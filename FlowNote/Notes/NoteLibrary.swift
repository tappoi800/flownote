import CoreGraphics
import Foundation
import UIKit

extension Notification.Name {
    /// The library folder changed (here or in the Files app): lists should reload.
    static let flowNoteLibraryChanged = Notification.Name("FlowNoteLibraryChanged")
}

/// The notes on this iPad (local first): every `.flownote` package directly in the app's
/// Documents folder, which the Files app shows under "On My iPad > FlowNote". A note's name is
/// its file name, so renaming, moving, adding or deleting notes in the Files app shows here at
/// once (the folder is watched). Moving `root` to an iCloud container later is enough to sync
/// (all file access is coordinated).
///
/// - Registry of open notes: `open` hands out one shared `NoteDocument` per note, so two tabs
///   or windows showing the same note share its ink, undo history and saving.
/// - Deleting in the app moves the note to "Recently Deleted" (kept 30 days, can be restored).
/// - Saving right away: when the app goes to the background or is closed, editors hand over
///   their unfinished changes and every open note is written at once (no autosave delay).
final class NoteLibrary {
    static let shared = NoteLibrary(root: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
                                    trash: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                                        .appendingPathComponent("Recently Deleted"))
    static let trashDays: Double = 30

    struct Entry {
        let url: URL
        let id: UUID
        let title: String
        let modified: Date
        let pageCount: Int
        var thumbnailURL: URL { url.appendingPathComponent(NoteFormat.thumbnailFile) }
    }

    struct TrashEntry {
        let folder: URL
        let note: URL
        let title: String
        let deleted: Date
    }

    let root: URL
    let trash: URL
    private var openNotes: [UUID: (document: NoteDocument, users: Int)] = [:]
    private var watcher: DispatchSourceFileSystemObject?
    private var observers: [NSObjectProtocol] = []

