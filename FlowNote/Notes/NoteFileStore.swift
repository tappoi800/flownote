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

    /// Removes leftovers of interrupted saves: temporary files and page files that the table of
    /// contents does not refer to.
    static func removeUnreferencedFiles(in package: URL, toc: NoteTOC) {
        let fm = FileManager.default
        let keep = Set(toc.pages.compactMap(\.ink)).union(toc.attachments.map(\.file))
        for directory in ["", NoteFormat.pagesDirectory, NoteFormat.attachmentsDirectory] {
            let dir = directory.isEmpty ? package : package.appendingPathComponent(directory)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let relative = directory.isEmpty ? name : "\(directory)/\(name)"
                let isTemporary = name.contains(".tmp-")
                let isStale = directory != "" && !keep.contains(relative)  // old page versions, unused attachments
                if isTemporary || isStale {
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
