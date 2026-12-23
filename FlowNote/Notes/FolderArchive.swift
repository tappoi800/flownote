import Foundation

/// Zips of folders and notes: what FlowNote writes when folders or several items are exported
/// (and reads back), and Goodnotes' folder export.
///
/// - The folders are the paths in the zip ("化学/有機/1.合成.goodnotes"); notes not in a folder
///   are at the top.
/// - Empty folders are only in a list at the top: FlowNote's own `FlowNote-folders.json`
///   ({"format": "flownote-folders", "version": 1, "folders": ["化学", "化学/有機"]}), or
///   Goodnotes' `.goodnotesmeta` ({"compatibilityVersion": 1, "items": [{"path": "化学/無機化学",
///   "color": …, "symbol": …}]}), which is only read.
/// - Names are compared and made in NFC: Goodnotes writes the zip's file names decomposed (NFD)
///   when they have dakuten, and the paths in its list composed.
enum FolderArchive {
    static let listFile = "FlowNote-folders.json"
    static let goodnotesList = ".goodnotesmeta"

    enum Kind: Equatable {
        case goodnotes, flownote, pdf
    }

    struct Note {
        /// The folder it is in ("" at the top), cleaned and NFC.
        let folder: String
        /// Its name, without the extension.
        let name: String
        let kind: Kind
        let item: Zip.Item
    }

    /// What a zip holds: every folder (parents before what is in them) and every note.
    struct Plan {
        var folders: [String]
        var notes: [Note]
        /// Files left out because FlowNote cannot read their kind (not counting hidden files and
        /// the folder lists).
        var unsupported = 0
    }

    /// A folder path as made in the library: each name NFC and usable as a file name.
    static func clean(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.split(separator: "/").map {
            NoteLibrary.sanitized(String($0), empty: "フォルダ")
        }.joined(separator: "/")
    }

    static func plan(_ data: Data) throws -> Plan {
        try plan(.data(data))
    }

    static func plan(_ source: ZipSource) throws -> Plan {
        let items = try source.index()
        var folders = Set<String>()
        var notes: [Note] = []
        var unsupported = 0
        func addFolder(_ path: String) {
            var parts: [String] = []
            for part in clean(path).split(separator: "/") {
                parts.append(String(part))
                folders.insert(parts.joined(separator: "/"))
            }
        }
        for item in items {
            let path = item.name.precomposedStringWithCanonicalMapping
            var parts = path.split(separator: "/").map(String.init)
            guard let last = parts.last, parts.first != "__MACOSX" else { continue }
            if item.isDirectory {
                if !parts.contains(where: { $0.hasPrefix(".") }) { addFolder(path) }
                continue
            }
            if parts.count == 1, last == goodnotesList || last == listFile {
                for listed in (try? listedFolders(source.content(item))) ?? [] { addFolder(listed) }
                continue
            }
            guard !parts.contains(where: { $0.hasPrefix(".") }) else { continue }
            let kind: Kind
            let lowered = last.lowercased()
            if lowered.hasSuffix(".goodnotes") {
                kind = .goodnotes
            } else if lowered.hasSuffix(".\(NoteFormat.archiveExtension)") {
                kind = .flownote
            } else if lowered.hasSuffix(".pdf") {
                kind = .pdf
            } else {
                unsupported += 1
                continue
            }
            parts.removeLast()
            let folder = parts.joined(separator: "/")
            if !folder.isEmpty { addFolder(folder) }
            let name = (last as NSString).deletingPathExtension
            notes.append(Note(folder: clean(folder), name: NoteLibrary.sanitized(name), kind: kind, item: item))
        }
        let ordered = folders.sorted { a, b in
            let da = a.split(separator: "/").count, db = b.split(separator: "/").count
            return da != db ? da < db : a < b
        }
        return Plan(folders: ordered, notes: notes, unsupported: unsupported)
    }

