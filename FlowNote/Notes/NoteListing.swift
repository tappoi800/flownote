import Foundation

/// The library as read once: its notes, folders and shortcuts, with where each is found (by id,
/// by place, by folder), so finding a note takes the same time with ten notes or ten thousand.
/// Made in the background; never changes.
final class NoteListing {
    static let empty = NoteListing(entries: [], folders: [], links: [])

    /// A shortcut's file: where it is and the note it names (there or not).
    struct Link: Equatable {
        var url: URL
        var key: String
        var folder: String
        var note: UUID
        static func == (a: Link, b: Link) -> Bool { a.key == b.key && a.note == b.note }
    }

    /// The newest first.
    let entries: [NoteLibrary.Entry]
    /// By path.
    let folders: [NoteLibrary.Folder]
    /// The shortcuts whose notes are there: each its note's entry placed in the shortcut's folder.
    let shortcuts: [NoteLibrary.Entry]
    let links: [Link]
    private let byID: [UUID: Int]
    private let byKey: [String: Int]
    private let folderByPath: [String: Int]
    private let notesIn: [String: [Int]]
    private let foldersIn: [String: [Int]]
    private let shortcutsIn: [String: [Int]]
    /// Every name's place among all names in the order lists show them (`localizedStandardCompare`,
    /// slow; equal names share a place): sorting a list by name then only compares numbers.
    private let places: [String: Int]

    init(entries: [NoteLibrary.Entry], folders: [NoteLibrary.Folder], links: [Link], after last: NoteListing? = nil,
         places known: [String: Int]? = nil) {
        let names = Set(entries.map(\.title)).union(folders.map(\.name))
        let places: [String: Int]
        if let known = known ?? last?.places, known.count < names.count * 2 + 200, names.allSatisfy({ known[$0] != nil }) {
            places = known  // (names no longer there do no harm to the order)
        } else {
            places = Self.places(names)
        }
        var entries = entries, folders = folders
        for i in entries.indices { entries[i].namePlace = places[entries[i].title] ?? -1 }
        for i in folders.indices { folders[i].namePlace = places[folders[i].name] ?? -1 }
        func newest(_ a: NoteLibrary.Entry, _ b: NoteLibrary.Entry) -> Bool {
            a.modified != b.modified ? a.modified > b.modified : (a.knownLinkKey ?? a.key) < (b.knownLinkKey ?? b.key)
        }
        entries.sort(by: newest)
        folders.sort { $0.path < $1.path }
        let byID = Dictionary(entries.indices.compactMap { i in entries[i].id.map { ($0, i) } }, uniquingKeysWith: { a, _ in a })
        let shortcuts = links.compactMap { link -> NoteLibrary.Entry? in
            guard let i = byID[link.note] else { return nil }
            var entry = entries[i]
            entry.folder = link.folder
            entry.link = link.url
            entry.knownLinkKey = link.key
            return entry
        }.sorted(by: newest)
        self.places = places
        self.entries = entries
        self.folders = folders
        self.shortcuts = shortcuts
        self.links = links.sorted { $0.key < $1.key }
        self.byID = byID
        byKey = Dictionary(entries.indices.map { (entries[$0].key, $0) }, uniquingKeysWith: { a, _ in a })
        folderByPath = Dictionary(folders.indices.map { (folders[$0].path, $0) }, uniquingKeysWith: { a, _ in a })
        notesIn = Dictionary(grouping: entries.indices, by: { entries[$0].folder })
        foldersIn = Dictionary(grouping: folders.indices, by: { folders[$0].parent })
        shortcutsIn = Dictionary(grouping: shortcuts.indices, by: { shortcuts[$0].folder })
    }

    /// The same with other covers (`NoteLibrary.key`: the cover's date): nothing else is worked
    /// out again.
    private init(_ old: NoteListing, covers: [String: Int64]) {
        var entries = old.entries, shortcuts = old.shortcuts
        for (key, stamp) in covers { if let i = old.byKey[key] { entries[i].cover = stamp } }
        for i in shortcuts.indices { if let stamp = covers[shortcuts[i].key] { shortcuts[i].cover = stamp } }
        self.entries = entries
        self.shortcuts = shortcuts
        folders = old.folders
        links = old.links
        byID = old.byID
        byKey = old.byKey
        folderByPath = old.folderByPath
        notesIn = old.notesIn
        foldersIn = old.foldersIn
        shortcutsIn = old.shortcutsIn
        places = old.places
    }

