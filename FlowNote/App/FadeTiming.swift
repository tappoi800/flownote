import UIKit

// MARK: - CI: the fade between a note and the home screen

extension RootViewController {
    /// CI (`-FlowNoteFadeTiming YES`): a note opened from the home screen (the note screen fading
    /// in), the home button (fading out), the note opened with 「ノートを開くときにフェードする」
    /// off (at once), the home button again; three rounds, with 200 notes and 30 folders in the
    /// library. Written to fade-timing.json: the frames that came late, whether a fade ran, and
    /// how much of the screen going away showed in each frame (the home screen when opening).
    func runFadeTiming() {
        let library = NoteLibrary.shared
        if (try? library.existingDirectory("棚01")) == nil {
            for f in 1...30 { _ = try? library.createFolder(named: String(format: "棚%02d", f)) }
            for n in 1...200 {
                let folder = n % 2 == 0 ? "" : String(format: "棚%02d", n % 30 + 1)
                _ = try? library.createBlank(title: "計測\(n)", pages: 1, in: folder)
            }
        }
        library.refreshList { [weak self] _ in
            let url = library.entries.first { $0.title == "フェード計測" }?.url
                ?? (try? library.createBlank(title: "フェード計測", pages: 3, in: ""))
            guard let self, let url else { return }
            self.showHome(fade: false)
            library.refreshList { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.measureFadeRound(url, round: 0, results: []) }
            }
        }
    }

    private func measureFadeRound(_ url: URL, round: Int, results: [[String: Any]]) {
        guard round < 3 else {
            if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted]) {
                try? data.write(to: ciDocuments.appendingPathComponent("fade-timing.json"))
            }
            return finishCIRun()
        }
        let steps: [(String, () -> Void)] = [
            ("open", { [weak self] in
                Self.fadesOnOpen = true
                self?.openNote(at: url)
            }),
            ("home", { [weak self] in self?.showHome() }),
            ("openOff", { [weak self] in
                Self.fadesOnOpen = false
                self?.openNote(at: url)
            }),
            ("home", { [weak self] in
                Self.fadesOnOpen = true
                self?.showHome()
            }),
            ("open", { [weak self] in self?.openNote(at: url) }),
            // The only tab closed by its button.
            ("closeLast", { [weak self] in self?.ciTapClose(0) }),
        ]
        var rows = results
        func step(_ i: Int) {
            guard i < steps.count else {
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.measureFadeRound(url, round: round + 1, results: rows)
                }
            }
            let recorder = FrameRecorder()
            recorder.start()
            var shown: [Double] = []
            var shownAt: [Double] = []
            var ran = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                recorder.mark()
                steps[i].1()
                // Each frame from the button: how much of the note screen shows (1 before the
                // fade starts), until it is gone.
                var frames = 0
                DisplayLinkLoop { done in
                    frames += 1
                    guard let self else {
                        done = true
                        return
                    }
                    let fade = self.fadeForCI
                    if fade.running { ran = true }
                    if steps[i].0 != "openOff" {
                        shown.append(Double(fade.running ? fade.leftShown ?? 1 : (ran ? 0 : 1)))
                        shownAt.append(fade.running ? fade.at ?? -1 : -1)
                    }
                    done = (ran && !fade.running) || frames > 60
                }.start()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    var row = recorder.stop()
                    row["action"] = steps[i].0
                    row["round"] = round
                    row["faded"] = ran
                    row["shown"] = shown.map { ($0 * 100).rounded() / 100 }
                    row["shownAt"] = shownAt.map { ($0 * 1000).rounded() }
                    row["libraryNotes"] = NoteLibrary.shared.entries.count
                    rows.append(row)
                    step(i + 1)
                }
            }
        }
        step(0)
    }

    /// (`-FlowNoteFadeRecordClose YES` as well: the note's tab, the only one, closed instead of the
    /// home button.)
    ///
    /// CI (`-FlowNoteFadeRecord YES`): for the screen recording of a note → the home screen. The
    /// home screen at an empty folder (nothing comes after the fade), a blank note opened, then
    /// after 3 s the home button; the run ends 2 s later. fade-record.json says the frames (the
    /// tab strip's and the tool bar's) before.
    func runFadeRecord() {
        let library = NoteLibrary.shared
        let folder = "フェード録画"
        if (try? library.existingDirectory(folder)) == nil { _ = try? library.createFolder(named: folder) }
        library.refreshList { [weak self] _ in
            let url = library.entries.first { $0.title == "フェード録画ノート" }?.url
                ?? (try? library.createBlank(title: "フェード録画ノート", pages: 2, in: ""))
            guard let self, let url else { return }
            self.ciCloseAllTabs()
            self.ciOpenFolder(folder)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.openNote(at: url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self else { return }
                    let scale = self.view.window?.screen.scale ?? 2
                    let info: [String: Any] = [
                        "scale": scale,
                        "screen": [Double(self.view.bounds.width), Double(self.view.bounds.height)],
                        "tabStrip": self.ciFrame(of: self.tabStripForCI),
                        "toolBar": self.ciFrame(of: self.ciEditor?.toolBarView),
                        "pressed": CACurrentMediaTime(),
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) {
                        try? data.write(to: ciDocuments.appendingPathComponent("fade-record.json"))
                    }
                    if UserDefaults.standard.bool(forKey: "FlowNoteFadeRecordClose") { self.ciTapClose(0) } else { self.showHome() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.finishCIRun() }
                }
            }
        }
    }

    /// CI (`-FlowNoteFadeOpenRecord YES`): for the screen recording of the home screen → a note
    /// (with the text of the sample PDF). The home screen at an empty folder, then after 2 s the
    /// note opened; fade-record.json says the frames (the tab strip's and the tool bar's) once it
    /// is there. The run ends 2 s later.
    func runFadeOpenRecord() {
        let library = NoteLibrary.shared
        let folder = "フェード録画"
        if (try? library.existingDirectory(folder)) == nil { _ = try? library.createFolder(named: folder) }
        library.refreshList { [weak self] _ in
            let pdf = Bundle.main.url(forResource: "Sample", withExtension: "pdf").flatMap { try? Data(contentsOf: $0) }
            let url = library.entries.first { $0.title == "フェード開く録画" }?.url
                ?? pdf.flatMap { try? library.create(title: "フェード開く録画", pdf: $0, in: "") }
            guard let self, let url else { return }
            Self.fadesOnOpen = true
            self.ciOpenFolder(folder)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.openNote(at: url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self else { return }
                    let info: [String: Any] = [
                        "scale": self.view.window?.screen.scale ?? 2,
                        "screen": [Double(self.view.bounds.width), Double(self.view.bounds.height)],
                        "tabStrip": self.ciFrame(of: self.tabStripForCI),
                        "toolBar": self.ciFrame(of: self.ciEditor?.toolBarView),
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) {
                        try? data.write(to: self.ciDocuments.appendingPathComponent("fade-open-record.json"))
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.finishCIRun() }
                }
            }
        }
    }

    /// A view's frame in the window (points), for CI.
    private func ciFrame(of view: UIView?) -> [Double] {
        guard let view, let window = view.window else { return [] }
        let r = view.convert(view.bounds, to: window)
        return [r.minX, r.minY, r.width, r.height].map(Double.init)
    }
}
