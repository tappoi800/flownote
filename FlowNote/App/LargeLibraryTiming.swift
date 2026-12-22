import UIKit

// MARK: - CI: a library of 1570 notes

/// CI (`-FlowNoteLargeTiming <mode>`): how smooth FlowNote is with 1570 notes in 9 folders and
/// 40,820 pages whose handwriting is still to be read (as after bringing a whole Goodnotes
/// library in). Everything in it is made here.
///
/// - `setup`: makes the library and the marks, then ends (the measuring runs start the app anew).
/// - `run`: the start, the list scrolling, a folder opened and scrolled, notes opened, scrolled,
///   written in, back home, the library changing while the list scrolls; then all of it again
///   after the home search was opened once. For each: the main thread's time in every frame, the
///   frames that came late, memory, and whether handwriting was being read.
/// - `few`: the same steps once with 5 notes (what 1570 are compared with).
/// - `grid`: the list steps in the grid (with `-FlowNoteHomeLayout grid`).
///
/// - `setup-few`: 5 notes instead of 1570 (what the start is compared with).
/// - `tabs-<n>`: n notes opened as tabs, the middle one chosen and scrolled (`tabs-0`: the home
///   screen left open); what was there is written to large-tabs.json for the next start.
/// - `start-<name>`: only the start: from the app's process until the home screen's rows, or the
///   note of the last run (its ink drawn, the main thread free), are there; how long a spinner
///   showed; and whether the tabs are as they were left. Added to large-start.json.
/// - `first20-<name>`: the 20 seconds after the app opened, still or (`…-scroll`) with the home
///   screen or the note scrolled by a finger five times: the main thread's frames and what ran in
///   the background meanwhile. Added to large-first20.json. `settle`: open for 15 seconds.
///
/// Written to Documents/large-<mode>.json after every step.
extension RootViewController {
    static let largeFolders: [(name: String, notes: Int)] = [
        ("電気電子", 420), ("数学", 300), ("物理", 220), ("情報", 160), ("英語", 130), ("実験", 90), ("教養", 50), ("その他", 20), ("予備", 10),
    ]
    static let largeAtTop = 170
    static let largePages = 26

