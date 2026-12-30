import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    /// A Goodnotes import started, moved on or finished (`GoodnotesImporter.shared.state`).
    static let flowNoteImportChanged = Notification.Name("FlowNoteImportChanged")
}

/// Imports `.goodnotes` files one after another, entirely in the background: the main thread only
/// hands the files over and receives the state. Writing elsewhere goes on as usual meanwhile (the
/// work runs at utility priority and never takes the save queue for long: only the final move of
/// a finished note).
///
/// Each file: read with file coordination (it is never written to), the note built in a
/// temporary folder (`GoodnotesImport.build`), then moved into the library under its name in one
/// step. A file that fails leaves nothing in the library.
final class GoodnotesImporter {
    static let shared = GoodnotesImporter()
    static let fileType = UTType(filenameExtension: "goodnotes") ?? .data

    struct State: Equatable {
        var file: String
        var fileIndex: Int
        var fileCount: Int
        var page: Int
        var pages: Int
    }

    enum Outcome {
        case imported(URL, GoodnotesImport.Report)
        case failed(String, String)
    }

    /// What is being imported now (main thread).
    private(set) var state: State?
    /// The outcomes since the last time they were shown (main thread).
    private(set) var outcomes: [Outcome] = [] {
        didSet { if outcomes.count > oldValue.count { history += outcomes[oldValue.count...] } }
    }
    /// Every outcome since the app started (the library takes `outcomes` to show them; CI reads this).
    private(set) var history: [Outcome] = []
    private var waiting: [(url: URL, folder: String)] = []
    private var total = 0
    private var done = 0
    private let queue = DispatchQueue(label: "flownote.goodnotes-import", qos: .utility)
    /// Where the notes go (the app's library; another one in tests).
    let library: NoteLibrary

    init(library: NoteLibrary = .shared) {
        self.library = library
    }

    /// Main thread. Files picked in the app (into the folder shown, "" the top) or opened from
    /// the Files app / share sheet.
    func importFiles(_ urls: [URL], into folder: String = "") {
        guard !urls.isEmpty else { return }
        guard !library.policy.readOnly else {
            outcomes += urls.map { .failed($0.lastPathComponent, "この端末では見るだけです") }
            return changed()
        }
        if state == nil, waiting.isEmpty {
            total = 0
            done = 0
        }
        waiting += urls.map { ($0, folder) }
        total += urls.count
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
        let (url, target) = waiting.removeFirst()
        done += 1
        let name = url.deletingPathExtension().lastPathComponent
        state = State(file: name, fileIndex: done, fileCount: total, page: 0, pages: 0)
        changed()
        let device = library.policy.device
        let scoped = url.startAccessingSecurityScopedResource()
        queue.async {
            let result = Result { () throws -> (URL, GoodnotesImport.Report) in
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Self.read(url)
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("goodnotes-\(UUID().uuidString)/\(NoteFormat.archiveFolder)")
                do {
                    let report = try GoodnotesImport.build(data, name: name, into: folder, device: device) { page, pages in
                        DispatchQueue.main.async { self.progress(page, pages) }
                    }
                    return (folder, report)
                } catch {
                    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
                    throw error
                }
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let (folder, report)):
                    self.library.adopt(folder, title: name, in: target) { adopted in
                        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
                        switch adopted {
                        case .success(let url): self.outcomes.append(.imported(url, report))
                        case .failure(let error): self.outcomes.append(.failed(name, error.localizedDescription))
                        }
                        self.next()
                    }
                case .failure(let error):
                    self.outcomes.append(.failed(name, error.localizedDescription))
                    self.next()
                }
            }
        }
    }

    private func progress(_ page: Int, _ pages: Int) {
        guard var current = state else { return }
        current.page = page
        current.pages = pages
        state = current
        // At most a few times a second is enough for the library's line.
        if page == pages || page % 5 == 0 { changed() }
    }

    private func changed() {
        NotificationCenter.default.post(name: .flowNoteImportChanged, object: nil)
    }

    /// The source, read with file coordination (it may be in iCloud Drive or another app's
    /// storage); it is only read.
    private static func read(_ url: URL) throws -> Data {
        var result: Result<Data, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { url in
            result = Result { try Data(contentsOf: url, options: .mappedIfSafe) }
        }
        if let coordinationError { throw coordinationError }
        return try result!.get()
    }
}

extension NoteLibrary {
    /// Moves a note package built elsewhere (an import) into the library under `title`, in one
    /// step, without the main thread waiting.
    func adopt(_ package: URL, title: String, in folder: String = "", drawsCover: Bool = false, done: @escaping (Result<URL, Error>) -> Void) {
        adoptImported(package, title: title, in: folder, drawsCover: drawsCover, done: done)
    }
}
