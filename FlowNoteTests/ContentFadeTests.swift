import UIKit
import XCTest
@testable import FlowNote

/// The fade between the home screen and a note (`ContentFade`): the screen left is laid over the
/// new one, 44 % faded in the first frame, letting the pen through, and is taken away at the end.
final class ContentFadeTests: XCTestCase {
    func testTheScreenLeftFadesOverTheNewOneAndLetsThePenThrough() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let container = UIView(frame: window.bounds)
        window.addSubview(container)
        window.isHidden = false
        let newScreen = UIView(frame: container.bounds)
        container.addSubview(newScreen)
        let left = UIView()
        let animator = ContentFade.run(left, over: container)
        XCTAssertTrue(container.subviews.last === left, "over the new screen")
        XCTAssertEqual(left.frame, container.bounds, "where it was: not moved, not scaled")
        XCTAssertEqual(1 - ContentFade.firstFrame, 0.56, accuracy: 0.001, "44 % of the way in the first frame")
        if let shown = left.layer.presentation()?.opacity {
            XCTAssertEqual(shown, 0.56, accuracy: 0.02, "the screen left, as drawn first")
        }
        XCTAssertFalse(left.isUserInteractionEnabled)
        XCTAssertTrue(container.hitTest(CGPoint(x: 400, y: 300), with: nil) === newScreen, "the pen goes to the new screen at once")
        XCTAssertEqual(animator.duration, 0.30, accuracy: 0.001)
        ContentFade.finish(animator)
        XCTAssertNil(left.superview, "taken away at the end")
    }

    func testTheCurveIsQuickAtFirstAndSettlesSlowly() {
        // The curve as measured on Goodnotes' video (60 frames a second, from its first moving frame).
        let measured: [Double] = [0.438, 0.484, 0.527, 0.571, 0.611, 0.654, 0.692, 0.733, 0.769, 0.805,
                                  0.836, 0.869, 0.896, 0.925, 0.943, 0.964, 0.981, 0.991, 0.998]
        let timing = UICubicTimingParameters(controlPoint1: ContentFade.controlPoint1, controlPoint2: ContentFade.controlPoint2)
        let p1 = timing.controlPoint1, p2 = timing.controlPoint2
        func progress(_ x: Double) -> Double {
            // The bezier's y where its x is `x` (by halving).
            var lo = 0.0, hi = 1.0
            func at(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s }
            for _ in 0..<60 {
                let mid = (lo + hi) / 2
                if at(mid, Double(p1.x), Double(p2.x)) < x { lo = mid } else { hi = mid }
            }
            return at(lo, Double(p1.y), Double(p2.y))
        }
        let first = Double(ContentFade.firstFrame)
        for (i, value) in measured.enumerated() {
            let x = min(Double(i) / 60 / ContentFade.duration, 1)
            XCTAssertEqual(first + (1 - first) * progress(x), value, accuracy: 0.01, "frame \(i + 1)")
        }
    }
}