    func with(covers: [String: Int64]) -> NoteListing { covers.isEmpty ? self : NoteListing(self, covers: covers) }

    /// This listing with what a look found put in: the folders looked at as they are now, folders
    /// that are gone with everything in them, single notes. The rest stays as it is.
    func changed(by found: LibraryLooker.Found) -> NoteListing {
        guard !found.isEmpty else { return self }
        var gone = found.gone
        for (path, now) in found.folders {
            let there = Set(now.folders.map(\.path))
            for folder in folders(in: path) where !there.contains(folder.path) { gone.insert(folder.path) }
        }
        gone.subtract(found.folders.keys)
        func isGone(_ path: String) -> Bool {
            guard !gone.isEmpty, !path.isEmpty else { return false }
            if gone.contains(path) { return true }
            var rest = path[...]
            while let cut = rest.lastIndex(of: "/") {
                rest = rest[..<cut]
                if gone.contains(String(rest)) { return true }
            }
            return false
        }
        var entries = self.entries.filter { found.folders[$0.folder] == nil && !isGone($0.folder) && found.notes[$0.key] == nil }
        var folders = self.folders.filter { found.folders[$0.parent] == nil && found.folders[$0.path] == nil && !isGone($0.path) }
        var links = self.links.filter { found.folders[$0.folder] == nil && !isGone($0.folder) }
        var inFolders = Set<String>()
        for (path, now) in found.folders {
            for entry in now.notes where found.notes[entry.key] == nil { entries.append(entry) }
            links += now.links
            // Each folder once: from its own look (its dates are the newest), else its parent's.
            if let record = now.record, inFolders.insert(path).inserted { folders.append(record) }
        }
        for now in found.folders.values {
            for folder in now.folders where inFolders.insert(folder.path).inserted { folders.append(folder) }
        }
        entries += found.notes.values.compactMap { $0 }
        return NoteListing(entries: entries, folders: folders, links: links, after: self)
    }

    private static func places(_ names: Set<String>) -> [String: Int] {
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var places: [String: Int] = [:]
        places.reserveCapacity(sorted.count)
        var place = 0
        for (i, name) in sorted.enumerated() {
            if i > 0, sorted[i - 1].localizedStandardCompare(name) != .orderedSame { place += 1 }
            places[name] = place
        }
        return places
    }

    func entry(_ id: UUID) -> NoteLibrary.Entry? { byID[id].map { entries[$0] } }
    /// The note at a place (`NoteLibrary.key`).
    func entry(at key: String) -> NoteLibrary.Entry? { byKey[key].map { entries[$0] } }
    func folder(_ path: String) -> NoteLibrary.Folder? { folderByPath[path].map { folders[$0] } }

    /// What is directly in a folder ("" the top).
    func notes(in folder: String) -> [NoteLibrary.Entry] { (notesIn[folder] ?? []).map { entries[$0] } }
    func folders(in folder: String) -> [NoteLibrary.Folder] { (foldersIn[folder] ?? []).map { folders[$0] } }
    func shortcuts(in folder: String) -> [NoteLibrary.Entry] { (shortcutsIn[folder] ?? []).map { shortcuts[$0] } }

    /// Nothing a list shows is different.
    func shows(sameAs other: NoteListing) -> Bool {
        self === other || entries == other.entries && folders == other.folders && links == other.links && shortcuts == other.shortcuts
    }
}

/// The listing kept between runs (Library/Caches): a cache, by places in the library (the app's
/// own folder has another path after an update). Anything wrong with it: read as none.
extension NoteListing {
    private static let form = 1

