import Foundation

/// Looking at a part of the library's files: single folders and single notes, never more than
/// asked for. A note's table of contents is read only when its file changed (`NoteSummaries`).
/// Any thread but the main one (tests: that too).
struct LibraryLooker {
    let root: URL
    /// The tables of contents of the open notes, by `NoteLibrary.key`.
    let open: [String: NoteTOC]
    /// Whether the covers' files are looked at too.
    var covers = true

    /// What is directly in one folder.
    struct FolderLook {
        /// The folder itself (nil: the top).
        var record: NoteLibrary.Folder?
        var notes: [NoteLibrary.Entry] = []
        var folders: [NoteLibrary.Folder] = []
        var links: [NoteListing.Link] = []
    }

    /// One folder read a name at a time, so it can be left off anywhere and gone on with.
    final class Reader {
        let path: String
        private let looker: LibraryLooker
        private let directory: URL
        private let names: [String]
        private var next = 0
        private(set) var look = FolderLook()

        /// nil: the folder is not there.
        init?(_ path: String, _ looker: LibraryLooker) {
            self.path = path
            self.looker = looker
            directory = path.isEmpty ? looker.root : looker.root.appendingPathComponent(path, isDirectory: true)
            guard let found = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
            names = Set(found.map(NoteFormat.realName)).sorted()
            if !path.isEmpty { look.record = LibraryLooker.folder(directory, path: path) }
        }

        /// Goes on until the end (true) or `mayGoOn` says no.
        func read(_ mayGoOn: () -> Bool = { true }) -> Bool {
            while next < names.count {
                guard mayGoOn() else { return false }
                let name = names[next], url = directory.appendingPathComponent(name)
                next += 1
                if name.hasSuffix(".\(NoteFormat.fileExtension)") {
                    if let entry = looker.note(url, folder: path) { look.notes.append(entry) }
                } else if name.hasSuffix(".\(NoteShortcut.fileExtension)") {
                    if let note = NoteShortcut.read(url) { look.links.append(NoteListing.Link(url: url, key: NoteLibrary.key(url), folder: path, note: note)) }
                } else if NoteLibrary.isFolderName(name, atTop: path.isEmpty), path.filter({ $0 == "/" }).count < 31 {
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                    look.folders.append(LibraryLooker.folder(url, path: path.isEmpty ? name : "\(path)/\(name)"))
                }
            }
            return true
        }
    }

    static func folder(_ url: URL, path: String) -> NoteLibrary.Folder {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let cut = path.lastIndex(of: "/")
        return NoteLibrary.Folder(url: url, path: path, name: cut.map { String(path[path.index(after: $0)...]) } ?? path,
                                  parent: cut.map { String(path[..<$0]) } ?? "",
                                  created: values?.creationDate ?? .distantPast, modified: values?.contentModificationDate ?? .distantPast,
                                  knownKey: NoteLibrary.key(url))
    }

    /// One note (nil: not there). A note whose files are only in the cloud is listed too (from its
    /// name; its table of contents is not read here, which would wait for it), and asked to come
    /// to this device.
    func note(_ url: URL, folder: String) -> NoteLibrary.Entry? {
        let title = url.deletingPathExtension().lastPathComponent, key = NoteLibrary.key(url)
        var entry: NoteLibrary.Entry
        if let toc = open[key], NoteFileStore.exists(url) {
            entry = .init(url: url, id: toc.id, title: title, created: toc.created, modified: toc.modified,
                          pageCount: toc.pages.count, folder: folder)
        } else if let known = NoteSummaries.shared.summary(of: url) {
            entry = .init(url: url, id: known.id, title: title, created: known.created, modified: known.modified,
                          pageCount: known.pages, folder: folder)
        } else {
            guard NoteFileStore.exists(url) else { return nil }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            entry = .init(url: url, id: nil, title: title, modified: .distantPast, pageCount: 0, folder: folder)
        }
        entry.knownKey = key
        if covers, entry.id != nil { entry.cover = NoteSummaries.stamp(entry.thumbnailURL)?.written }
        return entry
    }

