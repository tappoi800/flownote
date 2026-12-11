import XCTest

/// CI only (the workflow's window placement check sets FLOWNOTE_WINDOW_MODE): switches the
/// simulator's multitasking mode in the Settings app (Multitasking & Gestures → the option named
/// by FLOWNOTE_WINDOW_MODE, e.g. "Windowed Apps" or "Full Screen Apps"), as a person does. The
/// labels seen are printed when an option cannot be found.
final class WindowModeUITests: XCTestCase {
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The first element labelled `label`, scrolling `app` up to `scrolls` times to find it.
    private func find(_ label: String, in app: XCUIApplication, scrolls: Int = 10) -> XCUIElement? {
        for i in 0...scrolls {
            let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
            if let element = matches.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return element }
            guard i < scrolls else { break }
            // The settings list on the left (the sidebar), else the whole screen.
            let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
            if list.exists { list.swipeUp() } else { app.swipeUp() }
            usleep(400_000)
        }
        return nil
    }

    private func labels(_ app: XCUIApplication) -> String {
        app.descendants(matching: .staticText).allElementsBoundByIndex.prefix(80).map(\.label).joined(separator: " | ")
    }

    func testSwitchWindowMode() throws {
        guard let mode = ProcessInfo.processInfo.environment["FLOWNOTE_WINDOW_MODE"] else {
            throw XCTSkip("the workflow's window placement check only")
        }
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        sleep(3)
        shot("mode-1-settings")
        guard let row = find("Multitasking & Gestures", in: settings) else {
            print("WINDOW MODE: no \"Multitasking & Gestures\"; labels: \(labels(settings))")
            shot("mode-x-no-row")
            return XCTFail("Multitasking & Gestures not found")
        }
        row.tap()
        sleep(2)
        shot("mode-2-multitasking")
        guard let option = find(mode, in: settings, scrolls: 3) else {
            print("WINDOW MODE: no \"\(mode)\"; labels: \(labels(settings))")
            return XCTFail("\(mode) not found")
        }
        option.tap()
        sleep(3)
        shot("mode-3-chosen")
        print("WINDOW MODE: chose \"\(mode)\"; labels now: \(labels(settings))")
        settings.terminate()
        sleep(2)
    }
}
