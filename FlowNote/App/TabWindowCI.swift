import UIKit

// MARK: - CI: a tab sent to another window

extension RootViewController {
    private static var scenarioStarted = false

    /// CI (`-FlowNoteCIWindowScenario back|small|three`, run by WindowScenarioUITests, which
    /// makes a window small with ⌘M when the label says `step=minimize…`): windows made, then
    /// 「別ウィンドウで開く」 for the note 窓テスト, the windows before and after written to
    /// window-scenario-<name>.json (each window: on screen or not, place, size, tabs).
    /// - back: W1 (窓テスト2) behind W2 (窓テスト, the one sent; copy on) → W1.
    /// - small: W1 (窓テスト; copy off), W2 made small → W2 (its remembered tabs, if disconnected).
    /// - three: W1 (窓テスト2) behind, W2 (窓テスト; copy on), W3 made last and made small → W1.
    func runWindowScenario(_ name: String) {
        guard !Self.scenarioStarted else { return }
        Self.scenarioStarted = true
        CIWindows.watch()
        CIWindows.step = "setup"
        let app = UIApplication.shared
        guard let mine = view.window?.windowScene?.session else { return }
        // Windows of earlier runs closed: this one alone.
        for session in app.openSessions where session !== mine { app.requestSceneSessionDestruction(session, options: nil) }
        if name == "reset" {
            CIWindows.step = "done"
            return finishCIRun()
        }
        let library = NoteLibrary.shared
        library.refreshList { [weak self] _ in
            let sent = library.entries.first { $0.title == "窓テスト" }?.url ?? (try? library.createBlank(title: "窓テスト", pages: 2, in: ""))
            let other = library.entries.first { $0.title == "窓テスト2" }?.url ?? (try? library.createBlank(title: "窓テスト2", pages: 1, in: ""))
            guard let self, let sent, let other, let sentID = library.id(of: sent), let otherID = library.id(of: other) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                self.ciCloseAllTabs()
                var names = [mine.persistentIdentifier: "W1"]
                var minimized = "-"
                let finish = { (source: UISceneSession, copy: Bool, expected: String) in
                    self.ciSendAndRecord(name, source: source, copy: copy, expected: expected, names: names, minimized: minimized)
                }
                switch name {
                case "back":
                    self.openNote(at: other, fades: false) {
                        Self.ciNewWindow(opening: sentID, title: "窓テスト") { w2 in
                            guard let w2 else { return self.ciFail(name, "W2 was not made") }
                            names[w2.persistentIdentifier] = "W2"
                            finish(w2, true, "W1")
                        }
                    }
                case "small":
                    self.openNote(at: sent, fades: false) {
                        Self.ciNewWindow(opening: otherID, title: "窓テスト2") { w2 in
                            guard let w2 else { return self.ciFail(name, "W2 was not made") }
                            names[w2.persistentIdentifier] = "W2"
                            Self.ciMinimize(w2, "W2") { minimized = $0; finish(mine, false, "W2") }
                        }
                    }
                case "three":
                    self.openNote(at: other, fades: false) {
                        Self.ciNewWindow(opening: sentID, title: "窓テスト") { w2 in
                            guard let w2 else { return self.ciFail(name, "W2 was not made") }
                            names[w2.persistentIdentifier] = "W2"
                            Self.ciNewWindow(opening: otherID, title: "窓テスト2") { w3 in
                                guard let w3 else { return self.ciFail(name, "W3 was not made") }
                                names[w3.persistentIdentifier] = "W3"
                                Self.ciMinimize(w3, "W3") { minimized = $0; finish(w2, true, "W1") }
                            }
                        }
                    }
                default:
                    self.ciFail(name, "no such scenario")
                }
            }
        }
    }

    private func ciFail(_ name: String, _ why: String) {
        CIWindows.step = "done"
        let report: [String: Any] = ["scenario": name, "failed": why]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
            try? data.write(to: ciDocuments.appendingPathComponent("window-scenario-\(name).json"))
        }
        finishCIRun()
    }

    /// The windows before, 「別ウィンドウで開く」 from `source` (its open tab: 窓テスト), the windows 6 s after.
    private func ciSendAndRecord(_ name: String, source: UISceneSession, copy: Bool, expected: String, names: [String: String], minimized: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            guard let root = Self.ciRoot(source), let note = root.ciOpenNote, note.title == "窓テスト" else {
                return self.ciFail(name, "the source window does not show 窓テスト")
            }
            CIWindows.step = "before"
            let before = Self.ciWindows(names)
            root.openInOtherWindow(note, copy: copy)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self else { return }
                let report: [String: Any] = ["scenario": name, "source": names[source.persistentIdentifier] ?? "?", "copy": copy,
                                             "expected": expected, "minimized": minimized,
                                             "before": before, "after": Self.ciWindows(names)]
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
                    try? data.write(to: self.ciDocuments.appendingPathComponent("window-scenario-\(name).json"))
                }
                CIWindows.step = "done"
                self.finishCIRun()
            }
        }
    }

    private static func ciRoot(_ session: UISceneSession) -> RootViewController? {
        (session.scene as? UIWindowScene)?.windows.compactMap { $0.rootViewController as? RootViewController }.first
    }

    /// Polls `done` every 0.25 s for up to `timeout` s.
    private static func ciWait(_ timeout: Double, until done: @escaping () -> Bool, then: @escaping (Bool) -> Void) {
        let end = Date().addingTimeInterval(timeout)
        func check() {
            if done() { return then(true) }
            if Date() > end { return then(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: check)
        }
        check()
    }

    /// A new window (asked of iPadOS, as when there is no other window) with the note in a tab.
    private static func ciNewWindow(opening id: UUID, title: String, then: @escaping (UISceneSession?) -> Void) {
        let known = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
        let activity = NSUserActivity(activityType: openNoteActivity)
        activity.userInfo = ["noteID": id.uuidString]
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil)
        var made: UISceneSession?
        ciWait(15, until: {
            made = UIApplication.shared.openSessions.first { !known.contains($0.persistentIdentifier) }
            guard let found = made, let root = ciRoot(found) else { return false }
            return root.ciOpenNote?.title == title
        }) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { then(made) }
        }
    }

    /// Waits for the UI test to make `session`'s window small (⌘M, as a person does); says what came of it.
    private static func ciMinimize(_ session: UISceneSession, _ name: String, then: @escaping (String) -> Void) {
        CIWindows.step = "minimize-\(name)"
        ciWait(40, until: {
            guard let scene = session.scene else { return true }
            return scene.activationState == .background || scene.activationState == .unattached
        }) { ok in
            let state = session.scene.map { "connected, state \($0.activationState.rawValue)" } ?? "disconnected"
            CIWindows.step = "minimized"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let now = session.scene.map { "connected, state \($0.activationState.rawValue)" } ?? "disconnected"
                then(ok ? "\(name): \(state), 3 s later \(now)" : "\(name): not made small (\(state))")
            }
        }
    }

    /// Every window (named W1, W2, …): connected or not, its state (`activationState`: 0 in front
    /// and active, 1 in front and inactive, 2 in the background), its place and size on the
    /// screen, whether that is the whole screen, its tabs and the open one (a window not
    /// connected: its remembered tabs).
    private static func ciWindows(_ names: [String: String]) -> [[String: Any]] {
        UIApplication.shared.openSessions.map { session -> [String: Any] in
            var row: [String: Any] = ["name": names[session.persistentIdentifier] ?? String(session.persistentIdentifier.prefix(8))]
            if let scene = session.scene as? UIWindowScene, let root = ciRoot(session) {
                let space = scene.coordinateSpace, screen = scene.screen.bounds
                let f = space.convert(space.bounds, to: scene.screen.coordinateSpace)
                let tabs = root.ciTabs
                row["connected"] = true
                row["state"] = scene.activationState.rawValue
                row["frame"] = [f.minX, f.minY, f.width, f.height].map { Double($0.rounded()) }
                row["wholeScreen"] = f.insetBy(dx: -1, dy: -1).contains(screen)
                row["tabs"] = tabs.titles
                row["open"] = tabs.selected ?? -1
            } else {
                let tabs = ciRememberedTabs(session.persistentIdentifier)
                row["connected"] = false
                row["state"] = -1
                row["tabs"] = tabs.titles
                row["open"] = tabs.selected ?? -1
            }
            return row
        }.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
    }
}
