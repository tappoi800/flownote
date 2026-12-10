import CoreGraphics
import Foundation
import UIKit

/// Where the add-page panel puts new pages: before or after the page on screen, or at the end.
enum AddPagePosition: Int, CaseIterable {
    case before, after, end

    var title: String {
        switch self {
        case .before: return "前に"
        case .after: return "後に"
        case .end: return "最後のページ"
        }
    }

    /// The index the new pages go in at, with `current` the page on screen.
    func index(current: Int, pageCount: Int) -> Int {
        switch self {
        case .before: return min(max(current, 0), pageCount)
        case .after: return min(max(current + 1, 0), pageCount)
        case .end: return pageCount
        }
    }
}

/// The templates used last (newest first), kept on this device only (not in notes, not synced):
/// remembered when a page is added from one of the add-page panel's previews or from the
/// template list.
final class RecentTemplates {
    static let shared = RecentTemplates(defaults: .standard)
    static let kept = 12
    private let defaults: UserDefaults
    private let key = "FlowNote.recentTemplates"

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Newest first.
    var ids: [UUID] {
        (defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:))
    }

    func record(_ id: UUID) {
        var list = ids.filter { $0 != id }
        list.insert(id, at: 0)
        defaults.set(list.prefix(Self.kept).map(\.uuidString), forKey: key)
    }

    /// The `count` templates to show: the ones used last that are still in the collection, then
    /// built-in papers not among them (in their usual order) while there are too few.
    func shown(_ count: Int, in items: [TemplateLibrary.Item]) -> [TemplateLibrary.Item] {
        var result = ids.compactMap { id in items.first { $0.id == id } }
        for item in TemplateLibrary.builtIn where !result.contains(where: { $0.id == item.id }) {
            result.append(item)
        }
        return Array(result.prefix(count))
    }
}

extension TemplateLibrary {
    /// The first page of a user template's PDF (nil for a built-in paper, or until it is read).
    func pdfPage(of item: Item) -> CGPDFPage? {
        guard let data = pdfData(of: item), let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)?.page(at: 1)
    }

    /// How big a page made from `item` is: a paper (no size of its own) takes `current`'s size,
    /// upright or sideways as it is; a template from a PDF or an image keeps its own size.
    func pageSize(of item: Item, current: CGSize) -> CGSize {
        guard item.paper == nil, let page = pdfPage(of: item) else { return current }
        return PageArt.pdfSize(page)
    }
}

extension NoteDocument {
    /// "現在のテンプレート": a new page with page `index`'s paper only (its ruled lines or dots,
    /// its template, or its PDF page), at its size, without its ink or the pictures pasted over
    /// it. Returns where it went.
    @discardableResult
    func insertPaperCopy(of index: Int, at target: Int) -> Int {
        let page = paperCopy(of: index)
        let at = min(max(target, 0), toc.pages.count)
        insertPages([page], at: at)
        return at
    }

    /// The page "現在のテンプレート" and pulling past the last page both add: page `index`'s
    /// paper only, at its size, not yet in the note.
    func paperCopy(of index: Int) -> NotePage {
        let model = toc.pages[min(max(index, 0), toc.pages.count - 1)]
        return NotePage(id: UUID(), width: model.width, height: model.height, background: model.background, ink: nil)
    }

    /// The size page `index` is shown at (points).
    func pageSize(_ index: Int) -> CGSize {
        let page = toc.pages[min(max(index, 0), toc.pages.count - 1)]
        return CGSize(width: page.width, height: page.height)
    }
}

/// Pictures made into pages: each one a page as wide as `width`, as high as the picture's shape
/// makes it, the picture filling it; one PDF, the pictures in order.
enum ImagePages {
    /// Pictures are kept at most this many pixels on their long side (enough for a full-screen
    /// page on any iPad, and the note stays small).
    static let maxPixels: CGFloat = 2400
    /// A page made from a picture with nothing to match: A4's width (each as high as its picture's shape).
    static let defaultWidth: CGFloat = 595

    static func pageSize(of image: UIImage, width: CGFloat) -> CGSize {
        let w = max(image.size.width, 1), h = max(image.size.height, 1)
        return CGSize(width: width, height: (width * h / w).rounded())
    }

    static func pdf(_ images: [UIImage], width: CGFloat) -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: CGSize(width: width, height: width)))
        return renderer.pdfData { context in
            for image in images {
                let size = pageSize(of: image, width: width)
                context.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                let longest = max(image.size.width * image.scale, image.size.height * image.scale)
                let drawn: UIImage
                if longest > maxPixels {
                    let f = maxPixels / longest
                    let target = CGSize(width: (image.size.width * image.scale * f).rounded(),
                                        height: (image.size.height * image.scale * f).rounded())
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    drawn = UIGraphicsImageRenderer(size: target, format: format).image { _ in
                        image.draw(in: CGRect(origin: .zero, size: target))
                    }
                } else {
                    drawn = image
                }
                drawn.draw(in: CGRect(origin: .zero, size: size))
            }
        }
    }
}

extension PageClip {
    /// Every page of a note package (outside this note: a picked `.flownote`, or one built from a
    /// `.goodnotes` or unpacked from a `.flownotez`), with its ink, templates and PDFs, ready to
    /// paste. The PDFs are keyed by their hash. Off the main thread.
    static func read(package: URL, policy: StoragePolicy = .local) throws -> (clip: PageClip, pdfs: [String: Data]) {
        let toc = try NoteFileStore.readTOC(at: package)
        var pdfs: [String: Data] = [:]
        var attachments: [NoteAttachment] = []
        for entry in toc.attachments {
            guard let data = try? NoteFileStore.read(package.appendingPathComponent(entry.file), policy: policy) else { continue }
            let hash = entry.sha256 ?? NoteDocument.sha256(data)
            pdfs[hash] = data
            attachments.append(NoteAttachment(id: entry.id, file: entry.file, sha256: hash))
        }
        let pages = try toc.pages.map { page -> Page in
            let strokes = try page.ink.map { try NoteFileStore.readInk(at: package, file: $0, policy: policy) } ?? []
            var copy = page
            copy.ink = nil
            copy.history = nil
            return Page(page: copy, strokes: strokes)
        }
        let clip = PageClip(unitWidth: toc.unitWidth, pages: pages, templates: toc.templates, attachments: attachments,
                            copied: Date())
        return (clip, pdfs)
    }
}
