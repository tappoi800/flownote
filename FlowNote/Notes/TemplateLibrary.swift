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
    /// The user templates' PDFs, read in the background (a note copies one in when it uses it).
    private var pdfData: [String: Data] = [:]
    /// Reads and writes of the collection, in order, off the main thread.
    private let queue = DispatchQueue(label: "flownote.templates", qos: .userInitiated)

    /// The collection is read in the background (until then only the built-in papers are
    /// listed); `loaded` is for tests.
    init(root: URL, loaded: (() -> Void)? = nil) {
        self.root = root
        let indexURL = root.appendingPathComponent("index.json")
        queue.async {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let items = (try? Data(contentsOf: indexURL)).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
            var data: [String: Data] = [:]
            for file in items.compactMap(\.file) {
                data[file] = try? Data(contentsOf: root.appendingPathComponent(file))
            }
            DispatchQueue.main.async {
                self.userItems = items + self.userItems.filter { added in !items.contains { $0.id == added.id } }
                self.pdfData.merge(data) { mine, _ in mine }
                loaded?()
            }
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
            template.pdfData = pdfData[file]
        }
        return template
    }

    var plain: NoteTemplate { noteTemplate(Self.builtIn[0]) }

    /// A user template's PDF (nil for a built-in paper, or until the collection has been read).
    func pdfData(of item: Item) -> Data? { item.file.flatMap { pdfData[$0] } }

    func item(_ id: UUID) -> Item? { items.first { $0.id == id } }

    /// Writes the list in the background (in order with the other writes).
    private func store() throws {
        let data = try JSONEncoder().encode(userItems)
        let url = indexURL
        queue.async { try? NoteFileStore.atomicWrite(data, to: url) }
    }

    /// Tests: waits until every write has been done.
    func waitForWrites() { queue.sync {} }

    /// Adds a template from a PDF (its first page is the template).
    @discardableResult
    func importPDF(_ data: Data, name: String) throws -> Item {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
            throw NoteFileError.io("PDFを読めません")
        }
        let item = Item(id: UUID(), name: name, paper: nil, file: "\(UUID().uuidString).pdf")
        let target = root.appendingPathComponent(item.file!)
        queue.async { try? NoteFileStore.atomicWrite(data, to: target) }
        pdfData[item.file!] = data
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
        if let file = item.file {
            pdfData[file] = nil
            let target = root.appendingPathComponent(file)
            queue.async { try? FileManager.default.removeItem(at: target) }
        }
    }
}