    func runLargeTiming(_ mode: String) {
        if mode == "settle" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.finishCIRun() }
        } else if mode.hasPrefix("first20-") {
            FirstSecondsRun(self, String(mode.dropFirst(8))).start()
        } else if mode.hasPrefix("tabs-") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.leaveTabs(Int(mode.dropFirst(5)) ?? 1) }
        } else if mode.hasPrefix("start-") {
            StartRun(self, String(mode.dropFirst(6))).start()
        } else if mode.hasPrefix("setup") {
            DispatchQueue.global(qos: .userInitiated).async {
                do { try Self.makeLargeLibrary(few: mode == "setup-few") } catch { Self.largeNote("setup failed: \(error)") }
                DispatchQueue.main.async { self.finishCIRun() }
            }
        } else {
            LargeRun(self, mode).start()
        }
    }

    static func largeNote(_ text: String) {
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ci-progress.txt")
        try? Data(text.utf8).write(to: file)
    }

    /// Eight notes made as the app makes them (a PDF of text, ink on every page, a cover), copied
    /// as files under new ids, names and dates; put in place a folder at a time.
    private static func makeLargeLibrary(few: Bool) throws {
        let folders = few ? [("電気電子", 3), ("数学", 1)] : largeFolders.map { ($0.name, $0.notes) }, atTop = few ? 1 : largeAtTop
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let work = fm.temporaryDirectory.appendingPathComponent("large-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var models: [(url: URL, toc: NoteTOC)] = []
        for k in 0..<8 {
            largeNote("model \(k)")
            let pdf = ciTextPDF((1...largePages).map { page in
                (1...18).map { "第\(page)回 \($0)行目 科目\(k)の要点と計算例 \(page * 100 + $0 + k * 7)" }
            })
            let url = work.appendingPathComponent("model\(k).\(NoteFormat.fileExtension)")
            try NoteLibrary.writePDFNote(pdf, title: "model\(k)", at: url)
            var toc = try NoteFileStore.readTOC(at: url)
            var pages: [(file: String, strokes: [PageStroke])] = []
            for i in toc.pages.indices {
                let file = NoteFormat.pageInkFile(page: toc.pages[i].id, revision: 1)
                pages.append((file, largeStrokes(seed: k * 31 + i)))
                toc.pages[i].ink = file
            }
            try NoteFileStore.write(NoteFileStore.Snapshot(toc: toc, pages: pages), to: url)
            NoteThumbnail.writeMissing(for: url)
            models.append((url, toc))
        }
        let words = ["講義", "演習", "まとめ", "レポート", "過去問", "ノート", "資料", "小テスト"]
        var marks: [String: [String]] = [:]
        var number = 0
        func makeNotes(_ count: Int, in folder: URL, _ subject: String) throws {
            for i in 0..<count {
                let model = models[number % models.count]
                let title = "\(subject) \(words[number % words.count]) 第\(i + 1)回"
                let url = folder.appendingPathComponent("\(title).\(NoteFormat.fileExtension)")
                try fm.copyItem(at: model.url, to: url)
                var toc = model.toc
                toc.id = UUID()
                toc.title = title
                toc.created = Date(timeIntervalSinceNow: -Double(number) * 7_200)
                toc.modified = Date(timeIntervalSinceNow: -Double(number * 37 % 1571) * 3_600 - 86_400)
                try NoteFormat.encoder().encode(toc).write(to: url.appendingPathComponent(NoteFormat.tocFile))
                marks[toc.id.uuidString] = toc.pages.map(\.id.uuidString)
                number += 1
                if number % 100 == 0 { largeNote("made \(number) notes") }
            }
        }
        for (name, count) in folders {
            let folder = work.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try makeNotes(count, in: folder, name)
        }
        let top = work.appendingPathComponent("top")
        try fm.createDirectory(at: top, withIntermediateDirectories: true)
        try makeNotes(atTop, in: top, "メモ")
        largeNote("moving in")
        for (name, _) in folders { try fm.moveItem(at: work.appendingPathComponent(name), to: documents.appendingPathComponent(name)) }
        for name in try fm.contentsOfDirectory(atPath: top.path) {
            try fm.moveItem(at: top.appendingPathComponent(name), to: documents.appendingPathComponent(name))
        }
        let folder = HandwritingIndex.shared.folder
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(marks).write(to: folder.appendingPathComponent("pending.json"))
        UserDefaults.standard.set(true, forKey: "FlowNoteHandwritingMarkedAll1")
        largeNote("made \(number) notes, \(marks.values.reduce(0) { $0 + $1.count }) pages marked")
    }

    /// Wavy lines the size of handwriting (the size on disk of a written page).
    private static func largeStrokes(seed: Int) -> [PageStroke] {
        (0..<80).map { i -> PageStroke in
            var p: [Float] = []
            for k in 0..<30 {
                p.append(60 + Float(i % 10) * 85 + Float(k) * 2)
                p.append(120 + Float(i / 10) * 130 + sin(Float(k * 2 + seed) * 0.4) * 18)
            }
            return PageStroke(p: p, w: 2, c: [0, 0, 0.6])
        }
    }
}

extension RootViewController {
    /// The titles and the open one now, and where it is.
    private func tabsNow() -> [String: Any] {
        ["titles": ciTabs.titles, "selected": ciTabs.selected ?? -1, "page": ciEditor?.currentPageIndex ?? -1,
         "y": Double((ciEditor?.currentViewState().y ?? 0).rounded())]
    }