    init(root: URL, trash: URL? = nil) {
        self.root = root
        self.trash = trash ?? root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-Recently Deleted")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.trash, withIntermediateDirectories: true)
        purgeTrash()
        watch()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.saveAll()
        })
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.saveAllAndWait()
        })
    }

    deinit {
        watcher?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Reloads lists when the folder changes (the Files app adds, renames or deletes notes).
    private func watch() {
        let fd = Darwin.open(root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler {
            NotificationCenter.default.post(name: .flowNoteLibraryChanged, object: nil)
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    /// Connects to the file coordination service in the background, so opening the first note
    /// of an app run does not wait for it.
    func warmUp() {
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            OpenTimings.measure("0 warm-up: file coordination") {
                var error: NSError?
                NSFileCoordinator().coordinate(readingItemAt: root, options: [], error: &error) { _ in }
            }
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: .flowNoteLibraryChanged, object: nil)
    }

    // MARK: - Listing

    func list() -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasSuffix(".\(NoteFormat.fileExtension)") }.compactMap { name in
            let url = root.appendingPathComponent(name)
            let toc = openNotes.values.first(where: { $0.document.url.standardizedFileURL == url.standardizedFileURL })?.document.toc
                ?? (try? NoteFileStore.readTOC(at: url))
            guard let toc else { return nil }
            return Entry(url: url, id: toc.id, title: url.deletingPathExtension().lastPathComponent, modified: toc.modified,
                         pageCount: toc.pages.count)
        }.sorted { $0.modified > $1.modified }
    }

    func url(of id: UUID) -> URL? {
        if let document = openNotes[id]?.document { return document.url }
        return list().first(where: { $0.id == id })?.url
    }

    // MARK: - Creating

    /// A new note of A4 portrait pages of one template (blank paper by default).
    @discardableResult
    func createBlank(title: String, pages: Int = 10, template: NoteTemplate? = nil) throws -> URL {
        let size = CGSize(width: 595, height: 842)
        var def = template ?? TemplateLibrary.builtInPlain
        def.id = UUID()
        var attachments: [(file: String, data: Data)] = []
        var entries: [NoteAttachment] = []
        if let data = template?.pdfData {
            let id = UUID()
            let file = NoteFormat.attachmentFile(id)
            attachments.append((file, data))
            entries.append(NoteAttachment(id: id, file: file, sha256: NoteDocument.sha256(data)))
            def.attachment = id
            def.page = 0
        }
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(), unitWidth: Double(size.width),
                          pages: (0..<max(pages, 1)).map { _ in
                              NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                                       background: .template(def.id), ink: nil)
                          },
                          attachments: entries, templates: [def])
        let url = uniqueURL(for: title)
        try NoteFileStore.create(at: url, toc: toc, attachments: attachments)
        changed()
        return url
    }

    /// A new note whose pages are the pages of a PDF (stored once inside the note).
    @discardableResult
    func create(title: String, pdf data: Data) throws -> URL {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
            throw NoteFileError.io("PDFを読めません")
        }
        let attachment = UUID()
        var pages: [NotePage] = []
        for number in 1...pdf.numberOfPages {
            guard let page = pdf.page(at: number) else { continue }
            let size = PageArt.pdfSize(page)
            pages.append(NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                                  background: .pdf(attachment, page: number - 1), ink: nil))
        }
        let file = NoteFormat.attachmentFile(attachment)
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(),
                          unitWidth: pages.map(\.width).max() ?? 612, pages: pages,
                          attachments: [NoteAttachment(id: attachment, file: file, sha256: NoteDocument.sha256(data))])
        let url = uniqueURL(for: title)
        try NoteFileStore.create(at: url, toc: toc, attachments: [(file, data)])
        if let sha = toc.attachments.first?.sha256 { SearchIndexer.shared.extractAtImport(sha256: sha, data: data) }
        changed()
        return url
    }

    /// The test PDF that ships inside the app.
    static var bundledPDF: Data? {
        Bundle.main.url(forResource: "Sample", withExtension: "pdf").flatMap { try? Data(contentsOf: $0) }
    }

    /// Copies a note package from elsewhere (the Files app) into the library. A note that is
    /// already here (same id) is opened instead.
    func importNote(from source: URL) throws -> URL {
        let toc = try NoteFileStore.readTOC(at: source)
        if let existing = list().first(where: { $0.id == toc.id }) { return existing.url }
        let target = uniqueURL(for: source.deletingPathExtension().lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        changed()
        return target
    }

    /// Unpacks a `.flownotez` into the library. If the same note is already here, the unpacked
    /// one becomes a separate copy (new id), so nothing is overwritten.
    func importArchive(_ data: Data, name: String) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let files = try Zip.extract(data, to: temporary)
        guard let top = files.first?.split(separator: "/").first.map(String.init) else { throw NoteFileError.notANote }
        let package = temporary.appendingPathComponent(top)
        var toc = try NoteFileStore.readTOC(at: package)
        // The name: the title kept in the note (the folder inside the zip has a fixed ASCII name).
        var title = toc.title.trimmingCharacters(in: .whitespaces)
        if title.isEmpty { title = name }
        if list().contains(where: { $0.id == toc.id }) {
            toc.id = UUID()
            title += " のコピー"
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: package.appendingPathComponent(NoteFormat.tocFile))
        }
        let target = uniqueURL(for: title)
        try FileManager.default.moveItem(at: package, to: target)
        changed()
        return target
    }

    /// The note as a `.flownotez` file in a temporary folder (for sharing).
    func exportArchive(_ url: URL) throws -> URL {
        if let toc = try? NoteFileStore.readTOC(at: url), let document = openNotes[toc.id]?.document {
            NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
            try document.saveNow()
        }
        let data = try NoteExport.archive(url)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent).\(NoteFormat.archiveExtension)")
        try data.write(to: file)
        return file
    }

    private func sanitized(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        let cleaned = title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "ノート" : String(cleaned.prefix(80))
    }

    private func uniqueURL(for title: String, excluding current: URL? = nil) -> URL {
        let base = sanitized(title)
        var candidate = root.appendingPathComponent("\(base).\(NoteFormat.fileExtension)")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path), candidate.standardizedFileURL != current?.standardizedFileURL {
            candidate = root.appendingPathComponent("\(base) \(n).\(NoteFormat.fileExtension)")
            n += 1
        }
        return candidate
    }

    // MARK: - Opening (shared instances)

    /// The shared instance for the note at `url`; pair every call with `close`.
    func open(_ url: URL) throws -> NoteDocument {
        // Already open: the shared instance (no need to read the file again).
        if let found = openNotes.first(where: { $0.value.document.url.standardizedFileURL == url.standardizedFileURL }) {
            openNotes[found.key] = (found.value.document, found.value.users + 1)
            return found.value.document
        }
        let toc = try OpenTimings.measure("1 open: coordinated table-of-contents read") {
            try NoteFileStore.readTOCForOpening(at: url)
        }
        if let entry = openNotes[toc.id] {
            openNotes[toc.id] = (entry.document, entry.users + 1)
            return entry.document
        }
        let document = try OpenTimings.measure("2 open: note set-up") { try NoteDocument(url: url, toc: toc) }
        openNotes[document.id] = (document, 1)
        return document
    }

    /// The note is no longer shown by one of its users; the last one saves it and lets it go.
    func close(_ document: NoteDocument) {
        guard let entry = openNotes[document.id] else { return }
        if entry.users > 1 {
            openNotes[document.id] = (entry.document, entry.users - 1)
        } else {
            document.closeHistory()
            document.save()
            document.stopPresenting()
            openNotes[document.id] = nil
        }
    }

    func openDocument(_ id: UUID) -> NoteDocument? { openNotes[id]?.document }

    /// Saves every open note now: editors hand over their changes first (no autosave delay).
    func saveAll() {
        NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
        for entry in openNotes.values { entry.document.save() }
    }

    /// Same, waiting until everything is on storage (the app is being closed).
    func saveAllAndWait() {
        NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
        for entry in openNotes.values { try? entry.document.saveNow() }
    }

    // MARK: - Renaming and deleting

    func rename(_ url: URL, to title: String) throws -> URL {
        let toc = try NoteFileStore.readTOC(at: url)
        let target = uniqueURL(for: title, excluding: url)
        let name = target.deletingPathExtension().lastPathComponent
        if let document = openNotes[toc.id]?.document {
            try document.saveNow()
            NoteDocument.saveQueue.sync {}
            if target != url { try FileManager.default.moveItem(at: url, to: target) }
            document.moved(to: target)
            document.setTitle(name)
            try document.saveNow()
        } else {
            var renamed = toc
            renamed.title = name
            renamed.modified = Date()
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(renamed), to: url.appendingPathComponent(NoteFormat.tocFile))
            if target != url { try FileManager.default.moveItem(at: url, to: target) }
        }
        changed()
        return target
    }

    /// Moves a note to "Recently Deleted" (the caller closes its tabs first).
    func delete(_ url: URL) throws {
        if let toc = try? NoteFileStore.readTOC(at: url), let document = openNotes[toc.id]?.document {
            try? document.saveNow()
            document.isDeleted = true
            document.stopPresenting()
            openNotes[toc.id] = nil
        }
        NoteDocument.saveQueue.sync {}
        let folder = trash.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
        let info = ["deleted": Date().timeIntervalSince1970]
        try? JSONSerialization.data(withJSONObject: info).write(to: folder.appendingPathComponent("info.json"))
        changed()
    }

    func trashed() -> [TrashEntry] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []).compactMap { folder in
            guard let note = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                    .first(where: { $0.pathExtension == NoteFormat.fileExtension }) else { return nil }
            let info = (try? Data(contentsOf: folder.appendingPathComponent("info.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Double] }
            let deleted = Date(timeIntervalSince1970: info?["deleted"] ?? 0)
            return TrashEntry(folder: folder, note: note, title: note.deletingPathExtension().lastPathComponent, deleted: deleted)
        }.sorted { $0.deleted > $1.deleted }
    }

    /// Puts a deleted note back into the library.
    @discardableResult
    func restore(_ entry: TrashEntry) throws -> URL {
        let target = uniqueURL(for: entry.title)
        try FileManager.default.moveItem(at: entry.note, to: target)
        try? FileManager.default.removeItem(at: entry.folder)
        changed()
        return target
    }

    /// Deletes for good (the caller asks the user first).
    func deleteForever(_ entry: TrashEntry) throws {
        try FileManager.default.removeItem(at: entry.folder)
        changed()
    }

    /// Removes notes deleted more than 30 days ago.
    func purgeTrash(now: Date = Date()) {
        for entry in trashed() where now.timeIntervalSince(entry.deleted) > Self.trashDays * 86_400 {
            try? FileManager.default.removeItem(at: entry.folder)
        }
    }
}

extension TemplateLibrary {
    static var builtInPlain: NoteTemplate {
        NoteTemplate(id: builtIn[0].id, name: builtIn[0].name, paper: .plain, source: builtIn[0].id)
    }
}
