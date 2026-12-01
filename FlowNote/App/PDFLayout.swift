import CoreGraphics
import Foundation
import PDFKit

/// Lays the pages of a PDF out in one vertical column, in canvas units.
///
/// The layout is scaled so the whole column is exactly `width` canvas units wide. The view
/// controller passes the window width, so "page width fits the window" is canvas zoom 1.0:
/// at rest PencilKit renders committed ink at exactly the screen's resolution.
/// Pages keep their own size, so mixed page sizes stay in proportion to each other.
struct PDFLayout {
    struct Page {
        /// The PDF page drawn as the background, if any.
        let ref: CGPDFPage?
        /// Where the page sits in the canvas content, in canvas units (zoom 1).
        let frame: CGRect
        /// The page size in PDF points (after its /Rotate is applied).
        let pointSize: CGSize
        /// The PDF is a template: scaled to fit the page instead of drawn at its own size.
        var fitPDF = false
        /// Paper drawn from settings (ruled, grid, ...), nil for none.
        var paper: PaperStyle?
        /// Pictures pasted over the background (see `NotePage.overlay`).
        var overlay: CGPDFPage?

        /// Plain white pages without a PDF need no tiles (the renderer draws white paper).
        var needsTiles: Bool { ref != nil || overlay != nil || !(paper?.isPlainWhite ?? true) }
    }

    /// What a page shows, before layout.
    struct Source {
        var ref: CGPDFPage?
        var size: CGSize
        var fitPDF = false
        var paper: PaperStyle?
        var overlay: CGPDFPage?
    }

    /// Margins in PDF points (scaled with everything else).
    static let margin: CGFloat = 32
    static let gap: CGFloat = 32

    let pages: [Page]
    let contentSize: CGSize
    /// Canvas units per PDF point.
    let scale: CGFloat

    init(document: PDFDocument, width: CGFloat, pixel: CGFloat) {
        var sources: [Source] = []
        for index in 0..<document.pageCount {
            guard let ref = document.page(at: index)?.pageRef else { continue }
            sources.append(Source(ref: ref, size: PageArt.pdfSize(ref)))
        }
        self.init(pages: sources, width: width, pixel: pixel)
    }

    /// The pages of a note (each with its size in PDF points and its background).
    init(note: NoteDocument, width: CGFloat, pixel: CGFloat) {
        self.init(pages: note.toc.pages.indices.map { index in
            let page = note.toc.pages[index]
            return Source(ref: note.pdfPage(index), size: CGSize(width: page.width, height: page.height),
                          fitPDF: note.fitsPDF(index), paper: note.paper(index), overlay: note.overlayPage(index))
        }, width: width, pixel: pixel)
    }

    init(pages sources: [Source], width: CGFloat, pixel: CGFloat) {
        let maxWidth = sources.map(\.size.width).max() ?? 612
        let columnWidth = maxWidth + Self.margin * 2
        let scale = width / columnWidth
        // Page origins land on device pixels.
        func snap(_ v: CGFloat) -> CGFloat { (v / pixel).rounded() * pixel }

        var y = Self.margin * scale
        var pages: [Page] = []
        for source in sources {
            let size = source.size
            let w = size.width * scale
            let h = size.height * scale
            let frame = CGRect(x: snap((width - w) / 2), y: snap(y), width: w, height: h)
            pages.append(Page(ref: source.ref, frame: frame, pointSize: size, fitPDF: source.fitPDF, paper: source.paper,
                              overlay: source.overlay))
            y = frame.maxY + Self.gap * scale
        }
        self.pages = pages
        self.scale = scale
        self.contentSize = CGSize(width: width, height: snap(y - Self.gap * scale + Self.margin * scale))
    }

    /// The test PDF that ships inside the app bundle.
    static func bundledDocument() -> PDFDocument {
        guard let url = Bundle.main.url(forResource: "Sample", withExtension: "pdf"),
              let document = PDFDocument(url: url) else {
            fatalError("Sample.pdf is missing from the app bundle")
        }
        return document
    }

    /// Width of the page column in PDF points (used for the legacy "1 unit = 1 PDF point" mode).
    static func naturalWidth(of document: PDFDocument) -> CGFloat {
        1 / PDFLayout(document: document, width: 1, pixel: 1e-6).scale
    }
}
