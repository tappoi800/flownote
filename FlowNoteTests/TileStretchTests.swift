import Metal
import UIKit
import XCTest
@testable import FlowNote

/// The window's width changing: the PDF stays on screen (the old tiles stretched to the new size),
/// no tile is drawn while the width keeps changing, and sharp tiles replace the old ones once it
/// has settled. All data is generated.
final class TileStretchTests: XCTestCase {
    private func pdfPage() -> CGPDFPage {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            ctx.beginPage()
            UIColor.blue.setFill()
            UIRectFill(CGRect(x: 50, y: 50, width: 300, height: 200))
        }
        return CGPDFDocument(CGDataProvider(data: data as CFData)!)!.page(at: 1)!
    }

    private func layout(_ page: CGPDFPage, width: CGFloat) -> PDFLayout {
        PDFLayout(pages: [PDFLayout.Source(ref: page, size: CGSize(width: 595, height: 842))], width: width, pixel: 0.5)
    }

    /// Frames until `done` (tiles come back on the main queue).
    private func frames(_ cache: PDFTileCache, _ layout: PDFLayout, until done: ([PDFTileCache.DrawTile]) -> Bool,
                        timeout: TimeInterval = 5) -> [PDFTileCache.DrawTile] {
        let visible = CGRect(x: 0, y: 0, width: layout.contentSize.width, height: 600)
        let end = Date().addingTimeInterval(timeout)
        var out: [PDFTileCache.DrawTile] = []
        repeat {
            out = cache.tilesToDraw(visible: visible, prefetch: visible, level: 0)
            if done(out) { return out }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        } while Date() < end
        return out
    }

    func testThePDFStaysWhileTheWidthChangesAndIsSharpAfter() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let page = pdfPage()
        let cache = PDFTileCache(device: device)
        let wide = layout(page, width: 1000)
        cache.reset(layout: wide)
        let first = frames(cache, wide) { !$0.isEmpty && !cache.isSettling }
        XCTAssertFalse(first.isEmpty, "tiles drawn at the first width")

        // Narrower: the same picture, stretched to the new page at once.
        let narrow = layout(page, width: 700)
        cache.stretch(layout: narrow, pageMap: [0: 0])
        XCTAssertTrue(cache.isSettling)
        let during = cache.tilesToDraw(visible: CGRect(x: 0, y: 0, width: 700, height: 600),
                                       prefetch: CGRect(x: 0, y: 0, width: 700, height: 600), level: 0)
        XCTAssertFalse(during.isEmpty, "the page is not white while the width changes")
        for tile in during {
            XCTAssertTrue(narrow.pages[0].frame.insetBy(dx: -0.5, dy: -0.5).contains(tile.rect), "stretched onto the new page")
        }
        XCTAssertGreaterThan(cache.staleCount, 0)

        // Narrower again before anything was drawn: still shown.
        let narrower = layout(page, width: 500)
        cache.stretch(layout: narrower, pageMap: [0: 0])
        let again = cache.tilesToDraw(visible: CGRect(x: 0, y: 0, width: 500, height: 600),
                                      prefetch: CGRect(x: 0, y: 0, width: 500, height: 600), level: 0)
        XCTAssertFalse(again.isEmpty)
        XCTAssertEqual(again.map(\.rect.maxX).max() ?? 0, 500, accuracy: 0.5)

        // Settled: sharp tiles drawn, the old ones let go.
        _ = frames(cache, narrower) { _ in cache.staleCount == 0 }
        XCTAssertEqual(cache.staleCount, 0, "the old tiles are replaced once the new ones cover the view")
    }
}
