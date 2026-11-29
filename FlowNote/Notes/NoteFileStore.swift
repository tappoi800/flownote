import Foundation

/// Reads and writes note packages. Every write goes to a temporary file in the same directory,
/// is flushed to storage, and then renamed over the target (an atomic replace), so a file is
/// always either the old or the new version, never half written. See `NoteFormat` for why a
/// whole save is atomic too.
///
/// Writes go through `NSFileCoordinator`, so iCloud Drive can be added later without changing
/// callers.
enum NoteFileStore {
    /// Tests only: the next save throws after this many files were written (a crash mid-save).
    static var faultAfterWrites: Int?

    struct Snapshot {
        /// The table of contents to commit (ink file names already set for the new revisions).
        var toc: NoteTOC
        /// New page ink files to write first: relative path and strokes.
        var pages: [(file: String, strokes: [PageStroke])]
        /// New attachments (relative path and contents), written before the table of contents.
        var attachments: [(file: String, data: Data)] = []
        /// Optional new cover image (PNG), or how to draw it (run with the save, off the main thread).
        var thumbnail: Data?
        var makeThumbnail: (() -> Data?)? = nil
    }

    // MARK: - Reading

    /// Plain read (listing the library): every write replaces its file atomically, so a read never
    /// sees a half-written file.
    static func readTOC(at package: URL) throws -> NoteTOC {
        try NoteTOC.decode(Data(contentsOf: package.appendingPathComponent(NoteFormat.tocFile)))
    }

