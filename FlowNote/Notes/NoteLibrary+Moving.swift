import Foundation

/// A shortcut: one note shown in a second folder too ("コピー元と同期する"). It is a small file
/// in that folder naming the note by its id:
///
///     化学/<uuid>.flownotelink   {"note": "<the note's id>", "created": …}
///
/// The note itself is not touched, so notes and folders made before shortcuts open as they
/// did (an older app sees a file it does not list). Everything but where it sits is the note's:
/// opening it opens the note, writing shows in both, the name, cover and star are the note's.
///
/// - The note in "Recently Deleted" (or in a deleted folder): its shortcuts are not listed;
///   they come back when it is restored.
/// - The note deleted for good: its shortcuts are removed.
/// - A shortcut put in the trash: only that file goes.
enum NoteShortcut {
    static let fileExtension = "flownotelink"

    struct File: Codable {
        var note: UUID
        var created: Date
    }

    /// The note a shortcut file names (nil when it is not one).
    static func read(_ url: URL) -> UUID? {
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        return file.note
    }

    /// A new shortcut to `note` in `directory`.
    static func write(note: UUID, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(File(note: note, created: Date()))
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do { try data.write(to: target, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
        return url
    }
}

extension NoteLibrary {
    // MARK: - Shortcuts

    /// The ids of the notes at `url`: the note, or every note inside a folder.
    static func noteIDs(in url: URL) -> Set<UUID> {
        if url.pathExtension == NoteFormat.fileExtension {
            return Set([(try? NoteFileStore.readTOC(at: url))?.id].compactMap { $0 })
        }
        return Set(scan(root: url, open: [:], thumbnails: false).entries.compactMap(\.id))
    }

    /// Every shortcut file in the library and the note it names.
    func shortcutFiles() -> [(url: URL, note: UUID)] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var found: [(url: URL, note: UUID)] = []
        for case let url as URL in walker {
            if url.pathExtension == NoteFormat.fileExtension {
                walker.skipDescendants()
                continue
            }
            if url.pathExtension == NoteShortcut.fileExtension, let note = NoteShortcut.read(url) { found.append((url, note)) }
        }
        return found
    }

    /// Removes the shortcuts to notes deleted for good.
    func removeShortcuts(to ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let gone = shortcutFiles().filter { ids.contains($0.note) }.map(\.url)
        gone.forEach { try? FileManager.default.removeItem(at: $0) }
        if !gone.isEmpty { changed(at: gone) }
    }

    /// Puts a shortcut to note `id` in `folder`, now.
    @discardableResult
    func makeShortcut(to id: UUID, in folder: String) throws -> URL {
        let url = try NoteShortcut.write(note: id, in: existingDirectory(folder))
        changed(at: [url])
        return url
    }

    /// Moves a shortcut (only that placement) into `folder`, now.
    @discardableResult
    func moveShortcut(_ link: URL, into folder: String) throws -> URL {
        let directory = try existingDirectory(folder)
        let target = directory.appendingPathComponent(link.lastPathComponent)
        if Self.key(target) != Self.key(link) { try moveItem(link, to: target) }
        changed(at: [link, target])
        return target
    }

    /// Takes a shortcut away (the note stays where it is), now.
    func removeShortcut(_ link: URL) throws {
        var coordinationError: NSError?
        var removeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: link, options: .forDeleting, error: &coordinationError) { url in
            do { try FileManager.default.removeItem(at: url) } catch { removeError = error }
        }
        if let error = coordinationError ?? removeError { throw error }
        changed(at: [link])
    }

    // MARK: - Copying into a folder

    /// A copy of a note in `folder` (its own id; a number after its name when taken there), now.
    /// Save an open note first.
    @discardableResult
    func copyNote(_ url: URL, into folder: String) throws -> URL {
        let target = try duplicate(url, into: existingDirectory(folder))
        changed(at: [target])
        return target
    }

    /// A copy of a folder with everything in it, in `folder`, now: each note in it is a note of
    /// its own (a new id). Shortcuts inside stay shortcuts to the same notes. Save open notes first.
    @discardableResult
    func copyFolder(_ url: URL, into folder: String) throws -> URL {
        let directory = try existingDirectory(folder)
        let key = Self.key(url), destination = Self.key(directory)
        guard destination != key, !destination.hasPrefix(key + "/") else {
            throw NoteFileError.io("フォルダを、そのフォルダ自身やその中のフォルダにはコピーできません")
        }
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("copy-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let copy = staging.appendingPathComponent(url.lastPathComponent, isDirectory: true)
        var readError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            do { try fm.copyItem(at: source, to: copy) } catch { readError = error }
        }
        if let error = coordinationError ?? readError { throw error }
        if let walker = fm.enumerator(at: copy, includingPropertiesForKeys: nil) {
            for case let package as URL in walker where package.pathExtension == NoteFormat.fileExtension {
                walker.skipDescendants()
                guard var toc = try? NoteFileStore.readTOC(at: package) else { continue }
                toc.id = UUID()
                toc.created = Date()
                toc.modified = Date()
                try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: package.appendingPathComponent(NoteFormat.tocFile))
            }
        }
        let target = directory.appendingPathComponent(Self.freeName(url.lastPathComponent, in: directory, folder: true), isDirectory: true)
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { to in
            do { try fm.moveItem(at: copy, to: to) } catch { readError = error }
        }
        if let error = coordinationError ?? readError { throw error }
        changed(at: [target])
        return target
    }

    /// Copies in the background after the open notes in it are saved.
    func copy(_ url: URL, into folder: String, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        saveOpen(inside: url) { _ in
            self.inBackground({ () throws -> URL in
                if url.pathExtension == NoteFormat.fileExtension { return try self.copyNote(url, into: folder) }
                return try self.copyFolder(url, into: folder)
            }, done: done)
        }
    }

    func makeShortcut(to id: UUID, in folder: String, done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.makeShortcut(to: id, in: folder) }, done: done)
    }

    func moveShortcut(_ link: URL, into folder: String, done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.moveShortcut(link, into: folder) }, done: done)
    }

    func removeShortcut(_ link: URL, done: @escaping (Result<Void, Error>) -> Void) {
        changing({ try self.removeShortcut(link) }, done: done)
    }

    /// Whether a note is in the library (not in the trash) as last read.
    func contains(note id: UUID) -> Bool {
        listing.entry(id) != nil
    }
}
