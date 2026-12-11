import UIKit

// MARK: - CI: frame drops of the fade between the home screen and a note

extension RootViewController {
    /// CI (`-FlowNoteFadeTiming YES`): the frames that came late while the home screen fades
    /// into a note (as a note tapped there) and the note back into the home screen (the home
    /// button), three rounds, with 200 notes and 30 folders in the library. Written to
    /// fade-timing.json, with whether the fade ran and how much of the screen left showed in
    /// its first frame.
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
            ("open", { [weak self] in self?.openNote(at: url, fade: true) }),
            ("home", { [weak self] in self?.showHome() }),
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
            var firstShown: CGFloat?
            var ran = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                recorder.mark()
                steps[i].1()
                // The note is read in the background first: the fade starts when it is shown.
                var frames = 0
                DisplayLinkLoop { done in
                    frames += 1
                    if let fade = self?.fadeForCI, fade.running, !ran {
                        ran = true
                        firstShown = fade.leftShown
                    }
                    done = ran || frames > 60
                }.start()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    var row = recorder.stop()
                    row["action"] = steps[i].0
                    row["round"] = round
                    row["faded"] = ran
                    row["firstShown"] = firstShown.map { Double($0) } ?? -1
                    row["libraryNotes"] = NoteLibrary.shared.entries.count
                    rows.append(row)
                    step(i + 1)
                }
            }
        }
        step(0)
    }
}
