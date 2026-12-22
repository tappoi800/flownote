import CoreGraphics
import Foundation
import UIKit

extension Notification.Name {
    /// The library was read again and something in it is different (`NoteLibrary.entries`,
    /// `folders`, `shortcuts` have it): lists show it. Main thread.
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
                                        .appendingPathComponent("Recently Deleted"), keepsListingIn: { policy in
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(policy.shared ? "LibraryListing-iCloud.json" : "LibraryListing-iPad.json")
    })
    static let trashDays: Double = 30

    struct Entry: Equatable {
        let url: URL
        /// nil while the note's table of contents is not on this device yet (only in the cloud).
        let id: UUID?
        let title: String
        /// When the note was made (`.distantPast` while only in the cloud).
        var created: Date = .distantPast
        let modified: Date
        let pageCount: Int
        /// The cover file's date (nanoseconds; nil: no cover yet). `CoverStore` reads the cover.
        var cover: Int64? = nil
        var thumbnailURL: URL { url.appendingPathComponent(NoteFormat.thumbnailFile) }
        /// The folder the note is in ("" at the top; else its path from the top, "化学/有機").
        /// For a shortcut, the folder the shortcut is in.
        var folder: String = ""
        /// A shortcut: the link file that places this note in `folder` too (`url` and the rest
        /// are the original note's: opening, writing, renaming act on it). nil for the note itself.
        var link: URL? = nil
        var isShortcut: Bool { link != nil }
        /// Its name's place among all names in order (`NoteListing`; -1: not known).
        var namePlace = -1
        /// `NoteLibrary.key` of `url`, worked out when the library was read (it is slow).
        var knownKey: String? = nil
        var key: String { knownKey ?? NoteLibrary.key(url) }
        /// The same of `link`.
        var knownLinkKey: String? = nil

        /// The same in every list.
        static func == (a: Entry, b: Entry) -> Bool {
            a.key == b.key && a.id == b.id && a.title == b.title && a.modified == b.modified && a.created == b.created
                && a.pageCount == b.pageCount && a.cover == b.cover && a.folder == b.folder
                && a.link?.lastPathComponent == b.link?.lastPathComponent
        }
    }

    /// A folder of the library: a plain directory in it (the Files app shows the same ones).
    /// Folders hold notes and folders.
    struct Folder: Equatable {
        let url: URL
        /// Its path from the top ("化学/有機").
        let path: String
        let name: String
        /// The folder it is in ("" at the top).
        let parent: String
        let created: Date
        let modified: Date
        /// As `Entry.namePlace` and `Entry.knownKey`.
        var namePlace = -1
        var knownKey: String? = nil
        var key: String { knownKey ?? NoteLibrary.key(url) }

        static func == (a: Folder, b: Folder) -> Bool {
            a.key == b.key && a.path == b.path && a.created == b.created && a.modified == b.modified
        }
    }

    struct TrashEntry {
        let folder: URL
        /// The note package, or the deleted folder itself (`isFolder`).
        let note: URL
        let title: String
        let deleted: Date
        /// A folder deleted with what was in it.
        var isFolder = false
        /// Where it was ("" at the top; nil when it was deleted before folders were kept).
        var parent: String? = nil
    }

    private(set) var root: URL
    private(set) var trash: URL
    /// How the note folders may be read and changed (shared with other devices; viewing only).
    private(set) var policy: StoragePolicy
    private(set) var openNotes: [UUID: (document: NoteDocument, users: Int)] = [:]
    private var watcher: DispatchSourceFileSystemObject?
    private var folderWatchers: [String: DispatchSourceFileSystemObject] = [:]
    private var observers: [NSObjectProtocol] = []

    init(root: URL, trash: URL? = nil, policy: StoragePolicy = .local, keepsListingIn: ((StoragePolicy) -> URL)? = nil) {
        self.root = root
        self.keepsListingIn = keepsListingIn
        self.trash = trash ?? root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-Recently Deleted")
        self.policy = policy
        if !policy.readOnly {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: self.trash, withIntermediateDirectories: true)
            tidy(root)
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
        folderWatchers.values.forEach { $0.cancel() }
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Old deleted notes and half-made imports go, once the start of the app is over.
    private func tidy(_ root: URL) {
        Self.housekeeping.async { [weak self] in
            UserActivity.shared.waitUntilStill(2)
            WorkMeter.measure("tidying") { self?.purgeTrash(); Self.removeStaging(in: root, keeping: self) }
        }
    }
    private static let housekeeping = DispatchQueue(label: "flownote.library-tidying", qos: .utility)

    /// Moves the library to another place (iCloud Drive once it is known to be there): only
    /// before any note is open. Directories are made (in the background) unless viewing only.
    func use(root: URL, trash: URL, policy: StoragePolicy) {
        precondition(openNotes.isEmpty && opening.isEmpty, "the library moves before any note is open")
        let same = root == self.root && isFresh
        self.root = root
        self.trash = trash
        self.policy = policy
        if !same {
            listing = .empty
            isFresh = false
        }
        showKept()
        watcher?.cancel()
        watcher = nil
        Self.listQueue.async {
            self.folderWatchers.values.forEach { $0.cancel() }
            self.folderWatchers = [:]
        }
        if !policy.readOnly {
            NoteDocument.saveQueue.async {
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            }
            tidy(root)
        }
        NoteDocument.saveQueue.async { DispatchQueue.main.async { self.watch() } }
        changed()
    }

    /// Reloads lists when the folder changes (the Files app adds, renames or deletes notes).
    private func watch() {
        let fd = Darwin.open(root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in self?.changed() }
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

    /// Something in the library changed (here, in the Files app or on another device): it is read
    /// again in the background, once for changes that come one after another, and the lists are
    /// told if anything is different (`flowNoteLibraryChanged`). Any thread.
    func changed() {
        DispatchQueue.main.async { [weak self] in self?.readSoon() }
    }

    // MARK: - Listing

    /// Reads the list now, on the calling thread: background work and tests only (the main
    /// thread uses `entries` / `refreshList`).
    func list() -> [Entry] {
        assert(!Thread.isMainThread || Self.allowsListOnMain, "reads every note: never on the main thread")
        return Self.list(root: root, open: openTOCs(), thumbnails: false)
    }
    /// Reading every note never holds up the main thread (tests and CI runs do it there to wait for it).
    static let allowsListOnMain = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-FlowNote") }

    /// The tables of contents of the open notes (their latest state, saved or not).
    private func openTOCs() -> [String: NoteTOC] {
        Dictionary(openNotes.values.map { (Self.key($0.document.url), $0.document.toc) }, uniquingKeysWith: { a, _ in a })
    }

    /// A note whose files are only in the cloud is listed too (from its name; its table of
    /// contents is not read here, which would wait for it), and asked to come to this device.
    private static func list(root: URL, open: [String: NoteTOC], thumbnails: Bool) -> [Entry] {
        scan(root: root, open: open, thumbnails: thumbnails).entries
    }

    /// Every note and folder of the library, the folders' contents too (a folder is any
    /// directory whose name does not end in `.flownote`; hidden ones and iOS's "Inbox" at the
    /// top are not folders).
    static func scan(root: URL, open: [String: NoteTOC], thumbnails: Bool) -> (entries: [Entry], folders: [Folder]) {
        let all = scanAll(root: root, open: open, thumbnails: thumbnails)
        return (all.entries, all.folders)
    }

    /// `scan`, with the shortcuts too (each resolved to its note; one whose note is not in the
    /// library, deleted or not on this device yet, is left out).
    static func scanAll(root: URL, open: [String: NoteTOC], thumbnails: Bool)
        -> (entries: [Entry], folders: [Folder], shortcuts: [Entry]) {
        let fm = FileManager.default
        var entries: [Entry] = []
        var folders: [Folder] = []
        var links: [(url: URL, folder: String, note: UUID)] = []
        func walk(_ directory: URL, path: String, depth: Int) {
            let names = Set(((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).map(NoteFormat.realName))
            for name in names.sorted() {
                let url = directory.appendingPathComponent(name)
                if name.hasSuffix(".\(NoteFormat.fileExtension)") {
                    if let entry = note(url, folder: path, open: open, thumbnails: thumbnails) { entries.append(entry) }
                    continue
                }
                if name.hasSuffix(".\(NoteShortcut.fileExtension)") {
                    if let note = NoteShortcut.read(url) { links.append((url, path, note)) }
                    continue
                }
                guard depth < 32, isFolderName(name, atTop: path.isEmpty) else { continue }
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                let child = path.isEmpty ? name : "\(path)/\(name)"
                folders.append(Folder(url: url, path: child, name: name, parent: path,
                                      created: values?.creationDate ?? .distantPast,
                                      modified: values?.contentModificationDate ?? .distantPast, knownKey: Self.key(url)))
                walk(url, path: child, depth: depth + 1)
            }
        }
        walk(root, path: "", depth: 0)
        let byID = Dictionary(entries.compactMap { entry in entry.id.map { ($0, entry) } }, uniquingKeysWith: { a, _ in a })
        let shortcuts = links.compactMap { link -> Entry? in
            guard var entry = byID[link.note] else { return nil }
            entry.folder = link.folder
            entry.link = link.url
            entry.knownLinkKey = Self.key(link.url)
            return entry
        }
        return (entries.sorted { $0.modified > $1.modified }, folders, shortcuts.sorted { $0.modified > $1.modified })
    }

    /// A directory with this name is a folder of the library.
    static func isFolderName(_ name: String, atTop: Bool) -> Bool {
        !name.hasPrefix(".") && !name.hasSuffix(".\(NoteFormat.fileExtension)") && !(atTop && name == "Inbox")
    }

    private static func note(_ url: URL, folder: String, open: [String: NoteTOC], thumbnails: Bool) -> Entry? {
        let title = url.deletingPathExtension().lastPathComponent, key = Self.key(url)
        var entry: Entry
        if let toc = open[key] {
            entry = Entry(url: url, id: toc.id, title: title, created: toc.created, modified: toc.modified,
                          pageCount: toc.pages.count, folder: folder)
        } else if let known = NoteSummaries.shared.summary(of: url) {
            entry = Entry(url: url, id: known.id, title: title, created: known.created, modified: known.modified,
                          pageCount: known.pages, folder: folder)
        } else {
            guard NoteFileStore.exists(url) else { return nil }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            entry = Entry(url: url, id: nil, title: title, modified: .distantPast, pageCount: 0, folder: folder)
        }
        entry.knownKey = key
        if thumbnails, entry.id != nil { entry.cover = NoteSummaries.stamp(entry.thumbnailURL)?.written }
        return entry
    }

    /// The same note whatever form its URL has (a package URL may end with "/" or not).
    static func key(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    /// The library as last read (main thread). `refreshList` reads it again.
    private(set) var listing = NoteListing.empty
    /// `listing` was read from the notes in this run (not only kept from the last one).
    private(set) var isFresh = false
    /// How many times the notes were read in this run.
    private(set) var readNumber = 0
    /// Where the listing is kept between runs (nil: not kept). The app's library: in
    /// Library/Caches, apart for iCloud Drive and this iPad; never in the notes' folder.
    var keepsListingIn: ((StoragePolicy) -> URL)?
    private var keepAsked = false

    /// The listing of the last run, until the notes were looked at again: the home screen is
    /// there at once. One that is missing, damaged or of another form is as none.
    private func showKept() {
        guard let file = keepsListingIn?(policy), !isFresh else { return }
        let root = self.root
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let kept = NoteListing(kept: file, root: root) else { return }
            DispatchQueue.main.async {
                guard let self, self.root == root, !self.isFresh, self.listing.entries.isEmpty else { return }
                self.listing = kept
                NotificationCenter.default.post(name: .flowNoteLibraryChanged, object: nil)
            }
        }
    }

    /// The listing as it is now goes to its file, a little later (changes in a row: once).
    private func keepListing() {
        guard keepsListingIn != nil, !keepAsked else { return }
        keepAsked = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.keepAsked = false
            guard self.isFresh, let file = self.keepsListingIn?(self.policy) else { return }
            let now = self.listing, root = self.root
            Self.housekeeping.async { now.keep(in: file, root: root) }
        }
    }

    /// A note's place in the library ("化学/講義.flownote"; nil: not in it), and back.
    func place(of url: URL) -> String? {
        folderPath(of: url).flatMap { $0.isEmpty ? nil : $0 }
    }
    func url(at place: String) -> URL { root.appendingPathComponent(place, isDirectory: true) }

    /// The notes as last read, in every folder.
    var entries: [Entry] { listing.entries }
    /// The folders as last read, with `entries`.
    var folders: [Folder] { listing.folders }
    /// The shortcuts as last read, with `entries`: each is its note's entry placed in the
    /// shortcut's folder (`link` set).
    var shortcuts: [Entry] { listing.shortcuts }

    private var reading = false
    private var readAgain = false
    /// Someone shows the library: it is read again whenever it changes.
    private var followed = false
    private var waitingRead: DispatchWorkItem?
    private var lastRead: (ended: CFTimeInterval, took: CFTimeInterval) = (-.greatestFiniteMagnitude, 0)
    /// Notes whose missing cover was drawn (or tried) in this run.
    private var coversTried = Set<String>()
    private var listWaiters: [([Entry]) -> Void] = []
    private static let listQueue = DispatchQueue(label: "flownote.library-list", qos: .utility)
    private static let coverQueue = DispatchQueue(label: "flownote.cover-drawing", qos: .utility)

    /// Reads the list in the background (only the notes whose files changed); `done` gets it on
    /// the main thread. Requests made while a read is running are answered by the next read.
    /// `quietly`: nobody waits for it (at a low priority).
    func refreshList(quietly: Bool = false, _ done: (([Entry]) -> Void)? = nil) {
        followed = true
        if let done { listWaiters.append(done) }
        guard !reading else {
            readAgain = true
            return
        }
        waitingRead?.cancel()
        waitingRead = nil
        reading = true
        // The ones waiting now get this read's result, even if the list is read again after it
        // (covers being drawn change files all along: waiting for a read with no change after it
        // could take minutes).
        let served = listWaiters
        listWaiters.removeAll()
        let open = openTOCs(), root = self.root, last = listing, tried = coversTried, readOnly = policy.readOnly
        let work = { [weak self] in
            let start = CACurrentMediaTime()
            let found = WorkMeter.measure("the library read in the background") { Self.scanAll(root: root, open: open, thumbnails: true) }
            let next = NoteListing(entries: found.entries, folders: found.folders, shortcuts: found.shortcuts, after: last)
            let same = next.shows(sameAs: last)
            // Notes with no cover yet: imported and never opened (the cover is drawn when a note is saved).
            let missing = readOnly ? [] : next.entries.filter { $0.id != nil && $0.cover == nil && open[$0.key] == nil && !tried.contains($0.key) }
            self?.watchFolders(next.folders)  // (only the ones not watched yet)
            let took = CACurrentMediaTime() - start
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                self.lastRead = (CACurrentMediaTime(), took)
                guard self.root == root else {
                    // The library moved meanwhile: read where it is now.
                    self.listWaiters = served + self.listWaiters
                    return self.refreshList()
                }
                // (The listing kept from the last run may have come while this one was read.)
                let different = self.listing === last ? !same : !next.shows(sameAs: self.listing)
                if !self.isFresh || different { self.keepListing() }
                self.isFresh = true
                self.readNumber += 1
                if different {
                    self.listing = next
                    WorkMeter.measure("the lists told") { NotificationCenter.default.post(name: .flowNoteLibraryChanged, object: nil) }
                }
                served.forEach { $0(next.entries) }
                self.drawCovers(missing)
                // The list before this one is let go off the main thread (thousands of notes).
                Self.listQueue.async { withExtendedLifetime(last) {} }
                if self.readAgain {
                    self.readAgain = false
                    if self.listWaiters.isEmpty { self.readSoon() } else { self.refreshList() }
                }
            }
        }
        // Someone waits for it: at once; else (a change while a note is open) out of the way.
        if quietly || (served.isEmpty && !openNotes.isEmpty) {
            Self.listQueue.async(execute: work)
        } else {
            Self.listQueue.async(qos: .userInitiated, flags: .enforceQoS, execute: work)
        }
    }

    /// A change: read now, or — when it was read a moment ago — once after a short while, for all
    /// the changes that come meanwhile.
    private func readSoon() {
        guard followed, waitingRead == nil else { return }
        if reading {
            readAgain = true
            return
        }
        let wait = lastRead.ended + max(0.5, lastRead.took * 4) - CACurrentMediaTime()
        guard wait > 0 else { return refreshList() }
        let work = DispatchWorkItem { [weak self] in
            self?.waitingRead = nil
            self?.refreshList()
        }
        waitingRead = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Covers drawn from the notes' first pages, one at a time in the background and only while
    /// nothing is touched or moves; the lists show them as they come. Each note once per run.
    private func drawCovers(_ missing: [Entry]) {
        guard !missing.isEmpty else { return }
        missing.forEach { coversTried.insert($0.key) }
        Self.coverQueue.async { [weak self] in
            var told = CACurrentMediaTime(), drawn = false
            for entry in missing {
                UserActivity.shared.waitUntilStill(1)
                guard self != nil else { return }
                autoreleasepool { if WorkMeter.measure("a cover drawn", { NoteThumbnail.writeMissing(for: entry.url) }) { drawn = true } }
                if drawn, CACurrentMediaTime() - told > 3 {
                    self?.changed()
                    (told, drawn) = (CACurrentMediaTime(), false)
                }
            }
            if drawn { self?.changed() }
        }
    }

    /// The note with this id, or at this place, as last read.
    func entry(_ id: UUID) -> Entry? { listing.entry(id) }
    func entry(at url: URL) -> Entry? { listing.entry(at: Self.key(url)) }

    /// Where a note is, from the open notes and the list as last read (no file is read).
    func url(of id: UUID) -> URL? {
        if let document = openNotes[id]?.document { return document.url }
        return listing.entry(id)?.url
    }

    /// The id of the note at `url`, from the open notes and the list as last read.
    func id(of url: URL) -> UUID? {
        let key = Self.key(url)
        if let open = openNotes.values.first(where: { Self.key($0.document.url) == key }) { return open.document.id }
        return listing.entry(at: key)?.id
    }

    // MARK: - Creating

    /// A new note of A4 portrait pages of one template (blank paper by default). With `cover` (a
    /// PDF template: a built-in colour or the user's own), page 1 is the cover and `pages` pages of
    /// paper follow it.
    @discardableResult
    func createBlank(title: String, pages: Int = 10, template: NoteTemplate? = nil, cover: NoteTemplate? = nil,
                     in folder: String = "") throws -> URL {
        let size = CGSize(width: 595, height: 842)
        var attachments: [(file: String, data: Data)] = []
        var entries: [NoteAttachment] = []
        /// The template as this note keeps it: a new id, and its PDF (if any) attached.
        func adopted(_ given: NoteTemplate) -> NoteTemplate {
            var def = given
            def.id = UUID()
            if let data = given.pdfData {
                let id = UUID()
                let file = NoteFormat.attachmentFile(id)
                attachments.append((file, data))
                entries.append(NoteAttachment(id: id, file: file, sha256: NoteDocument.sha256(data)))
                def.attachment = id
                def.page = 0
            }
            return def
        }
        let paper = adopted(template ?? TemplateLibrary.builtInPlain)
        let first = cover.map(adopted)
        func page(_ def: NoteTemplate) -> NotePage {
            NotePage(id: UUID(), width: Double(size.width), height: Double(size.height), background: .template(def.id), ink: nil)
        }
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(), unitWidth: Double(size.width),
                          pages: (first.map { [page($0)] } ?? []) + (0..<max(pages, 1)).map { _ in page(paper) },
                          attachments: entries, templates: (first.map { [$0] } ?? []) + [paper])
        let url = uniqueURL(for: title, in: try existingDirectory(folder))
        try NoteFileStore.create(at: url, toc: toc, attachments: attachments)
        changed()
        return url
    }

    /// A new note whose pages are the pages of a PDF (stored once inside the note).
    @discardableResult
    func create(title: String, pdf data: Data, in folder: String = "") throws -> URL {
        let url = uniqueURL(for: title, in: try existingDirectory(folder))
        try Self.writePDFNote(data, title: url.deletingPathExtension().lastPathComponent, at: url)
        changed()
        return url
    }

    /// A note whose pages are a PDF's, written at `url` (made here).
    static func writePDFNote(_ data: Data, title: String, at url: URL) throws {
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
        try NoteFileStore.create(at: url, toc: toc, attachments: [(file, data)])
        if let sha = toc.attachments.first?.sha256 { SearchIndexer.shared.extractAtImport(sha256: sha, data: data) }
    }

    /// The test PDF that ships inside the app.
    static var bundledPDF: Data? {
        Bundle.main.url(forResource: "Sample", withExtension: "pdf").flatMap { try? Data(contentsOf: $0) }
    }

    /// Copies a note package from elsewhere (the Files app) into the library. A note that is
    /// already here (same id) is opened instead.
    func importNote(from source: URL, in folder: String = "") throws -> URL {
        let toc = try NoteFileStore.readTOC(at: source)
        if let existing = Self.list(root: root, open: [:], thumbnails: false).first(where: { $0.id == toc.id }) { return existing.url }
        let target = uniqueURL(for: source.deletingPathExtension().lastPathComponent, in: try existingDirectory(folder))
        try FileManager.default.copyItem(at: source, to: target)
        changed()
        return target
    }

    /// Unpacks a `.flownotez` into the library as a new note (checked and tidied first: see
    /// `NoteArchiveImport`). Its name is the note's own name; when a note of that name is already
    /// here, a number follows it ("講義 2"). If the same note is already here (the same id), the
    /// new one gets an id of its own, so nothing is overwritten. Off the main thread.
    func importArchive(_ data: Data, name: String, in folder: String = "") throws -> URL {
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
        let target = uniqueURL(for: title, in: try existingDirectory(folder))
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
    func duplicate(_ url: URL, into directory: URL? = nil) throws -> URL {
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
        let target = uniqueURL(for: url.deletingPathExtension().lastPathComponent, in: directory ?? url.deletingLastPathComponent())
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

    /// A name that can be a file name: no "/" and the like, no dot first (hidden), not ending in
    /// ".flownote" (a folder would be read as a note), NFC (as the Files app keeps names).
    static func sanitized(_ title: String, empty: String = "ノート") -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        var cleaned = title.precomposedStringWithCanonicalMapping
            .components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.lowercased().hasSuffix(".\(NoteFormat.fileExtension)") { cleaned = String(cleaned.dropLast(NoteFormat.fileExtension.count + 1)) }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? empty : String(cleaned.prefix(80))
    }

    private func sanitized(_ title: String) -> String { Self.sanitized(title) }

    /// The directory of a folder path ("" is the top).
    func directory(_ folder: String) -> URL {
        folder.isEmpty ? root : root.appendingPathComponent(folder, isDirectory: true)
    }

    /// The folder path of a directory in the library ("" for the top; nil when outside it).
    func folderPath(of directory: URL) -> String? {
        let top = Self.key(root), here = Self.key(directory)
        if here == top { return "" }
        guard here.hasPrefix(top + "/") else { return nil }
        return String(here.dropFirst(top.count + 1))
    }

    /// A free name in `directory`: "化学", else "化学 2", "化学 3" … Notes and folders are kept
    /// apart: a note's name is taken only by a note of that name, a folder's only by a folder
    /// (or another file) of that name, so a folder 「化学」 sits beside a note 「化学」.
    /// `current` (being renamed) does not take its own name.
    static func freeName(_ base: String, in directory: URL, folder: Bool, excluding current: URL? = nil) -> String {
        func taken(_ name: String) -> Bool {
            let url = folder ? directory.appendingPathComponent(name) : directory.appendingPathComponent("\(name).\(NoteFormat.fileExtension)")
            return NoteFileStore.exists(url) && Self.key(url) != current.map(Self.key)
        }
        var name = base
        var n = 2
        while taken(name) {
            name = "\(base) \(n)"
            n += 1
        }
        return name
    }

    func uniqueURL(for title: String, in directory: URL? = nil, excluding current: URL? = nil) -> URL {
        let directory = directory ?? root
        let name = Self.freeName(sanitized(title), in: directory, folder: false, excluding: current)
        return directory.appendingPathComponent("\(name).\(NoteFormat.fileExtension)")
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
        let target = uniqueURL(for: title, in: url.deletingLastPathComponent(), excluding: url)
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

    /// Whether the note `id` is in "Recently Deleted" (alone, or in a folder deleted with it).
    func isInTrash(_ id: UUID) -> Bool {
        let fm = FileManager.default
        func notes(in folder: URL) -> [URL] {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
            return items.flatMap { $0.pathExtension == NoteFormat.fileExtension ? [$0] : ($0.hasDirectoryPath ? notes(in: $0) : []) }
        }
        for note in notes(in: trash) {
            guard let data = try? Data(contentsOf: note.appendingPathComponent(NoteFormat.tocFile)),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["id"] as? String, UUID(uuidString: text) == id else { continue }
            return true
        }
        return false
    }

    /// What is in "Recently Deleted": each note or folder in a folder of its own with
    /// `info.json` ({"deleted": seconds since 1970, "parent": where it was, "kind": "folder"}).
    /// Notes deleted before folders were kept have no "parent" (they go back to the top).
    func trashed() -> [TrashEntry] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []).compactMap { folder in
            let info = (try? Data(contentsOf: folder.appendingPathComponent("info.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let deleted = Date(timeIntervalSince1970: (info["deleted"] as? Double) ?? 0)
            let parent = info["parent"] as? String
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if info["kind"] as? String == "folder" {
                guard let item = items.first(where: { $0.lastPathComponent != "info.json" && !$0.lastPathComponent.hasPrefix(".") })
                else { return nil }
                return TrashEntry(folder: folder, note: item, title: item.lastPathComponent, deleted: deleted, isFolder: true, parent: parent)
            }
            guard let note = items.first(where: { $0.pathExtension == NoteFormat.fileExtension }) else { return nil }
            return TrashEntry(folder: folder, note: note, title: note.deletingPathExtension().lastPathComponent, deleted: deleted,
                              parent: parent)
        }.sorted { $0.deleted > $1.deleted }
    }

    /// Puts a deleted note (or folder, with what was in it) back where it was; at the top when
    /// that folder is gone. A number follows its name when the name is taken there.
    @discardableResult
    func restore(_ entry: TrashEntry) throws -> URL {
        var directory = root
        if let parent = entry.parent, !parent.isEmpty {
            var isDirectory: ObjCBool = false
            let place = self.directory(parent)
            if FileManager.default.fileExists(atPath: place.path, isDirectory: &isDirectory), isDirectory.boolValue { directory = place }
        }
        let target: URL
        if entry.isFolder {
            target = directory.appendingPathComponent(Self.freeName(entry.title, in: directory, folder: true), isDirectory: true)
        } else {
            target = uniqueURL(for: entry.title, in: directory)
        }
        try FileManager.default.moveItem(at: entry.note, to: target)
        try? FileManager.default.removeItem(at: entry.folder)
        changed()
        return target
    }

    /// Deletes for good (the caller asks the user first).
    func deleteForever(_ entry: TrashEntry) throws {
        let gone = Self.noteIDs(in: entry.note)
        try FileManager.default.removeItem(at: entry.folder)
        removeShortcuts(to: gone)
        changed()
    }

    /// Removes notes deleted more than 30 days ago.
    func purgeTrash(now: Date = Date()) {
        for entry in trashed() where now.timeIntervalSince(entry.deleted) > Self.trashDays * 86_400 {
            let gone = Self.noteIDs(in: entry.note)
            try? FileManager.default.removeItem(at: entry.folder)
            removeShortcuts(to: gone)
        }
    }

    // MARK: - Without the main thread waiting
    //
    // What the app calls: the file work runs on the save queue (after any save in progress, in
    // order) and the result comes back on the main thread. The synchronous versions above are
    // for that background work and for tests.

    func inBackground<T>(_ work: @escaping () throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        NoteDocument.saveQueue.async(qos: .userInitiated) {
            let result = Result { try work() }
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Changing the library: refused when viewing only (nothing is written to the note folders).
    func changing<T>(_ work: @escaping () throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        inBackground(work, done: done)
    }

    func createBlank(title: String, pages: Int = 10, template: NoteTemplate? = nil, cover: NoteTemplate? = nil,
                     in folder: String = "", done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.createBlank(title: title, pages: pages, template: template, cover: cover, in: folder) }, done: done)
    }

    func create(title: String, pdf data: Data, in folder: String = "", done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.create(title: title, pdf: data, in: folder) }, done: done)
    }

    /// Copies a note package (or unpacks a `.flownotez`) from outside the library. `source` is
    /// read in the background; a security-scoped URL stays accessible until it is read.
    func importFile(_ source: URL, in folder: String = "", done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        let scoped = source.startAccessingSecurityScopedResource()
        inBackground({ () throws -> URL in
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            if source.pathExtension.lowercased() == NoteFormat.archiveExtension {
                return try self.importArchive(Data(contentsOf: source), name: source.deletingPathExtension().lastPathComponent,
                                              in: folder)
            }
            return try self.importNote(from: source, in: folder)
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
                let target = self.uniqueURL(for: title, in: url.deletingLastPathComponent(), excluding: url)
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
                let target = self.uniqueURL(for: title, in: url.deletingLastPathComponent(), excluding: url)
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

    /// Into "Recently Deleted": the note (or folder, `isFolder`) in a folder of its own, with
    /// when and from where. The record is written before the move, so a crash between them
    /// leaves the item where it was.
    private func moveToTrash(_ url: URL, isFolder: Bool = false) throws {
        let folder = trash.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var info: [String: Any] = ["deleted": Date().timeIntervalSince1970]
        if let parent = folderPath(of: url.deletingLastPathComponent()) { info["parent"] = parent }
        if isFolder { info["kind"] = "folder" }
        try? JSONSerialization.data(withJSONObject: info).write(to: folder.appendingPathComponent("info.json"))
        do {
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Moves a finished package into the library under a free name (coordinated, on the save
    /// queue); `done` on the main thread.
    func adoptImported(_ package: URL, title: String, in folder: String = "", done: @escaping (Result<URL, Error>) -> Void) {
        changing({ () throws -> URL in
            let target = self.uniqueURL(for: title, in: try self.existingDirectory(folder))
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

    // MARK: - Folders
    //
    // A folder is a plain directory in the library (the Files app shows the same ones), so notes
    // that were in the library before folders existed are simply at the top: nothing is moved or
    // rewritten for them. A folder's path from the top ("化学/有機") names it in the app.

    /// The directory of a folder that is there ("" is the top).
    func existingDirectory(_ folder: String) throws -> URL {
        let url = directory(folder)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw NoteFileError.io("フォルダ「\(folder)」が見つかりません")
        }
        return url
    }

    /// The folder at `path`, as last read.
    func folder(_ path: String) -> Folder? { listing.folder(path) }

    /// A new folder in `parent` ("化学 2" when the name is taken there).
    @discardableResult
    func createFolder(named name: String, in parent: String = "") throws -> URL {
        let directory = try existingDirectory(parent)
        let target = directory.appendingPathComponent(Self.freeName(Self.sanitized(name, empty: "フォルダ"), in: directory, folder: true),
                                                      isDirectory: true)
        var coordinationError: NSError?
        var createError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: [], error: &coordinationError) { url in
            do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) } catch { createError = error }
        }
        if let error = coordinationError ?? createError { throw error }
        changed()
        return target
    }

    /// The open notes at `url` (a note) or inside it (a folder).
    func openDocuments(inside url: URL) -> [NoteDocument] {
        let top = Self.key(url)
        return openNotes.values.map(\.document).filter {
            let key = Self.key($0.url)
            return key == top || key.hasPrefix(top + "/")
        }
    }

    /// Where a folder (or note) goes: renamed in its place.
    private func renamedFolderURL(_ url: URL, to name: String) -> URL {
        let parent = url.deletingLastPathComponent()
        return parent.appendingPathComponent(Self.freeName(Self.sanitized(name, empty: "フォルダ"), in: parent, folder: true, excluding: url),
                                             isDirectory: true)
    }

    /// Where a note or folder goes when moved into `directory` (its name, a number after it when
    /// taken there). A folder never goes into itself or into a folder inside it.
    func movedURL(_ url: URL, into directory: URL) throws -> URL {
        if Self.key(url.deletingLastPathComponent()) == Self.key(directory) { return url }
        guard url.pathExtension == NoteFormat.fileExtension else {
            let key = Self.key(url), destination = Self.key(directory)
            guard destination != key, !destination.hasPrefix(key + "/") else {
                throw NoteFileError.io("フォルダを、そのフォルダ自身やその中のフォルダには移動できません")
            }
            return directory.appendingPathComponent(Self.freeName(url.lastPathComponent, in: directory, folder: true), isDirectory: true)
        }
        return uniqueURL(for: url.deletingPathExtension().lastPathComponent, in: directory)
    }

    /// Moves a note or folder (coordinated). A note given another name ("化学 2") keeps that name
    /// inside too when it is not open (an open one is told by `followMove`).
    func moveItem(_ url: URL, to target: URL) throws {
        guard Self.key(url) != Self.key(target) else { return }
        let isNote = url.pathExtension == NoteFormat.fileExtension
        let newName = target.deletingPathExtension().lastPathComponent
        if isNote, newName != url.deletingPathExtension().lastPathComponent, openDocument(at: url) == nil,
           var toc = try? NoteFileStore.readTOC(at: url) {
            toc.title = newName
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: url.appendingPathComponent(NoteFormat.tocFile))
        }
        var coordinationError: NSError?
        var moveError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: target, options: .forReplacing,
                               error: &coordinationError) { from, to in
            do {
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            } catch {
                moveError = error
            }
        }
        if let error = coordinationError ?? moveError { throw error }
    }

    /// The open notes that were at or inside `from` are at `to` now (later saves go there).
    func followMove(_ documents: [NoteDocument], from: URL, to: URL) {
        let old = Self.key(from)
        for document in documents {
            let key = Self.key(document.url)
            let rest = String(key.dropFirst(old.count))
            let moved = rest.isEmpty ? to : URL(fileURLWithPath: Self.key(to) + rest, isDirectory: true)
            document.moved(to: moved)
            if rest.isEmpty { document.setTitle(moved.deletingPathExtension().lastPathComponent) }
        }
    }

    /// Renames a folder in its place, now (tests and background work). Open notes in it follow.
    @discardableResult
    func renameFolder(_ url: URL, to name: String) throws -> URL {
        try relocateNow(url) { self.renamedFolderURL(url, to: name) }
    }

    /// Moves a note or folder into `folder`, now (tests and background work).
    @discardableResult
    func move(_ url: URL, into folder: String) throws -> URL {
        let directory = try existingDirectory(folder)
        return try relocateNow(url) { try self.movedURL(url, into: directory) }
    }

    private func relocateNow(_ url: URL, target: () throws -> URL) throws -> URL {
        let open = openDocuments(inside: url)
        if !open.isEmpty { NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil) }
        for document in open { try document.saveNow() }
        NoteDocument.saveQueue.sync {}
        let destination = try target()
        try moveItem(url, to: destination)
        followMove(open, from: url, to: destination)
        changed()
        return destination
    }

    /// Saves each open note at or inside `url`, then `then` (main thread).
    func saveOpen(inside url: URL, then: @escaping ([NoteDocument]) -> Void) {
        let open = openDocuments(inside: url)
        if !open.isEmpty { NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil) }
        func next(_ rest: ArraySlice<NoteDocument>) {
            guard let document = rest.first else { return then(open) }
            document.save { next(rest.dropFirst()) }
        }
        next(open[...])
    }

    /// Moves in the background after the open notes in it are saved; they follow it.
    private func relocate(_ url: URL, target: @escaping () throws -> URL, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        saveOpen(inside: url) { open in
            self.inBackground({ () throws -> URL in
                let destination = try target()
                try self.moveItem(url, to: destination)
                return destination
            }, done: { result in
                if case .success(let destination) = result {
                    self.followMove(open, from: url, to: destination)
                    if !open.isEmpty { open.forEach { $0.save() } }
                    self.changed()
                }
                done(result)
            })
        }
    }

    func createFolder(named name: String, in parent: String = "", done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.createFolder(named: name, in: parent) }, done: done)
    }

    func renameFolder(_ url: URL, to name: String, done: @escaping (Result<URL, Error>) -> Void) {
        relocate(url, target: { self.renamedFolderURL(url, to: name) }, done: done)
    }

    /// Moves a note or folder into `folder` (dragged onto it).
    func move(_ url: URL, into folder: String, done: @escaping (Result<URL, Error>) -> Void) {
        relocate(url, target: { try self.movedURL(url, into: self.existingDirectory(folder)) }, done: done)
    }

    /// Moves a folder, with everything in it, to "Recently Deleted" (the caller closes the tabs
    /// of the notes in it first), now.
    func deleteFolder(_ url: URL) throws {
        for document in openDocuments(inside: url) {
            try? document.saveNow()
            document.isDeleted = true
            document.stopPresenting()
            openNotes[document.id] = nil
        }
        NoteDocument.saveQueue.sync {}
        try moveToTrash(url, isFolder: true)
        changed()
    }

    func deleteFolder(_ url: URL, done: @escaping (Result<Void, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        saveOpen(inside: url) { open in
            for document in open {
                document.isDeleted = true
                document.stopPresenting()
                self.openNotes[document.id] = nil
            }
            self.inBackground({ try self.moveToTrash(url, isFolder: true) }, done: { result in
                self.changed()
                done(result)
            })
        }
    }

    // MARK: - Imports built in a hidden folder

    static let stagingPrefix = ".flownote-import-"

    /// A hidden folder in the library where a whole import is built before it shows: a crash
    /// leaves nothing half made in the list (`removeStaging` clears what is left at the next start).
    func makeStaging() throws -> URL {
        let name = "\(Self.stagingPrefix)\(UUID().uuidString)"
        stagingLock.lock()
        ownStaging.insert(name)
        stagingLock.unlock()
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Imports this library started: never cleared as left over (an import can start before the
    /// clearing at launch has run, e.g. a zip that opened the app).
    private var ownStaging = Set<String>()
    private let stagingLock = NSLock()

    /// Clears imports a crash left half made (not the ones `library` is making).
    private static func removeStaging(in root: URL, keeping library: NoteLibrary?) {
        let fm = FileManager.default
        var own = Set<String>()
        if let library {
            library.stagingLock.lock()
            own = library.ownStaging
            library.stagingLock.unlock()
        }
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(stagingPrefix) && !own.contains(name) {
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// Moves everything built in `staging` into `folder` (each under a free name there), then
    /// removes `staging`. On the save queue, so no save runs meanwhile (a background thread in
    /// the app; tests call it on the main thread).
    func adoptStaged(_ staging: URL, into folder: String) throws -> [URL] {
        var moved: [URL] = []
        var failure: Error?
        NoteDocument.saveQueue.sync {
            do {
                let directory = try existingDirectory(folder)
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).sorted()
                for name in names where !name.hasPrefix(".") {
                    let item = staging.appendingPathComponent(name)
                    let isNote = name.hasSuffix(".\(NoteFormat.fileExtension)")
                    let target = isNote ? uniqueURL(for: String(name.dropLast(NoteFormat.fileExtension.count + 1)), in: directory)
                        : directory.appendingPathComponent(Self.freeName(name, in: directory, folder: true), isDirectory: true)
                    try moveItem(item, to: target)
                    moved.append(target)
                }
            } catch {
                failure = error
            }
            try? FileManager.default.removeItem(at: staging)
        }
        DispatchQueue.main.async { self.changed() }
        if let failure { throw failure }
        return moved
    }

    /// Watches the folders too (the Files app changes what is in them). On the list queue.
    private func watchFolders(_ folders: [Folder]) {
        let wanted = Set(folders.prefix(256).map { Self.key($0.url) })
        for (key, source) in folderWatchers where !wanted.contains(key) {
            source.cancel()
            folderWatchers[key] = nil
        }
        for key in wanted where folderWatchers[key] == nil {
            let fd = Darwin.open(key, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in self?.changed() }
            source.setCancelHandler { Darwin.close(fd) }
            source.resume()
            folderWatchers[key] = source
        }
    }
}

extension TemplateLibrary {
    static var builtInPlain: NoteTemplate {
        NoteTemplate(id: builtIn[0].id, name: builtIn[0].name, paper: .plain, source: builtIn[0].id)
    }
}
