import XCTest

/// Simulator check run in CI: a stroke can be drawn in the Ink version and shows on screen.
/// A finger stands in for the Pencil (`-FlowNoteFingerDraws YES`). The workflow compares the
/// before/after screenshots.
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
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.55))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.60))
        start.press(forDuration: 0.2, thenDragTo: end, withVelocity: 400, thenHoldForDuration: 0.2)
        sleep(2)
        screenshot("ink-after")
    }
}
