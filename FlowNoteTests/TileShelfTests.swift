import Metal
import UIKit
import XCTest
@testable import FlowNote

/// A tab left and shown again: its PDF tiles are kept on the shelf and come back at once, so the
/// first frame is complete without drawing anything again. All data is generated.
final class TileShelfTests: XCTestCase {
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

    private let visible = CGRect(x: 0, y: 0, width: 1000, height: 600)

    func testTilesComeBackWhenTheTabIsShownAgain() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let page = pdfPage()
        let ids = [UUID()]
        let note = UUID()
        TileShelf.shared.removeAll()

        // The tab first shown: tiles drawn until the view is complete.
        let first = PDFTileCache(device: device)
        let wide = layout(page, width: 1000)
        first.reset(layout: wide)
        let end = Date().addingTimeInterval(5)
        var drawn: [PDFTileCache.DrawTile] = []
        repeat {
            drawn = first.tilesToDraw(visible: visible, prefetch: visible, level: 0)
            if first.visibleComplete { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        } while Date() < end
        XCTAssertTrue(first.visibleComplete)

        // Left: on the shelf.
        TileShelf.shared.put(first.shelve(pageIDs: ids, limit: TileShelf.maxTilesPerNote), for: note)
        XCTAssertGreaterThan(TileShelf.shared.count(note), 0)

        // Shown again (a new editor): complete on its very first frame.
        let again = PDFTileCache(device: device)
        again.reset(layout: layout(page, width: 1000))
        let shelved = try XCTUnwrap(TileShelf.shared.take(note))
        XCTAssertGreaterThan(again.restore(shelved, pageIDs: ids), 0)
        let firstFrame = again.tilesToDraw(visible: visible, prefetch: visible, level: 0)
        XCTAssertTrue(again.visibleComplete, "nothing missing on the first frame")
        XCTAssertEqual(firstFrame.count, drawn.count)
        XCTAssertNil(TileShelf.shared.take(note), "taken off the shelf")

        // Shown again at another width: the kept tiles show stretched (not white).
        TileShelf.shared.put(first.shelve(pageIDs: ids, limit: TileShelf.maxTilesPerNote), for: note)
        let narrow = PDFTileCache(device: device)
        narrow.reset(layout: layout(page, width: 700))
        narrow.restore(try XCTUnwrap(TileShelf.shared.take(note)), pageIDs: ids)
        XCTAssertGreaterThan(narrow.staleCount, 0)
        XCTAssertFalse(narrow.tilesToDraw(visible: visible, prefetch: visible, level: 0).isEmpty)
    }

    func testTheShelfKeepsOnlyTheMostRecentNotes() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 4, height: 4, mipmapped: false)
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        func tiles(_ n: Int) -> [ShelvedTile] {
            (0..<n).map { ShelvedTile(pageID: UUID(), level: 0, x: $0, y: 0, texture: texture, pageSize: CGSize(width: 1, height: 1)) }
        }
        TileShelf.shared.removeAll()
        let notes = (0..<(TileShelf.maxNotes + 1)).map { _ in UUID() }
        for id in notes { TileShelf.shared.put(tiles(10), for: id) }
        XCTAssertEqual(TileShelf.shared.count(notes[0]), 0, "the oldest note is let go")
        XCTAssertEqual(TileShelf.shared.count(notes.last!), 10)
        // The tile budget: big notes push the older ones out.
        for id in notes.prefix(3) { TileShelf.shared.put(tiles(TileShelf.maxTilesPerNote), for: id) }
        XCTAssertEqual(TileShelf.shared.count(notes[2]), TileShelf.maxTilesPerNote)
        XCTAssertEqual(TileShelf.shared.count(notes[0]), 0)
        TileShelf.shared.removeAll()
    }
}
