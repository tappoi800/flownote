import UIKit
import XCTest
@testable import FlowNote

/// A lasso selection is grabbed only inside the shape drawn, not in a margin around it.
final class LassoHitTests: XCTestCase {
    private func lasso() -> InkSelection {
        // A triangle: its bounding box is much larger than the shape.
        let outline = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 0, y: 100)]
        return InkSelection(mode: .lasso, strokes: [], outline: outline, snapshot: [], isNew: true)
    }

    func testInsideGrabs() {
        XCTAssertEqual(lasso().hit(CGPoint(x: 20, y: 20), tolerance: 22, handleOffset: 30), .move)
    }

    func testJustOutsideTheOutlineDoesNotGrab() {
        let s = lasso()
        // 10 points outside each edge (well within the touch tolerance): not grabbed.
        XCTAssertNil(s.hit(CGPoint(x: 50, y: -10), tolerance: 22, handleOffset: 30))
        XCTAssertNil(s.hit(CGPoint(x: -10, y: 50), tolerance: 22, handleOffset: 30))
        XCTAssertNil(s.hit(CGPoint(x: 58, y: 58), tolerance: 22, handleOffset: 30))
        // Inside the bounding box but outside the triangle.
        XCTAssertNil(s.hit(CGPoint(x: 80, y: 80), tolerance: 22, handleOffset: 30))
    }
}
