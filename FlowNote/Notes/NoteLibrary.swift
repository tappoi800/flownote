import CoreGraphics
import Foundation

/// The notes on this iPad (local first): every `.flownote` package directly in the app's
/// Documents folder, which the Files app shows under "On My iPad > FlowNote". Moving `root` to an
/// iCloud container later is enough to sync (all file access is coordinated).
///
/// Also the registry of open notes: `open` hands out one shared `NoteDocument` per note, so
/// two tabs or windows showing the same note share its ink, undo history and saving.
final class NoteLibrary {
    static let shared = NoteLibrary(root: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])

    struct Entry {
        let url: URL
        let id: UUID
        let title: String
        let modified: Date
        let pageCount: Int
        var thumbnailURL: URL { url.appendingPathComponent(NoteFormat.thumbnailFile) }
    }

    let root: URL
    private var openNotes: [UUID: (document: NoteDocument, users: Int)] = [:]

    init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: - Listing

    func list() -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasSuffix(".\(NoteFormat.fileExtension)") }.compactMap { name in
            let url = root.appendingPathComponent(name)
            let toc = openNotes.values.first(where: { $0.document.url.standardizedFileURL == url.standardizedFileURL })?.document.toc
                ?? (try? NoteFileStore.readTOC(at: url))
            guard let toc else { return nil }
            return Entry(url: url, id: toc.id, title: toc.title, modified: toc.modified, pageCount: toc.pages.count)
        }.sorted { $0.modified > $1.modified }
    }

    func url(of id: UUID) -> URL? {
        if let document = openNotes[id]?.document { return document.url }
        return list().first(where: { $0.id == id })?.url
    }

    // MARK: - Creating

    /// A new note of blank A4 portrait pages.
    @discardableResult
    func createBlank(title: String, pages: Int = 10) throws -> URL {
        let size = CGSize(width: 595, height: 842)
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(), unitWidth: Double(size.width),
                          pages: (0..<max(pages, 1)).map { _ in
                              NotePage(id: UUID(), width: Double(size.width), height: Double(size.height), background: .blank, ink: nil)
                          },
                          attachments: [])
        let url = uniqueURL(for: title)
        try NoteFileStore.create(at: url, toc: toc, attachments: [])
        return url
    }

    /// A new note whose pages are the pages of a PDF (stored once inside the note).
    @discardableResult
    func create(title: String, pdf data: Data) throws -> URL {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
            throw NoteFileError.io("PDFを読めません")
        }
        let attachment = NoteAttachment(id: UUID(), file: "")
        var pages: [NotePage] = []
        for number in 1...pdf.numberOfPages {
            guard let page = pdf.page(at: number) else { continue }
            let box = page.getBoxRect(.cropBox)
            let quarterTurns = ((page.rotationAngle / 90) % 4 + 4) % 4
            let size = quarterTurns % 2 == 1 ? CGSize(width: box.height, height: box.width) : box.size
            pages.append(NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                                  background: .pdf(attachment.id, page: number - 1), ink: nil))
        }
        let file = NoteFormat.attachmentFile(attachment.id)
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(),
                          unitWidth: pages.map(\.width).max() ?? 612, pages: pages,
                          attachments: [NoteAttachment(id: attachment.id, file: file)])
        let url = uniqueURL(for: title)
        try NoteFileStore.create(at: url, toc: toc, attachments: [(file, data)])
        return url
    }

    /// The test PDF that ships inside the app.
    static var bundledPDF: Data? {
        Bundle.main.url(forResource: "Sample", withExtension: "pdf").flatMap { try? Data(contentsOf: $0) }
    }

    /// Copies a note package from elsewhere (the Files app) into the library.
    func importNote(from source: URL) throws -> URL {
        let toc = try NoteFileStore.readTOC(at: source)
        var title = toc.title
        // Same note already here: open that one instead of making a copy.
        if let existing = list().first(where: { $0.id == toc.id }) { return existing.url }
        if title.isEmpty { title = source.deletingPathExtension().lastPathComponent }
        let target = uniqueURL(for: title)
        try FileManager.default.copyItem(at: source, to: target)
        return target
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
        let toc = try NoteFileStore.readTOC(at: url)
        if let entry = openNotes[toc.id] {
            openNotes[toc.id] = (entry.document, entry.users + 1)
            return entry.document
        }
        let document = try NoteDocument(url: url)
        openNotes[document.id] = (document, 1)
        return document
    }

    /// The note is no longer shown by one of its users; the last one saves it and lets it go.
    func close(_ document: NoteDocument) {
        guard let entry = openNotes[document.id] else { return }
        if entry.users > 1 {
            openNotes[document.id] = (entry.document, entry.users - 1)
        } else {
            document.save()
            openNotes[document.id] = nil
        }
    }

    func openDocument(_ id: UUID) -> NoteDocument? { openNotes[id]?.document }

    /// Saves every open note now (the app is going to the background).
    func saveAll() {
        for entry in openNotes.values { entry.document.save() }
    }

    // MARK: - Renaming and deleting

    func rename(_ url: URL, to title: String) throws -> URL {
        let toc = try NoteFileStore.readTOC(at: url)
        let target = uniqueURL(for: title, excluding: url)
        if let document = openNotes[toc.id]?.document {
            try document.saveNow()
            NoteDocument.saveQueue.sync {}
            if target != url { try FileManager.default.moveItem(at: url, to: target) }
            document.moved(to: target)
            document.setTitle(title)
            try document.saveNow()
        } else {
            var renamed = toc
            renamed.title = title
            renamed.modified = Date()
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(renamed), to: url.appendingPathComponent(NoteFormat.tocFile))
            if target != url { try FileManager.default.moveItem(at: url, to: target) }
        }
        return target
    }

    /// Deletes a note for good (the caller asks the user first and closes its tabs).
    func delete(_ url: URL) throws {
        if let toc = try? NoteFileStore.readTOC(at: url) {
            openNotes[toc.id]?.document.isDeleted = true
            openNotes[toc.id] = nil
        }
        NoteDocument.saveQueue.sync {}
        try FileManager.default.removeItem(at: url)
    }
}
