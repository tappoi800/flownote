import XCTest

/// Simulator check run in CI: in the Ink version a stroke can be drawn and shows on screen; the
/// eraser removes part of it and undo brings it back. A finger stands in for the Pencil
/// (`-FlowNoteFingerDraws YES`). The workflow compares the screenshots.
final class FlowNoteUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testInkStrokeDraws() {
        let app = XCUIApplication()
        app.launchArguments = ["-FlowNoteFingerDraws", "YES"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(5)
        screenshot("ink-before")

        let window = app.windows.firstMatch
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        point(0.20, 0.55).press(forDuration: 0.2, thenDragTo: point(0.75, 0.60), withVelocity: 400, thenHoldForDuration: 0.2)
        sleep(2)
        screenshot("ink-after")

        // Eraser: drag across the middle of the stroke.
        app.segmentedControls["toolSwitch"].buttons["消しゴム"].tap()
        point(0.47, 0.50).press(forDuration: 0.2, thenDragTo: point(0.49, 0.65), withVelocity: 300, thenHoldForDuration: 0.2)
        sleep(2)
        screenshot("ink-erased")

        // Undo brings the erased part back.
        app.buttons["取り消し"].tap()
        sleep(2)
        screenshot("ink-undone")
    }

    /// Real finger motions (UIKit's own fling, rubber band and zoom) with the frame log on; the
    /// workflow reads the log: how often the screen moved during each kind of motion.
    func testMotionsAreRecordedFrameByFrame() {
        let app = XCUIApplication()
        // The demo note opens at launch (the frame log runs while a note is on screen).
        app.launchArguments = ["-FlowNoteFrameLog", "YES", "-FlowNoteOpenDemo", "YES"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(5)
        let window = app.windows.firstMatch
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        // Zoom in (pinch), so there is room to scroll both ways.
        window.pinch(withScale: 2.5, velocity: 2)
        sleep(2)
        // Flings: up and back down, each left to slow down by itself.
        point(0.5, 0.75).press(forDuration: 0.05, thenDragTo: point(0.5, 0.35), withVelocity: 1500, thenHoldForDuration: 0)
        sleep(3)
        point(0.5, 0.35).press(forDuration: 0.05, thenDragTo: point(0.5, 0.75), withVelocity: 1500, thenHoldForDuration: 0)
        sleep(3)
        // Pull past the top and let go: the rubber band brings it back.
        for _ in 0..<3 {
            point(0.5, 0.3).press(forDuration: 0.05, thenDragTo: point(0.5, 0.9), withVelocity: 600, thenHoldForDuration: 0.1)
            sleep(3)
        }
        // Zoom back out.
        window.pinch(withScale: 0.5, velocity: -2)
        sleep(3)
    }
}
