import Foundation

/// Reads and writes note packages. Every write goes to a temporary file in the same directory,
/// is flushed to storage, and then renamed over the target (an atomic replace), so a file is
/// always either the old or the new version, never half written. See `NoteFormat` for why a
/// whole save is atomic too.
///
/// Writes go through `NSFileCoordinator`, so iCloud Drive can be added later without changing
/// callers.
/// How a note's folder may be read and changed.
struct StoragePolicy {
    /// This install's mark in the names of the page files it writes.
    var device: String = NoteFormat.deviceTag
    /// The folder is shared with other devices (iCloud Drive). Then:
    /// - files are read with file coordination, which waits (off the main thread) until a file
    ///   that is only in the cloud has arrived; a file that cannot be read is "not here yet",
    ///   never "empty";
    /// - a file is never judged missing or unused from a folder listing alone (iCloud may show a
    ///   stand-in `.<name>.icloud`, or keep the name with no data on the device);
    /// - only this install's own old page files are removed, and only a day after they were
    ///   written (another device may still be reading them).
    var shared = false
    /// Nothing at all is written to the note folders (viewing only, on iPhone): no saves, no
    /// clean-up, no set-aside PDFs, no covers, no moves.
    var readOnly = false

    static let local = StoragePolicy()
}

enum NoteFileStore {
    /// Tests only: the next save throws after this many files were written (a crash mid-save).
    static var faultAfterWrites: Int?

    /// Tests: every save in a shared folder stops as if another device's version had arrived.
    static var stopEverySharedSaveForTesting = false

