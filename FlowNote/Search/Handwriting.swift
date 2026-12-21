import BackgroundTasks
import CryptoKit
import UIKit
import Vision

/// What the handwriting on each page says, for the search (the home search and the note's own):
/// read on this device with Apple's Vision (no network), or brought in from Goodnotes' own
/// reading at import. Kept outside the notes (Library/Application Support/Handwriting/<note
/// id>.json, a page per page id): nothing in a note's file changes. Lines as the PDF text's
/// (`SearchIndex.Line`, page points, top-left origin), source "ink" (read here) or "goodnotes".
final class HandwritingIndex {
    static let shared = HandwritingIndex(folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Handwriting"))

    struct Page: Codable, Equatable {
        /// The page's ink file when it was read (`NotePage.ink`): the same file, nothing to read.
        var ink: String?
        /// The page's strokes (not its text boxes) when they were read, as a hash: the same
        /// strokes in a new file (a text box changed), nothing to read either.
        var strokes: String
        /// "ink" (Vision, here) or "goodnotes" (Goodnotes' reading, brought in).
        var source: String
        /// Whether the lines say where they are on the page (Goodnotes' reading may not).
        var located: Bool
        var lines: [SearchIndex.Line]
    }

    struct NoteFile: Codable {
        var version = 1
        var pages: [String: Page] = [:]
    }

    let folder: URL
    private let lock = NSLock()
    private var memory: [UUID: NoteFile] = [:]

    init(folder: URL) {
        self.folder = folder
    }

    private func url(_ note: UUID) -> URL { folder.appendingPathComponent("\(note.uuidString).json") }

    func file(_ note: UUID) -> NoteFile {
        lock.lock()
        if let kept = memory[note] {
            lock.unlock()
            return kept
        }
        lock.unlock()
        let read = (try? Data(contentsOf: url(note))).flatMap { try? JSONDecoder().decode(NoteFile.self, from: $0) } ?? NoteFile()
        lock.lock()
        memory[note] = read
        lock.unlock()
        return read
    }

    func page(_ note: UUID, _ page: UUID) -> Page? { file(note).pages[page.uuidString] }

    /// The lines read on a page (none: not read, or nothing written).
    func lines(note: UUID, page: UUID) -> [SearchIndex.Line] { self.page(note, page)?.lines ?? [] }

    func set(_ entries: [UUID: Page], note: UUID) {
        guard !entries.isEmpty else { return }
        var file = file(note)
        for (id, page) in entries { file.pages[id.uuidString] = page }
        lock.lock()
        memory[note] = file
        lock.unlock()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(file) { try? NoteFileStore.atomicWrite(data, to: url(note)) }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.changed, object: nil, userInfo: ["note": note])
            WorkMeter.measure("HandwritingIndex.set: list() of every note") {
                if LibraryText.shared.following { LibraryText.shared.update(NoteLibrary.shared.list()) }
            }
        }
    }

    /// When the note's file last changed (0: none), for the home search's text.
    func modified(_ note: UUID) -> Double {
        let values = try? url(note).resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate?.timeIntervalSince1970 ?? 0
    }

    /// Posted (main queue) when a note's handwriting was read (`userInfo["note"]`).
    static let changed = Notification.Name("FlowNoteHandwritingChanged")

    func removeAll() {
        lock.lock()
        memory.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Reads handwriting with Vision (on this device). The page's strokes (not its text boxes or
/// pictures, not the PDF under them) drawn black-on-white as they are, then read in Japanese
/// and English.
enum HandwritingRecognizer {
    /// The strokes' hash (what was read).
    static func hash(_ strokes: [PageStroke]) -> String {
        var hasher = SHA256()
        for s in strokes {
            s.p.withUnsafeBytes { hasher.update(bufferPointer: $0) }
            withUnsafeBytes(of: s.w) { hasher.update(bufferPointer: $0) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The picture Vision reads: `pixelsPerPoint` pixels per page point (at most 2600 on a side).
    static func picture(_ strokes: [PageStroke], page: CGSize, unitWidth: Double) -> CGImage? {
        guard page.width > 0, page.height > 0 else { return nil }
        let scale = min(3, 2600 / max(page.width, page.height))
        let size = CGSize(width: (page.width * scale).rounded(), height: (page.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            cg.scaleBy(x: scale, y: scale)
            InkDrawing.draw(strokes, unit: CGFloat(unitWidth) / 1000, in: cg)
        }.cgImage
    }

    /// The lines read on a page of this size (page points, top-left origin).
    static func read(_ strokes: [PageStroke], page: CGSize, unitWidth: Double) -> [SearchIndex.Line] {
        let ink = strokes.filter { $0.e == nil && $0.p.count >= 2 }
        guard !ink.isEmpty, let image = picture(ink, page: page, unitWidth: unitWidth) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["ja-JP", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            let box = observation.boundingBox
            let rect = CGRect(x: box.minX * page.width, y: (1 - box.maxY) * page.height,
                              width: box.width * page.width, height: box.height * page.height)
            return SearchIndex.Line(text: text, key: SearchIndex.normalize(text), x: rect.minX, y: rect.minY,
                                    w: rect.width, h: rect.height, source: "ink")
        }
    }
}

/// When handwriting is read. A change to a page (a stroke written, erased, moved) only marks it
/// ("to read"), kept on this device at once (Library/Application Support/Handwriting/
/// pending.json: a mark outlives a crash). Marked pages are read:
/// - 3 seconds after the pen was lifted, if nothing was written meanwhile;
/// - when a page is left, a tab or note closed, a window put away;
/// - when the app goes to the background (in the time iOS gives, `beginBackgroundTask`);
/// - at launch (marks left), and when the iPad charges unused (`BGProcessingTask`).
/// Never while the pen is down nor in the 3 seconds after it; one page at a time at a low
/// priority, off the main thread. The search never reads: it only looks at what was read.
final class HandwritingReader {
    static let shared = HandwritingReader()
    /// The notes it reads (tests: their own).
    var library = NoteLibrary.shared
    static let processingTask = "com.tappoi800.flownote.handwriting"
    /// Quiet time after the pen (no reading).
    static var quiet: TimeInterval = 3

    private let queue = DispatchQueue(label: "flownote.handwriting", qos: .utility)
    /// Writes the marks (never on the main thread: a stroke only changes memory there).
    private let io = DispatchQueue(label: "flownote.handwriting-marks", qos: .utility)
    private let lock = NSLock()
    /// note id -> page id -> mark number (a page marked again while it is read stays marked).
    private var marks: [UUID: [UUID: Int]] = [:]
    private var counter = 0
    private var loaded = false
    private var running = false
    private var stop = false
    private var penDown = false
    private var quietUntil: CFTimeInterval = 0
    private var retry: DispatchWorkItem?
    /// Pages read (note, page), newest last (CI and tests).
    private var log: [(note: UUID, page: UUID, why: String)] = []
    var readLog: [(note: UUID, page: UUID, why: String)] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }
    private var why = ""

    private var pendingURL: URL {
        HandwritingIndex.shared.folder.appendingPathComponent("pending.json")
    }

    private func loadMarks() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: pendingURL),
              let saved = try? JSONDecoder().decode([String: [String]].self, from: data) else { return }
        for (note, pages) in saved {
            guard let id = UUID(uuidString: note) else { continue }
            for page in pages.compactMap(UUID.init(uuidString:)) {
                counter += 1
                marks[id, default: [:]][page] = counter
            }
        }
    }

    private var marksWritten = 0
    /// Called with the lock held: the marks as they are now, written in order off this thread.
    private func saveMarks() {
        let saved = WorkMeter.measure("saveMarks: every mark as text, lock held") { Dictionary(uniqueKeysWithValues: marks.filter { !$0.value.isEmpty }.map { ($0.key.uuidString, $0.value.keys.map(\.uuidString)) }) }
        marksWritten += 1
        let number = marksWritten, url = pendingURL
        io.async {
            // Only the newest (several marks in a row: one write).
            self.lock.lock()
            let newest = number == self.marksWritten
            self.lock.unlock()
            guard newest, let data = try? JSONEncoder().encode(saved) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? NoteFileStore.atomicWrite(data, to: url)
        }
    }

    /// Tests: waits until the marks are on disk.
    func marksWrittenForTesting() { io.sync {} }

    /// A page changed: marked to be read (nothing read now).
    func mark(note: UUID, pages: [UUID]) { WorkMeter.measure("mark (waiting for the lock too)") { mark0(note: note, pages: pages) } }
    private func mark0(note: UUID, pages: [UUID]) {
        guard !pages.isEmpty else { return }
        lock.lock()
        loadMarks()
        let known = marks[note].map { Set($0.keys) } ?? []
        for page in pages {
            counter += 1
            marks[note, default: [:]][page] = counter
        }
        // A page marked again (each stroke on it): the file has it already.
        if !Set(pages).isSubset(of: known) { saveMarks() }
        lock.unlock()
    }

    /// Pages marked now (note -> pages).
    var marked: [UUID: Set<UUID>] {
        lock.lock()
        loadMarks()
        defer { lock.unlock() }
        return marks.mapValues { Set($0.keys) }.filter { !$0.value.isEmpty }
    }

    var hasMarks: Bool { !marked.isEmpty }

    /// The pen touched the screen: nothing is read until it has been up for `quiet` seconds.
    func penWentDown() {
        lock.lock()
        penDown = true
        lock.unlock()
    }

    /// The pen was lifted: marked pages are read `quiet` seconds later if it stays up.
    func penWentUp() {
        lock.lock()
        penDown = false
        quietUntil = CACurrentMediaTime() + Self.quiet
        lock.unlock()
        readSoon("3 seconds after the pen", after: Self.quiet + 0.05)
    }

    private var writing: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        if penDown { return Self.quiet }
        let left = quietUntil - CACurrentMediaTime()
        return left > 0 ? left : nil
    }

    /// Reads the marked pages (now, or `after` seconds), unless writing holds it back.
    func readSoon(_ reason: String, after delay: TimeInterval = 0) {
        DispatchQueue.main.async {
            self.retry?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.start(reason) }
            self.retry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// The app goes to the background: read what is marked in the time iOS gives.
    func readInBackground() {
        guard hasMarks else { return }
        var task: UIBackgroundTaskIdentifier = .invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "handwriting") { [weak self] in
            self?.stopReading()
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        start("the app went to the background", ignoringPen: true) {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
    }

    /// The iPad charging, unused: reads what is marked (a `BGProcessingTask`).
    func run(_ task: BGTask) {
        task.expirationHandler = { [weak self] in self?.stopReading() }
        start("charging, unused", ignoringPen: true) {
            task.setTaskCompleted(success: true)
            Self.scheduleProcessing()
        }
    }

    /// Asks iOS for a time to read while charging (when there are marks).
    static func scheduleProcessing() {
        guard shared.hasMarks else { return }
        let request = BGProcessingTaskRequest(identifier: processingTask)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        try? BGTaskScheduler.shared.submit(request)
    }

    private func stopReading() {
        lock.lock()
        stop = true
        lock.unlock()
    }

    /// Reads every marked page, one at a time; stops for the pen (and tries again after it).
    private func start(_ reason: String, ignoringPen: Bool = false, done: (() -> Void)? = nil) {
        WorkMeter.measure("HandwritingReader.start: finding the notes") { start0(reason, ignoringPen: ignoringPen, done: done) }
    }
    private func start0(_ reason: String, ignoringPen: Bool = false, done: (() -> Void)? = nil) {
        lock.lock()
        loadMarks()
        if running {
            lock.unlock()
            done?()
            return
        }
        if !ignoringPen, penDown || quietUntil > CACurrentMediaTime() {
            let left = max(quietUntil - CACurrentMediaTime(), 0.5)
            lock.unlock()
            done?()
            return readSoon(reason, after: left + 0.05)
        }
        guard !marks.isEmpty else {
            lock.unlock()
            done?()
            return
        }
        running = true
        stop = false
        why = reason
        let jobs = marks.map { (note: $0.key, pages: $0.value) }
        lock.unlock()
        // Where the notes are, and which have changes not saved yet (read after they are saved).
        let library = self.library
        var places: [(note: UUID, url: URL, pages: [UUID: Int])] = []
        var unsaved = false
        for job in jobs {
            if let open = library.openDocument(job.note), open.hasUnsavedChanges { unsaved = true; continue }
            guard let url = library.url(of: job.note) else { continue }  // in the trash, or not here yet
            places.append((job.note, url, job.pages))
        }
        let policy = library.policy
        queue.async {
            // Saves already asked for are written first (never the ink from before them).
            NoteDocument.saveQueue.sync {}
            var heldBack = false
            outer: for place in places {
                guard let toc = try? NoteFileStore.readTOC(at: place.url) else { continue }
                var read: [UUID: HandwritingIndex.Page] = [:]
                var finished: [UUID: Int] = [:]
                for (pageID, number) in place.pages {
                    self.lock.lock()
                    let stopNow = self.stop
                    self.lock.unlock()
                    if stopNow { heldBack = true; break outer }
                    if !ignoringPen, self.writing != nil { heldBack = true; break outer }
                    guard let page = toc.pages.first(where: { $0.id == pageID }) else {
                        finished[pageID] = number  // the page is gone
                        continue
                    }
                    autoreleasepool {
                        if let entry = self.readPage(page, note: place.note, url: place.url, toc: toc, policy: policy) {
                            read[pageID] = entry
                        }
                    }
                    finished[pageID] = number
                    self.lock.lock()
                    self.log.append((place.note, pageID, self.why))
                    self.lock.unlock()
                    print("HANDWRITING READ page \(pageID.uuidString.prefix(8)) (\(reason)): \(read[pageID]?.lines.count ?? -1) lines")
                }
                HandwritingIndex.shared.set(read, note: place.note)
                self.lock.lock()
                for (pageID, number) in finished where self.marks[place.note]?[pageID] == number {
                    self.marks[place.note]?[pageID] = nil
                }
                if self.marks[place.note]?.isEmpty == true { self.marks[place.note] = nil }
                self.saveMarks()
                self.lock.unlock()
            }
            self.lock.lock()
            self.running = false
            self.lock.unlock()
            DispatchQueue.main.async {
                done?()
                if heldBack, !ignoringPen { self.readSoon(reason, after: (self.writing ?? 0) + 0.05) }
                // A note not saved yet: tried again once its autosave has had time.
                else if unsaved, !ignoringPen { self.readSoon(reason, after: 3) }
            }
        }
    }

    /// One page: nothing to do when its ink file (or strokes) are what was read last.
    private func readPage(_ page: NotePage, note: UUID, url: URL, toc: NoteTOC, policy: StoragePolicy) -> HandwritingIndex.Page? {
        let old = HandwritingIndex.shared.page(note, page.id)
        if let old, old.ink == page.ink { return nil }
        guard let file = page.ink else {
            return HandwritingIndex.Page(ink: nil, strokes: "", source: "ink", located: true, lines: [])
        }
        guard let ink = try? NoteFileStore.readInk(at: url, file: file, policy: policy) else { return nil }
        let strokes = ink.filter { $0.e == nil }
        let hash = HandwritingRecognizer.hash(strokes)
        if var old, old.strokes == hash {
            old.ink = page.ink
            return old
        }
        let lines = WorkMeter.measure("Vision, one page") { HandwritingRecognizer.read(strokes, page: CGSize(width: page.width, height: page.height), unitWidth: toc.unitWidth) }
        return HandwritingIndex.Page(ink: page.ink, strokes: hash, source: "ink", located: true, lines: lines)
    }

    /// Every page with ink of every note, marked once (notes written before handwriting was
    /// read; pages Goodnotes' reading came with are left: the index has them).
    func markEveryNoteOnce() {
        let key = "FlowNoteHandwritingMarkedAll1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let entries = library.list().filter { !$0.isShortcut && $0.id != nil }
        queue.async {
            for entry in entries {
                guard let id = entry.id, let toc = try? NoteFileStore.readTOC(at: entry.url) else { continue }
                let pages = toc.pages.filter { page in
                    guard let ink = page.ink else { return false }
                    return HandwritingIndex.shared.page(id, page.id)?.ink != ink
                }.map(\.id)
                self.mark(note: id, pages: pages)
            }
            DispatchQueue.main.async {
                UserDefaults.standard.set(true, forKey: key)
                self.readSoon("notes written before", after: 5)
            }
        }
    }

    /// Tests: marks and the log forgotten.
    func resetForTesting() {
        // A read asked for or under way (an earlier test's) finishes first: it logs nothing after.
        retry?.cancel()
        retry = nil
        queue.sync {}
        lock.lock()
        marks.removeAll()
        log.removeAll()
        loaded = true
        penDown = false
        quietUntil = 0
        saveMarks()
        lock.unlock()
    }

    var isReadingForTesting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }
}
