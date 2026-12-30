import UIKit
import UniformTypeIdentifiers

/// ＋新規 → 読み込む: files picked together (PDF, .flownotez, .goodnotes, .zip), read into one folder
/// of the library one after another, in the background. One that cannot be read does not stop
/// the others; at the end, how many of how many came in and the names of the ones that did not.
/// A zip goes through the folder-zip import (Goodnotes' and FlowNote's); one holding only kinds
/// FlowNote cannot read makes nothing and says so.
final class FileImportBatch {
    static let shared = FileImportBatch()

    /// The kinds that can be picked.
    static var types: [UTType] {
        let archive = UTType(NoteFormat.archiveTypeIdentifier) ?? UTType(filenameExtension: NoteFormat.archiveExtension) ?? .data
        return [.pdf, archive, GoodnotesImporter.fileType, .zip]
    }

    static let noReadableFiles = "対応している形式のファイルが入っていません"

    struct State: Equatable {
        var file: String
        var index: Int
        var count: Int
        /// Inside the file: notes of a zip, pages of a Goodnotes note (done, all); nil before.
        var part: (done: Int, all: Int)?

        static func == (a: State, b: State) -> Bool {
            a.file == b.file && a.index == b.index && a.count == b.count && a.part?.done == b.part?.done && a.part?.all == b.part?.all
        }
    }

    struct Outcome: Equatable {
        let total: Int
        let imported: Int
        /// What could not be read: "file（why）", or "zip／note" for a note inside a zip.
        let failed: [String]
        /// The notes made (not folders), in the order the files were picked.
        let notes: [URL]
        /// Each zip of folders: its notes in all, read and not read.
        var zips: [String] = []
    }

    /// What is being read now (main thread).
    private(set) var state: State?
    /// The last batch's result until it has been shown (main thread).
    private(set) var outcome: Outcome?
    let library: NoteLibrary
    private let queue = DispatchQueue(label: "flownote.file-import", qos: .utility)
    /// The files still to read: one each, or the pictures together (one note of them).
    private var waiting: [[URL]] = []
    private var folder = ""
    private var count = 0
    private var imported = 0
    private var failed: [String] = []
    private var notes: [URL] = []
    /// What the zips brought: notes, and folders of them.
    private var fromZips: [URL] = []
    /// Each zip's notes: in all, read, not read (shown with the result).
    private var zipNotes: [String] = []
    /// Tests: called on the main thread when a batch has finished.
    var finished: ((Outcome) -> Void)?

    init(library: NoteLibrary = .shared) {
        self.library = library
    }

    /// Main thread: the picked files go into `folder` ("" the top). A batch already running takes
    /// them on after its own.
    func run(_ urls: [URL], into folder: String) {
        guard !urls.isEmpty else { return }
        if state == nil {
            self.folder = folder
            count = 0
            imported = 0
            failed = []
            notes = []
            fromZips = []
            zipNotes = []
        }
        let jobs = PageImport.groups(urls)
        waiting += jobs
        count += jobs.count
        if state == nil { next() }
    }

    func takeOutcome() -> Outcome? {
        defer { outcome = nil }
        return outcome
    }

    private func next() {
        guard !waiting.isEmpty else {
            state = nil
            let result = Outcome(total: count, imported: imported, failed: failed, notes: notes, zips: zipNotes)
            outcome = result
            AIMemoAuto.shared.made(notes + fromZips)
            changed()
            finished?(result)
            return
        }
        let job = waiting.removeFirst()
        let url = job[0]
        let name = url.lastPathComponent
        state = State(file: url.deletingPathExtension().lastPathComponent, index: count - waiting.count, count: count, part: nil)
        changed()
        guard !library.policy.readOnly else { return done(name, .failure(NoteFileError.io("この端末では見るだけです"))) }
        if PageImport.isImage(url) { return importImages(job, name: name) }
        switch url.pathExtension.lowercased() {
        case "pdf": importPDF(url, name: name)
        case NoteFormat.fileExtension:
            library.importFile(url, in: folder, drawsCover: isOnlyOne) { [weak self] result in self?.done(name, result.map { [$0] }) }
        case NoteFormat.archiveExtension:
            library.importFile(url, in: folder, drawsCover: isOnlyOne) { [weak self] result in self?.done(name, result.map { [$0] }) }
        case "goodnotes": importGoodnotes(url, name: name)
        case "zip": importZip(url, name: name)
        default: done(name, .failure(NoteFileError.io("読み込めない形式です")))
        }
    }

