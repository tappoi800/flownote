import UIKit
import XCTest
@testable import FlowNote

/// Dashed and dotted lines: dashes 3 widths long with 2 widths between them, dots one width
/// across with their centres 2 widths apart; a piece cut from a line keeps the pattern where it
/// was; saved as two optional keys; drawn with gaps in PDFs and thumbnails. All data generated.
final class DashedLineTests: XCTestCase {
    private func line(_ length: CGFloat, step: CGFloat = 1) -> [CGPoint] {
        stride(from: 0, through: length, by: step).map { CGPoint(x: $0, y: 50) }
    }

    func testSolidIsDrawnWhole() {
        XCTAssertNil(InkGeometry.patternPieces(line(100), style: .solid, width: 2, phase: 0))
    }

    func testDashesAreThreeWidthsLongTwoApart() throws {
        let pieces = try XCTUnwrap(InkGeometry.patternPieces(line(100), style: .dashed, width: 2, phase: 0))
        // Centre lines 4 long every 10: with round ends (1 each side) 6 long, 4 apart.
        XCTAssertEqual(pieces.count, 11)
        for (i, piece) in pieces.dropLast().enumerated() {
            XCTAssertEqual(piece.first!.x, CGFloat(i) * 10, accuracy: 0.001)
            XCTAssertEqual(piece.last!.x, CGFloat(i) * 10 + 4, accuracy: 0.001)
        }
    }

    func testDotsAreTwoWidthsApart() throws {
        let pieces = try XCTUnwrap(InkGeometry.patternPieces(line(100), style: .dotted, width: 2, phase: 0))
        XCTAssertEqual(pieces.count, 26)
        XCTAssertTrue(pieces.allSatisfy { $0.count == 1 })
        XCTAssertEqual(pieces[3][0].x, 12, accuracy: 0.001)
    }

    func testPartialEraseKeepsThePattern() throws {
        // A dashed line erased in the middle: the dashes left are exactly where they were.
        let stroke = InkStroke(width: 2)
        stroke.points = line(200, step: 3)
        stroke.style = .dashed
        stroke.phase = 1.5
        let whole = try XCTUnwrap(InkGeometry.patternPieces(stroke.points, style: .dashed, width: 2, phase: 1.5))
        let parts = try XCTUnwrap(InkGeometry.erase(stroke, center: CGPoint(x: 100, y: 50), radius: 10, extra: 0))
        XCTAssertEqual(parts.count, 2)
        let starts = Set(whole.map { ($0.first!.x * 1000).rounded() })
        for part in parts {
            XCTAssertEqual(part.style, .dashed)
            let pieces = try XCTUnwrap(InkGeometry.patternPieces(part.points, style: part.style, width: part.width, phase: part.phase))
            // Every whole dash of the part starts where a dash of the line started.
            for piece in pieces.dropFirst().dropLast() {
                XCTAssertTrue(starts.contains((piece.first!.x * 1000).rounded()), "dash at \(piece.first!.x)")
            }
        }
    }

    func testLassoMovedOrScaledKeepsStyleAndPattern() {
        let stroke = InkStroke(width: 2)
        stroke.points = line(100)
        stroke.style = .dotted
        stroke.phase = 3
        let scaled = stroke.transformed(CGAffineTransform(scaleX: 2, y: 2))
        XCTAssertEqual(scaled.style, .dotted)
        XCTAssertEqual(scaled.phase, 6, accuracy: 0.001)
        XCTAssertEqual(scaled.width, 4, accuracy: 0.001)
    }

    func testSavedAsOptionalKeys() throws {
        let solid = PageStroke(p: [0, 0, 10, 0], w: 1, c: [0, 0, 0])
        let json = String(decoding: try NoteFormat.encoder().encode(solid), as: UTF8.self)
        XCTAssertFalse(json.contains("\"s\""), "a solid stroke is saved as before")
        XCTAssertFalse(json.contains("\"ph\""))

        var dashed = solid
        dashed.s = LineStyle.dashed.rawValue
        dashed.ph = 0.5
        let back = try JSONDecoder().decode(PageStroke.self, from: try NoteFormat.encoder().encode(dashed))
        XCTAssertEqual(back, dashed)
        XCTAssertEqual(back.style, .dashed)

        // Saved by a version before: solid. A style from a later version: solid here.
        let old = try JSONDecoder().decode(PageStroke.self, from: Data(#"{"p":[0,0,1,1],"w":1,"c":[0,0,0]}"#.utf8))
        XCTAssertEqual(old.style, .solid)
        let later = try JSONDecoder().decode(PageStroke.self, from: Data(#"{"p":[0,0,1,1],"w":1,"c":[0,0,0],"s":7}"#.utf8))
        XCTAssertEqual(later.style, .solid)
    }

    func testDrawnWithGapsInPDFsAndThumbnails() {
        // A dashed line 2 wide across a white picture: dark on the dashes, white in the gaps.
        var stroke = PageStroke(p: [0, 20, 200, 20], w: 2, c: [0, 0, 0])
        stroke.s = LineStyle.dashed.rawValue
        stroke.ph = 0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 40), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 40))
            InkDrawing.draw([stroke], unit: 1, in: context.cgContext)
        }
        let data = image.cgImage!.dataProvider!.data! as Data
        let row = image.cgImage!.bytesPerRow
        func brightness(_ x: Int) -> UInt8 { data[20 * row + x * 4 + 1] }
        XCTAssertLessThan(brightness(12), 80, "on a dash (10...14)")
        XCTAssertGreaterThan(brightness(17), 200, "in a gap (15...19 less the round ends)")
        XCTAssertLessThan(brightness(22), 80, "the next dash")
    }

    func testPiecesAreQuickForALongStroke() throws {
        let points = (0..<5000).map { CGPoint(x: CGFloat($0) * 0.7, y: 50 + sin(CGFloat($0) / 30) * 40) }
        let start = CACurrentMediaTime()
        for _ in 0..<10 { _ = InkGeometry.patternPieces(points, style: .dashed, width: 2, phase: 0) }
        let ms = (CACurrentMediaTime() - start) * 100
        print(String(format: "DASH pieces of a 5000-point stroke: %.2f ms", ms))
        XCTAssertLessThan(ms, 20)
    }
}
