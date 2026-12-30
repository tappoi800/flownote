import Foundation

/// Reads zips of folders (Goodnotes' folder export, FlowNote's own: `FolderArchive`) into a
/// folder of the library, one zip after another, in the background.
///
/// Everything is built in a hidden folder of the library first (`NoteLibrary.makeStaging`), then
/// moved in: a crash leaves nothing half made (the hidden folder is cleared at the next start).
/// A note that cannot be read is left out; the others come in. At the end: how many of how many.
final class FolderZipImporter {
    static let shared = FolderZipImporter()

    struct State: Equatable {
        var file: String
        var note: Int
        var notes: Int
    }

    struct Outcome: Equatable {
        let file: String
        let total: Int
        let imported: Int
        /// The notes that could not be read (their paths in the zip).
        let failed: [String]
        /// The zip itself could not be read.
        let error: String?
        /// What came into the library: notes, and folders of them.
        var made: [URL] = []
    }

    /// What is being read now (main thread).
    private(set) var state: State?
    /// Finished since they were last shown (main thread).
    private(set) var outcomes: [Outcome] = []
    private var waiting: [(url: URL, folder: String)] = []
    private let queue = DispatchQueue(label: "flownote.folder-zip-import", qos: .utility)
    let library: NoteLibrary

    init(library: NoteLibrary = .shared) {
        self.library = library
    }

    /// Main thread: zips picked in the app go into `folder` ("" is the top).
    func importZips(_ urls: [URL], into folder: String) {
        guard !urls.isEmpty else { return }
        guard !library.policy.readOnly else {
            outcomes += urls.map { Outcome(file: $0.lastPathComponent, total: 0, imported: 0, failed: [], error: "この端末では見るだけです") }
            return changed()
        }
        waiting += urls.map { ($0, folder) }
        if state == nil { next() }
    }

    func takeOutcomes() -> [Outcome] {
        defer { outcomes.removeAll() }
        return outcomes
    }

    private func next() {
        guard !waiting.isEmpty else {
            state = nil
            return changed()
        }
        let (url, folder) = waiting.removeFirst()
        let name = url.deletingPathExtension().lastPathComponent
        state = State(file: name, note: 0, notes: 0)
        changed()
        let library = self.library
        let scoped = url.startAccessingSecurityScopedResource()
        queue.async {
            let outcome: Outcome
            do {
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try FileImportBatch.openZip(url)
                outcome = try Self.run(.file(file), name: name, library: library, into: folder) { note, notes in
                    DispatchQueue.main.async { self.progress(note, notes) }
                }
            } catch {
                outcome = Outcome(file: name, total: 0, imported: 0, failed: [], error: error.localizedDescription)
            }
            DispatchQueue.main.async {
                self.outcomes.append(outcome)
                self.next()
            }
        }
    }

    private func progress(_ note: Int, _ notes: Int) {
        guard var current = state else { return }
        current.note = note
        current.notes = notes
        state = current
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: .flowNoteImportChanged, object: nil)
    }

    /// The work itself, on the calling thread (background; tests). `progress` gets (notes done,
    /// notes in all) as each note is finished.
    static func run(_ data: Data, name: String, library: NoteLibrary, into folder: String,
                    progress: ((Int, Int) -> Void)? = nil) throws -> Outcome {
        try run(.data(data), name: name, library: library, into: folder, progress: progress)
    }

    /// The same from a zip file read a note at a time (only one note's bytes in memory at once).
    static func run(_ source: ZipSource, name: String, library: NoteLibrary, into folder: String,
                    progress: ((Int, Int) -> Void)? = nil) throws -> Outcome {
        let plan = try FolderArchive.plan(source)
        _ = try library.existingDirectory(folder)
        let staging = try library.makeStaging()
        var keepStaging = false
        defer { if !keepStaging { try? FileManager.default.removeItem(at: staging) } }
        let fm = FileManager.default
        for path in plan.folders {
            try fm.createDirectory(at: staging.appendingPathComponent(path, isDirectory: true), withIntermediateDirectories: true)
        }
        // Notes already in the library keep their ids; one brought in again gets its own.
        var ids = Set(NoteLibrary.scan(root: library.root, open: [:], thumbnails: false).entries.compactMap(\.id))
        var failed: [String] = []
        var imported = 0
        let device = library.policy.device
        for (index, note) in plan.notes.enumerated() {
            let directory = note.folder.isEmpty ? staging : staging.appendingPathComponent(note.folder, isDirectory: true)
            let title = NoteLibrary.freeName(note.name, in: directory, folder: false)
            let package = directory.appendingPathComponent("\(title).\(NoteFormat.fileExtension)", isDirectory: true)
            do {
                try autoreleasepool {
                    let content = try source.content(note.item)
                    switch note.kind {
                    case .goodnotes:
                        _ = try GoodnotesImport.build(content, name: title, into: package, device: device)
                    case .pdf:
                        try NoteLibrary.writePDFNote(content, title: title, at: package)
                    case .flownote:
                        let temporary = fm.temporaryDirectory.appendingPathComponent("folder-import-\(UUID().uuidString)")
                        defer { try? fm.removeItem(at: temporary) }
                        let unpacked = try NoteArchiveImport.unpack(content, into: temporary)
                        var toc = unpacked.toc
                        if ids.contains(toc.id) { toc.id = UUID() }
                        toc.title = title
                        if toc != unpacked.toc {
                            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc),
                                                          to: unpacked.package.appendingPathComponent(NoteFormat.tocFile))
                        }
                        try fm.moveItem(at: unpacked.package, to: package)
                        ids.insert(toc.id)
                    }
                }
                imported += 1
            } catch {
                try? fm.removeItem(at: package)
                failed.append(note.folder.isEmpty ? note.name : "\(note.folder)/\(note.name)")
            }
            progress?(index + 1, plan.notes.count)
        }
        keepStaging = true  // adoptStaged removes it
        let made = try library.adoptStaged(staging, into: folder)
        return Outcome(file: name, total: plan.notes.count, imported: imported, failed: failed, error: nil, made: made)
    }
}
