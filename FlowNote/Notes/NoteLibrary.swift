import CoreGraphics
import Foundation
import UIKit

extension Notification.Name {
    /// The library folder changed (here or in the Files app): lists should reload.
    static let flowNoteLibraryChanged = Notification.Name("FlowNoteLibraryChanged")
}

/// The notes on this iPad (local first): every `.flownote` package directly in the app's
/// Documents folder, which the Files app shows under "On My iPad > FlowNote". A note's name is
/// its file name, so renaming, moving, adding or deleting notes in the Files app shows here at
/// once (the folder is watched). Moving `root` to an iCloud container later is enough to sync
/// (all file access is coordinated).
///
/// - Registry of open notes: `open` hands out one shared `NoteDocument` per note, so two tabs
///   or windows showing the same note share its ink, undo history and saving.
/// - Deleting in the app moves the note to "Recently Deleted" (kept 30 days, can be restored).
/// - Saving right away: when the app goes to the background or is closed, editors hand over
///   their unfinished changes and every open note is written at once (no autosave delay).
final class NoteLibrary {
    static let shared = NoteLibrary(root: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
                                    trash: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                                        .appendingPathComponent("Recently Deleted"))
    static let trashDays: Double = 30

    struct Entry {
        let url: URL
        /// nil while the note's table of contents is not on this device yet (only in the cloud).
        let id: UUID?
        let title: String
        /// When the note was made (`.distantPast` while only in the cloud).
        var created: Date = .distantPast
        let modified: Date
        let pageCount: Int
        /// The cover, decoded in the background (`refreshList`); nil from `list()`.
        var thumbnail: UIImage?
        var thumbnailURL: URL { url.appendingPathComponent(NoteFormat.thumbnailFile) }
    }

    struct TrashEntry {
        let folder: URL
        let note: URL
        let title: String
        let deleted: Date
    }

    private(set) var root: URL
    private(set) var trash: URL
    /// How the note folders may be read and changed (shared with other devices; viewing only).
    private(set) var policy: StoragePolicy
    private var openNotes: [UUID: (document: NoteDocument, users: Int)] = [:]
    private var watcher: DispatchSourceFileSystemObject?
    private var observers: [NSObjectProtocol] = []

