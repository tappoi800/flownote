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
}
