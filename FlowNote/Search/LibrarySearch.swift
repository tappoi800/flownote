import Foundation

/// The text of every note, ready for the home search: per note, the PDF text of its pages
/// (normalised as `SearchIndex.normalize`, each page's lines joined as the in-note search joins
/// them, pages kept apart), so one search over the whole library is a plain text match per note.
///
/// - Kept in memory and on this device (Library/Caches/LibraryText/<note id>.json, with the
///   note's modified date): a cache that can be deleted and is rebuilt; nothing is in a note.
/// - Built in the background (`update`, at utility priority) when the home search opens and
///   whenever the library changes after that: only notes whose modified date changed are read
///   again. A PDF without an index gets one then (the same extraction the in-note search uses).
/// - Nothing runs at launch, when a note opens, while writing or scrolling.
final class LibraryText {
    static let shared = LibraryText(folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LibraryText"))
    /// Posted (main queue) when more notes' text is ready: a search on screen runs again.
    static let updated = Notification.Name("FlowNoteLibraryTextUpdated")

    struct Item: Codable {
        var modified: Double
        var text: String
    }

    let folder: URL
    private let queue = DispatchQueue(label: "flownote.library-text", qos: .utility)
    private let lock = NSLock()
    private var texts: [UUID: (modified: Double, text: NSString)] = [:]
    /// The library is being followed (the home search was opened once).
    private(set) var following = false
    /// Seconds the last full `update` took (CI).
    private(set) var lastUpdateSeconds: Double = 0

    init(folder: URL) {
        self.folder = folder
    }

    /// Reads (or makes) the text of these notes in the background; others are forgotten. At once
    /// while the home search is on screen (or `done` is given, once all is read); else as one of
    /// `BackgroundWork`'s jobs. Asked again meanwhile: the notes given last.
    func update(_ entries: [NoteLibrary.Entry], done: (() -> Void)? = nil) {
        following = true
        lock.lock()
        unread = true
        lock.unlock()
        queue.async {
            self.rest = entries.filter { $0.id != nil && !$0.isShortcut }[...]
            self.lock.lock()
            self.unread = !self.rest.isEmpty
            self.lock.unlock()
            self.forget(others: self.rest)
            self.goOn { done != nil || self.isWaitedFor }
            if let done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// One note's text again (its handwriting was read): the other notes are not looked at.
    func refresh(_ entry: NoteLibrary.Entry) {
        guard let id = entry.id else { return }
        queue.async {
            guard self.read(entry, id) else { return }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.updated, object: self) }
        }
    }

    /// The home search is on screen: its text is made at once (else a job for when nothing is
    /// touched: taking the text out of thousands of PDFs takes a while).
    var isWaitedFor: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return waitedFor || askers > 0
        }
        set {
            lock.lock()
            let begins = newValue && !waitedFor
            waitedFor = newValue
            lock.unlock()
            if begins { queue.async { self.goOn { self.isWaitedFor } } }
        }
    }
    private var waitedFor = false
    /// Questions of 「AIに聞く」 under way: they wait for the text as the home search does.
    private var askers = 0
    /// Some notes' text is still to be read.
    private var unread = false

    /// A question begins (`on`) or ends.
    func asked(_ on: Bool) {
        lock.lock()
        askers = max(askers + (on ? 1 : -1), 0)
        lock.unlock()
        if on { queue.async { self.goOn { self.isWaitedFor } } }
    }

    /// Every note's text was read (as far as it can be) since `update`. Any thread.
    var isAllRead: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !unread
    }
    /// The notes still to be looked at (on `queue`).
    private var rest: ArraySlice<NoteLibrary.Entry> = []

    /// On `queue`: note after note while `mayGoOn`; what is left becomes a job.
    private func goOn(_ mayGoOn: () -> Bool) {
        defer {
            lock.lock()
            unread = !rest.isEmpty
            lock.unlock()
        }
        guard !rest.isEmpty else { return }
        let start = Date()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var added = 0
        while let entry = rest.first, mayGoOn() {
            rest = rest.dropFirst()
            guard let id = entry.id, read(entry, id) else { continue }
            added += 1
            if added % 20 == 0 { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.updated, object: self) } }
        }
        lastUpdateSeconds = Date().timeIntervalSince(start)
        let left = !rest.isEmpty
        DispatchQueue.main.async {
            if added > 0 { NotificationCenter.default.post(name: Self.updated, object: self) }
            if left { self.askForJob() }
        }
    }

    private func askForJob() {
        guard !BackgroundWork.shared.has(.searchText) else { return }
        BackgroundWork.shared.add(.searchText, .init(quiet: { 2 }, run: { [weak self] turn, done in
            guard let self else { return done(true) }
            self.queue.async {
                self.goOn { turn.mayGoOn || self.isWaitedFor }
                let ended = self.rest.isEmpty
                DispatchQueue.main.async { done(ended) }
            }
        }))
    }

    /// On `queue`: this note's text, if it changed since it was last read. False: nothing new.
    private func read(_ entry: NoteLibrary.Entry, _ id: UUID) -> Bool {
        // The note's own date, or its handwriting's when that was read later.
        let modified = max(entry.modified.timeIntervalSince1970, HandwritingIndex.shared.modified(id))
        lock.lock()
        let known = texts[id]?.modified
        lock.unlock()
        if known == modified { return false }
        return autoreleasepool {
            let file = folder.appendingPathComponent("\(id.uuidString).json")
            var item = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) }
            if item?.modified != modified {
                guard let toc = try? NoteFileStore.readTOC(at: entry.url) else { return false }
                item = Item(modified: modified, text: Self.text(of: toc, note: entry.url))
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if let item, let data = try? JSONEncoder().encode(item) { try? data.write(to: file, options: .atomic) }
            }
            guard let item else { return false }
            lock.lock()
            texts[id] = (item.modified, item.text as NSString)
            lock.unlock()
            return true
        }
    }

    /// On `queue`: the texts (and files) of notes not among these go.
    private func forget(others entries: ArraySlice<NoteLibrary.Entry>) {
        let wanted = Set(entries.compactMap(\.id))
        lock.lock()
        texts = texts.filter { wanted.contains($0.key) }
        lock.unlock()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".json") {
            guard let id = UUID(uuidString: String(name.dropLast(5))), !wanted.contains(id) else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// A note's text: each page's PDF lines (keys) joined, pages apart (a match never runs from
    /// one page into the next, as in the note's own search).
    static func text(of toc: NoteTOC, note url: URL) -> String {
        var files: [UUID: SearchIndex.File] = [:]
        let used = Set(toc.pages.compactMap { $0.background.kind == .pdf ? $0.background.attachment : nil })
        for attachment in toc.attachments where used.contains(attachment.id) {
            guard let sha = attachment.sha256 else { continue }
            let file = url.appendingPathComponent(attachment.file)
            files[attachment.id] = SearchIndexer.shared.index(sha256: sha) { try? Data(contentsOf: file) }
        }
        var pages: [String] = []
        let handwriting = HandwritingIndex.shared.file(toc.id)
        for page in toc.pages {
            if page.background.kind == .pdf, let attachment = page.background.attachment, let number = page.background.page,
               let file = files[attachment], number < file.pages.count {
                pages.append(file.pages[number].lines.map(\.key).joined())
            }
            if let lines = handwriting.pages[page.id.uuidString]?.lines, !lines.isEmpty {
                pages.append(lines.map(\.key).joined())
            }
        }
        return pages.joined(separator: "\u{1}")
    }

    /// The notes (of `ids`) whose text has `key` (normalised). Notes not read yet are left out.
    func notes(containing key: String, among ids: [UUID]) -> Set<UUID> {
        guard !key.isEmpty else { return [] }
        lock.lock()
        let snapshot = texts
        lock.unlock()
        var found = Set<UUID>()
        for id in ids {
            guard let text = snapshot[id]?.text else { continue }
            if text.range(of: key, options: .literal).location != NSNotFound { found.insert(id) }
        }
        return found
    }

    /// Which of the words a note's text has (`AINeedles`): in all, and side by side (a page's PDF
    /// and handwriting).
    typealias Masks = (all: UInt64, pairs: Set<UInt64>)

    /// The notes (of `ids`) whose text has some of the words, on all cores.
    func masks(_ needles: AINeedles, among ids: [UUID]) -> [UUID: Masks] {
        lock.lock()
        let snapshot = texts
        lock.unlock()
        let pieces = AINeedles.pieces(ids.count)
        let found = AINeedles.together(pieces.count) { piece -> [(UUID, Masks)] in
            ids[pieces[piece]].compactMap { id -> (UUID, Masks)? in
                guard let text = snapshot[id]?.text else { return nil }
                let masks = needles.masks(inParts: text as String)
                return masks.all == 0 ? nil : (id, masks)
            }
        }
        return Dictionary(found.joined(), uniquingKeysWith: { first, _ in first })
    }

    /// How many notes' text is ready.
    var readyCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return texts.count
    }
}

