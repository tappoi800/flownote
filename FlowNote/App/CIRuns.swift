import UIKit

/// CI only: measurements and checks that need the real app (several launches).
///
/// `-FlowNoteOpenTiming <mode> -FlowNoteRunToken <n>`: how long opening a note takes, from the
/// tap until the first frame with its ink is drawn, by kind:
/// - `setup`: makes three 100-page notes with ink (not measured);
/// - `first-0/1/2`: opens note A / B / C for the first time (a fresh app run);
/// - `relaunch`: the app was quit and started again; opens note A (opened before);
/// - in every measured run, after the first open: closing the tab and opening the note again
///   (`reopen`, 5 times), then switching between two tabs (`switch`, 6 times).
/// Each run first shows the library for 1.5 s (as a person would), during which the launch
/// warm-up runs. Results are appended to Documents/open-timing.json; when a run is done its
/// token is written to Documents/ci-status.txt.
///
/// `-FlowNoteAddPageTiming YES`: frame drops when a page is added, by the menu ("insert after")
/// and by pulling past the last page, 3 times each, in a 30-page note with ink. For each, the
/// display link's frame intervals are recorded for 1 s before and 1.5 s after the action
/// (the autosave runs 0.8 s after a change, so it is inside the window). Results in
/// Documents/add-page-timing.json.
///
/// `-FlowNoteExportCheck YES`: writes a `.flownotez` of a generated note (PDF pages, templates,
/// ink) to Documents/check.flownotez, with the SHA-256 of every file in the package in
/// Documents/check-manifest.json, so CI can unpack it with `unzip` and `ditto` and compare.
extension RootViewController {
    static let timingNotes = ["計測ノートA", "計測ノートB", "計測ノートC"]

    /// The app's Documents folder (where CI looks), whatever folder the library is using.
    var ciDocuments: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    func finishCIRun() {
        let token = UserDefaults.standard.string(forKey: "FlowNoteRunToken") ?? "done"
        try? Data(token.utf8).write(to: ciDocuments.appendingPathComponent("ci-status.txt"))
    }

    // MARK: - Open timing