    /// One file alone: its note comes with its cover (of many, the covers are drawn later).
    private var isOnlyOne: Bool { count == 1 }

    /// One file finished: its notes, or why it could not be read.
    private func done(_ name: String, _ result: Result<[URL], Error>) {
        switch result {
        case .success(let made):
            imported += 1
            notes += made
        case .failure(let error):
            failed.append("\(name)（\(error.localizedDescription)）")
        }
        next()
    }

    private func part(_ done: Int, _ all: Int) {
        guard var current = state else { return }
        current.part = (done, all)
        state = current
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: .flowNoteImportChanged, object: nil)
    }

    private func importPDF(_ url: URL, name: String) {
        let title = url.deletingPathExtension().lastPathComponent
        let folder = self.folder
        read(url) { [weak self] data in
            guard let self else { return }
            switch data {
            case .failure(let error): self.done(name, .failure(error))
            case .success(let data):
                self.library.create(title: title, pdf: data, in: folder, drawsCover: self.isOnlyOne) { result in self.done(name, result.map { [$0] }) }
            }
        }
    }

    /// Pictures: one note of them in their order (a page each, A4's width), named after the first.
    private func importImages(_ urls: [URL], name: String) {
        let title = urls[0].deletingPathExtension().lastPathComponent
        let folder = self.folder
        let access = urls.map { $0.startAccessingSecurityScopedResource() }
        queue.async {
            let pictures = urls.compactMap(PageImport.readImage)
            for (url, scoped) in Swift.zip(urls, access) where scoped { url.stopAccessingSecurityScopedResource() }
            let data = pictures.isEmpty ? nil : ImagePages.pdf(pictures, width: ImagePages.defaultWidth)
            DispatchQueue.main.async {
                guard let data else { return self.done(name, .failure(NoteFileError.io("写真を読めませんでした"))) }
                self.library.create(title: title, pdf: data, in: folder, drawsCover: self.isOnlyOne) { result in self.done(name, result.map { [$0] }) }
            }
        }
    }

    private func importGoodnotes(_ url: URL, name: String) {
        let title = url.deletingPathExtension().lastPathComponent
        let target = folder, device = library.policy.device
        let scoped = url.startAccessingSecurityScopedResource()
        queue.async {
            let built = Result { () throws -> URL in
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Self.coordinatedRead(url)
                let package = FileManager.default.temporaryDirectory
                    .appendingPathComponent("goodnotes-\(UUID().uuidString)/\(NoteFormat.archiveFolder)")
                do {
                    _ = try GoodnotesImport.build(data, name: title, into: package, device: device) { page, pages in
                        if page == pages || page % 5 == 0 { DispatchQueue.main.async { self.part(page, pages) } }
                    }
                    return package
                } catch {
                    try? FileManager.default.removeItem(at: package.deletingLastPathComponent())
                    throw error
                }
            }
            DispatchQueue.main.async {
                switch built {
                case .failure(let error): self.done(name, .failure(error))
                case .success(let package):
                    self.library.adopt(package, title: title, in: target, drawsCover: self.isOnlyOne) { adopted in
                        try? FileManager.default.removeItem(at: package.deletingLastPathComponent())
                        self.done(name, adopted.map { [$0] })
                    }
                }
            }
        }
    }

    /// A zip of folders, read from the file a note at a time (a zip of several GB is never all in
    /// memory). The screen does not lock meanwhile; the app's own copy of the zip (the picker's)
    /// is removed afterwards, the user's original never.
    private func importZip(_ url: URL, name: String) {
        let title = url.deletingPathExtension().lastPathComponent
        let target = folder, library = self.library
        let scoped = url.startAccessingSecurityScopedResource()
        ScreenAwake.begin()
        queue.async {
            let result = Result { () throws -> FolderZipImporter.Outcome in
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let source = ZipSource.file(try Self.openZip(url))
                let plan = try FolderArchive.plan(source)
                if plan.notes.isEmpty && (plan.unsupported > 0 || plan.folders.isEmpty) {
                    throw NoteFileError.io(Self.noReadableFiles)
                }
                return try FolderZipImporter.run(source, name: title, library: library, into: target) { note, notes in
                    DispatchQueue.main.async { self.part(note, notes) }
                }
            }
            Self.removeOwnCopy(url)
            DispatchQueue.main.async {
                ScreenAwake.end()
                switch result {
                case .failure(let error): self.done(name, .failure(error))
                case .success(let outcome):
                    self.zipNotes.append(Self.zipSummary(name, outcome))
                    self.fromZips += outcome.made
                    self.failed += outcome.failed.map { "\(name)／\($0)" }
                    if let error = outcome.error {
                        self.done(name, .failure(NoteFileError.io(error)))
                    } else if outcome.total > 0, outcome.imported == 0 {
                        self.done(name, .failure(NoteFileError.io("中のノートを読めませんでした")))
                    } else {
                        self.done(name, .success([]))
                    }
                }
            }
        }
    }

    /// A zip opened for reading a piece at a time, with file coordination (it is only read).
    static func openZip(_ url: URL) throws -> ZipFile {
        var result: Result<ZipFile, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { url in
            result = Result { try ZipFile(url) }
        }
        if let coordinationError { throw coordinationError }
        return try result!.get()
    }

    /// The picker's copy (`asCopy`: in the app's own temporary folder or Inbox) is removed once
    /// read; a file anywhere else (the user's own) is left alone.
    static func removeOwnCopy(_ url: URL) {
        guard isOwnCopy(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func isOwnCopy(_ url: URL) -> Bool {
        func path(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path }
        let file = path(url)
        let fm = FileManager.default
        var own = [path(fm.temporaryDirectory)]
        if let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            own.append(path(documents.appendingPathComponent("Inbox", isDirectory: true)))
        }
        return own.contains { file.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    /// One zip's line in the result: notes in all, read, and not read.
    static func zipSummary(_ name: String, _ outcome: FolderZipImporter.Outcome) -> String {
        "\(name)：ノート\(outcome.total)冊中\(outcome.imported)冊を読み込みました（読み込めなかったもの \(outcome.failed.count)冊）"
    }

    /// A picked file's bytes, read off the main thread.
    private func read(_ url: URL, done: @escaping (Result<Data, Error>) -> Void) {
        let scoped = url.startAccessingSecurityScopedResource()
        queue.async {
            let data = Result { () throws -> Data in
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try Self.coordinatedRead(url)
            }
            DispatchQueue.main.async { done(data) }
        }
    }

    /// The source, read with file coordination (it may be in iCloud Drive or another app's
    /// storage); it is only read.
    static func coordinatedRead(_ url: URL) throws -> Data {
        var result: Result<Data, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { url in
            result = Result { try Data(contentsOf: url, options: .mappedIfSafe) }
        }
        if let coordinationError { throw coordinationError }
        return try result!.get()
    }

    /// The batch's result for the library's alert: "N件中M件を読み込みました。" and what could not be read.
    static func describe(_ outcome: Outcome) -> String {
        var text = "\(outcome.total)件中\(outcome.imported)件を読み込みました。"
        if !outcome.zips.isEmpty { text += "\n\n" + outcome.zips.joined(separator: "\n") }
        if !outcome.failed.isEmpty { text += "\n\n読み込めなかったもの：\n" + outcome.failed.joined(separator: "\n") }
        return text
    }
}