    /// What a look came to: folders as they are now, notes one by one, folders that are gone.
    struct Found {
        var folders: [String: FolderLook] = [:]
        /// By `NoteLibrary.key` (nil: not there).
        var notes: [String: NoteLibrary.Entry?] = [:]
        var gone = Set<String>()

        var isEmpty: Bool { folders.isEmpty && notes.isEmpty && gone.isEmpty }
    }

    /// A folder, and everything in those of its folders `known` does not know yet. `entering`: a
    /// folder is about to be read.
    func look(in path: String, into found: inout Found, entering: (String) -> Void = { _ in }, known: (String) -> Bool) {
        entering(path)
        guard let reader = Reader(path, self), reader.read() else {
            found.gone.insert(path)
            return
        }
        found.folders[path] = reader.look
        for folder in reader.look.folders where !known(folder.path) && found.folders[folder.path] == nil {
            look(in: folder.path, into: &found, entering: entering, known: known)
        }
    }
}

/// The whole library looked over once, a note at a time: it can be left off anywhere (a touch) and
/// goes on from there. What it finds is put in at the end, all together (a note moved from one
/// folder to another is never missing in between). On the library's queue.
final class LibraryCheck {
    private var waiting = [""]
    private var reader: LibraryLooker.Reader?
    private(set) var found = LibraryLooker.Found()
    /// Notes and folders looked at so far (tests, the launch's record).
    private(set) var steps = 0

    /// Goes on; true once everything was looked at. `entering`: a folder is about to be read.
    func go(_ looker: LibraryLooker, entering: (String) -> Void, _ mayGoOn: () -> Bool) -> Bool {
        while true {
            if reader == nil {
                guard let path = waiting.popLast() else { return true }
                entering(path)
                reader = LibraryLooker.Reader(path, looker)
                if reader == nil { found.gone.insert(path) }
            }
            guard let reader else { continue }
            guard reader.read({ steps += 1; return mayGoOn() }) else { return false }
            found.folders[reader.path] = reader.look
            waiting += reader.look.folders.map(\.path).filter { found.folders[$0] == nil }
            self.reader = nil
        }
    }

    /// A look by itself found this meanwhile: what the check found of the same folders is old, and
    /// folders that are not there any more go with everything in them.
    func putIn(_ look: LibraryLooker.Found) {
        func isGone(_ path: String) -> Bool {
            if look.gone.contains(where: { !$0.isEmpty && (path == $0 || path.hasPrefix($0 + "/")) }) { return true }
            for (above, now) in look.folders where !path.isEmpty && path != above && (above.isEmpty || path.hasPrefix(above + "/")) {
                // Its folder directly in the one looked at.
                let rest = path.dropFirst(above.isEmpty ? 0 : above.count + 1)
                let child = (above.isEmpty ? "" : above + "/") + (rest.firstIndex(of: "/").map { rest[..<$0] } ?? rest)
                if !now.folders.contains(where: { $0.path == child }) { return true }
            }
            return false
        }
        for path in Array(found.folders.keys) where isGone(path) { found.folders[path] = nil }
        waiting.removeAll(where: isGone)
        if let path = reader?.path, isGone(path) { reader = nil }
        forget(Set(look.folders.keys), whole: true)
    }

    /// These folders were looked at by themselves meanwhile (`whole`), or notes in them: what was
    /// found here is old. Looked at again when only a part of them was.
    func forget(_ folders: Set<String>, whole: Bool) {
        for path in folders {
            guard found.folders[path] != nil || reader?.path == path else { continue }
            found.folders[path] = nil
            if reader?.path == path { reader = nil }
            // (Its folders still have to be gone through; reading it again finds them.)
            if !whole || reader == nil, !waiting.contains(path) { waiting.append(path) }
        }
    }
}