    /// Opening a note: one coordinated read of the whole package (so iCloud, later, can finish
    /// bringing the note in first). Pages are then read as needed without coordinating each one.
    static func readTOCForOpening(at package: URL) throws -> NoteTOC {
        var result: Result<NoteTOC, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: package, options: [], error: &coordinationError) { url in
            result = Result { try readTOC(at: url) }
        }
        if let coordinationError { throw coordinationError }
        return try result!.get()
    }

    static func readInk(at package: URL, file: String) throws -> [PageStroke] {
        let data = try Data(contentsOf: package.appendingPathComponent(file))
        let ink = try JSONDecoder().decode(PageInkFile.self, from: data)
        guard ink.formatVersion <= NoteFormat.currentVersion else {
            throw NoteFileError.unsupportedVersion(ink.formatVersion)
        }
        return ink.strokes
    }

    // MARK: - Writing

    /// Writes a new note package (used when a note is created or imported).
    static func create(at package: URL, toc: NoteTOC, attachments: [(file: String, data: Data)]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: package.appendingPathComponent(NoteFormat.pagesDirectory), withIntermediateDirectories: true)
        try fm.createDirectory(at: package.appendingPathComponent(NoteFormat.attachmentsDirectory), withIntermediateDirectories: true)
        for attachment in attachments {
            try atomicWrite(attachment.data, to: package.appendingPathComponent(attachment.file))
        }
        try atomicWrite(NoteFormat.encoder().encode(toc), to: package.appendingPathComponent(NoteFormat.tocFile))
    }

    /// Commits a save: new page files, then the table of contents (the commit point), then the
    /// cover; finally removes files no longer referred to.
    static func write(_ snapshot: Snapshot, to package: URL, presenter: NSFilePresenter? = nil) throws {
        var writes = 0
        func step() throws {
            writes += 1
            if let limit = faultAfterWrites, writes > limit {
                faultAfterWrites = nil
                throw NoteFileError.injectedFault
            }
        }
        try coordinatedWrite(package, presenter: presenter) { url in
            for directory in [NoteFormat.pagesDirectory, NoteFormat.attachmentsDirectory] {
                try FileManager.default.createDirectory(at: url.appendingPathComponent(directory), withIntermediateDirectories: true)
            }
            for attachment in snapshot.attachments {
                try step()
                try atomicWrite(attachment.data, to: url.appendingPathComponent(attachment.file))
            }
            for page in snapshot.pages {
                try step()
                let data = try NoteFormat.encoder().encode(PageInkFile(strokes: page.strokes))
                try atomicWrite(data, to: url.appendingPathComponent(page.file))
            }
            try step()
            try atomicWrite(NoteFormat.encoder().encode(snapshot.toc), to: url.appendingPathComponent(NoteFormat.tocFile))
            if let thumbnail = snapshot.thumbnail ?? snapshot.makeThumbnail?() {
                try? atomicWrite(thumbnail, to: url.appendingPathComponent(NoteFormat.thumbnailFile))
            }
            removeUnreferencedFiles(in: url, toc: snapshot.toc)
        }
    }

    // MARK: - Unused PDFs (kept 7 days)

    static let unusedDirectory = "unused"
    private struct UnusedEntry: Codable { var id: UUID; var file: String; var sha256: String; var moved: Date }

    private static func unusedIndex(_ package: URL) -> [UnusedEntry] {
        (try? Data(contentsOf: package.appendingPathComponent("\(unusedDirectory)/index.json")))
            .flatMap { try? JSONDecoder().decode([UnusedEntry].self, from: $0) } ?? []
    }

    private static func storeUnusedIndex(_ entries: [UnusedEntry], in package: URL) {
        if let data = try? JSONEncoder().encode(entries) {
            try? atomicWrite(data, to: package.appendingPathComponent("\(unusedDirectory)/index.json"))
        }
    }

    /// A PDF no page uses any more is moved to `unused/` (not deleted) and kept 7 days.
    private static func setAside(_ name: String, in package: URL) {
        let fm = FileManager.default
        let source = package.appendingPathComponent("\(NoteFormat.attachmentsDirectory)/\(name)")
        let folder = package.appendingPathComponent(unusedDirectory)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: source),
              let id = UUID(uuidString: (name as NSString).deletingPathExtension) else {
            try? fm.removeItem(at: source)
            return
        }
        do {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
            try fm.moveItem(at: source, to: folder.appendingPathComponent(name))
            var index = unusedIndex(package).filter { $0.id != id }
            index.append(UnusedEntry(id: id, file: name, sha256: NoteDocument.sha256(data), moved: Date()))
            storeUnusedIndex(index, in: package)
        } catch {
            try? fm.removeItem(at: source)
        }
    }

    /// Takes a set-aside PDF back into `attachments/` when the same PDF is attached again.
    static func restoreUnused(sha256: String, in package: URL) -> NoteAttachment? {
        var index = unusedIndex(package)
        guard let i = index.firstIndex(where: { $0.sha256 == sha256 }) else { return nil }
        let entry = index.remove(at: i)
        let fm = FileManager.default
        let target = package.appendingPathComponent("\(NoteFormat.attachmentsDirectory)/\(entry.file)")
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? fm.moveItem(at: package.appendingPathComponent("\(unusedDirectory)/\(entry.file)"), to: target)) != nil else {
            return nil
        }
        storeUnusedIndex(index, in: package)
        return NoteAttachment(id: entry.id, file: "\(NoteFormat.attachmentsDirectory)/\(entry.file)", sha256: entry.sha256)
    }

    /// Attachments the table of contents refers to that are not in `attachments/` but were set
    /// aside are moved back (for example a table of contents that arrives later from another
    /// device, via sync, and still uses a PDF this device had set aside). Returns how many.
    @discardableResult
    static func restoreReferenced(in package: URL, toc: NoteTOC) -> Int {
        let fm = FileManager.default
        var index = unusedIndex(package)
        guard !index.isEmpty else { return 0 }
        var restored = 0
        for attachment in toc.attachments {
            let target = package.appendingPathComponent(attachment.file)
            guard !fm.fileExists(atPath: target.path) else { continue }
            let name = (attachment.file as NSString).lastPathComponent
            guard let i = index.firstIndex(where: { $0.id == attachment.id || $0.file == name }) else { continue }
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.moveItem(at: package.appendingPathComponent("\(unusedDirectory)/\(index[i].file)"), to: target)) != nil {
                index.remove(at: i)
                restored += 1
            }
        }
        if restored > 0 { storeUnusedIndex(index, in: package) }
        return restored
    }

    /// Deletes set-aside PDFs older than `age` seconds.
    static func purgeUnused(in package: URL, olderThan age: TimeInterval, now: Date = Date()) {
        let index = unusedIndex(package)
        guard !index.isEmpty else { return }
        var kept: [UnusedEntry] = []
        for entry in index {
            if now.timeIntervalSince(entry.moved) > age {
                try? FileManager.default.removeItem(at: package.appendingPathComponent("\(unusedDirectory)/\(entry.file)"))
            } else {
                kept.append(entry)
            }
        }
        storeUnusedIndex(kept, in: package)
    }

    /// Removes leftovers of interrupted saves: temporary files and page files that the table of
    /// contents does not refer to. Attachments no page uses are set aside (see `setAside`).
    static func removeUnreferencedFiles(in package: URL, toc: NoteTOC) {
        // First, what the table of contents uses again comes back from `unused/`.
        restoreReferenced(in: package, toc: toc)
        let fm = FileManager.default
        let keep = Set(toc.pages.compactMap(\.ink)).union(toc.attachments.map(\.file))
        for directory in ["", NoteFormat.pagesDirectory, NoteFormat.attachmentsDirectory] {
            let dir = directory.isEmpty ? package : package.appendingPathComponent(directory)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let relative = directory.isEmpty ? name : "\(directory)/\(name)"
                let isTemporary = name.contains(".tmp-")
                let isStale = directory != "" && !keep.contains(relative)  // old page versions, unused attachments
                if isTemporary {
                    try? fm.removeItem(at: dir.appendingPathComponent(name))
                } else if isStale, directory == NoteFormat.attachmentsDirectory {
                    setAside(name, in: package)
                } else if isStale {
                    try? fm.removeItem(at: dir.appendingPathComponent(name))
                }
            }
        }
    }

    /// Temporary file + flush + rename: the target is replaced in one step.
    static func atomicWrite(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw NoteFileError.io("書き込めません: \(temporary.lastPathComponent)")
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.write(contentsOf: data)
            try handle.synchronize()  // on storage before it becomes visible under the real name
            try handle.close()
            if rename(temporary.path, url.path) != 0 {
                throw NoteFileError.io("置き換えに失敗しました: \(String(cString: strerror(errno)))")
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    // MARK: - Coordination

    private static func coordinatedWrite(_ url: URL, presenter: NSFilePresenter? = nil, _ body: (URL) throws -> Void) throws {
        var result: Result<Void, Error>?
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try body(url) }
        }
        if let coordinationError { throw coordinationError }
        try result!.get()
    }
}
