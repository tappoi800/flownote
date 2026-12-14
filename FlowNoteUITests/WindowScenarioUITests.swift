import XCTest

/// CI only (the workflow's window check sets FLOWNOTE_WINDOW_SCENARIOS, e.g. "back small three",
/// with the simulator in Windowed Apps): FlowNote is started with each scenario
/// (`-FlowNoteCIWindowScenario`, see `runWindowScenario`); it makes its windows and sends a
/// tab to another window by itself. When it asks for a window to be made small (its label says
/// `step=minimize-…`), that window (the one in front, just made) is made small as a person
/// does it: ⌘M, else the window's own Minimize button. Screens are kept at each step.
final class WindowScenarioUITests: XCTestCase {
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testWindowScenarios() throws {
        guard let list = ProcessInfo.processInfo.environment["FLOWNOTE_WINDOW_SCENARIOS"] else {
            throw XCTSkip("the workflow's window check only")
        }
        continueAfterFailure = true
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func step() -> String {
            let label = app.staticTexts["ci-windows"].firstMatch
            guard label.exists else { return "?" }
            return label.label.split(separator: " ").first { $0.hasPrefix("step=") }.map { String($0.dropFirst(5)) } ?? "?"
        }
        func minimizeButtons() -> [XCUIElement] {
            [springboard, app].flatMap {
                $0.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'minimi' OR identifier CONTAINS[c] 'minimi'")).allElementsBoundByIndex
            }.filter { $0.exists && $0.isHittable }
        }
        for name in list.split(separator: " ").map(String.init) {
            app.terminate()
            app.launchArguments = ["-FlowNoteWindowWatch", "YES", "-FlowNoteCIWindowScenario", name]
            app.launch()
            var seen = ""
            var asked = Date.distantFuture
            var tried = 0
            let end = Date().addingTimeInterval(240)
            while Date() < end {
                let now = step()
                if now != seen {
                    print("WINDOW SCENARIO \(name): step \(now)")
                    shot("\(name)-\(now)")
                    seen = now
                    if now.hasPrefix("resize-") {
                        // The window in front covers the screen: its bottom-right corner dragged in.
                        let size = XCUIScreen.main.screenshot().image.size
                        let to: (CGFloat, CGFloat) = now.hasSuffix("W1") ? (0.8, 0.85) : now.hasSuffix("W2") ? (0.62, 0.68) : (0.5, 0.55)
                        let origin = springboard.coordinate(withNormalizedOffset: .zero)
                        let corner = origin.withOffset(CGVector(dx: size.width - 4, dy: size.height - 4))
                        corner.press(forDuration: 0.4, thenDragTo: origin.withOffset(CGVector(dx: size.width * to.0, dy: size.height * to.1)))
                        print("WINDOW SCENARIO \(name): dragged the corner of \(now.dropFirst(7)) in, screen \(size)")
                    }
                    if now.hasPrefix("minimize-") {
                        asked = Date()
                        app.typeKey("m", modifierFlags: .command)
                        print("WINDOW SCENARIO \(name): sent ⌘M")
                    }
                }
                if now == "done" { break }
                // ⌘M did nothing: the window's own Minimize button (shown once its controls are tapped).
                if seen.hasPrefix("minimize-"), Date().timeIntervalSince(asked) > 6, tried < 2 {
                    tried += 1
                    asked = Date()
                    if let button = minimizeButtons().first {
                        print("WINDOW SCENARIO \(name): tapping \"\(button.label)\" (\(button.identifier))")
                        button.tap()
                    } else {
                        let labels = springboard.buttons.allElementsBoundByIndex.prefix(40).map { "\($0.label)/\($0.identifier)" }
                        print("WINDOW SCENARIO \(name): no Minimize button; SpringBoard buttons: \(labels.joined(separator: " | "))")
                        shot("\(name)-no-minimize-\(tried)")
                    }
                }
                usleep(500_000)
            }
            shot("\(name)-end")
            let result = app.staticTexts["ci-window-result"].firstMatch
            if result.exists { print("WINDOW RESULT \(name) \(result.label)") }
            print("WINDOW SCENARIO \(name): ended at step \(step())")
        }
        app.terminate()
    }
}