    /// The folder paths in a list file (FlowNote's or Goodnotes').
    static func listedFolders(_ data: Data) throws -> [String] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        if let folders = object["folders"] as? [String] { return folders }
        let items = object["items"] as? [[String: Any]] ?? []
        return items.compactMap { $0["path"] as? String }
    }

    /// FlowNote's list of `folders`.
    static func listData(_ folders: [String]) -> Data {
        let object: [String: Any] = ["format": "flownote-folders", "version": 1, "folders": folders]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// The zip of the files made for the notes (each at its path) and the folders' list, written
    /// into `target` a file at a time. `removing`: each file is deleted once it is in the zip.
    /// `step` gets how much is in (0...1), and throws to stop.
    static func zip(_ files: [(path: String, url: URL)], folders: [String], to target: URL, removing: Bool = false,
                    limits: Zip.Limits = Zip.Limits(), step: @escaping (Double) throws -> Void = { _ in }) throws {
        let total = files.reduce(0) { $0 + ((try? $1.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        var taken = 0
        let zip = try ZipWriter(target, limits: limits) { count in
            taken += count
            try step(min(Double(taken) / Double(max(total, 1)), 1))
        }
        try zip.add(listData(folders), path: listFile)
        for file in files {
            try zip.add(contentsOf: file.url, path: file.path, compress: !packed.contains(file.url.pathExtension.lowercased()))
            if removing { try? FileManager.default.removeItem(at: file.url) }
        }
        try zip.finish()
    }

    /// Files that are compressed already: stored as they are.
    private static let packed: Set<String> = [NoteFormat.archiveExtension, "zip", "jpg"]
}

// MARK: - Exporting from the home screen

extension FolderArchive {
    /// One note to export, and the folder of the zip it goes in ("" the top).
    struct Job {
        let entry: NoteLibrary.Entry
        let directory: String
    }

    /// What exporting the chosen items makes: the notes (each in its folder of the zip), every
    /// folder (empty ones too), and the zip's name (the folder's, when one folder alone is
    /// exported; else "書類"). Folders keep their nesting from the chosen folder down; chosen
    /// notes are at the top.
    struct Layout {
        var jobs: [Job]
        var folders: [String]
        var name: String
    }

    static func layout(notes: [NoteLibrary.Entry], folders: [NoteLibrary.Folder],
                       allNotes: [NoteLibrary.Entry], allFolders: [NoteLibrary.Folder]) -> Layout {
        var jobs = notes.map { Job(entry: $0, directory: "") }
        var listed: [String] = []
        for folder in folders {
            let base = folder.parent
            func relative(_ path: String) -> String { base.isEmpty ? path : String(path.dropFirst(base.count + 1)) }
            func inside(_ path: String) -> Bool { path == folder.path || path.hasPrefix(folder.path + "/") }
            listed.append(relative(folder.path))
            for other in allFolders where other.path.hasPrefix(folder.path + "/") { listed.append(relative(other.path)) }
            for entry in allNotes where inside(entry.folder) { jobs.append(Job(entry: entry, directory: relative(entry.folder))) }
        }
        let name = folders.count == 1 && notes.isEmpty ? folders[0].name : "書類"
        return Layout(jobs: jobs, folders: listed, name: name)
    }

    /// Where the files made for one note go: one file beside the others; several (images) in a
    /// folder of the note's name. Names already used in the zip get a number.
    static func paths(for files: [URL], title: String, directory: String, used: inout Set<String>) -> [(path: String, url: URL)] {
        func free(_ path: String) -> String {
            var candidate = path
            var n = 2
            let ext = (path as NSString).pathExtension, stem = (path as NSString).deletingPathExtension
            while used.contains(candidate.lowercased()) {
                candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
                n += 1
            }
            used.insert(candidate.lowercased())
            return candidate
        }
        let prefix = directory.isEmpty ? "" : directory + "/"
        if files.count == 1 { return [(free(prefix + files[0].lastPathComponent), files[0])] }
        let folder = free(prefix + NoteLibrary.sanitized(title))
        return files.map { ("\(folder)/\($0.lastPathComponent)", $0) }
    }
}
