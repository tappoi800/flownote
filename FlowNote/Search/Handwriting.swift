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
    /// The notes looked at last (a page's readings are looked for one after another).
    private var memory = RecentCache<UUID, NoteFile>(limit: 24)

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
        // (Not while a reading is being put in: never the file from before it.)
        files.lock()
        defer { files.unlock() }
        return readFile(note)
    }

    private let files = NSLock()

    /// With `files` held.
    private func readFile(_ note: UUID) -> NoteFile {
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
        files.lock()
        var file = readFile(note)
        for (id, page) in entries { file.pages[id.uuidString] = page }
        lock.lock()
        memory[note] = file
        lock.unlock()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(file) { try? NoteFileStore.atomicWrite(data, to: url(note)) }
        files.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.changed, object: nil, userInfo: ["note": note])
            // The home search's text: this note's only.
            if LibraryText.shared.following, let entry = NoteLibrary.shared.entry(note) { LibraryText.shared.refresh(entry) }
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
        read(strokes, page: page, unitWidth: unitWidth, HandwritingReading(.written, why: "now", unused: true)) ?? []
    }

    /// The same as part of a reading; nil when that was stopped before the end.
    static func read(_ strokes: [PageStroke], page: CGSize, unitWidth: Double, _ reading: HandwritingReading) -> [SearchIndex.Line]? {
        let ink = strokes.filter { $0.e == nil && $0.p.count >= 2 }
        guard !ink.isEmpty, let image = picture(ink, page: page, unitWidth: unitWidth) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["ja-JP", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard reading.perform(request, handler) else { return nil }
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

/// One reading under way; it can be stopped from any thread, at once.
final class HandwritingReading {
    enum Kind {
        /// The pages written in this run.
        case written
        /// The written pages, then the pages left over (imported, or marked in an earlier run).
        case left
    }
    let kind: Kind
    let why: String
    /// The app is not in use (in the background, or charging unused): stillness is not asked for.
    let unused: Bool
    private let lock = NSLock()
    private var stopped = false
    private var request: VNRequest?

    init(_ kind: Kind, why: String, unused: Bool) {
        self.kind = kind
        self.why = why
        self.unused = unused
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func stop() {
        lock.lock()
        stopped = true
        let running = request
        request = nil
        lock.unlock()
        // (Not here: the caller may be the main thread taking a touch.)
        if let running { DispatchQueue.global(qos: .userInteractive).async { running.cancel() } }
    }

    /// Runs Vision; false when it was stopped before it finished.
    func perform(_ request: VNRequest, _ handler: VNImageRequestHandler) -> Bool {
        lock.lock()
        if stopped {
            lock.unlock()
            return false
        }
        self.request = request
        lock.unlock()
        defer {
            lock.lock()
            self.request = nil
            lock.unlock()
        }
        try? handler.perform([request])
        return !isStopped
    }
}

/// When handwriting is read. A change to a page (a stroke written, erased, moved), and every page
/// an import brings without a reading, only marks it ("to read"); the marks outlive the app
/// (Library/Application Support/Handwriting). Two kinds of marks:
///
/// - Pages written in this run of the app (pending-written.json): read once the pen, fingers,
///   scrolling and everything else on screen has been still for 3 seconds, and when the app goes
///   to the background (in the time iOS gives).
/// - Pages left over (pending.json): imported ones and marks from earlier runs, often thousands.
///   Never while the app is in use: only while charging, with the app open and nothing touched for
///   30 seconds, or by iOS's `BGProcessingTask` (charging, unused); and not when the iPad is hot
///   or in Low Power Mode.
///
/// Any touch stops a reading at once (the Vision request too); the page keeps its mark. One page
/// at a time at a low priority; the main thread neither reads nor waits for a file or for the
/// marks to be written. The search never reads: it only looks at what was read.
final class HandwritingReader {
    static let shared = HandwritingReader()
    /// The notes it reads (tests: their own).
    var library = NoteLibrary.shared
    static let processingTask = "com.tappoi800.flownote.handwriting"
    /// Stillness before the written pages, and before the left-over ones, are read.
    static var quiet: TimeInterval = 3
    static var longQuiet: TimeInterval = 30

    private let queue = DispatchQueue(label: "flownote.handwriting", qos: .utility)
    /// Reads and writes the files of marks (never the main thread).
    private let io = DispatchQueue(label: "flownote.handwriting-marks", qos: .utility)
    /// Held only for a moment (the main thread takes it on every stroke).
    private let lock = NSLock()
    /// note id -> page id -> mark number (a page marked again while it is read stays marked).
    private var written: [UUID: [UUID: Int]] = [:]
    private var left: [UUID: Set<UUID>] = [:]
    private var counter = 0
    private var loaded = false
    private var writtenSaveAsked = false
    private var leftSaveAsked = false
    private var current: HandwritingReading?
    /// Everything left over that can be read was (until more is marked).
    private var leftDone = false
    /// Pages read (note, page), newest last (CI and tests).
    private var log: [(note: UUID, page: UUID, why: String)] = []
    var readLog: [(note: UUID, page: UUID, why: String)] { locked { log } }

    /// The notes already gone through by `markEveryNoteOnce` in this run.
    private var markedNotes = Set<UUID>()
    private var observer: NSObjectProtocol?

    init() {
        UserActivity.shared.whenBusy { [weak self] in self?.interrupt() }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// The app started: the marks left are read from their file, and the left-over pages are read
    /// whenever the iPad allows it. (Not in tests and CI runs that read when they mean to.)
    func begin() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        // (Notes that could not be read before may be there now.)
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.locked { self?.leftDone = false }
            BackgroundWork.shared.look()
        }
        BackgroundWork.shared.add(.marks, .init(quiet: { 2 }, run: { [weak self] turn, done in
            guard let self else { return done(true) }
            self.io.async {
                self.load()
                DispatchQueue.main.async {
                    self.askToReadLeft()
                    self.markEveryNoteOnce(turn, done)
                }
            }
        }))
    }

    /// The pages written in this run, once everything has been still for 3 seconds.
    private func askToReadWritten() {
        guard Thread.isMainThread else { return DispatchQueue.main.async { self.askToReadWritten() } }
        guard !BackgroundWork.shared.has(.writtenHandwriting) else { return BackgroundWork.shared.look() }
        BackgroundWork.shared.add(.writtenHandwriting, .init(quiet: { Self.quiet }, allowed: { [weak self] in
            self.map { reader in reader.locked { !reader.written.isEmpty } } ?? false
        }, run: { [weak self] turn, done in
            guard let self else { return done(true) }
            self.read(.written, why: "still for 3 seconds", turn) { done(self.locked { self.written.isEmpty }) }
        }))
    }

    /// The pages left over, whenever the iPad allows big jobs.
    private func askToReadLeft() {
        guard Thread.isMainThread else { return DispatchQueue.main.async { self.askToReadLeft() } }
        guard !BackgroundWork.shared.has(.leftHandwriting) else { return BackgroundWork.shared.look() }
        BackgroundWork.shared.add(.leftHandwriting, .init(quiet: { Self.longQuiet }, allowed: { [weak self] in
            self.map { reader in reader.mayReadLeft() && reader.locked { !reader.left.isEmpty && !reader.leftDone } } ?? false
        }, run: { [weak self] turn, done in
            guard let self else { return done(true) }
            self.read(.left, why: "charging, not touched", turn) { done(false) }  // (it waits for more)
        }))
    }

    private func read(_ kind: HandwritingReading.Kind, why: String, _ turn: BackgroundWork.Turn, done: @escaping () -> Void) {
        let reading = HandwritingReading(kind, why: why, unused: false)
        turn.whenStopped { reading.stop() }
        start(reading, done: done)
    }

    // MARK: The marks

    private var leftURL: URL { HandwritingIndex.shared.folder.appendingPathComponent("pending.json") }
    private var writtenURL: URL { HandwritingIndex.shared.folder.appendingPathComponent("pending-written.json") }

    private static func readMarks(_ url: URL) -> [UUID: Set<UUID>] {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        var marks: [UUID: Set<UUID>] = [:]
        for (note, pages) in saved {
            if let id = UUID(uuidString: note) { marks[id] = Set(pages.compactMap(UUID.init(uuidString:))) }
        }
        return marks
    }

    private static func writeMarks(_ marks: [String: [String]], _ url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(marks) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? NoteFileStore.atomicWrite(data, to: url)) != nil
    }

    /// On `io`, before anything else there: the marks of earlier runs, all left over now.
    private func load() {
        guard !locked({ loaded }) else { return }
        var saved = Self.readMarks(leftURL)
        let before = Self.readMarks(writtenURL)
        for (note, pages) in before { saved[note, default: []].formUnion(pages) }
        locked {
            for (note, pages) in saved { left[note, default: []].formUnion(pages) }
            loaded = true
        }
        // The pages written in an earlier run go to the left-over file before their own is used again.
        if !before.isEmpty, writeLeft() { try? FileManager.default.removeItem(at: writtenURL) }
    }

    private func writeLeft() -> Bool {
        let now = locked { left }
        return Self.writeMarks(Dictionary(uniqueKeysWithValues: now.map { ($0.key.uuidString, $0.value.map(\.uuidString)) }), leftURL)
    }

    private func writeWritten() {
        let now = locked { written }
        _ = Self.writeMarks(Dictionary(uniqueKeysWithValues: now.map { ($0.key.uuidString, $0.value.keys.map(\.uuidString)) }), writtenURL)
    }

    /// With the lock held: the written pages' marks go to their (small) file.
    private func saveWritten() {
        guard !writtenSaveAsked else { return }
        writtenSaveAsked = true
        io.async {
            self.load()
            self.locked { self.writtenSaveAsked = false }
            self.writeWritten()
        }
    }

    /// With the lock held: the left-over marks go to their file, at most every few seconds (what
    /// was read is only looked at again if that is lost); `now`: new marks, at once.
    private func saveLeft(now: Bool = false) {
        if now {
            leftSaveAsked = true
            return io.async { self.saveLeftNow() }
        }
        guard !leftSaveAsked else { return }
        leftSaveAsked = true
        io.asyncAfter(deadline: .now() + 3) { self.saveLeftNow() }
    }

    /// On `io`, if it was asked for.
    private func saveLeftNow() {
        load()
        let asked = locked { () -> Bool in
            defer { leftSaveAsked = false }
            return leftSaveAsked
        }
        if asked { _ = writeLeft() }
    }

    /// Tests: waits until the marks are on disk.
    func marksWrittenForTesting() {
        io.sync {
            load()
            writeWritten()
            _ = writeLeft()
        }
    }

    /// Pages to be read (nothing is read now): `written` by the person in this run; else left
    /// over (an import).
    func mark(note: UUID, pages: [UUID], written byHand: Bool) {
        guard !pages.isEmpty else { return }
        locked {
            if byHand {
                let known = written[note]?.count ?? 0
                for page in pages {
                    counter += 1
                    written[note, default: [:]][page] = counter
                }
                // A page marked again (each stroke on it): the file has it already.
                if written[note]?.count != known { saveWritten() }
            } else {
                left[note, default: []].formUnion(pages)
                leftDone = false
                saveLeft(now: true)
            }
        }
        if byHand { askToReadWritten() } else { askToReadLeft() }
    }

    /// Pages marked now (note -> pages). Tests (waits for the file of marks).
    var marked: [UUID: Set<UUID>] {
        io.sync { load() }
        return locked { written.mapValues { Set($0.keys) }.merging(left) { $0.union($1) }.filter { !$0.value.isEmpty } }
    }

    // MARK: When

    /// Whether the iPad may read the left-over pages with the app open. Main thread. (Tests: their own.)
    var mayReadLeft: () -> Bool = { BackgroundWork.shared.mayDoBigJobs() }

    /// Something was touched or moved: the reading under way stops (any thread, at once).
    private func interrupt() {
        locked { current }?.stop()
    }

    /// The app goes to the background: the pages written in this run, in the time iOS gives.
    func readInBackground() {
        guard locked({ !written.isEmpty }) else { return }
        var task: UIBackgroundTaskIdentifier = .invalid
        let end = {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        let reading = HandwritingReading(.written, why: "the app went to the background", unused: true)
        task = UIApplication.shared.beginBackgroundTask(withName: "handwriting") {
            reading.stop()
            end()
        }
        // The saves asked for just now first (the ink is read from the files).
        NoteDocument.saveQueue.async { DispatchQueue.main.async { self.start(reading, done: end) } }
    }

    /// The iPad charging, unused: everything that is marked (a `BGProcessingTask`).
    func run(_ task: BGTask) {
        let reading = HandwritingReading(.left, why: "charging, unused", unused: true)
        task.expirationHandler = { reading.stop() }
        // The app may have been started just for this: where the notes are is found first.
        CloudStorage.shared.prepare { _ in
            self.library.refreshList { entries in
                // The covers left over first, then the handwriting.
                self.queue.async {
                    CoverDrawing.drawAll(entries) { !reading.isStopped }
                    DispatchQueue.main.async {
                        self.start(reading) {
                            task.setTaskCompleted(success: true)
                            Self.scheduleProcessing()
                        }
                    }
                }
            }
        }
    }

    /// Asks iOS for a time to read while charging (when there are marks).
    static func scheduleProcessing() {
        let covers = CoverDrawing.shared.hasLeft
        shared.io.async {
            shared.load()
            guard covers || shared.locked({ !shared.left.isEmpty || !shared.written.isEmpty }) else { return }
            let request = BGProcessingTaskRequest(identifier: processingTask)
            request.requiresExternalPower = true
            request.requiresNetworkConnectivity = false
            try? BGTaskScheduler.shared.submit(request)
        }
    }

    // MARK: Reading

    /// Main thread. A reading for the app in the background takes the place of one under way.
    private func start(_ reading: HandwritingReading, done: (() -> Void)? = nil) {
        let refused = locked { () -> Bool in
            if let current {
                guard reading.unused else { return true }
                current.stop()
            }
            current = reading
            return false
        }
        guard !refused else {
            done?()
            return
        }
        // Where the notes are, and which have changes not saved yet (read after they are saved).
        let listing = library.listing, policy = library.policy
        var open: [UUID: URL] = [:], unsaved = Set<UUID>()
        for (id, entry) in library.openNotes {
            open[id] = entry.document.url
            if entry.document.hasUnsavedChanges { unsaved.insert(id) }
        }
        let places = open, notSaved = unsaved
        queue.async {
            self.read(reading, policy: policy, unsaved: notSaved) { places[$0] ?? listing.entry($0)?.url }
            self.locked { if self.current === reading { self.current = nil } }
            DispatchQueue.main.async { done?() }
        }
    }

    /// On `queue`. Written pages not saved yet stay marked (read a little later).
    private func read(_ reading: HandwritingReading, policy: StoragePolicy, unsaved: Set<UUID>, url: (UUID) -> URL?) {
        // Saves already asked for are written first (never the ink from before them).
        NoteDocument.saveQueue.sync {}
        if reading.kind == .left { io.sync { load() } }
        func mayGoOn() -> Bool {
            if reading.isStopped { return false }
            if !reading.unused, UserActivity.shared.idle < Self.quiet { return false }
            return reading.kind == .written || BackgroundWork.isCoolEnough
        }
        for note in Array(locked { written }.keys) {
            guard mayGoOn() else { return }
            if unsaved.contains(note) { continue }
            let pages = locked { written[note] } ?? [:]
            guard let place = url(note), let toc = try? NoteFileStore.readTOC(at: place) else {
                // Not in the library now (in the trash, or not here yet): left for later.
                locked {
                    written[note] = nil
                    left[note, default: []].formUnion(pages.keys)
                    saveLeft(now: true)
                    saveWritten()
                }
                continue
            }
            readPages(Array(pages.keys), of: note, at: place, toc: toc, policy: policy, mayGoOn: mayGoOn, reading) { finished in
                for page in finished {
                    if self.written[note]?[page] == pages[page] { self.written[note]?[page] = nil }
                    self.left[note]?.remove(page)
                }
                if self.written[note]?.isEmpty == true { self.written[note] = nil }
                self.saveWritten()
            }
        }
        guard reading.kind == .left else { return }
        for note in Array(locked { left }.keys) {
            guard mayGoOn() else { return }
            guard !unsaved.contains(note), let place = url(note), let toc = try? NoteFileStore.readTOC(at: place) else { continue }
            let pages = locked { left[note] } ?? []
            readPages(Array(pages), of: note, at: place, toc: toc, policy: policy, mayGoOn: mayGoOn, reading) { finished in
                self.left[note]?.subtract(finished)
                self.saveLeft()
            }
        }
        if mayGoOn() { locked { leftDone = true } }
    }

    /// Reads these pages of a note until it may not go on; what was read is kept either way.
    /// `clear` (with the lock held) takes the marks of the pages that are done.
    private func readPages(_ pages: [UUID], of note: UUID, at url: URL, toc: NoteTOC, policy: StoragePolicy, mayGoOn: () -> Bool,
                           _ reading: HandwritingReading, clear: (Set<UUID>) -> Void) {
        let there = Dictionary(toc.pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var read: [UUID: HandwritingIndex.Page] = [:]
        var finished = Set<UUID>()
        loop: for id in pages {
            guard mayGoOn() else { break }
            guard let page = there[id] else {
                finished.insert(id)  // the page is gone
                continue
            }
            switch autoreleasepool(invoking: { readPage(page, note: note, url: url, toc: toc, policy: policy, reading) }) {
            case .stopped: break loop
            case .later: continue
            case .read(let entry): read[id] = entry
            case .same: break
            }
            finished.insert(id)
            locked { log.append((note, id, reading.why)) }
            print("HANDWRITING READ page \(id.uuidString.prefix(8)) (\(reading.why)): \(read[id]?.lines.count ?? -1) lines")
        }
        HandwritingIndex.shared.set(read, note: note)
        guard !finished.isEmpty else { return }
        locked {
            clear(finished)
            if left[note]?.isEmpty == true { left[note] = nil }
        }
    }

    private enum PageResult {
        case read(HandwritingIndex.Page)
        /// Nothing new (its ink is what was read last), or its ink cannot be read.
        case same
        /// Stopped before it was done: the page stays marked.
        case stopped
        /// Its ink is only in iCloud now: not waited for, the page stays marked.
        case later
    }

    private func readPage(_ page: NotePage, note: UUID, url: URL, toc: NoteTOC, policy: StoragePolicy, _ reading: HandwritingReading) -> PageResult {
        let old = HandwritingIndex.shared.page(note, page.id)
        if let old, old.ink == page.ink { return .same }
        guard let file = page.ink else {
            return .read(HandwritingIndex.Page(ink: nil, strokes: "", source: "ink", located: true, lines: []))
        }
        if policy.shared, reading.kind == .left,
           let here = try? url.appendingPathComponent(file).resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
           here == .notDownloaded { return .later }
        guard let ink = try? NoteFileStore.readInk(at: url, file: file, policy: policy) else { return .same }
        let strokes = ink.filter { $0.e == nil }
        let hash = HandwritingRecognizer.hash(strokes)
        if var old, old.strokes == hash {
            old.ink = page.ink
            return .read(old)
        }
        guard let lines = HandwritingRecognizer.read(strokes, page: CGSize(width: page.width, height: page.height),
                                                     unitWidth: toc.unitWidth, reading) else { return .stopped }
        return .read(HandwritingIndex.Page(ink: page.ink, strokes: hash, source: "ink", located: true, lines: lines))
    }

    /// Every page with ink of every note, marked once (notes written before handwriting was
    /// read; pages Goodnotes' reading came with are left: the index has them). A note at a time;
    /// a touch leaves it off, and it goes on.
    private func markEveryNoteOnce(_ turn: BackgroundWork.Turn, _ done: @escaping (Bool) -> Void) {
        let key = "FlowNoteHandwritingMarkedAll1"
        guard !UserDefaults.standard.bool(forKey: key) else { return done(true) }
        guard library.isFresh else { return done(false) }  // once the library was looked over
        let entries = library.entries
        queue.async {
            var ended = true
            for entry in entries {
                guard let id = entry.id, !self.markedNotes.contains(id) else { continue }
                guard turn.mayGoOn else {
                    ended = false
                    break
                }
                self.markedNotes.insert(id)  // (only here, on `queue`)
                guard let toc = try? NoteFileStore.readTOC(at: entry.url) else { continue }
                let pages = toc.pages.filter { page in
                    guard let ink = page.ink else { return false }
                    return HandwritingIndex.shared.page(id, page.id)?.ink != ink
                }.map(\.id)
                self.mark(note: id, pages: pages, written: false)
            }
            // (Marked on storage first.)
            ended = ended && self.io.sync(execute: { () -> Bool in
                self.load()
                return self.writeLeft()
            })
            if ended { UserDefaults.standard.set(true, forKey: key) }
            DispatchQueue.main.async { done(ended) }
        }
    }

    /// Tests: marks and the log forgotten.
    func resetForTesting() {
        // A read asked for or under way (an earlier test's) finishes first: it logs nothing after.
        BackgroundWork.shared.remove(.writtenHandwriting)
        BackgroundWork.shared.remove(.leftHandwriting)
        interrupt()
        queue.sync {}
        io.sync {
            locked {
                written.removeAll()
                left.removeAll()
                log.removeAll()
                loaded = true
                leftDone = false
                leftSaveAsked = false
                current = nil
            }
            writeWritten()
            _ = writeLeft()
        }
    }

    /// Tests: the marks as a new start of the app finds them.
    func startAgainForTesting() {
        io.sync {
            locked {
                written.removeAll()
                left.removeAll()
                loaded = false
            }
            load()
        }
    }

    var isReadingForTesting: Bool { locked { current != nil } }
}
