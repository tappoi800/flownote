import UIKit
import XCTest
@testable import FlowNote

/// A note → the home screen (`ContentFade`): the note screen (a picture of it) lies over the
/// home screen where it was, letting the pen through, fades by the opacities measured on
/// Goodnotes' video, and is taken away at the end.
final class ContentFadeTests: XCTestCase {
    func testTheNoteScreenFadesOverTheHomeScreenAndLetsThePenThrough() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let container = UIView(frame: window.bounds)
        window.addSubview(container)
        window.isHidden = false
        let home = UIView(frame: container.bounds)
        container.addSubview(home)
        let note = UIView()
        let fade = ContentFade(note, over: container, from: CACurrentMediaTime())
        XCTAssertTrue(container.subviews.last === note, "over the home screen")
        XCTAssertEqual(note.frame, container.bounds, "where it was: not moved, not scaled")
        XCTAssertTrue(note.autoresizingMask.isEmpty, "fixed, whatever happens under it")
        XCTAssertNotNil(note.layer.animation(forKey: "fade"))
        XCTAssertFalse(note.isUserInteractionEnabled)
        XCTAssertTrue(container.hitTest(CGPoint(x: 400, y: 300), with: nil) === home, "the pen goes to the home screen at once")
        XCTAssertTrue(fade.isRunning)
        var ended = false
        fade.whenDone { ended = true }
        fade.finish()
        XCTAssertTrue(ended)
        XCTAssertFalse(fade.isRunning)
        XCTAssertNil(note.superview, "taken away at the end")
    }

    func testTheOpacitiesAreGoodnotes() {
        // Measured on Goodnotes' video (60 frames a second, from the button pressed).
        XCTAssertEqual(ContentFade.times, [0, 0.017, 0.033, 0.050, 0.067, 0.100, 0.133, 0.167, 0.200, 0.233, 0.267, 0.300, 0.317])
        XCTAssertEqual(ContentFade.opacities, [1, 1, 0.91, 0.85, 0.77, 0.63, 0.49, 0.36, 0.23, 0.13, 0.05, 0.01, 0])
        XCTAssertEqual(ContentFade.opacities.first, 1, "the first frame as it was")
        for (a, b) in zip(ContentFade.opacities, ContentFade.opacities.dropFirst()) {
            XCTAssertLessThanOrEqual(b, a, "never back up")
            XCTAssertLessThanOrEqual(a - b, 0.15, "no big jump")
        }
    }
}
