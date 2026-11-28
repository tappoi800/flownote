import CoreGraphics
import Foundation
import PDFKit

/// Lays the pages of a PDF out in one vertical column, in PDF points (1 pt = 1 canvas unit at zoom 1).
/// Pages keep their own size, so mixed page sizes stay in proportion to each other.
struct PDFLayout {
    struct Page {
        let ref: CGPDFPage
        /// Where the page sits in the canvas content, in unzoomed points.
        let frame: CGRect
    }

    static let margin: CGFloat = 32
    static let gap: CGFloat = 32

    let pages: [Page]
    let contentSize: CGSize

    init(document: PDFDocument) {
        var sizes: [(CGPDFPage, CGSize)] = []
        for index in 0..<document.pageCount {
            guard let ref = document.page(at: index)?.pageRef else { continue }
            let box = ref.getBoxRect(.cropBox)
            let quarterTurns = ((ref.rotationAngle / 90) % 4 + 4) % 4
            let size = quarterTurns % 2 == 1 ? CGSize(width: box.height, height: box.width) : box.size
            sizes.append((ref, size))
        }

        // Whole-point content width and page origins, so that at the zoom levels the view
        // controller picks, page edges land on device pixels.
        let maxWidth = (sizes.map(\.1.width).max() ?? 612).rounded(.up)
        let contentWidth = maxWidth + Self.margin * 2
        var y = Self.margin
        var pages: [Page] = []
        for (ref, size) in sizes {
            let x = ((contentWidth - size.width) / 2).rounded()
            pages.append(Page(ref: ref, frame: CGRect(x: x, y: y, width: size.width, height: size.height)))
            y = (y + size.height + Self.gap).rounded(.up)
        }
        self.pages = pages
        self.contentSize = CGSize(width: contentWidth, height: max(y - Self.gap + Self.margin, Self.margin * 2))
    }

    /// The test PDF that ships inside the app bundle.
    static func bundled() -> PDFLayout {
        guard let url = Bundle.main.url(forResource: "Sample", withExtension: "pdf"),
              let document = PDFDocument(url: url) else {
            fatalError("Sample.pdf is missing from the app bundle")
        }
        return PDFLayout(document: document)
    }
}
