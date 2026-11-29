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

    var ciDocuments: URL { NoteLibrary.shared.root }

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
            results.append(["category": kind, "seconds": seconds, "run": mode])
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
        let start = CACurrentMediaTime()
        openNote(at: url, newTab: newTab)
        whenFirstFrameDrawn { done(CACurrentMediaTime() - start) }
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
        let actions = ["scroll", "menu", "pull", "scroll", "menu", "pull", "scroll", "menu", "pull"]
        func step(_ i: Int) {
            guard i < actions.count, let editor = self.ciEditor else {
                if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted]) {
                    try? data.write(to: self.ciDocuments.appendingPathComponent("add-page-timing.json"))
                }
                return self.finishCIRun()
            }
            // Scrolling is compared from the middle of the note (it needs room to scroll).
            editor.showPage(actions[i] == "scroll" ? 10 : editor.note.pageCount - 1)
            let recorder = FrameRecorder()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                recorder.start()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    OpenTimings.reset()
                    InkNoteViewController.ciFrameLog = []
                    recorder.mark()
                    if actions[i] == "scroll" {
                        // Ordinary scrolling for 1.2 s (the comparison: the same screen redrawn every frame).
                        var remaining = 72
                        let scroller = DisplayLinkLoop { done in
                            editor.scrollBy(6)
                            remaining -= 1
                            done = remaining <= 0
                        }
                        scroller.start()
                    } else if actions[i] == "menu" {
                        editor.insertPage(TemplateLibrary.builtIn[1], offset: 1)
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
                        row["drawnFrames"] = draws.count
                        row["drawMaxMs"] = draws.max() ?? 0
                        row["drawAvgMs"] = draws.isEmpty ? 0 : draws.reduce(0, +) / Double(draws.count)
                        row["tickMaxMs"] = frames.map { $0.tick }.max() ?? 0
                        results.append(row)
                        step(i + 1)
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.openNote(at: url)
            self.whenFirstFrameDrawn {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { step(0) }
            }
        }
    }

    // MARK: - Search: indexing time, search speed, and frames while indexing

    /// `-FlowNoteSearchTiming YES -FlowNoteFrameLog YES`: a 100-page text PDF plus 4 pages that are
    /// pictures of text (text recognition) in a new note, indexed from scratch in the background
    /// while the note is open; meanwhile 2 s untouched, 1.5 s of scrolling and a page add are
    /// recorded in the frame log. Then the time until the index is complete, and search speed.
    /// Results: Documents/search-timing.json and Documents/frame-log.txt.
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
        let pictures = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 842, height: 595)).pdfData { context in
            for word in ["画像の文字その一", "画像の文字その二", "SCANNED PAGE THREE", "スキャン四ページ目"] {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 1684, height: 1190)).image { _ in
                    UIColor.white.setFill()
                    UIRectFill(CGRect(x: 0, y: 0, width: 1684, height: 1190))
                    (word as NSString).draw(at: CGPoint(x: 80, y: 400), withAttributes: [.font: UIFont.systemFont(ofSize: 110, weight: .bold)])
                }
                context.beginPage()
                image.draw(in: CGRect(x: 0, y: 0, width: 842, height: 595))
            }
        }
        guard let url = try? library.create(title: "検索計測", pdf: text) else { return finishCIRun() }
        SearchIndex.removeAll()
        FrameLog.shared.clear()
        let opened = CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.openNote(at: url)
            guard let editor = self.ciEditor else { return self.finishCIRun() }
            try? editor.note.insertPDF(pictures, at: 100)
            self.whenFirstFrameDrawn {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    FrameLog.shared.begin("索引づくり中・手を止めている")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) {
                        FrameLog.shared.begin("索引づくり中・スクロール")
                        var remaining = 90
                        DisplayLinkLoop { done in
                            editor.scrollBy(8)
                            remaining -= 1
                            done = remaining <= 0
                        }.start()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) {
                            FrameLog.shared.begin("索引づくり中・ページ追加")
                            editor.insertPage(TemplateLibrary.builtIn[1], offset: 1)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.finishSearchTiming(editor, opened: opened) }
                        }
                    }
                }
            }
        }
    }

    private func finishSearchTiming(_ editor: InkNoteViewController, opened: CFTimeInterval) {
        // Wait (up to 3 minutes) for the index to be complete.
        let shas = editor.note.toc.attachments.compactMap(\.sha256)
        let complete = shas.allSatisfy { SearchIndex.load($0)?.isComplete == true }
        if !complete, CACurrentMediaTime() - opened < 180 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.finishSearchTiming(editor, opened: opened) }
            return
        }
        let wall = CACurrentMediaTime() - opened
        let queries = ["第50ページ", "search timing text 7305", "日本語の文章", "画像の文字", "scanned page", "存在しない語"]
        let toc = editor.note.toc
        let start = CACurrentMediaTime()
        var counts: [String: Int] = [:]
        for query in queries { counts[query] = NoteSearch.search(query, toc: toc).count }
        let searchMs = (CACurrentMediaTime() - start) / Double(queries.count) * 1000
        let ocrHits = NoteSearch.search("画像の文字", toc: toc).filter { $0.source == "ocr" }.count
        let result: [String: Any] = [
            "complete": complete, "wallSeconds": wall,
            "indexSeconds": shas.reduce(0) { $0 + (SearchIndexer.shared.timings[$1] ?? 0) },
            "pages": toc.pages.count, "searchAvgMs": searchMs, "hits": counts, "ocrHits": ocrHits,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: ciDocuments.appendingPathComponent("search-timing.json"))
        }
        try? FileManager.default.removeItem(at: ciDocuments.appendingPathComponent("frame-log.txt"))
        try? FileManager.default.copyItem(at: FrameLog.shared.fileURL, to: ciDocuments.appendingPathComponent("frame-log.txt"))
        finishCIRun()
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