    private struct Kept: Codable {
        struct Note: Codable {
            var place: String
            var id: UUID?
            var created: Date
            var modified: Date
            var pages: Int
            var cover: Int64?
        }
        struct Folder: Codable {
            var place: String
            var created: Date
            var modified: Date
        }
        struct Shortcut: Codable {
            var place: String
            var note: UUID
        }
        var form: Int
        var notes: [Note]
        var folders: [Folder]
        var shortcuts: [Shortcut]
        /// The names in order and their places (`places`): not sorted again at the next start.
        /// (Not in what builds before 108 kept.)
        var names: [String]?
        var namePlaces: [Int]?
    }

    /// Off the main thread.
    func keep(in file: URL, root: URL) {
        let top = NoteLibrary.key(root) + "/"
        func place(_ key: String) -> String? { key.hasPrefix(top) ? String(key.dropFirst(top.count)) : nil }
        let kept = Kept(form: Self.form, notes: entries.compactMap { entry in
            place(entry.key).map { Kept.Note(place: $0, id: entry.id, created: entry.created, modified: entry.modified, pages: entry.pageCount, cover: entry.cover) }
        }, folders: folders.map { Kept.Folder(place: $0.path, created: $0.created, modified: $0.modified) }, shortcuts: links.compactMap { link in
            place(link.key).map { Kept.Shortcut(place: $0, note: link.note) }
        }, names: Array(places.keys), namePlaces: Array(places.values))
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: file, options: .atomic) }
    }

    /// nil: nothing usable is kept. Off the main thread.
    convenience init?(kept file: URL, root: URL) {
        struct Head: Decodable { var form: Int }
        guard let data = try? Data(contentsOf: file), (try? JSONDecoder().decode(Head.self, from: data))?.form == Self.form,
              let kept = try? JSONDecoder().decode(Kept.self, from: data) else { return nil }
        let top = NoteLibrary.key(root)
        func parts(_ place: String) -> (folder: String, name: String) {
            guard let cut = place.lastIndex(of: "/") else { return ("", place) }
            return (String(place[..<cut]), String(place[place.index(after: cut)...]))
        }
        let ending = ".\(NoteFormat.fileExtension)"
        let entries = kept.notes.compactMap { note -> NoteLibrary.Entry? in
            let (folder, name) = parts(note.place)
            guard name.hasSuffix(ending) else { return nil }
            var entry = NoteLibrary.Entry(url: root.appendingPathComponent(note.place, isDirectory: true), id: note.id,
                                          title: String(name.dropLast(ending.count)), created: note.created, modified: note.modified,
                                          pageCount: note.pages, cover: note.cover, folder: folder)
            entry.knownKey = top + "/" + note.place
            return entry
        }
        let folders = kept.folders.map { folder -> NoteLibrary.Folder in
            let (parent, name) = parts(folder.place)
            return NoteLibrary.Folder(url: root.appendingPathComponent(folder.place, isDirectory: true), path: folder.place, name: name,
                                      parent: parent, created: folder.created, modified: folder.modified, knownKey: top + "/" + folder.place)
        }
        let links = kept.shortcuts.map { shortcut in
            Link(url: root.appendingPathComponent(shortcut.place, isDirectory: false), key: top + "/" + shortcut.place,
                 folder: parts(shortcut.place).folder, note: shortcut.note)
        }
        var places: [String: Int]?
        if let names = kept.names, let numbers = kept.namePlaces, names.count == numbers.count {
            places = Dictionary(zip(names, numbers), uniquingKeysWith: { a, _ in a })
        }
        self.init(entries: entries, folders: folders, links: links, places: places)
    }
}

/// What the lists need from each note's table of contents, kept by file (its number, size and
/// date on storage): only a table of contents that changed is read again; a note renamed or moved
/// keeps its file. Kept in Library/Caches too, so the next start reads only what changed; it can
/// be deleted (everything is read once more). Any thread.
final class NoteSummaries {
    static let shared = NoteSummaries(file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LibraryList.json"))

    struct Summary: Codable, Equatable {
        var size: Int64
        /// Nanoseconds since 1970.
        var written: Int64
        var id: UUID
        var created: Date
        var modified: Date
        var pages: Int
    }

    private let file: URL?
    private let lock = NSLock()
    private var kept: [String: Summary] = [:]
    private var used = Set<String>()
    private var loaded = false
    private var saveAsked = false
    private var read = 0
    private let io = DispatchQueue(label: "flownote.library-summaries", qos: .utility)

    init(file: URL?) { self.file = file }

    /// Tables of contents read since the start (tests, CI).
    var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return read
    }