    /// Shared folders: own old page files are kept this long after they were written.
    static let sharedPageGrace: TimeInterval = 86_400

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
        /// Picture files no page uses but that must stay (undo / redo can bring them back, or a
        /// selection holds them).
        var keepImages: Set<String> = []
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
        try readTOCAndDigest(at: package).toc
    }

    /// The same, with the mark of the very bytes on storage (`write` returns the mark of what it
    /// wrote: tells a version this device wrote from another device's).
    static func readTOCAndDigest(at package: URL) throws -> (toc: NoteTOC, digest: String) {
        var result: Result<(toc: NoteTOC, digest: String), Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: package, options: [], error: &coordinationError) { url in
            result = Result {
                let data = try Data(contentsOf: url.appendingPathComponent(NoteFormat.tocFile))
                return (try NoteTOC.decode(data), NoteDocument.sha256(data))
            }
        }
        if let coordinationError { throw coordinationError }
        return try result!.get()
    }

    static func readInk(at package: URL, file: String, policy: StoragePolicy = .local) throws -> [PageStroke] {
        let data = try read(package.appendingPathComponent(file), policy: policy)
        let ink = try JSONDecoder().decode(PageInkFile.self, from: data)
        guard ink.formatVersion <= NoteFormat.currentVersion else {
            throw NoteFileError.unsupportedVersion(ink.formatVersion)
        }
        return ink.content
    }

    /// Reads a file. In a shared folder the read is coordinated: if the file is only in the cloud,
    /// it waits until it has arrived (callers are never on the main thread).
    static func read(_ url: URL, policy: StoragePolicy) throws -> Data {
        guard policy.shared else { return try Data(contentsOf: url) }
        var result: Result<Data, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordinationError { throw coordinationError }
        return try result!.get()
    }

    /// The file is in the folder, on this device or only in the cloud (a stand-in, or a file with
    /// no data here). A folder listing is not trusted to say a file is missing.
    static func exists(_ url: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { return true }
        let standIn = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return fm.fileExists(atPath: standIn.path)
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
    /// cover; finally removes files no longer referred to. Returns the mark of the table of
    /// contents written (see `readTOCAndDigest`).
    @discardableResult
    static func write(_ snapshot: Snapshot, to package: URL, presenter: NSFilePresenter? = nil,
                      base: NoteTOC? = nil, policy: StoragePolicy = .local) throws -> String {
        precondition(!policy.readOnly, "nothing is written to a note in viewing-only mode")
        let contents = try NoteFormat.encoder().encode(snapshot.toc)
        var writes = 0
        func step() throws {
            writes += 1
            if let limit = faultAfterWrites, writes > limit {
                faultAfterWrites = nil
                throw NoteFileError.injectedFault
            }
        }
        try coordinatedWrite(package, presenter: presenter) { url in
            // Shared folder: another device's table of contents may have arrived since this one
            // last read it. Then nothing is written: the caller puts the two together first.
            if policy.shared, let base,
               let onStorage = try? readTOC(at: url), onStorage != base, onStorage != snapshot.toc {
                throw NoteFileError.changedOnStorage
            }
            if policy.shared, stopEverySharedSaveForTesting { throw NoteFileError.changedOnStorage }
            for directory in [NoteFormat.pagesDirectory, NoteFormat.attachmentsDirectory]
                + (snapshot.attachments.contains { $0.file.hasPrefix(NoteImages.directory + "/") } ? [NoteImages.directory] : []) {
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
            try atomicWrite(contents, to: url.appendingPathComponent(NoteFormat.tocFile))
            if let thumbnail = snapshot.thumbnail ?? snapshot.makeThumbnail?() {
                try? atomicWrite(thumbnail, to: url.appendingPathComponent(NoteFormat.thumbnailFile))
            }
            removeUnreferencedFiles(in: url, toc: snapshot.toc, base: base, policy: policy, keepImages: snapshot.keepImages)
        }
        return NoteDocument.sha256(contents)
    }

    // MARK: - Unused PDFs (kept 7 days)

    static let unusedDirectory = "unused"
    private struct UnusedEntry: Codable { var id: UUID; var file: String; var sha256: String; var moved: Date }

    /// The set-aside list. Each install keeps its own file (`index-<device>.json`), so two
    /// devices never write the same one; the list is all of them (and the older `index.json`).
    private static func unusedIndex(_ package: URL) -> [UnusedEntry] {
        let folder = package.appendingPathComponent(unusedDirectory)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map(NoteFormat.realName)
        var all: [UUID: UnusedEntry] = [:]
        for name in Set(names) where name.hasPrefix("index") && name.hasSuffix(".json") {
            let entries = (try? Data(contentsOf: folder.appendingPathComponent(name)))
                .flatMap { try? JSONDecoder().decode([UnusedEntry].self, from: $0) } ?? []
            for entry in entries where all[entry.id].map({ $0.moved < entry.moved }) ?? true { all[entry.id] = entry }
        }
        return Array(all.values)
    }

    /// Stores the list as this install's file; other installs' files are left alone except in
    /// a folder only this device uses.
    private static func storeUnusedIndex(_ entries: [UnusedEntry], in package: URL, policy: StoragePolicy = .local) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        let folder = package.appendingPathComponent(unusedDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if policy.shared {
            try? atomicWrite(data, to: folder.appendingPathComponent("index-\(policy.device).json"))
        } else {
            try? atomicWrite(data, to: folder.appendingPathComponent("index.json"))
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.hasPrefix("index-") && name.hasSuffix(".json") {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    /// A PDF no page uses any more is moved to `unused/` (never deleted here) and kept 7 days.
    /// Its hash comes from `knownHash` (the table of contents that last used it) or from reading
    /// it; if it cannot be read, it stays where it is.
    private static func setAside(_ name: String, in package: URL, knownHash: String?, policy: StoragePolicy) {
        let fm = FileManager.default
        let source = package.appendingPathComponent("\(NoteFormat.attachmentsDirectory)/\(name)")
        let folder = package.appendingPathComponent(unusedDirectory)
        guard let id = UUID(uuidString: (name as NSString).deletingPathExtension),
              let hash = knownHash ?? (try? read(source, policy: policy)).map(NoteDocument.sha256) else { return }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(name)
        guard !exists(target), (try? fm.moveItem(at: source, to: target)) != nil else { return }
        var index = unusedIndex(package).filter { $0.id != id }
        index.append(UnusedEntry(id: id, file: name, sha256: hash, moved: Date()))
        storeUnusedIndex(index, in: package, policy: policy)
    }

    /// Takes a set-aside PDF back into `attachments/` when the same PDF is attached again.
    static func restoreUnused(sha256: String, in package: URL, policy: StoragePolicy = .local) -> NoteAttachment? {
        guard !policy.readOnly else { return nil }
        var index = unusedIndex(package)
        guard let i = index.firstIndex(where: { $0.sha256 == sha256 }) else { return nil }
        let entry = index.remove(at: i)
        let fm = FileManager.default
        let target = package.appendingPathComponent("\(NoteFormat.attachmentsDirectory)/\(entry.file)")
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? fm.moveItem(at: package.appendingPathComponent("\(unusedDirectory)/\(entry.file)"), to: target)) != nil else {
            return nil
        }
        storeUnusedIndex(index, in: package, policy: policy)
        return NoteAttachment(id: entry.id, file: "\(NoteFormat.attachmentsDirectory)/\(entry.file)", sha256: entry.sha256)
    }

    /// Attachments the table of contents refers to that are not in `attachments/` but were set
    /// aside are moved back (for example a table of contents that arrives later from another
    /// device, via sync, and still uses a PDF this device had set aside). Returns how many.
    @discardableResult
    static func restoreReferenced(in package: URL, toc: NoteTOC, policy: StoragePolicy = .local) -> Int {
        guard !policy.readOnly else { return 0 }
        let fm = FileManager.default
        var index = unusedIndex(package)
        guard !index.isEmpty else { return 0 }
        var restored = 0
        for attachment in toc.attachments {
            let target = package.appendingPathComponent(attachment.file)
            guard !exists(target) else { continue }
            let name = (attachment.file as NSString).lastPathComponent
            guard let i = index.firstIndex(where: { $0.id == attachment.id || $0.file == name }) else { continue }
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.moveItem(at: package.appendingPathComponent("\(unusedDirectory)/\(index[i].file)"), to: target)) != nil {
                index.remove(at: i)
                restored += 1
            }
        }
        if restored > 0 { storeUnusedIndex(index, in: package, policy: policy) }
        return restored
    }

    /// Deletes set-aside PDFs older than `age` seconds.
    static func purgeUnused(in package: URL, olderThan age: TimeInterval, now: Date = Date(), policy: StoragePolicy = .local) {
        guard !policy.readOnly else { return }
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
        storeUnusedIndex(kept, in: package, policy: policy)
    }

    /// Removes leftovers of interrupted saves: temporary files and page files that the table of
    /// contents does not refer to. Attachments no page uses are set aside (see `setAside`).
    ///
    /// In a shared folder (iCloud) it only removes what is certainly this install's own and no
    /// longer needed: files are never judged by the listing alone (stand-ins `.<name>.icloud` and
    /// files with no data here count as present), page files written by other devices are never
    /// removed, and this install's old page files only once they are a day old. `base` is the
    /// table of contents this device read last: what it refers to is kept too.
    /// Pictures (`images/`) that no page uses (in the trash neither) and not in `keepImages` go
    /// too; with `images` false they are left alone.
    static func removeUnreferencedFiles(in package: URL, toc: NoteTOC, base: NoteTOC? = nil,
                                        policy: StoragePolicy = .local, now: Date = Date(),
                                        keepImages: Set<String> = [], images: Bool = true) {
        guard !policy.readOnly else { return }
        // First, what the table of contents uses again comes back from `unused/`.
        restoreReferenced(in: package, toc: toc, policy: policy)
        let fm = FileManager.default
        // Shared: what the version read last refers to may still be read by another device.
        let tocs = [toc] + (policy.shared ? base.map { [$0] } ?? [] : [])
        let keep = Set(tocs.flatMap { $0.allPages.compactMap(\.ink) + $0.attachments.map(\.file) + $0.allPages.flatMap { $0.images ?? [] } })
            .union(keepImages)
        let hashes = Dictionary(tocs.flatMap(\.attachments).compactMap { entry in
            entry.sha256.map { ((entry.file as NSString).lastPathComponent, $0) }
        }, uniquingKeysWith: { a, _ in a })
        for directory in ["", NoteFormat.pagesDirectory, NoteFormat.attachmentsDirectory] + (images ? [NoteImages.directory] : []) {
            let dir = directory.isEmpty ? package : package.appendingPathComponent(directory)
            for listed in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let name = NoteFormat.realName(listed)
                let standIn = name != listed
                let url = dir.appendingPathComponent(listed)
                let relative = directory.isEmpty ? name : "\(directory)/\(name)"
                if name.contains(".tmp-") {
                    // Ours or long abandoned (another device's half-written file is never needed).
                    if !standIn, !policy.shared || name.contains(".tmp-\(policy.device)-") || age(url, now) > 3_600 {
                        try? fm.removeItem(at: url)
                    }
                    continue
                }
                guard directory != "", !keep.contains(relative), !standIn else { continue }
                if directory == NoteFormat.attachmentsDirectory {
                    setAside(name, in: package, knownHash: hashes[name], policy: policy)
                } else if directory == NoteImages.directory, policy.shared {
                    // Shared: another device may use a picture its table of contents has not
                    // brought here yet; it goes once it is a day old.
                    if age(url, now) > sharedPageGrace { try? fm.removeItem(at: url) }
                } else if !policy.shared {
                    try? fm.removeItem(at: url)
                } else if let parsed = NoteFormat.parsePageFile(name), parsed.device == policy.device,
                          age(url, now) > sharedPageGrace {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    /// Seconds since the file was last written (0 if unknown: treated as new).
    private static func age(_ url: URL, _ now: Date) -> TimeInterval {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        return modified.map { now.timeIntervalSince($0) } ?? 0
    }

    /// Temporary file + flush + rename: the target is replaced in one step.
    static func atomicWrite(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).tmp-\(NoteFormat.deviceTag)-\(UUID().uuidString)")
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

// MARK: - Versions iCloud kept apart

extension NoteFileStore {
    /// A file two devices wrote at the same time (the cover): the newest version is kept, the
    /// others are marked resolved and removed. Coordinated; off the main thread.
    static func keepNewestVersion(of url: URL) {
        let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
        guard !conflicts.isEmpty else { return }
        let current = NSFileVersion.currentVersionOfItem(at: url)
        let newest = conflicts.max { ($0.modificationDate ?? .distantPast) < ($1.modificationDate ?? .distantPast) }
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: nil) { url in
            if let newest, (newest.modificationDate ?? .distantPast) > (current?.modificationDate ?? .distantPast) {
                _ = try? newest.replaceItem(at: url)
            }
            for version in conflicts { version.isResolved = true }
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
    }

    /// Versions of the table of contents that were put together into the current one.
    static func markResolved(_ versions: [NSFileVersion], of url: URL) {
        guard !versions.isEmpty else { return }
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil) { url in
            for version in versions { version.isResolved = true }
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
    }
}

/// Changes a save in a shared folder keeps on this device first (Application Support/Unsaved
/// Changes, outside the note), until a save that has them gets through: so a save that keeps
/// stopping (another device's version arriving first), the app closing or a crash never loses
/// what was written. Put back when the note opens next.
struct UnsavedChanges: Codable {
    var id: UUID
    /// The install that made them (each keeps its own file).
    var device: String
    /// The note's table of contents on storage when these changes were made.
    var base: NoteTOC
    /// This device's table of contents (pages in order, with the changed ones).
    var toc: NoteTOC
    /// The changed pages' strokes, by page id.
    var pages: [UUID: [PageStroke]]
    /// The ink file each of these pages gets in the save this was kept for: when the note has it,
    /// that save got through. (Missing in copies kept by build 114 and before.)
    var files: [UUID: String]? = nil
    var kept: Date

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Unsaved Changes")
    }

    private static func file(_ id: UUID, _ device: String) -> URL {
        folder.appendingPathComponent("\(id.uuidString)-\(device).json")
    }

    static func read(_ id: UUID, device: String = NoteFormat.deviceTag) -> UnsavedChanges? {
        (try? Data(contentsOf: file(id, device))).flatMap { try? JSONDecoder().decode(UnsavedChanges.self, from: $0) }
    }

    /// Off the main thread (the save queue).
    static func write(_ changes: UnsavedChanges) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(changes) {
            try? NoteFileStore.atomicWrite(data, to: file(changes.id, changes.device))
        }
    }

    static func remove(_ id: UUID, device: String = NoteFormat.deviceTag) {
        try? FileManager.default.removeItem(at: file(id, device))
    }
}

/// What this device last had in common with the others, per note (kept on the device, outside
/// the note: Application Support/Sync Base). Used as the starting point when two devices changed
/// a note apart (`NoteMerge`).
enum SyncBase {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sync Base")
    }

    static func read(_ id: UUID) -> NoteTOC? {
        (try? Data(contentsOf: folder.appendingPathComponent("\(id.uuidString).json"))).flatMap { try? NoteTOC.decode($0) }
    }

    static func write(_ toc: NoteTOC) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? NoteFormat.encoder().encode(toc) {
            try? NoteFileStore.atomicWrite(data, to: folder.appendingPathComponent("\(toc.id.uuidString).json"))
        }
    }
}