    init(root: URL, trash: URL? = nil, policy: StoragePolicy = .local) {
        self.root = root
        self.trash = trash ?? root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-Recently Deleted")
        self.policy = policy
        if !policy.readOnly {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: self.trash, withIntermediateDirectories: true)
            Self.listQueue.async { [weak self] in self?.purgeTrash() }
        }
        watch()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.saveAll()
        })
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.saveAllAndWait()
        })
    }

    deinit {
        watcher?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Moves the library to another place (iCloud Drive once it is known to be there): only
    /// before any note is open. Directories are made (in the background) unless viewing only.
    func use(root: URL, trash: URL, policy: StoragePolicy) {
        precondition(openNotes.isEmpty && opening.isEmpty, "the library moves before any note is open")
        self.root = root
        self.trash = trash
        self.policy = policy
        entries = []
        watcher?.cancel()
        watcher = nil
        if !policy.readOnly {
            NoteDocument.saveQueue.async {
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            }
            Self.listQueue.async { [weak self] in self?.purgeTrash() }
        }
        NoteDocument.saveQueue.async { DispatchQueue.main.async { self.watch() } }
        changed()
    }

    /// Reloads lists when the folder changes (the Files app adds, renames or deletes notes).
    private func watch() {
        let fd = Darwin.open(root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler {
            NotificationCenter.default.post(name: .flowNoteLibraryChanged, object: nil)
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    /// Connects to the file coordination service in the background, so opening the first note
    /// of an app run does not wait for it.
    func warmUp() {
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            OpenTimings.measure("0 warm-up: file coordination") {
                var error: NSError?
                NSFileCoordinator().coordinate(readingItemAt: root, options: [], error: &error) { _ in }
            }
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: .flowNoteLibraryChanged, object: nil)
    }

    // MARK: - Listing

    /// Reads the list now, on the calling thread: background work and tests only (the main
    /// thread uses `entries` / `refreshList`).
    func list() -> [Entry] {
        Self.list(root: root, open: openTOCs(), thumbnails: false)
    }

    /// The tables of contents of the open notes (their latest state, saved or not).
    private func openTOCs() -> [String: NoteTOC] {
        Dictionary(openNotes.values.map { (Self.key($0.document.url), $0.document.toc) }, uniquingKeysWith: { a, _ in a })
    }

    /// A note whose files are only in the cloud is listed too (from its name; its table of
    /// contents is not read here, which would wait for it), and asked to come to this device.
    private static func list(root: URL, open: [String: NoteTOC], thumbnails: Bool) -> [Entry] {
        let names = Set(((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).map(NoteFormat.realName))
        return names.filter { $0.hasSuffix(".\(NoteFormat.fileExtension)") }.compactMap { name in
            let url = root.appendingPathComponent(name)
            let title = url.deletingPathExtension().lastPathComponent
            guard let toc = open[Self.key(url)] ?? (try? NoteFileStore.readTOC(at: url)) else {
                guard NoteFileStore.exists(url) else { return nil }
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                return Entry(url: url, id: nil, title: title, modified: .distantPast, pageCount: 0)
            }
            var entry = Entry(url: url, id: toc.id, title: title, created: toc.created, modified: toc.modified,
                              pageCount: toc.pages.count)
            if thumbnails {
                entry.thumbnail = UIImage(contentsOfFile: entry.thumbnailURL.path)?.preparingForDisplay()
            }
            return entry
        }.sorted { $0.modified > $1.modified }
    }

    /// The same note whatever form its URL has (a package URL may end with "/" or not).
    static func key(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    /// The notes as last read (main thread). `refreshList` reads them again.
    private(set) var entries: [Entry] = []
    private var listing = false
    private var listAgain = false
    private var listWaiters: [([Entry]) -> Void] = []
    private static let listQueue = DispatchQueue(label: "flownote.library-list", qos: .userInitiated)

    /// Reads the list (and the covers) in the background; `done` gets it on the main thread.
    /// Requests made while a read is running are answered by the next read.
    func refreshList(_ done: (([Entry]) -> Void)? = nil) {
        if let done { listWaiters.append(done) }
        guard !listing else {
            listAgain = true
            return
        }
        listing = true
        let open = openTOCs(), root = self.root
        Self.listQueue.async {
            let entries = Self.list(root: root, open: open, thumbnails: true)
            DispatchQueue.main.async {
                self.listing = false
                self.entries = entries
                if self.listAgain {
                    self.listAgain = false
                    self.refreshList()
                    return
                }
                let waiters = self.listWaiters
                self.listWaiters.removeAll()
                waiters.forEach { $0(entries) }
            }
        }
    }

    /// Where a note is, from the open notes and the list as last read (no file is read).
    func url(of id: UUID) -> URL? {
        if let document = openNotes[id]?.document { return document.url }
        return entries.first(where: { $0.id == id })?.url
    }

    /// The id of the note at `url`, from the open notes and the list as last read.
    func id(of url: URL) -> UUID? {
        let key = Self.key(url)
        if let open = openNotes.values.first(where: { Self.key($0.document.url) == key }) { return open.document.id }
        return entries.first(where: { Self.key($0.url) == key })?.id
    }

    // MARK: - Creating

    /// A new note of A4 portrait pages of one template (blank paper by default).
    @discardableResult
    func createBlank(title: String, pages: Int = 10, template: NoteTemplate? = nil) throws -> URL {
        let size = CGSize(width: 595, height: 842)
        var def = template ?? TemplateLibrary.builtInPlain
        def.id = UUID()
        var attachments: [(file: String, data: Data)] = []
        var entries: [NoteAttachment] = []
        if let data = template?.pdfData {
            let id = UUID()
            let file = NoteFormat.attachmentFile(id)
            attachments.append((file, data))
            entries.append(NoteAttachment(id: id, file: file, sha256: NoteDocument.sha256(data)))
            def.attachment = id
            def.page = 0
        }
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(), unitWidth: Double(size.width),
                          pages: (0..<max(pages, 1)).map { _ in
                              NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                                       background: .template(def.id), ink: nil)
                          },
                          attachments: entries, templates: [def])
        let url = uniqueURL(for: title)
        try NoteFileStore.create(at: url, toc: toc, attachments: attachments)
        changed()
        return url
    }

    /// A new note whose pages are the pages of a PDF (stored once inside the note).
    @discardableResult
    func create(title: String, pdf data: Data) throws -> URL {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
            throw NoteFileError.io("PDFを読めません")
        }
        let attachment = UUID()
        var pages: [NotePage] = []
        for number in 1...pdf.numberOfPages {
            guard let page = pdf.page(at: number) else { continue }
            let size = PageArt.pdfSize(page)
            pages.append(NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                                  background: .pdf(attachment, page: number - 1), ink: nil))
        }
        let file = NoteFormat.attachmentFile(attachment)
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(),
                          unitWidth: pages.map(\.width).max() ?? 612, pages: pages,
                          attachments: [NoteAttachment(id: attachment, file: file, sha256: NoteDocument.sha256(data))])
        let url = uniqueURL(for: title)
        try NoteFileStore.create(at: url, toc: toc, attachments: [(file, data)])
        if let sha = toc.attachments.first?.sha256 { SearchIndexer.shared.extractAtImport(sha256: sha, data: data) }
        changed()
        return url
    }

    /// The test PDF that ships inside the app.
    static var bundledPDF: Data? {
        Bundle.main.url(forResource: "Sample", withExtension: "pdf").flatMap { try? Data(contentsOf: $0) }
    }

    /// Copies a note package from elsewhere (the Files app) into the library. A note that is
    /// already here (same id) is opened instead.
    func importNote(from source: URL) throws -> URL {
        let toc = try NoteFileStore.readTOC(at: source)
        if let existing = Self.list(root: root, open: [:], thumbnails: false).first(where: { $0.id == toc.id }) { return existing.url }
        let target = uniqueURL(for: source.deletingPathExtension().lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        changed()
        return target
    }

    /// Unpacks a `.flownotez` into the library as a new note (checked and tidied first: see
    /// `NoteArchiveImport`). Its name is the note's own name; when a note of that name is already
    /// here, a number follows it ("講義 2"). If the same note is already here (the same id), the
    /// new one gets an id of its own, so nothing is overwritten. Off the main thread.
    func importArchive(_ data: Data, name: String) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let unpacked = try NoteArchiveImport.unpack(data, into: temporary)
        let package = unpacked.package
        var toc = unpacked.toc
        var title = toc.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { title = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        if Self.list(root: root, open: [:], thumbnails: false).contains(where: { $0.id == toc.id }) {
            toc.id = UUID()
        }
        let target = uniqueURL(for: title)
        // The name shown is the file's; the note keeps the same one inside.
        toc.title = target.deletingPathExtension().lastPathComponent
        if toc != unpacked.toc {
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: package.appendingPathComponent(NoteFormat.tocFile))
        }
        // Into the library (iCloud Drive's FlowNote folder when that is where the notes are).
        var moveError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do { try FileManager.default.moveItem(at: package, to: url) } catch { moveError = error }
        }
        if let error = coordinationError ?? moveError { throw error }
        changed()
        return target
    }

    /// A copy of a note in the library ("講義 2"): every file of the package copied as it is, then
    /// the copy's table of contents given an id, name and dates of its own (the note copied is
    /// only read). Off the main thread, on a note that is saved (`duplicate(_:done:)` saves an
    /// open note first).
    @discardableResult
    func duplicate(_ url: URL) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("duplicate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let package = temporary.appendingPathComponent(url.lastPathComponent)
        var readError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            do { try FileManager.default.copyItem(at: source, to: package) } catch { readError = error }
        }
        if let error = coordinationError ?? readError { throw error }
        var toc = try NoteFileStore.readTOC(at: package)
        let target = uniqueURL(for: url.deletingPathExtension().lastPathComponent)
        toc.id = UUID()
        toc.title = target.deletingPathExtension().lastPathComponent
        toc.created = Date()
        toc.modified = Date()
        try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: package.appendingPathComponent(NoteFormat.tocFile))
        var moveError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { destination in
            do { try FileManager.default.moveItem(at: package, to: destination) } catch { moveError = error }
        }
        if let error = coordinationError ?? moveError { throw error }
        return target
    }

    /// The note as a `.flownotez` file in a temporary folder (for sharing).
    func exportArchive(_ url: URL) throws -> URL {
        if let toc = try? NoteFileStore.readTOC(at: url), let document = openNotes[toc.id]?.document {
            NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
            try document.saveNow()
        }
        let data = try NoteExport.archive(url)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent).\(NoteFormat.archiveExtension)")
        try data.write(to: file)
        return file
    }

    private func sanitized(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        let cleaned = title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "ノート" : String(cleaned.prefix(80))
    }

    private func uniqueURL(for title: String, excluding current: URL? = nil) -> URL {
        let base = sanitized(title)
        var candidate = root.appendingPathComponent("\(base).\(NoteFormat.fileExtension)")
        var n = 2
        while NoteFileStore.exists(candidate), Self.key(candidate) != current.map(Self.key) {
            candidate = root.appendingPathComponent("\(base) \(n).\(NoteFormat.fileExtension)")
            n += 1
        }
        return candidate
    }

    // MARK: - Opening (shared instances)

    /// Opens the note at `url` without the main thread waiting: its files are read in the
    /// background (after any save in progress), then `done` gets the shared instance on the main
    /// thread. Pair every success with `close`. Several requests for the same note while it is
    /// being read share one read.
    func open(_ url: URL, done: @escaping (Result<NoteDocument, Error>) -> Void) {
        let key = Self.key(url)
        if let found = openNotes.first(where: { Self.key($0.value.document.url) == key }) {
            openNotes[found.key] = (found.value.document, found.value.users + 1)
            return done(.success(found.value.document))
        }
        if opening[key] != nil {
            opening[key]?.append(done)
            return
        }
        opening[key] = [done]
        let policy = self.policy
        let asked = CACurrentMediaTime()
        NoteDocument.saveQueue.async(qos: .userInitiated) {
            // Time spent behind saves in progress (the queue keeps reads after writes).
            OpenTimings.record("0 open: waiting behind saves", CACurrentMediaTime() - asked)
            let result = Result { try NoteDocument.prepare(url, policy: policy) }
            DispatchQueue.main.async {
                let waiting = self.opening.removeValue(forKey: key) ?? []
                for callback in waiting {
                    callback(result.map { self.register($0) })
                }
            }
        }
    }

    private var opening: [String: [(Result<NoteDocument, Error>) -> Void]] = [:]

    /// One more user of the note read in the background (the shared instance if it is open).
    private func register(_ prepared: NoteDocument.Opening) -> NoteDocument {
        let key = Self.key(prepared.url)
        if let found = openNotes.first(where: { Self.key($0.value.document.url) == key }) {
            openNotes[found.key] = (found.value.document, found.value.users + 1)
            return found.value.document
        }
        if let entry = openNotes[prepared.toc.id] {
            openNotes[prepared.toc.id] = (entry.document, entry.users + 1)
            return entry.document
        }
        let document = OpenTimings.measure("2 open: note set-up") { NoteDocument(opening: prepared) }
        openNotes[document.id] = (document, 1)
        return document
    }

    /// Opens on the calling thread, reading files there: tests and CI set-up only (the app uses
    /// `open(_:done:)`). Pair every call with `close`.
    func open(_ url: URL) throws -> NoteDocument {
        // Already open: the shared instance (no need to read the file again).
        if let found = openNotes.first(where: { Self.key($0.value.document.url) == Self.key(url) }) {
            openNotes[found.key] = (found.value.document, found.value.users + 1)
            return found.value.document
        }
        let toc = try OpenTimings.measure("1 open: coordinated table-of-contents read") {
            try NoteFileStore.readTOCForOpening(at: url)
        }
        if let entry = openNotes[toc.id] {
            openNotes[toc.id] = (entry.document, entry.users + 1)
            return entry.document
        }
        let document = try OpenTimings.measure("2 open: note set-up") { try NoteDocument(url: url, toc: toc) }
        openNotes[document.id] = (document, 1)
        return document
    }

    /// The note is no longer shown by one of its users; the last one saves it and lets it go.
    func close(_ document: NoteDocument) {
        guard let entry = openNotes[document.id] else { return }
        if entry.users > 1 {
            openNotes[document.id] = (entry.document, entry.users - 1)
        } else {
            document.closeHistory()
            document.save()
            document.stopPresenting()
            openNotes[document.id] = nil
        }
    }

    func openDocument(_ id: UUID) -> NoteDocument? { openNotes[id]?.document }

    /// The open note at `url`, if it is open.
    func openDocument(at url: URL) -> NoteDocument? {
        let key = Self.key(url)
        return openNotes.values.first(where: { Self.key($0.document.url) == key })?.document
    }

    /// Saves every open note now: editors hand over their changes first (no autosave delay).
    func saveAll() {
        NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
        for entry in openNotes.values { entry.document.save() }
    }

    /// Same, waiting until everything is on storage (the app is being closed).
    func saveAllAndWait() {
        NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
        for entry in openNotes.values { try? entry.document.saveNow() }
    }

    // MARK: - Renaming and deleting

    func rename(_ url: URL, to title: String) throws -> URL {
        let toc = try NoteFileStore.readTOC(at: url)
        let target = uniqueURL(for: title, excluding: url)
        let name = target.deletingPathExtension().lastPathComponent
        if let document = openNotes[toc.id]?.document {
            try document.saveNow()
            NoteDocument.saveQueue.sync {}
            if target != url { try FileManager.default.moveItem(at: url, to: target) }
            document.moved(to: target)
            document.setTitle(name)
            try document.saveNow()
        } else {
            var renamed = toc
            renamed.title = name
            renamed.modified = Date()
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(renamed), to: url.appendingPathComponent(NoteFormat.tocFile))
            if target != url { try FileManager.default.moveItem(at: url, to: target) }
        }
        changed()
        return target
    }

    /// Moves a note to "Recently Deleted" (the caller closes its tabs first).
    func delete(_ url: URL) throws {
        if let toc = try? NoteFileStore.readTOC(at: url), let document = openNotes[toc.id]?.document {
            try? document.saveNow()
            document.isDeleted = true
            document.stopPresenting()
            openNotes[toc.id] = nil
        }
        NoteDocument.saveQueue.sync {}
        try moveToTrash(url)
        changed()
    }

    func trashed() -> [TrashEntry] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []).compactMap { folder in
            guard let note = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                    .first(where: { $0.pathExtension == NoteFormat.fileExtension }) else { return nil }
            let info = (try? Data(contentsOf: folder.appendingPathComponent("info.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Double] }
            let deleted = Date(timeIntervalSince1970: info?["deleted"] ?? 0)
            return TrashEntry(folder: folder, note: note, title: note.deletingPathExtension().lastPathComponent, deleted: deleted)
        }.sorted { $0.deleted > $1.deleted }
    }

    /// Puts a deleted note back into the library.
    @discardableResult
    func restore(_ entry: TrashEntry) throws -> URL {
        let target = uniqueURL(for: entry.title)
        try FileManager.default.moveItem(at: entry.note, to: target)
        try? FileManager.default.removeItem(at: entry.folder)
        changed()
        return target
    }

    /// Deletes for good (the caller asks the user first).
    func deleteForever(_ entry: TrashEntry) throws {
        try FileManager.default.removeItem(at: entry.folder)
        changed()
    }

    /// Removes notes deleted more than 30 days ago.
    func purgeTrash(now: Date = Date()) {
        for entry in trashed() where now.timeIntervalSince(entry.deleted) > Self.trashDays * 86_400 {
            try? FileManager.default.removeItem(at: entry.folder)
        }
    }

    // MARK: - Without the main thread waiting
    //
    // What the app calls: the file work runs on the save queue (after any save in progress, in
    // order) and the result comes back on the main thread. The synchronous versions above are
    // for that background work and for tests.

    private func inBackground<T>(_ work: @escaping () throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        NoteDocument.saveQueue.async(qos: .userInitiated) {
            let result = Result { try work() }
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Changing the library: refused when viewing only (nothing is written to the note folders).
    private func changing<T>(_ work: @escaping () throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        inBackground(work, done: done)
    }

    func createBlank(title: String, pages: Int = 10, template: NoteTemplate? = nil, done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.createBlank(title: title, pages: pages, template: template) }, done: done)
    }

    func create(title: String, pdf data: Data, done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.create(title: title, pdf: data) }, done: done)
    }

    /// Copies a note package (or unpacks a `.flownotez`) from outside the library. `source` is
    /// read in the background; a security-scoped URL stays accessible until it is read.
    func importFile(_ source: URL, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        let scoped = source.startAccessingSecurityScopedResource()
        inBackground({ () throws -> URL in
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            if source.pathExtension.lowercased() == NoteFormat.archiveExtension {
                return try self.importArchive(Data(contentsOf: source), name: source.deletingPathExtension().lastPathComponent)
            }
            return try self.importNote(from: source)
        }, done: done)
    }

    /// The note as a `.flownotez` file in a temporary folder (for sharing). An open note is
    /// saved first (its editors hand over their changes).
    func exportArchive(_ url: URL, done: @escaping (Result<URL, Error>) -> Void) {
        let work = { self.inBackground({ try self.writeArchive(url) }, done: done) }
        if let id = id(of: url), let document = openNotes[id]?.document {
            NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
            document.save(then: work)
        } else {
            work()
        }
    }

    /// A copy of a note (`duplicate(_:)`), in the background. An open note is saved first.
    func duplicate(_ url: URL, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        let work = {
            self.inBackground({ try self.duplicate(url) }, done: { result in
                if case .success = result { self.changed() }
                done(result)
            })
        }
        if let id = id(of: url), let document = openNotes[id]?.document {
            NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
            document.save(then: work)
        } else {
            work()
        }
    }

    private func writeArchive(_ url: URL) throws -> URL {
        let data = try NoteExport.archive(url)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent).\(NoteFormat.archiveExtension)")
        try data.write(to: file)
        return file
    }

    /// Renames a note (its file name is its name). An open note is saved first, then moved and
    /// told its new place.
    func rename(_ url: URL, to title: String, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        guard let id = id(of: url), let document = openNotes[id]?.document else {
            return inBackground({ () throws -> URL in
                var toc = try NoteFileStore.readTOC(at: url)
                let target = self.uniqueURL(for: title, excluding: url)
                toc.title = target.deletingPathExtension().lastPathComponent
                toc.modified = Date()
                try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: url.appendingPathComponent(NoteFormat.tocFile))
                if target != url { try FileManager.default.moveItem(at: url, to: target) }
                return target
            }, done: { result in
                if case .success = result { self.changed() }
                done(result)
            })
        }
        document.save {
            self.inBackground({ () throws -> URL in
                let target = self.uniqueURL(for: title, excluding: url)
                if target != url { try FileManager.default.moveItem(at: url, to: target) }
                return target
            }, done: { result in
                if case .success(let target) = result {
                    document.moved(to: target)
                    document.setTitle(target.deletingPathExtension().lastPathComponent)
                    document.save()
                    self.changed()
                }
                done(result)
            })
        }
    }

    /// Moves a note to "Recently Deleted" (the caller closes its tabs first). An open note is
    /// saved first and writes nothing after.
    func delete(_ url: URL, done: @escaping (Result<Void, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        let move = {
            self.inBackground({ try self.moveToTrash(url) }, done: { result in
                self.changed()
                done(result)
            })
        }
        guard let id = id(of: url), let document = openNotes[id]?.document else { return move() }
        document.save {
            document.isDeleted = true
            document.stopPresenting()
            self.openNotes[id] = nil
            move()
        }
    }

    private func moveToTrash(_ url: URL) throws {
        let folder = trash.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
        let info = ["deleted": Date().timeIntervalSince1970]
        try? JSONSerialization.data(withJSONObject: info).write(to: folder.appendingPathComponent("info.json"))
    }

    /// Moves a finished package into the library under a free name (coordinated, on the save
    /// queue); `done` on the main thread.
    func adoptImported(_ package: URL, title: String, done: @escaping (Result<URL, Error>) -> Void) {
        changing({ () throws -> URL in
            let target = self.uniqueURL(for: title)
            var moveError: Error?
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
                do { try FileManager.default.moveItem(at: package, to: url) } catch { moveError = error }
            }
            if let error = coordinationError ?? moveError { throw error }
            return target
        }, done: { result in
            if case .success = result { self.changed() }
            done(result)
        })
    }

    func trashed(done: @escaping ([TrashEntry]) -> Void) {
        inBackground({ self.trashed() }, done: { done((try? $0.get()) ?? []) })
    }

    func restore(_ entry: TrashEntry, done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.restore(entry) }, done: done)
    }

    func deleteForever(_ entry: TrashEntry, done: @escaping (Result<Void, Error>) -> Void) {
        changing({ try self.deleteForever(entry) }, done: done)
    }
}

extension TemplateLibrary {
    static var builtInPlain: NoteTemplate {
        NoteTemplate(id: builtIn[0].id, name: builtIn[0].name, paper: .plain, source: builtIn[0].id)
    }
}
