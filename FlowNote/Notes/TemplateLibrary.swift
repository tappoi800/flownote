import CoreGraphics
import Foundation
import UIKit

/// The app's template collection: the built-in papers (blank, ruled, grid, dots) and the user's
/// own templates imported from a PDF or an image (stored as a one-page PDF), kept in
/// Application Support/Templates. A note copies a template in when it first uses it
/// (`NoteDocument.adopt`), so changing or deleting a template here never changes a note.
final class TemplateLibrary {
    static let shared = TemplateLibrary(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Templates"))

    struct Item: Codable, Equatable {
        var id: UUID
        var name: String
        var paper: PaperStyle?
        /// The PDF file (in the collection folder) of an imported template.
        var file: String?
    }

    static let builtIn: [Item] = [
        Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-000000000001")!, name: "白紙", paper: .plain, file: nil),
        Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-000000000002")!, name: "罫線", paper: .ruled, file: nil),
        Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-000000000003")!, name: "方眼", paper: .grid, file: nil),
        Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-000000000004")!, name: "ドット", paper: .dots, file: nil),
    ]

    let root: URL
    private(set) var userItems: [Item] = []

    init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL), let items = try? JSONDecoder().decode([Item].self, from: data) {
            userItems = items
        }
    }

    private var indexURL: URL { root.appendingPathComponent("index.json") }

    var items: [Item] { Self.builtIn + userItems }

    /// The template as a note uses it (paper settings, or the PDF to attach).
    func noteTemplate(_ item: Item) -> NoteTemplate {
        var template = NoteTemplate(id: item.id, name: item.name, paper: item.paper, page: item.file == nil ? nil : 0,
                                    source: item.id)
        if let file = item.file {
            template.attachment = UUID()  // replaced by the note's own attachment id
            template.pdfData = try? Data(contentsOf: root.appendingPathComponent(file))
        }
        return template
    }

    var plain: NoteTemplate { noteTemplate(Self.builtIn[0]) }

    private func store() throws {
        try NoteFileStore.atomicWrite(JSONEncoder().encode(userItems), to: indexURL)
    }

    /// Adds a template from a PDF (its first page is the template).
    @discardableResult
    func importPDF(_ data: Data, name: String) throws -> Item {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
            throw NoteFileError.io("PDFを読めません")
        }
        let item = Item(id: UUID(), name: name, paper: nil, file: "\(UUID().uuidString).pdf")
        try NoteFileStore.atomicWrite(data, to: root.appendingPathComponent(item.file!))
        userItems.append(item)
        try store()
        return item
    }

    /// Adds a template from an image (made into a one-page PDF of the same proportions).
    @discardableResult
    func importImage(_ image: UIImage, name: String) throws -> Item {
        let width: CGFloat = 595
        let size = CGSize(width: width, height: (width * image.size.height / max(image.size.width, 1)).rounded())
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            context.beginPage()
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return try importPDF(data, name: name)
    }

    func rename(_ id: UUID, to name: String) throws {
        guard let index = userItems.firstIndex(where: { $0.id == id }) else { return }
        userItems[index].name = name
        try store()
    }

    func delete(_ id: UUID) throws {
        guard let index = userItems.firstIndex(where: { $0.id == id }) else { return }
        let item = userItems.remove(at: index)
        try store()
        if let file = item.file { try? FileManager.default.removeItem(at: root.appendingPathComponent(file)) }
    }
}
