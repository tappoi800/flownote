import UIKit

// MARK: - CI: a tab opened in another window

extension RootViewController {
    private static var windowMoveStarted = false

    /// CI (`-FlowNoteCIWindowMove YES`): a note's tab sent to another window twice from the first
    /// window: 「コピーして開く」 on (a new window is made; the tab stays here too), then off (the
    /// other window, which already has the note: its tab shown, none added; the tab here closed).
    /// The windows and their tabs after each are written to window-move.json, with the windows
    /// before (no window may appear but the one made).
    func runWindowMove() {
        guard !Self.windowMoveStarted else { return }
        Self.windowMoveStarted = true
        let library = NoteLibrary.shared
        library.refreshList { [weak self] _ in
            let first = library.entries.first { $0.title == "窓テスト" }?.url
                ?? (try? library.createBlank(title: "窓テスト", pages: 2, in: ""))
            let second = library.entries.first { $0.title == "窓テスト2" }?.url
                ?? (try? library.createBlank(title: "窓テスト2", pages: 1, in: ""))
            guard let self, let first, let second else { return }
            let documents = self.ciDocuments
            var report: [String: Any] = ["before": Self.ciWindows()]
            self.openNote(at: second) { [weak self] in
                self?.openNote(at: first) { [weak self] in
                    guard let self, let note = self.ciOpenNote else { return }
                    report["here"] = self.ciTabs.titles
                    self.openInOtherWindow(note, copy: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                        guard let self else { return }
                        report["copy"] = Self.ciWindows()
                        // The first window again, its tab of the note shown, then moved.
                        if let i = self.ciTabs.titles.firstIndex(of: "窓テスト") { self.ciSelect(i) }
                        guard let note = self.ciOpenNote else { return self.finishCIRun() }
                        self.openInOtherWindow(note, copy: false)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                            report["move"] = Self.ciWindows()
                            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
                                try? data.write(to: documents.appendingPathComponent("window-move.json"))
                            }
                            // The window made here closed again (the runs after start with one window).
                            let mine = self?.view.window?.windowScene?.session
                            for session in UIApplication.shared.openSessions where session !== mine {
                                UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.finishCIRun() }
                        }
                    }
                }
            }
        }
    }

    /// Every window: its session, whether it is on screen (`activationState`: 0 in front and
    /// active, 1 in front and inactive, 2 in the background, e.g. made small), its place and
    /// size on the screen (its coordinate space in the screen's), whether that is the whole screen,
    /// its tabs and the open one.
    private static func ciWindows() -> [String: Any] {
        let app = UIApplication.shared
        var windows: [[String: Any]] = []
        for case let scene as UIWindowScene in app.connectedScenes {
            for window in scene.windows {
                guard let root = window.rootViewController as? RootViewController else { continue }
                let tabs = root.ciTabs
                let space = scene.coordinateSpace, screen = scene.screen.bounds
                let f = space.convert(space.bounds, to: scene.screen.coordinateSpace)
                windows.append(["session": String(scene.session.persistentIdentifier.prefix(8)),
                                "state": scene.activationState.rawValue, "tabs": tabs.titles, "open": tabs.selected ?? -1,
                                "frame": [f.minX, f.minY, f.width, f.height].map { Double($0.rounded()) },
                                "wholeScreen": f.insetBy(dx: -1, dy: -1).contains(screen)])
            }
        }
        let screen = (app.connectedScenes.first as? UIWindowScene)?.screen.bounds ?? .zero
        return ["connected": app.connectedScenes.count, "sessions": app.openSessions.count, "windows": windows,
                "screen": [screen.width, screen.height].map(Double.init),
                "placement": UserDefaults.standard.string(forKey: "FlowNoteCIWindowPlacement") ?? "standard"]
    }
}