    /// The file's number, size and date (nil: not there).
    static func stamp(_ url: URL) -> (number: String, size: Int64, written: Int64)? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return (String(info.st_ino), Int64(info.st_size), Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec))
    }

    /// nil when the table of contents cannot be read (or is not on this device).
    func summary(of package: URL) -> Summary? {
        let url = package.appendingPathComponent(NoteFormat.tocFile, isDirectory: false)
        // Looked at before reading: a file replaced in between is read again next time.
        guard let stamp = Self.stamp(url) else { return nil }
        lock.lock()
        loadIfNeeded()
        let known = kept[stamp.number]
        used.insert(stamp.number)
        lock.unlock()
        if let known, known.size == stamp.size, known.written == stamp.written { return known }
        guard let toc = autoreleasepool(invoking: { try? NoteFileStore.readTOC(at: package) }) else { return nil }
        let made = Summary(size: stamp.size, written: stamp.written, id: toc.id, created: toc.created, modified: toc.modified, pages: toc.pages.count)
        lock.lock()
        kept[stamp.number] = made
        read += 1
        saveSoon()
        lock.unlock()
        return made
    }

    /// With the lock held (never on the main thread).
    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([String: Summary].self, from: data) else { return }
        kept = saved
    }

    private func saveSoon() {
        guard file != nil, !saveAsked else { return }
        saveAsked = true
        io.asyncAfter(deadline: .now() + 3) { self.save() }
    }

    private func save() {
        lock.lock()
        saveAsked = false
        // Files not seen in this run (notes deleted long ago) go once there are many.
        if kept.count > used.count * 2 + 500 { kept = kept.filter { used.contains($0.key) } }
        let now = kept
        lock.unlock()
        if let file, let data = try? JSONEncoder().encode(now) { try? data.write(to: file, options: .atomic) }
    }
}

/// How one list becomes another with few changes: the rows to take out and the rows to put in
/// (a row that moved is both).
enum ListChanges {
    /// nil: too different (or too many) — show the list anew.
    static func between(_ old: [String], _ new: [String], limit: Int = 60) -> (out: [Int], into: [Int])? {
        let oldSet = Set(old), newSet = Set(new)
        guard oldSet.count == old.count, newSet.count == new.count else { return nil }
        // The rows that moved: found walking both lists side by side.
        var moved = Set<String>()
        let a = old.filter(newSet.contains), b = new.filter(oldSet.contains)
        guard old.count - a.count + new.count - b.count <= limit else { return nil }
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { i += 1; j += 1; continue }
            if moved.contains(a[i]) { i += 1; continue }
            if moved.contains(b[j]) { j += 1; continue }
            if i + 1 < a.count, a[i + 1] == b[j] { moved.insert(a[i]) } else { moved.insert(b[j]) }
            guard moved.count <= limit else { return nil }
        }
        let out = old.indices.filter { !newSet.contains(old[$0]) || moved.contains(old[$0]) }
        let into = new.indices.filter { !oldSet.contains(new[$0]) || moved.contains(new[$0]) }
        return out.count + into.count <= limit * 2 ? (out, into) : nil
    }
}

/// The newest `limit` values used; older ones are let go. Not for use from several threads at once.
struct RecentCache<Key: Hashable, Value> {
    let limit: Int
    private var values: [Key: (value: Value, used: Int)] = [:]
    private var clock = 0

    init(limit: Int) { self.limit = limit }

    var count: Int { values.count }

    subscript(key: Key) -> Value? {
        mutating get {
            guard let found = values[key] else { return nil }
            clock += 1
            values[key]?.used = clock
            return found.value
        }
        set {
            clock += 1
            values[key] = newValue.map { ($0, clock) }
            while values.count > limit, let oldest = values.min(by: { $0.value.used < $1.value.used })?.key { values[oldest] = nil }
        }
    }

    mutating func removeAll() { values = [:] }
}
