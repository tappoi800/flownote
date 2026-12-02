import CoreGraphics
import XCTest
@testable import FlowNote

/// The pages' shadow against Goodnotes: brightness (0-255) measured on two Goodnotes
/// screenshots (iPad, 2 pixels a point, desk 245), next to what FlowNote draws with its
/// defaults. Also: the pieces cut from the one blurred square give the real blur of the page.
final class PageShadowTests: XCTestCase {
    private let shadow = PageShadow.Settings.goodnotes
    private let desk: CGFloat = 245

    /// Brightness at a point under the shadows of `pages` (screen points).
    private func brightness(_ x: CGFloat, _ y: CGFloat, pages: [CGRect]) -> CGFloat {
        var light: CGFloat = 1
        for page in pages {
            light *= 1 - shadow.opacity * PageShadow.coverage(at: CGPoint(x: x, y: y), page: page, settings: shadow, unitsPerPoint: 1)
        }
        return desk * light
    }

    private func assertNear(_ measured: [CGFloat], _ drawn: [CGFloat], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        for (i, (m, d)) in zip(measured, drawn).enumerated() {
            XCTAssertEqual(d, m, accuracy: 3, "\(what), pixel \(i + 1): Goodnotes \(m), FlowNote \(d)", file: file, line: line)
        }
    }

    func testTheSideOfAPageZoomedOutLooksAsInGoodnotes() {
        // Left of a page, half way down: pixels 1...15 from its edge.
        let measured: [CGFloat] = [211, 216, 220, 224, 228, 232, 235, 237, 239, 241, 242, 243, 244, 244, 244]
        let page = CGRect(x: 0, y: 0, width: 450, height: 1000)
        assertNear(measured, (1...15).map { brightness(-(CGFloat($0) - 0.5) / 2, 500, pages: [page]) }, "side")
    }

    func testTheGapAtFitWidthLooksAsInGoodnotes() {
        // 26 pixels between two pages: the upper page's shadow, then the lower page's top.
        let measured: [CGFloat] = [192, 196, 201, 206, 211, 216, 220, 224, 228, 232, 235, 237, 239, 241, 242, 242,
                                   243, 243, 242, 242, 241, 239, 237, 235, 232, 228]
        let upper = CGRect(x: 0, y: -1000, width: 1210, height: 1000), lower = CGRect(x: 0, y: 13, width: 1210, height: 1000)
        assertNear(measured, (0..<26).map { brightness(605, (CGFloat($0) + 0.5) / 2, pages: [upper, lower]) }, "gap at fit width")
    }

    func testTheGapZoomedOutLooksAsInGoodnotes() {
        let measured: [CGFloat] = [194, 198, 202, 207, 211, 215, 218, 220, 222, 222, 222]
        let upper = CGRect(x: 0, y: -1000, width: 450, height: 1000), lower = CGRect(x: 0, y: 5.5, width: 450, height: 1000)
        assertNear(measured, (0..<11).map { brightness(225, (CGFloat($0) + 0.5) / 2, pages: [upper, lower]) }, "gap zoomed out")
    }

    func testThePiecesOfTheBlurredSquareAreTheBlurOfThePage() {
        // The texture's profile is the blur of the square's edge (as erf gives it).
        let profile = PageShadow.profile()
        let n = profile.count, sigma = CGFloat(PageShadow.pixelsPerSigma)
        for i in stride(from: 0, to: n / 2, by: 7) {
            let v = (CGFloat(i) + 0.5 - CGFloat(n / 4)) / sigma  // sigmas from the edge (inside: +)
            let expected = (1 + erf(v / sqrt(2))) / 2
            XCTAssertEqual(CGFloat(profile[i]), expected, accuracy: 0.01, "pixel \(i)")
        }
        // The pieces: corners, edges stretched along the page; the middle is not drawn.
        let page = CGRect(x: 100, y: 200, width: 600, height: 800)
        let pieces = PageShadow.pieces(of: page, settings: shadow, unitsPerPoint: 0.5)
        XCTAssertEqual(pieces.count, 8)
        let m = PageShadow.reach * shadow.sigma * 0.5
        let moved = page.offsetBy(dx: 0, dy: shadow.offset * 0.5)
        let union = pieces.map(\.rect).reduce(CGRect.null) { $0.union($1) }
        let expected = moved.insetBy(dx: -m, dy: -m)
        XCTAssertEqual(union.minX, expected.minX, accuracy: 1e-6)
        XCTAssertEqual(union.minY, expected.minY, accuracy: 1e-6)
        XCTAssertEqual(union.maxX, expected.maxX, accuracy: 1e-6)
        XCTAssertEqual(union.maxY, expected.maxY, accuracy: 1e-6)
        // Sampled through a piece, the texture gives the page's blur at that point.
        let bottom = pieces.first { $0.rect.minY > moved.midY && $0.rect.minX < moved.midX && $0.rect.maxX > moved.midX }!
        for k in 0...10 {
            let y = bottom.rect.minY + bottom.rect.height * CGFloat(k) / 10
            let t = bottom.uv.minY + bottom.uv.height * CGFloat(k) / 10
            let sampled = CGFloat(profile[min(n - 1, Int(t * CGFloat(n)))]) * CGFloat(profile[n / 2])
            let blur = PageShadow.coverage(at: CGPoint(x: moved.midX, y: y), page: page, settings: shadow, unitsPerPoint: 0.5)
            XCTAssertEqual(sampled, blur, accuracy: 0.02, "below the page, \(k)/10")
        }
    }

    func testNoShadowAtZeroOpacity() {
        var none = shadow
        none.opacity = 0
        XCTAssertTrue(PageShadow.pieces(of: CGRect(x: 0, y: 0, width: 500, height: 700), settings: none, unitsPerPoint: 1).isEmpty)
    }
}