/// The home search: names of notes and folders, and the PDF text in notes.
enum LibrarySearch {
    struct Scope: Equatable {
        /// Only this folder and the folders in it (「このフォルダのみ」); nil: the whole library.
        var folder: String?
    }

    /// One result: a folder or a note (or shortcut), and whether its name matched (else the
    /// text inside: it opens with the search going on in it).
    struct Found: Equatable {
        var item: HomeItem
        var byName: Bool
    }

    /// The results for `query`, in order: name matches (folders, then notes), then notes whose
    /// text matches (not by name); each group by name. Not the trash (the library lists never
    /// have it). A shortcut and its note are one result: the note's, or — when only the folder
    /// is searched and only the shortcut is in it — the shortcut's.
    static func search(_ query: String, scope: Scope, entries: [NoteLibrary.Entry], shortcuts: [NoteLibrary.Entry],
                       folders: [NoteLibrary.Folder], text: LibraryText) -> [Found] {
        let key = SearchIndex.normalize(query)
        guard !key.isEmpty else { return [] }
        func inScope(_ path: String) -> Bool {
            guard let folder = scope.folder, !folder.isEmpty else { return true }
            return path == folder || path.hasPrefix(folder + "/")
        }
        func byName(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

        // The notes as they show: each note once (itself when it is in scope, else a shortcut to
        // it that is).
        var notes: [NoteLibrary.Entry] = entries.filter { inScope($0.folder) }
        var seen = Set(notes.compactMap(\.id))
        for shortcut in shortcuts.sorted(by: { byName($0.folder, $1.folder) }) where inScope(shortcut.folder) {
            guard let id = shortcut.id, !seen.contains(id) else { continue }
            seen.insert(id)
            notes.append(shortcut)
        }
        let matchingFolders = folders.filter { inScope($0.parent) && (scope.folder == nil || $0.path != scope.folder)
            && SearchIndex.normalize($0.name).contains(key) }
            .sorted { byName($0.name, $1.name) }
        var named: [NoteLibrary.Entry] = []
        var rest: [NoteLibrary.Entry] = []
        for note in notes {
            if SearchIndex.normalize(note.title).contains(key) { named.append(note) } else { rest.append(note) }
        }
        let inside = text.notes(containing: key, among: rest.compactMap(\.id))
        let byText = rest.filter { $0.id.map(inside.contains) ?? false }
        return matchingFolders.map { Found(item: .folder($0), byName: true) }
            + named.sorted { byName($0.title, $1.title) }.map { Found(item: .note($0), byName: true) }
            + byText.sorted { byName($0.title, $1.title) }.map { Found(item: .note($0), byName: false) }
    }
}
