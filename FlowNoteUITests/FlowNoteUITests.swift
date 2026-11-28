import XCTest

/// Screenshot-based checks run in CI on an iPad simulator. The screenshots are attached to the
/// test result; the workflow exports them and compares the before/after images.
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
        sleep(4) // let the PDF tiles and ink render
        return app
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Issue 1: committing a new stroke must not move or re-thicken the existing ink.
    /// A finger stands in for the Pencil (`-FlowNoteFingerDraws YES`), so this is a real stroke.
    func testNewStrokeLeavesExistingInkUntouched() {
        let app = launch(["-FlowNoteDemoInk", "YES", "-FlowNoteZoom", "2.37", "-FlowNoteFingerDraws", "YES"])
        sleep(10) // the CI simulator renders zoomed PDF tiles slowly; wait until they are all drawn
        screenshot("stroke-before")

        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.78))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.82))
        start.press(forDuration: 0.1, thenDragTo: end)
        sleep(3)
        screenshot("stroke-after")
    }

    /// Issue 2: pinching out past the minimum zoom bounces back; during the pinch and the bounce
    /// the ink must stay exactly on the PDF. XCUITest waits for animations to finish before a
    /// screenshot, so the workflow records the screen as video and extracts the in-between frames.
    func testBounceKeepsInkOnPDF() {
        let app = launch(["-FlowNoteDemoInk", "YES"])
        sleep(4)
        screenshot("bounce-0-rest")
        app.windows.firstMatch.pinch(withScale: 0.4, velocity: -2)
        sleep(4)
        screenshot("bounce-9-settled")
    }
}
