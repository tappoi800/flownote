import CoreGraphics
import Foundation
import PDFKit

/// Lays the pages of a PDF out in one vertical column, in canvas units, as Goodnotes does.
///
/// The column is exactly `width` canvas units wide, with no margin at the sides: the view
/// controller passes the window width, so at zoom 1.0 ("fit width") the pages' edges are the
/// screen's edges.
/// - `equalWidth` (the default): every page is `width` wide, whatever its size (A4 portrait,
///   landscape, slides), each with its own scale.
/// - otherwise: pages keep their sizes in proportion to each other, the widest `width` wide,
///   each centred.
/// Between pages, and above the first and below the last, is a gap of `gap` page units (1000
/// = the column's width; Goodnotes leaves about 11), so it grows and shrinks with the zoom.
/// Only how pages are shown changes: the ink keeps its page units (see `Page.scale`).
struct PDFLayout {
    struct Page {
        /// The PDF page drawn as the background, if any.
        let ref: CGPDFPage?
        /// Where the page sits in the canvas content, in canvas units (zoom 1).
        let frame: CGRect
        /// The page size in PDF points (after its /Rotate is applied).
        let pointSize: CGSize
        /// Canvas units per PDF point on this page (pages differ when their widths are made equal).
        var scale: CGFloat = 1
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

    /// The gap between pages in page units (1000 = the column's width), as Goodnotes.
    static let defaultGap: CGFloat = 11

    let pages: [Page]
    let contentSize: CGSize
    /// Canvas units per PDF point of the widest page (every page's when sizes are kept in
    /// proportion; see `Page.scale`).
    let scale: CGFloat

    init(document: PDFDocument, width: CGFloat, pixel: CGFloat, equalWidth: Bool = false, gap: CGFloat = PDFLayout.defaultGap) {
        var sources: [Source] = []
        for index in 0..<document.pageCount {
            guard let ref = document.page(at: index)?.pageRef else { continue }
            sources.append(Source(ref: ref, size: PageArt.pdfSize(ref)))
        }
        self.init(pages: sources, width: width, pixel: pixel, equalWidth: equalWidth, gap: gap)
    }

    /// The pages of a note (each with its size in PDF points and its background).
    init(note: NoteDocument, width: CGFloat, pixel: CGFloat, equalWidth: Bool = true, gap: CGFloat = PDFLayout.defaultGap) {
        self.init(pages: note.toc.pages.indices.map { index in
            let page = note.toc.pages[index]
            return Source(ref: note.pdfPage(index), size: CGSize(width: page.width, height: page.height),
                          fitPDF: note.fitsPDF(index), paper: note.paper(index), overlay: note.overlayPage(index))
        }, width: width, pixel: pixel, equalWidth: equalWidth, gap: gap)
    }

    init(pages sources: [Source], width: CGFloat, pixel: CGFloat, equalWidth: Bool = true, gap: CGFloat = PDFLayout.defaultGap) {
        let maxWidth = max(sources.map(\.size.width).max() ?? 612, 1)
        let scale = width / maxWidth
        let space = max(gap, 0) / 1000 * width
        // Page origins land on device pixels.
        func snap(_ v: CGFloat) -> CGFloat { (v / pixel).rounded() * pixel }

        var y = space
        var pages: [Page] = []
        for source in sources {
            let size = source.size
            let pageScale = equalWidth ? width / max(size.width, 1) : scale
            let w = size.width * pageScale
            let h = size.height * pageScale
            let frame = CGRect(x: equalWidth ? 0 : snap((width - w) / 2), y: snap(y), width: w, height: h)
            pages.append(Page(ref: source.ref, frame: frame, pointSize: size, scale: pageScale, fitPDF: source.fitPDF,
                              paper: source.paper, overlay: source.overlay))
            y = frame.maxY + space
        }
        self.pages = pages
        self.scale = scale
        self.contentSize = CGSize(width: width, height: snap(max(y, space * 2)))
    }

    /// The page at height `y` (canvas units); between two pages, the nearer one.
    func pageIndex(atY y: CGFloat) -> Int {
        guard !pages.isEmpty else { return 0 }
        // The first page whose lower boundary (half way to the next page) is below y.
        var low = 0, high = pages.count - 1
        while low < high {
            let mid = (low + high) / 2
            let boundary = (pages[mid].frame.maxY + pages[mid + 1].frame.minY) / 2
            if y < boundary { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// The parts of `visible` outside every page (canvas units): the gaps between pages and the
    /// sides of narrower pages. Drawn over the ink in the desk's colour, so ink shows only on
    /// its page.
    func outsidePages(in visible: CGRect) -> [CGRect] {
        var rects: [CGRect] = []
        var top = visible.minY
        for page in pages where page.frame.maxY > visible.minY && page.frame.minY < visible.maxY {
            let f = page.frame
            if f.minY > top { rects.append(CGRect(x: visible.minX, y: top, width: visible.width, height: f.minY - top)) }
            if f.minX > visible.minX {
                rects.append(CGRect(x: visible.minX, y: f.minY, width: f.minX - visible.minX, height: f.height))
            }
            if f.maxX < visible.maxX {
                rects.append(CGRect(x: f.maxX, y: f.minY, width: visible.maxX - f.maxX, height: f.height))
            }
            top = max(top, f.maxY)
        }
        if top < visible.maxY { rects.append(CGRect(x: visible.minX, y: top, width: visible.width, height: visible.maxY - top)) }
        return rects.filter { $0.width > 0 && $0.height > 0 }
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