    func runOpenTiming(_ mode: String) {
        let library = NoteLibrary.shared
        if mode == "setup" {
            for name in Self.timingNotes {
                for entry in library.list() where entry.title == name { try? library.delete(entry.url) }
                guard let url = try? library.createBlank(title: name, pages: 100), let note = try? library.open(url) else { continue }
                var all: [Int: [PageStroke]] = [:]
                for page in 0..<100 { all[page] = Self.timingStrokes(seed: page) }
                note.apply(all, origin: nil)
                try? note.saveNow()
                library.close(note)
            }
            try? FileManager.default.removeItem(at: ciDocuments.appendingPathComponent("open-timing.json"))
            finishCIRun()
            return
        }
        let first: String
        let category: String
        if mode.hasPrefix("first-"), let k = Int(mode.dropFirst(6)), Self.timingNotes.indices.contains(k) {
            first = Self.timingNotes[k]
            category = "first"
        } else {
            first = Self.timingNotes[0]
            category = "relaunch"
        }
        let other = first == Self.timingNotes[0] ? Self.timingNotes[1] : Self.timingNotes[0]
        guard let firstURL = library.list().first(where: { $0.title == first })?.url,
              let otherURL = library.list().first(where: { $0.title == other })?.url else {
            finishCIRun()
            return
        }
        var results: [[String: Any]] = []
        func record(_ kind: String, _ seconds: Double) {
            // Where the time went (stages of the open just measured), for slow ones.
            let stages = OpenTimings.snapshot.mapValues { ($0 * 1000).rounded() }
            results.append(["category": kind, "seconds": seconds, "run": mode, "stagesMs": stages])
        }
        // The library is on screen for a moment first (the launch warm-up runs meanwhile).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.timeOpen(firstURL) { seconds in
                record(category, seconds)
                self.reopen(firstURL, times: 5, record: { record("reopen", $0) }) {
                    // A second tab, then switching back and forth.
                    self.timeOpen(otherURL, newTab: true) { _ in
                        self.switchTabs(times: 6, record: { record("switch", $0) }) {
                            self.appendTimings(results)
                            self.finishCIRun()
                        }
                    }
                }
            }
        }
    }

    private static func timingStrokes(seed: Int) -> [PageStroke] {
        (0..<120).map { i -> PageStroke in
            var p: [Float] = []
            for k in 0..<60 {
                let x: Float = 40 + Float(i % 12) * 45 + Float(k) * 0.6
                let y: Float = 40 + Float(i / 12) * 75 + sin(Float(k + seed) * 0.3) * 8
                p.append(x)
                p.append(y)
            }
            return PageStroke(p: p, w: 1.2, c: [0, 0, 0])
        }
    }

    /// Opens a note and reports the time until its first frame is drawn.
    private func timeOpen(_ url: URL, newTab: Bool = false, done: @escaping (Double) -> Void) {
        OpenTimings.reset()
        let start = CACurrentMediaTime()
        openNote(at: url, newTab: newTab) {
            OpenTimings.record("9 open: note handed to the tab", CACurrentMediaTime() - start)
            self.whenFirstFrameDrawn { done(CACurrentMediaTime() - start) }
        }
    }

    private func reopen(_ url: URL, times: Int, record: @escaping (Double) -> Void, then: @escaping () -> Void) {
        guard times > 0 else { return then() }
        closeSelectedTab()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.timeOpen(url) { seconds in
                record(seconds)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.reopen(url, times: times - 1, record: record, then: then)
                }
            }
        }
    }

    private func switchTabs(times: Int, record: @escaping (Double) -> Void, then: @escaping () -> Void) {
        guard times > 0 else { return then() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let start = CACurrentMediaTime()
            self.selectOtherTab()
            self.whenFirstFrameDrawn {
                record(CACurrentMediaTime() - start)
                self.switchTabs(times: times - 1, record: record, then: then)
            }
        }
    }

    // MARK: - Switching tabs: the first frames

    /// CI (`-FlowNoteOpenDemo YES -FlowNoteDemoTabs tab-switch`): the PDF demo note and a
    /// handwritten note in two tabs, switched 8 times. Switches 1-4 come quickly; for 5-8 the tab's
    /// last picture stays 3 s (as the very first frame shows it), so CI can screenshot it
    /// (`tabswitch-held-<k>.txt` is written then) and the canvas after it
    /// (`tabswitch-live-<k>.txt`). For each switch, `tabswitch.txt` says whether the picture was
    /// shown first and how many frames after it were not sharp (see `SwitchWatch`); the last line
    /// is the total (`done, not sharp 0` when every switch was right).
    func runTabSwitchDemo(pdfNote: URL) {
        let library = NoteLibrary.shared
        let docs = ciDocuments
        for entry in library.list() where entry.title == "CI手書き" { try? library.delete(entry.url) }
        guard let hand = try? library.createBlank(title: "CI手書き", pages: 3), let note = try? library.open(hand) else {
            return openNote(at: pdfNote)
        }
        var all: [Int: [PageStroke]] = [:]
        for page in 0..<3 { all[page] = Self.timingStrokes(seed: page) }
        note.apply(all, origin: nil)
        try? note.saveNow()
        library.close(note)

        var log = ""
        var total = 0
        func write(_ name: String, _ text: String) {
            try? text.write(to: docs.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        func step(_ k: Int) {
            guard k <= 8 else {
                log += "done, not sharp \(total)\n"
                write("tabswitch.txt", log)
                write("tabswitch-done.txt", "done")
                return
            }
            let slow = k >= 5
            InkNoteViewController.pictureHoldForCI = slow ? 3 : 0
            let start = CACurrentMediaTime()
            var finished = false
            func finish(_ line: String) {
                guard !finished else { return }
                finished = true
                // The frames for a moment after the picture went are counted too.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if slow { write("tabswitch-live-\(k).txt", "live") }
                    total += SwitchWatch.shared.notSharp
                    log += "switch \(k): \(line), \(SwitchWatch.shared.summary)\n"
                    write("tabswitch.txt", log)
                    DispatchQueue.main.asyncAfter(deadline: .now() + (slow ? 2 : 0.3)) { step(k + 1) }
                }
            }
            onTabShownForCI = { editor, shown in
                SwitchWatch.shared.begin(editor.rendererWatchID, picture: shown)
                let title = editor.note.title
                guard shown else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish("to \(title), no picture: \(self.pictureNoteForCI)") }
                    return
                }
                editor.onPictureGone = { reason in
                    SwitchWatch.shared.reveal()
                    finish(String(format: "to %@, picture gone after %.0f ms (%@)", title,
                                  (CACurrentMediaTime() - start) * 1000, reason))
                }
                if slow {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { write("tabswitch-held-\(k).txt", "held") }
                }
            }
            selectOtherTab()
        }
        openNote(at: pdfNote) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.openNote(at: hand, newTab: true) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { step(1) }
                }
            }
        }
    }

    private func appendTimings(_ results: [[String: Any]]) {
        let file = ciDocuments.appendingPathComponent("open-timing.json")
        var all = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        all += results
        if let data = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted]) { try? data.write(to: file) }
    }

    // MARK: - Smoothness of adding a page

    func runAddPageTiming() {
        let library = NoteLibrary.shared
        for entry in library.list() where entry.title == "追加計測" { try? library.delete(entry.url) }
        guard let url = try? library.createBlank(title: "追加計測", pages: 30), let note = try? library.open(url) else {
            return finishCIRun()
        }
        var all: [Int: [PageStroke]] = [:]
        for page in 0..<30 { all[page] = Self.timingStrokes(seed: page) }
        note.apply(all, origin: nil)
        try? note.saveNow()
        library.close(note)

        var results: [[String: Any]] = []
        let actions = ["write", "scroll", "zoom", "menu", "pull", "write", "scroll", "zoom", "menu", "pull",
                       "write", "scroll", "zoom", "menu", "pull"]
        func step(_ i: Int) {
            guard i < actions.count, let editor = self.ciEditor else {
                if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted]) {
                    try? data.write(to: self.ciDocuments.appendingPathComponent("add-page-timing.json"))
                }
                return self.finishCIRun()
            }
            // Scrolling is compared from the middle of the note (it needs room to scroll).
            editor.showPage(["scroll", "write", "zoom"].contains(actions[i]) ? 10 : editor.note.pageCount - 1)
            // The frames the content should change on screen: while the action drives it.
            var contentWindow: (from: CFTimeInterval, to: CFTimeInterval)?
            let recorder = FrameRecorder()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                recorder.start()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    OpenTimings.reset()
                    InkNoteViewController.ciFrameLog = []
                    recorder.mark()
                    RenderStats.start()
                    let actionStart = CACurrentMediaTime()
                    if actions[i] == "scroll" || actions[i] == "write" || actions[i] == "zoom" {
                        contentWindow = (actionStart + 0.05, actionStart + 1.15)
                    }
                    if actions[i] == "zoom" {
                        // Pinching in and out for 1.2 s (zoom 1 -> 2 -> 1).
                        var frame = 0
                        let zoomer = DisplayLinkLoop { done in
                            frame += 1
                            editor.zoomForTesting(1 + sin(CGFloat(frame) / 72 * .pi))
                            done = frame >= 72
                        }
                        zoomer.start()
                    } else if actions[i] == "scroll" {
                        // Ordinary scrolling for 1.2 s (the comparison: the same screen redrawn every frame).
                        var remaining = 72
                        let scroller = DisplayLinkLoop { done in
                            editor.scrollBy(6)
                            remaining -= 1
                            done = remaining <= 0
                        }
                        scroller.start()
                    } else if actions[i] == "write" {
                        // Writing for 1.2 s: short wavy strokes left to right, line by line, two
                        // pen samples a frame (as the Pencil delivers them), with pressure; each
                        // ends in a hook (a flick as the pen lifts), cut when the pen lifts.
                        var frame = 0
                        let origin = CGPoint(x: editor.view.bounds.midX - 300, y: editor.view.bounds.midY - 200)
                        let writer = DisplayLinkLoop { done in
                            let stroke = frame / 18, inStroke = frame % 18
                            let base = CGPoint(x: origin.x + CGFloat(stroke % 4) * 150, y: origin.y + CGFloat(stroke / 4) * 60)
                            func point(_ t: CGFloat, force: CGFloat = 0.5) -> PencilStrokeRecognizer.Sample {
                                .init(location: CGPoint(x: base.x + t * 6, y: base.y + sin(t * 0.7) * 14),
                                      time: CACurrentMediaTime(), force: force)
                            }
                            let t = CGFloat(inStroke * 2)
                            if inStroke == 0 { editor.handle(.down, [point(0)]) }
                            if inStroke == 17 {
                                let end = point(t).location
                                editor.handle(.move, [.init(location: CGPoint(x: end.x + 0.5, y: end.y + 1.5), time: CACurrentMediaTime(), force: 0.03)])
                                editor.handle(.up, [.init(location: CGPoint(x: end.x - 1.5, y: end.y + 3.5), time: CACurrentMediaTime() + 0.001, force: 0)])
                            } else {
                                editor.handle(.move, [point(t + 1), point(t + 2)])
                            }
                            frame += 1
                            done = frame >= 72
                        }
                        writer.start()
                    } else if actions[i] == "menu" {
                        // The scroll to the new page (about 0.3 s) once it starts.
                        editor.onInsertScrollStart = { _ in
                            let now = CACurrentMediaTime()
                            contentWindow = (now + 0.02, now + 0.28)
                            editor.onInsertScrollStart = nil
                        }
                        editor.insertPage(TemplateLibrary.builtIn[1], at: editor.currentPageIndex + 1)
                    } else {
                        editor.setPullArmed(true)
                        editor.addPageFromPull()
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        var row = recorder.stop()
                        row["action"] = actions[i]
                        row["mainThread"] = OpenTimings.snapshot.filter { $0.key.hasPrefix("add:") }.mapValues { $0 * 1000 }
                        let frames = InkNoteViewController.ciFrameLog ?? []
                        InkNoteViewController.ciFrameLog = nil
                        let draws = frames.map { $0.draw }.filter { $0 > 0 }
                        row["drawMaxMs"] = draws.max() ?? 0
                        row["drawAvgMs"] = draws.isEmpty ? 0 : draws.reduce(0, +) / Double(draws.count)
                        row["tickMaxMs"] = frames.map { $0.tick }.max() ?? 0
                        let presents = RenderStats.stop()
                        row["drawnFrames"] = presents.count
                        let strokes = RenderStats.strokeCheck
                        row["strokeFrames"] = strokes.frames
                        row["strokeGaps"] = strokes.gaps
                        let cpu = RenderStats.renderCPU
                        row["renderCpuMedianMs"] = cpu.median
                        row["renderCpuMaxMs"] = cpu.max
                        if let window = contentWindow {
                            let frame = (row["frameMs"] as? Double ?? 1000.0 / 60) / 1000
                            let content = RenderStats.dropped(presents, from: window.from, to: window.to, frame: frame)
                            row["contentDropped"] = content.dropped
                            row["contentLongestMs"] = content.longestMs
                        }
                        results.append(row)
                        step(i + 1)
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.openNote(at: url) {
                self.whenFirstFrameDrawn {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { step(0) }
                }
            }
        }
    }

    // MARK: - Goodnotes import: a big file, while writing in another note

    /// `-FlowNoteGoodnotesTiming YES -FlowNoteFrameLog YES`: a generated 120-page `.goodnotes`
    /// (a 120-page lecture PDF, 40 lines on every page) is imported while the Pencil writes in
    /// another note without a break. Recorded: the import time, the main thread's dropped frames
    /// and longest frame while writing, and the imported note's pages and lines. Results in
    /// Documents/goodnotes-timing.json.
    func runGoodnotesTiming() {
        let library = NoteLibrary.shared
        for entry in library.list() where entry.title.hasPrefix("取り込み計測") || entry.title == "書きながら" { try? library.delete(entry.url) }
        guard let url = try? library.createBlank(title: "書きながら", pages: 3) else { return finishCIRun() }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("取り込み計測.goodnotes")
        DispatchQueue.global(qos: .utility).async {
            let gn: CGFloat = 1091.35 / 595.28
            let size = CGSize(width: 595.28, height: 841.89)
            let lecture = GoodnotesTestFile.pdf(Array(repeating: size, count: 120))
            // A photo, a sticky note and a text box on every fourth page (pasted as pictures).
            let photo = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 320)).jpegData(withCompressionQuality: 0.8) { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 400, height: 320))
            }
            let pages = (0..<120).map { page in
                GoodnotesTestFile.Page(pdf: 0, pdfPage: page + 1, size: CGSize(width: size.width * gn, height: size.height * gn),
                                       lines: (0..<40).map { i in
                                           GoodnotesTestFile.Line(points: (0..<30).map { k in
                                               CGPoint(x: 80 + CGFloat(k) * 25, y: 100 + CGFloat(i) * 35 + sin(CGFloat(k + page)) * 6)
                                           }, width: 2)
                                       },
                                       image: page % 4 == 0 ? 0 : nil, sticky: page % 4 == 0 ? "付箋 \(page + 1)" : nil,
                                       textBox: page % 4 == 0 ? "文字ボックス \(page + 1)" : nil)
            }
            try? GoodnotesTestFile.make(pdfs: [lecture], images: [photo], pages: pages).write(to: source)
            DispatchQueue.main.async {
                self.openNote(at: url) {
                    self.whenFirstFrameDrawn {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.importWhileWriting(source) }
                    }
                }
            }
        }
    }

    private func importWhileWriting(_ source: URL) {
        guard let editor = ciEditor else { return finishCIRun() }
        let recorder = FrameRecorder()
        recorder.start()
        recorder.mark()
        FrameLog.shared.begin("取り込み中に書く")
        var importing = true
        var frame = 0
        let origin = CGPoint(x: editor.view.bounds.midX - 300, y: 160)
        DisplayLinkLoop { done in
            let stroke = frame / 18, inStroke = frame % 18
            let base = CGPoint(x: origin.x + CGFloat(stroke % 4) * 150, y: origin.y + CGFloat((stroke / 4) % 12) * 50)
            func point(_ t: CGFloat) -> PencilStrokeRecognizer.Sample {
                .init(location: CGPoint(x: base.x + t * 6, y: base.y + sin(t * 0.7) * 10), time: CACurrentMediaTime())
            }
            let t = CGFloat(inStroke * 2)
            if inStroke == 0 { editor.handle(.down, [point(0)]) }
            if inStroke == 17 { editor.handle(.up, [point(t)]) } else { editor.handle(.move, [point(t + 1), point(t + 2)]) }
            frame += 1
            if frame % 120 == 0 { FrameLog.shared.begin("取り込み中に書く") }
            done = !importing && inStroke == 17
        }.start()
        let started = CACurrentMediaTime()
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(forName: .flowNoteImportChanged, object: nil, queue: .main) { _ in
            guard GoodnotesImporter.shared.state == nil else { return }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            let seconds = CACurrentMediaTime() - started
            importing = false
            let outcomes = GoodnotesImporter.shared.history.suffix(1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                var row = recorder.stop()
                row["importSeconds"] = seconds
                row["writtenFrames"] = frame
                if case .imported(let url, let report)? = outcomes.first {
                    row["pages"] = report.pages
                    row["strokes"] = report.strokes
                    // Pasted as pictures, or brought in as FlowNote's own (text boxes, images).
                    row["pasted"] = report.pasted.count + (report.converted?.count ?? 0)
                    row["converted"] = report.converted?.count ?? 0
                    row["note"] = url.lastPathComponent
                } else {
                    row["pages"] = 0
                    if case .failed(_, let message)? = outcomes.first {
                        row["error"] = message
                    } else {
                        row["error"] = "no outcome"
                    }
                }
                if let data = try? JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: self.ciDocuments.appendingPathComponent("goodnotes-timing.json"))
                }
                try? FileManager.default.removeItem(at: self.ciDocuments.appendingPathComponent("frame-log.txt"))
                try? FileManager.default.copyItem(at: FrameLog.shared.flushedFileURL(),
                                                  to: self.ciDocuments.appendingPathComponent("frame-log.txt"))
                self.writePressureComparison()
                self.finishCIRun()
            }
        }
        GoodnotesImporter.shared.importFiles([source])
    }

    /// For scripts/compare_goodnotes_pdf.sh: lines whose width changes (pressure), drawn as
    /// Goodnotes draws them (the width changing all along) in goodnotes-pressure-reference.pdf,
    /// and as FlowNote exports them after importing them (short strokes of near-equal width) in
    /// goodnotes-pressure-flownote.pdf. Compared, the joints must not show.
    private func writePressureComparison() {
        let a4 = CGSize(width: 1091.35, height: 1543.47)
        let lines: [GoodnotesTestFile.Line] = (0..<6).map { row in
            let top = 150 + CGFloat(row) * 220
            let thick: CGFloat = [4, 8, 14, 20, 30, 40][row]
            let period: CGFloat = 50 + CGFloat(row) * 10
            let points: [CGPoint] = (0...180).map { i -> CGPoint in
                let x: CGFloat = 80 + CGFloat(i) * 5
                let y: CGFloat = top + 60 * sin(x / period)
                return CGPoint(x: x, y: y)
            }
            let widths: [CGFloat] = (0...180).map { i -> CGFloat in
                let wave: CGFloat = 0.5 + 0.5 * sin(CGFloat(i) / 9)
                return thick * (0.15 + 0.85 * wave)
            }
            return GoodnotesTestFile.Line(points: points, width: 1, widths: widths)
        }
        let data = GoodnotesTestFile.make(pdfs: [], pages: [.init(pdf: nil, size: a4, lines: lines)])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pressure-\(UUID().uuidString).flownote")
        defer { try? FileManager.default.removeItem(at: folder) }
        guard (try? GoodnotesImport.build(data, name: "筆圧", into: folder)) != nil, let note = try? NoteDocument(url: folder),
              let file = try? GoodnotesFile.read(data) else { return }
        let overlay = GoodnotesImport.Overlay()
        _ = overlay.begin(size: CGSize(width: 595.28, height: 841.89), scale: 595.28 / 1091.35)
        for case .stroke(let stroke) in file.pages[0].elements { overlay.draw(stroke) }
        overlay.end()
        try? overlay.finish()?.write(to: ciDocuments.appendingPathComponent("goodnotes-pressure-reference.pdf"))
        try? NoteExport.pdf(note, width: .original).write(to: ciDocuments.appendingPathComponent("goodnotes-pressure-flownote.pdf"))
        note.stopPresenting()
    }

    // MARK: - Sync: writing while another device's changes come in

    /// `-FlowNoteSyncTiming YES -FlowNoteFrameLog YES`: a note in a shared folder (as in iCloud
    /// Drive) is open and written in with the Pencil (1.2 s of strokes, then 0.8 s rest, 5 times).
    /// Meanwhile "another device" (a background queue, mark "bbbb") changes the note every 0.3 s
    /// as iCloud would bring it in: a new page file and a new table of contents, written with file
    /// coordination; every other change is on the page being written on. Recorded: the main
    /// thread's dropped frames over the whole time (and the frame log), how many changes were put
    /// in, and, from storage at the end, whether every stroke of both sides is in the note.
    /// Results in Documents/sync-timing.json.
    /// CI: how far a run got (printed by CI when a run does not finish).
    func ciStep(_ text: String) {
        let file = ciDocuments.appendingPathComponent("ci-progress.txt")
        let line = Data("\(String(format: "%.2f", CACurrentMediaTime())) \(text)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: file)
        }
    }

    func runSyncTiming() {
        try? FileManager.default.removeItem(at: ciDocuments.appendingPathComponent("ci-progress.txt"))
        ciStep("start")
        let folder = ciDocuments.appendingPathComponent("SyncCI")
        try? FileManager.default.removeItem(at: folder)
        var policy = StoragePolicy()
        policy.device = "aaaa"
        policy.shared = true
        NoteLibrary.shared.use(root: folder, trash: ciDocuments.appendingPathComponent("SyncCI-deleted"), policy: policy)
        FrameLog.shared.clear()
        NoteDocument.saveQueue.async {
            guard let url = try? NoteLibrary.shared.createBlank(title: "同期計測", pages: 6) else {
                return DispatchQueue.main.async { self.finishCIRun() }
            }
            DispatchQueue.main.async {
                self.ciStep("created")
                self.openNote(at: url) {
                    self.ciStep("opened")
                    self.whenFirstFrameDrawn {
                        self.ciStep("first frame")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.syncSessions(url) }
                    }
                }
            }
        }
    }

    private func syncSessions(_ url: URL) {
        guard let editor = ciEditor else { return finishCIRun() }
        let other = DispatchQueue(label: "ci.other-device")
        var otherWrites: [Float] = []
        var running = true
        // Another device's change every 0.3 s.
        func otherDevice(_ k: Int) {
            guard running else { return }
            other.async {
                let marker = Float(1000 + k)
                if Self.writeAsOtherDevice(url, page: k % 2 == 0 ? 4 : 0, marker: marker) {
                    DispatchQueue.main.async { otherWrites.append(marker) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { otherDevice(k + 1) }
            }
        }
        let recorder = FrameRecorder()
        recorder.start()
        recorder.mark()
        RenderStats.start()
        otherDevice(0)
        var session = 0
        var written = 0
        func write() {
            guard session < 5 else { return finish() }
            ciStep("session \(session), other device wrote \(otherWrites.count)")
            FrameLog.shared.begin("同期を受けながら書く")
            var frame = 0
            let origin = CGPoint(x: editor.view.bounds.midX - 300, y: 140 + CGFloat(session) * 40)
            DisplayLinkLoop { done in
                let stroke = frame / 18, inStroke = frame % 18
                let base = CGPoint(x: origin.x + CGFloat(stroke % 4) * 150, y: origin.y)
                func point(_ t: CGFloat) -> PencilStrokeRecognizer.Sample {
                    .init(location: CGPoint(x: base.x + t * 6, y: base.y + sin(t * 0.7) * 10), time: CACurrentMediaTime())
                }
                let t = CGFloat(inStroke * 2)
                if inStroke == 0 { editor.handle(.down, [point(0)]) }
                if inStroke == 17 {
                    editor.handle(.up, [point(t)])
                    written += 1
                } else {
                    editor.handle(.move, [point(t + 1), point(t + 2)])
                }
                frame += 1
                done = frame >= 72
            }.start()
            session += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { write() }
        }
        func finish() {
            running = false
            // The last changes go in (no one writes now), then everything is saved.
            ciStep("finishing")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.ciStep("last changes")
                editor.note.storageChanged()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    var row = recorder.stop()
                    _ = RenderStats.stop()
                    editor.syncToNote()
                    self.ciStep("saving")
                    // Saved for good: a save may stop once to put a late change in first.
                    func saved(_ tries: Int, then: @escaping () -> Void) {
                        editor.note.save {
                            if editor.note.hasUnsavedChanges, tries > 0 {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { saved(tries - 1, then: then) }
                            } else {
                                then()
                            }
                        }
                    }
                    saved(20) {
                        self.ciStep("saved")
                        NoteDocument.saveQueue.async {
                            let note = try? NoteDocument(url: url)
                            let strokes = note.map { n in (0..<n.pageCount).flatMap { n.ink($0) } } ?? []
                            DispatchQueue.main.async {
                                let markers = Set(strokes.compactMap { $0.p.count == 4 ? $0.p[1] : nil })
                                row["otherWrites"] = otherWrites.count
                                row["otherMissing"] = otherWrites.filter { !markers.contains($0) }.count
                                row["ownWritten"] = written
                                row["ownStored"] = strokes.filter { $0.p.count > 4 }.count
                                row["pages"] = note?.pageCount ?? 0
                                if let data = try? JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]) {
                                    try? data.write(to: self.ciDocuments.appendingPathComponent("sync-timing.json"))
                                }
                                try? FileManager.default.removeItem(at: self.ciDocuments.appendingPathComponent("frame-log.txt"))
                                try? FileManager.default.copyItem(at: FrameLog.shared.flushedFileURL(),
                                                                  to: self.ciDocuments.appendingPathComponent("frame-log.txt"))
                                self.finishCIRun()
                            }
                        }
                    }
                }
            }
        }
        write()
    }

    /// Another device's change as iCloud brings it in: one stroke (a marker in y) added to a page,
    /// in a new page file of its own, and the table of contents replaced, both coordinated.
    private static func writeAsOtherDevice(_ url: URL, page index: Int, marker: Float) -> Bool {
        var ok = false
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil) { url in
            guard var toc = try? NoteFileStore.readTOC(at: url), toc.pages.indices.contains(index) else { return }
            var page = toc.pages[index]
            let existing = page.ink.flatMap { try? NoteFileStore.readInk(at: url, file: $0) } ?? []
            let revision = (page.ink.flatMap(NoteFormat.parsePageFile)?.revision ?? 0) + 1
            let file = NoteFormat.pageInkFile(page: page.id, revision: revision, device: "bbbb")
            let strokes = existing + [PageStroke(p: [20, marker, 300, marker], w: 2, c: [1, 0, 0])]
            guard let data = try? NoteFormat.encoder().encode(PageInkFile(strokes: strokes)) else { return }
            try? NoteFileStore.atomicWrite(data, to: url.appendingPathComponent(file))
            page.history = [page.inkMark] + (page.history ?? [])
            page.ink = file
            toc.pages[index] = page
            toc.modified = Date()
            if let tocData = try? NoteFormat.encoder().encode(toc) {
                ok = (try? NoteFileStore.atomicWrite(tocData, to: url.appendingPathComponent(NoteFormat.tocFile))) != nil
            }
        }
        return ok
    }

    // MARK: - Search: taking text out of PDFs, search speed, and nothing running meanwhile

    /// `-FlowNoteSearchTiming YES -FlowNoteFrameLog YES`: a 100-page text PDF imported into a new
    /// note (its text taken out once at import). Its index is then thrown away, as for a note
    /// imported before indexes existed; the note is opened, and 2 s untouched, scrolling and a page
    /// add are recorded in the frame log, checking that nothing is being extracted meanwhile. Then
    /// the first search (which takes the text out) and later searches are timed.
    func runSearchTiming() {
        let library = NoteLibrary.shared
        for entry in library.list() where entry.title == "検索計測" { try? library.delete(entry.url) }
        let text = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            for n in 1...100 {
                context.beginPage(withBounds: CGRect(x: 0, y: 0, width: n % 2 == 0 ? 842 : 595, height: n % 2 == 0 ? 595 : 842),
                                  pageInfo: [:])
                for line in 1...14 {
                    ("第\(n)ページ \(line)行目 search timing text \(n * 100 + line) 日本語の文章" as NSString)
                        .draw(at: CGPoint(x: 40, y: 40 + CGFloat(line) * 30), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
                }
            }
        }
        SearchIndex.removeAll()
        let sha = NoteDocument.sha256(text)
        guard let url = try? library.create(title: "検索計測", pdf: text) else { return finishCIRun() }
        let imported = CACurrentMediaTime()
        func afterImport() {
            guard SearchIndexer.shared.isIdle || CACurrentMediaTime() - imported > 60 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { afterImport() }
                return
            }
            let importSeconds = SearchIndexer.shared.timings[sha] ?? 0
            let madeAtImport = SearchIndex.load(sha) != nil
            SearchIndex.removeAll()
            FrameLog.shared.clear()
            var busy = 0
            var watching = true
            DisplayLinkLoop { done in
                if !SearchIndexer.shared.isIdle { busy += 1 }
                done = !watching
            }.start()
            openNote(at: url) {
                guard let editor = self.ciEditor else { return self.finishCIRun() }
                self.whenFirstFrameDrawn {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        FrameLog.shared.begin("手を止めている")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) {
                            FrameLog.shared.begin("スクロール")
                            var remaining = 90
                            DisplayLinkLoop { done in
                                editor.scrollBy(8)
                                remaining -= 1
                                done = remaining <= 0
                            }.start()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) {
                                FrameLog.shared.begin("ページ追加")
                                editor.insertPage(TemplateLibrary.builtIn[1], at: editor.currentPageIndex + 1)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                                    watching = false
                                    self.finishSearchTiming(editor, sha: sha, importSeconds: importSeconds,
                                                            madeAtImport: madeAtImport, busyFrames: busy)
                                }
                            }
                        }
                    }
                }
            }
        }
        afterImport()
    }

    private func finishSearchTiming(_ editor: InkNoteViewController, sha: String, importSeconds: Double,
                                    madeAtImport: Bool, busyFrames: Int) {
        let toc = editor.note.toc
        let url = editor.note.url
        let queries = ["第50ページ", "search timing text 7305", "日本語の文章", "存在しない語"]
        DispatchQueue.global(qos: .userInitiated).async {
            var start = CACurrentMediaTime()
            let first = NoteSearch.search("第50ページ", toc: toc, note: url).count
            let firstSearch = CACurrentMediaTime() - start
            start = CACurrentMediaTime()
            var counts: [String: Int] = [:]
            for query in queries { counts[query] = NoteSearch.search(query, toc: toc, note: url).count }
            let searchMs = (CACurrentMediaTime() - start) / Double(queries.count) * 1000
            DispatchQueue.main.async {
                let result: [String: Any] = [
                    "madeAtImport": madeAtImport, "importSeconds": importSeconds,
                    "busyFramesWhileUsing": busyFrames, "firstSearchSeconds": firstSearch, "firstSearchHits": first,
                    "complete": SearchIndex.load(sha) != nil,
                    "pages": toc.pages.count, "searchAvgMs": searchMs, "hits": counts,
                ]
                if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: self.ciDocuments.appendingPathComponent("search-timing.json"))
                }
                try? FileManager.default.removeItem(at: self.ciDocuments.appendingPathComponent("frame-log.txt"))
                try? FileManager.default.copyItem(at: FrameLog.shared.flushedFileURL(), to: self.ciDocuments.appendingPathComponent("frame-log.txt"))
                self.finishCIRun()
            }
        }
    }

    // MARK: - .flownotez check

    func runExportCheck() {
        let library = NoteLibrary.shared
        for entry in library.list() where entry.title == "書き出し確認" { try? library.delete(entry.url) }
        guard let pdf = NoteLibrary.bundledPDF, let url = try? library.create(title: "書き出し確認", pdf: pdf),
              let note = try? library.open(url) else { return finishCIRun() }
        note.insertPage(template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[1]), size: CGSize(width: 595, height: 842), at: 1)
        note.insertPage(template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[3]), size: CGSize(width: 842, height: 595), at: 2)
        note.apply([0: Self.timingStrokes(seed: 1), 1: Self.timingStrokes(seed: 2), 3: Self.timingStrokes(seed: 3)], origin: nil)
        try? note.saveNow()
        library.close(note)
        do {
            let archive = try library.exportArchive(url)
            let target = ciDocuments.appendingPathComponent("check.flownotez")
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: archive, to: target)
            // The expected contents: every file of the package and its SHA-256.
            var manifest: [String: String] = [:]
            let base = url.standardizedFileURL.path
            for case let file as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey])! {
                guard (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { continue }
                let relative = String(file.standardizedFileURL.path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if relative.hasPrefix(NoteFileStore.unusedDirectory + "/") { continue }
                manifest["\(NoteFormat.archiveFolder)/\(relative)"] = NoteDocument.sha256(try Data(contentsOf: file))
            }
            try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
                .write(to: ciDocuments.appendingPathComponent("check-manifest.json"))
        } catch {
            NSLog("FlowNote: export check failed: %@", String(describing: error))
        }
        finishCIRun()
    }
}
