import CoreGraphics
import Foundation
import UIKit

/// The app's template collection: the built-in papers (blank, ruled, grid, dots) and the user's
/// own templates imported from a PDF or an image (stored as a one-page PDF), kept in
/// Application Support/Templates. A note copies a template in when it first uses it
/// (`NoteDocument.adopt`), so changing or deleting a template here never changes a note.
///
/// `covers` is a second collection of the same kind for a new note's cover (its first page):
/// "表紙なし", a few plain colours, then the user's own (Application Support/Covers, this device
/// only). A cover goes into a note as a PDF template of one page, so notes need nothing new.
final class TemplateLibrary {
    static let shared = TemplateLibrary(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Templates"))
    static let covers = TemplateLibrary(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Covers"), builtIn: coverBuiltIn)

    struct Item: Codable, Equatable {
        var id: UUID
        var name: String
        var paper: PaperStyle?
        /// The PDF file (in the collection folder) of an imported template.
        var file: String?
        /// A built-in cover: one colour all over (0xRRGGBB). Nil for everything else (and in
        /// index files written before covers existed).
        var color: UInt32? = nil
    }

    static let builtIn: [Item] = [
        Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-000000000001")!, name: "白紙", paper: .plain, file: nil),
        Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-000000000002")!, name: "罫線", paper: .ruled, file: nil),
        Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-000000000003")!, name: "方眼", paper: .grid, file: nil),
        Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-000000000004")!, name: "ドット", paper: .dots, file: nil),
    ]

    /// "表紙なし": no cover (the note starts with its paper).
    static let noCover = Item(id: UUID(uuidString: "6F1C0000-0000-4000-8000-0000000000C0")!, name: "表紙なし", paper: nil, file: nil)

    /// The built-in covers: none, then plain colours (muted, of FlowNote's own choosing).
    static let coverBuiltIn: [Item] = [noCover] + [
        ("墨", 0x3A3A3C), ("テラコッタ", 0xB5563C), ("オリーブ", 0x6B7B3A), ("砂", 0xCDB892), ("葡萄", 0x6E3B5A),
    ].enumerated().map { i, entry in
        Item(id: UUID(uuidString: String(format: "6F1C0000-0000-4000-8000-0000000000C%X", i + 1))!, name: entry.0,
             paper: nil, file: nil, color: UInt32(entry.1))
    }

    /// Posted (on the main thread, object: the collection) when the user's items have been read
    /// in or changed: lists showing them read them again.
    static let changed = Notification.Name("FlowNoteTemplatesChanged")

    let root: URL
    /// The items every device has (papers, or the covers), before the user's own.
    let builtIn: [Item]
    private(set) var userItems: [Item] = []
    /// The user templates' PDFs, read in the background (a note copies one in when it uses it).
    private var pdfData: [String: Data] = [:]
    /// Reads and writes of the collection, in order, off the main thread.
    private let queue = DispatchQueue(label: "flownote.templates", qos: .userInitiated)

    /// The collection is read in the background (until then only the built-in papers are
    /// listed); `loaded` is for tests.
    init(root: URL, builtIn: [Item] = TemplateLibrary.builtIn, loaded: (() -> Void)? = nil) {
        self.root = root
        self.builtIn = builtIn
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
                self.isLoaded = true
                NotificationCenter.default.post(name: Self.changed, object: self)
                loaded?()
            }
        }
    }

    private var indexURL: URL { root.appendingPathComponent("index.json") }

    var items: [Item] { builtIn + userItems }
    /// The user's items have been read in (until then only the built-in ones are listed).
    private(set) var isLoaded = false

    /// One of the built-in items (not the user's: those can be renamed and deleted).
    func isBuiltIn(_ item: Item) -> Bool { builtIn.contains { $0.id == item.id } }

    /// The template as a note uses it (paper settings, or the PDF to attach).
    func noteTemplate(_ item: Item) -> NoteTemplate {
        let pdf = item.file != nil || item.color != nil
        var template = NoteTemplate(id: item.id, name: item.name, paper: item.paper, page: pdf ? 0 : nil, source: item.id)
        if pdf {
            template.attachment = UUID()  // replaced by the note's own attachment id
            template.pdfData = pdfData(of: item)
        }
        return template
    }

    var plain: NoteTemplate { noteTemplate(Self.builtIn[0]) }

    /// A user template's PDF, or a colour cover's (made here); nil for a built-in paper, for
    /// "表紙なし", or until the collection has been read.
    func pdfData(of item: Item) -> Data? {
        if let color = item.color { return Self.colorPDF(color) }
        return item.file.flatMap { pdfData[$0] }
    }

    private static var colorPDFs: [UInt32: Data] = [:]
    private static let colorPDFLock = NSLock()

    /// A one-page A4 PDF in one colour (a built-in cover).
    static func colorPDF(_ color: UInt32) -> Data {
        colorPDFLock.lock()
        defer { colorPDFLock.unlock() }
        if let data = colorPDFs[color] { return data }
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let fill = UIColor(red: CGFloat((color >> 16) & 0xFF) / 255, green: CGFloat((color >> 8) & 0xFF) / 255,
                           blue: CGFloat(color & 0xFF) / 255, alpha: 1)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            fill.setFill()
            context.fill(bounds)
        }
        colorPDFs[color] = data
        return data
    }

    func item(_ id: UUID) -> Item? { items.first { $0.id == id } }

    /// Writes the list in the background (in order with the other writes).
    private func store() throws {
        NotificationCenter.default.post(name: Self.changed, object: self)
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