    fileprivate func leaveTabs(_ count: Int) {
        guard !ciRestoring else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.leaveTabs(count) }
            return
        }
        ciCloseAllTabs()
        NoteLibrary.shared.refreshList { entries in
            let notes = entries.sorted { ($0.folder, $0.title) < ($1.folder, $1.title) }
            let chosen = (0..<count).map { notes[$0 * max(1, notes.count / max(count, 1)) % notes.count] }
            func open(_ i: Int) {
                guard i < chosen.count else { return choose() }
                self.openNote(at: chosen[i].url, newTab: true) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { open(i + 1) } }
            }
            func choose() {
                if count > 0 { self.ciSelect(count / 2) } else { self.showHome(fade: false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    for _ in 0..<40 where count > 0 { self.ciEditor?.scrollBy(120) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        self.saveSession()
                        self.write(self.tabsNow(), "large-tabs.json")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.finishCIRun() }
                    }
                }
            }
            open(0)
        }
    }

    fileprivate func write(_ value: Any, _ name: String) {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: ciDocuments.appendingPathComponent(name))
        }
    }

    fileprivate func startReport(_ name: String, _ row: [String: Any]) {
        var row = row
        row["name"] = name
        row["now"] = tabsNow()
        row["library"] = NoteLibrary.shared.entries.count
        let left = (try? Data(contentsOf: ciDocuments.appendingPathComponent("large-tabs.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        row["left"] = left ?? [:]
        let file = ciDocuments.appendingPathComponent("large-start.json")
        var rows = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        rows.append(row)
        write(rows, "large-start.json")
    }
}

/// The 20 seconds after the app opened.
private final class FirstSecondsRun {
    private let root: RootViewController
    private let name: String
    private var keep: FirstSecondsRun?
    private let meter = MainThreadMeter()

    init(_ root: RootViewController, _ name: String) {
        self.root = root
        self.name = name
    }

    func start() {
        keep = self
        WorkMeter.isOn = true
        var memory = 0.0
        meter.onFrame = { [meter] in if meter.frames.count % 10 == 0 { memory = max(memory, MainThreadMeter.memoryMB()) } }
        meter.start()
        if name.contains("scroll") {
            for k in 0..<5 { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(k) * 3.5) { self.scroll(k) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            var row = self.meter.stop()
            row["name"] = self.name
            row["memoryMB"] = memory
            row["work"] = WorkMeter.take()
            row["pagesRead"] = HandwritingReader.shared.readLog.count
            row["coversMissing"] = NoteLibrary.shared.entries.filter { $0.cover == nil }.count
            row["library"] = NoteLibrary.shared.entries.count
            let file = self.root.ciDocuments.appendingPathComponent("large-first20.json")
            var rows = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
            rows.append(row)
            self.root.write(rows, "large-first20.json")
            self.root.finishCIRun()
            self.keep = nil
        }
    }

    /// A finger on the screen for 1.2 seconds, what is shown moving under it.
    private func scroll(_ k: Int) {
        let list = root.homeScreen.viewIfLoaded.flatMap { _ in root.homeScreen.stack(of: .documents)?.topViewController?.viewIfLoaded }?
            .subviews.compactMap { $0 as? UICollectionView }.first
        var left = 72
        UserActivity.shared.touched(down: true)
        DisplayLinkLoop { [weak root] done in
            if let editor = root?.ciEditor {
                editor.scrollBy(24)
            } else if let list {
                let most = max(list.contentSize.height - list.bounds.height, 0)
                list.contentOffset.y = min(max(list.contentOffset.y + (k % 2 == 0 ? 28 : -28), 0), most)
            }
            left -= 1
            done = left <= 0
            if done { UserActivity.shared.touched(down: false) }
        }.start()
    }
}

/// The start of the app, looked at in every frame from the first screen on.
private final class StartRun {
    private let root: RootViewController
    private let name: String
    private var keep: StartRun?
    private var home: Double?, note: Double?, spinner = 0.0, lastFrame = CACurrentMediaTime(), asked = false
    private let meter = MainThreadMeter()

    init(_ root: RootViewController, _ name: String) {
        self.root = root
        self.name = name
    }

    /// Milliseconds since iOS made the app's process.
    private static func sinceProcess() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let made = info.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(made.tv_sec) - Double(made.tv_usec) / 1_000_000) * 1000
    }

    func start() {
        keep = self
        let first = Self.sinceProcess()
        let end = CACurrentMediaTime() + 60
        meter.start()
        DisplayLinkLoop { done in
            let now = CACurrentMediaTime()
            if self.spins { self.spinner += (now - self.lastFrame) * 1000 }
            self.lastFrame = now
            if self.home == nil, self.showsRows { self.home = Self.sinceProcess() }
            if !self.asked, self.root.ciEditor != nil {
                self.asked = true
                self.root.whenFirstFrameDrawn {
                    // Free for a touch: the next turn of the main thread.
                    DispatchQueue.main.async { self.note = Self.sinceProcess() }
                }
            }
            done = now > end || (self.name.contains("home") ? self.home != nil : self.note != nil)
            guard done else { return }
            // A moment more: the rest of the start (the library looked at, the tabs following it).
            DispatchQueue.main.asyncAfter(deadline: .now() + (self.name.contains("moved") ? 8 : 4)) {
                var row = self.meter.stop()
                row["firstScreenMs"] = first
                row["homeMs"] = self.home ?? -1
                row["noteMs"] = self.note ?? -1
                row["spinnerMs"] = self.spinner
                self.root.startReport(self.name, row)
                self.root.finishCIRun()
                self.keep = nil
            }
        }.start()
    }

    /// Rows of notes or folders on the home screen, in the window.
    private var showsRows: Bool {
        guard let list = root.homeScreen.viewIfLoaded.flatMap({ _ in root.homeScreen.stack(of: .documents)?.topViewController?.viewIfLoaded })?
            .subviews.compactMap({ $0 as? UICollectionView }).first else { return false }
        return list.window != nil && !list.visibleCells.isEmpty
    }

    private var spins: Bool {
        func look(_ view: UIView) -> Bool {
            view.subviews.contains { ($0 as? UIActivityIndicatorView)?.isAnimating == true }
        }
        return (root.view.window.map(look) ?? false) || look(root.view)
    }
}

/// The steps of one measuring run.
private final class LargeRun {
    private let root: RootViewController
    private let mode: String
    private var rows: [[String: Any]] = []
    private var keep: LargeRun?
    private var pressed: CFTimeInterval = 0

    private typealias Step = (name: String, seconds: Double, action: () -> Void)

    init(_ root: RootViewController, _ mode: String) {
        self.root = root
        self.mode = mode
    }

    private var home: LibraryViewController { root.homeScreen }
    private var stack: UINavigationController? { home.stack(of: .documents) }
    private var list: UICollectionView? {
        stack?.topViewController?.view.subviews.compactMap { $0 as? UICollectionView }.first
    }

    func start() {
        keep = self
        WorkMeter.isOn = true
        // The start: from the window until the notes are listed (and a second more).
        measure("launch", until: { NoteLibrary.shared.entries.count >= (self.mode == "few" ? 5 : 1500) && !self.root.ciRestoring }, extra: 2, {}) {
            self.root.showHome(fade: false)
            self.home.select(.documents)
            // The app reads handwriting left over 8 s after it opened: that has begun.
            self.after(6) { self.run(self.steps(""), then: self.mode == "run" ? self.searchOnce : self.finish) }
        }
    }

    private func steps(_ prefix: String) -> [Step] {
        var steps: [Step] = [
            ("homeScroll", 2.0, { self.scrollList(110) }),
            ("openFolder", 1.0, { self.openFolder("電気電子") }),
            ("folderScroll", 2.0, { self.scrollList(110) }),
            ("closeFolder", 1.0, { self.stack?.popViewController(animated: true) }),
        ]
        if mode != "grid" {
            for k in 0..<3 {
                steps += [
                    ("openNote", 1.5, { self.openNote("電気電子", k * 13 + 2) }),
                    ("noteScroll", 3.0, { self.scrollNote(170) }),
                    ("write", 1.6, { self.write() }),
                    ("goHome", 1.2, { self.root.showHome() }),
                ]
            }
            steps.append(("changes", 2.0, {
                self.scrollList(110)
                for i in 0..<10 { self.after(Double(i) * 0.15) { NoteLibrary.shared.changed() } }
            }))
            // Nobody touches the screen: what was just written is read now.
            steps.append(("idle", 9.0, {}))
        }
        return steps.map { (prefix + $0.name, $0.seconds, $0.action) }
    }

    private func searchOnce() {
        run([("search:open", 1.5, { self.home.openSearch() }),
             ("search:word", 2.0, { self.home.searchScreen?.searchWord("要点") }),
             ("search:back", 1.0, { self.stack?.popViewController(animated: true) })]) {
            self.run(self.steps("searched:"), then: self.finish)
        }
    }

    private func finish() {
        root.finishCIRun()
        keep = nil
    }

    private func after(_ seconds: Double, _ body: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: body)
    }

    private func run(_ steps: [Step], then: @escaping () -> Void) {
        guard let step = steps.first else { return then() }
        let end = CACurrentMediaTime() + step.seconds
        measure(step.name, until: { CACurrentMediaTime() >= end }, extra: 0, step.action) {
            self.after(0.4) { self.run(Array(steps.dropFirst()), then: then) }
        }
    }

    private func measure(_ name: String, until: @escaping () -> Bool, extra: Double, _ action: @escaping () -> Void,
                         then: @escaping () -> Void) {
        RootViewController.largeNote("\(mode): \(name)")
        _ = WorkMeter.take()
        let meter = MainThreadMeter()
        let reader = HandwritingReader.shared
        let readBefore = reader.readLog.count
        let began = CACurrentMediaTime()
        var reading = 0, memory = 0.0
        meter.onFrame = {
            if reader.isReadingForTesting { reading += 1 }
            if meter.frames.count % 10 == 0 { memory = max(memory, MainThreadMeter.memoryMB()) }
        }
        meter.start()
        // A tap starts every step but the still one.
        if !name.hasSuffix("idle"), name != "launch" {
            UserActivity.shared.touched(down: true)
            UserActivity.shared.touched(down: false)
        }
        action()
        func check() {
            guard until() else { return after(0.05, check) }
            after(extra) {
                var row = meter.stop()
                row["step"] = name
                row["seconds"] = CACurrentMediaTime() - began
                row["memoryMB"] = max(memory, MainThreadMeter.memoryMB())
                row["framesReading"] = reading
                row["pagesRead"] = reader.readLog.count - readBefore
                row["work"] = WorkMeter.take()
                self.rows.append(row)
                if let data = try? JSONSerialization.data(withJSONObject: self.rows, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: self.root.ciDocuments.appendingPathComponent("large-\(self.mode).json"))
                }
                then()
            }
        }
        after(0.05, check)
    }

    // MARK: What is done

    /// The list moved a little every frame, down and (when it ends) up again.
    private func scrollList(_ frames: Int) {
        guard let list else { return }
        var left = frames, step: CGFloat = 28
        DisplayLinkLoop { done in
            let most = max(list.contentSize.height - list.bounds.height, 0)
            if list.contentOffset.y + step > most { step = -28 }
            list.contentOffset.y = max(list.contentOffset.y + step, 0)
            left -= 1
            done = left <= 0
        }.start()
    }

    private func openFolder(_ name: String) {
        guard let folder = NoteLibrary.shared.folder(name), let top = stack?.topViewController as? DocumentListViewController else { return }
        top.open(folder)
    }

    private func openNote(_ folder: String, _ index: Int) {
        let notes = NoteLibrary.shared.entries.filter { $0.folder == folder }.sorted { $0.title < $1.title }
        guard !notes.isEmpty else { return }
        root.openNote(at: notes[index % notes.count].url)
    }

    private func scrollNote(_ frames: Int) {
        var left = frames
        DisplayLinkLoop { [weak root] done in
            root?.ciEditor?.scrollBy(24)
            left -= 1
            done = left <= 0
        }.start()
    }

    /// Four short strokes, two pen samples a frame (as the Pencil gives them).
    private func write() {
        guard let editor = root.ciEditor else { return }
        var frame = 0
        let origin = CGPoint(x: editor.view.bounds.midX - 300, y: editor.view.bounds.midY)
        DisplayLinkLoop { done in
            let stroke = frame / 18, inStroke = frame % 18
            let base = CGPoint(x: origin.x + CGFloat(stroke) * 150, y: origin.y)
            func point(_ t: CGFloat) -> PencilStrokeRecognizer.Sample {
                .init(location: CGPoint(x: base.x + t * 3, y: base.y + sin(t * 0.7) * 14), time: CACurrentMediaTime(), force: 0.5)
            }
            let t = CGFloat(inStroke * 2)
            if inStroke == 0 {
                editor.handle(.down, [point(0)])
            } else if inStroke == 17 {
                editor.handle(.up, [point(t)])
            } else {
                editor.handle(.move, [point(t), point(t + 1)])
            }
            frame += 1
            done = frame >= 72
        }.start()
    }
}
