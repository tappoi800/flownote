import XCTest

/// Screenshot-based checks run in CI on an iPad simulator. Screenshots are attached to the test
/// result; the workflow also records the screen as video (XCUITest screenshots wait until the app
/// is idle, so they cannot show the moment a stroke is still being drawn) and analyzes both.
final class FlowNoteUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(6) // let the PDF tiles and ink render
        return app
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Existing ink must look the same before, during and after a new stroke (no blur when the
    /// stroke is committed). A finger stands in for the Pencil (`-FlowNoteFingerDraws YES`).
    private func drawOneStroke(extraArguments: [String], prefix: String) {
        let app = launch(["-FlowNoteDemoInk", "YES", "-FlowNoteFingerDraws", "YES"] + extraArguments)
        screenshot("\(prefix)-before")
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.55))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.60))
        // Slow, so the video has many frames while the stroke is still live.
        start.press(forDuration: 0.3, thenDragTo: end, withVelocity: 150, thenHoldForDuration: 1.0)
        sleep(3)
        screenshot("\(prefix)-after")
    }

    func testStrokeCrispness() {
        drawOneStroke(extraArguments: [], prefix: "new")
    }

    /// The previous coordinate system (fit-width zoom about 1.14), for comparison.
    func testStrokeCrispnessLegacy() {
        drawOneStroke(extraArguments: ["-FlowNoteLegacyUnits", "YES"], prefix: "legacy")
    }
}
