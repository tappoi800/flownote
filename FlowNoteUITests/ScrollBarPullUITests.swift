import XCTest

/// Pulling past the last page adds a page only when the note itself is pulled, not when the
/// scroll bar's knob is dragged to the end. Real touches in the simulator; the app writes how it
/// was scrolled (`-FlowNoteScrollProbe YES`) into an element "scrollProbe" read here and printed
/// ("SCROLL PROBE ...").
final class ScrollBarPullUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func probe(_ app: XCUIApplication, _ name: String) -> [String: String] {
        let element = app.descendants(matching: .any)["scrollProbe"]
        XCTAssertTrue(element.waitForExistence(timeout: 5), "the probe is there")
        let text = element.label
        print("SCROLL PROBE \(name): \(text)")
        var out: [String: String] = [:]
        for part in text.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    func testPullingTheNoteAddsAPageAndDraggingTheScrollBarDoesNot() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-FlowNoteOpenDemo", "YES", "-FlowNoteScrollProbe", "YES"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(6)
        let window = app.windows.firstMatch
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        }
        let size = window.frame.size

        // A little scroll by finger, so the probe is written and the scroll bar shows.
        at(size.width * 0.5, size.height * 0.6).press(forDuration: 0.05, thenDragTo: at(size.width * 0.5, size.height * 0.5),
                                                        withVelocity: 300, thenHoldForDuration: 0.1)
        sleep(1)
        let start = probe(app, "start")
        let pages = Int(start["pages"] ?? "") ?? -1
        XCTAssertGreaterThan(pages, 1)
        let scrollBars = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'scroll'"))
            .allElementsBoundByIndex.map { "\($0.elementType.rawValue) \($0.label) \($0.frame)" }
        print("SCROLL PROBE scroll bar elements: \(scrollBars)")

        // The scroll bar's knob, grabbed and dragged to the bottom of the screen (past the end),
        // held there, let go: no page added.
        let knob = (start["knob"] ?? "").split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
        XCTAssertEqual(knob.count, 4, "the knob's place")
        let k = CGPoint(x: knob[0] + knob[2] / 2, y: knob[1] + knob[3] / 2)
        // Shown again first (it fades when the note stands still).
        at(size.width * 0.5, size.height * 0.5).press(forDuration: 0.05, thenDragTo: at(size.width * 0.5, size.height * 0.48),
                                                        withVelocity: 200, thenHoldForDuration: 0.05)
        at(k.x, k.y).press(forDuration: 0.6, thenDragTo: at(k.x, size.height - 2), withVelocity: 600, thenHoldForDuration: 1.5)
        sleep(2)
        shot("scrollbar-dragged")
        let bar = probe(app, "scroll bar dragged")
        XCTAssertEqual(Int(bar["pages"] ?? ""), pages, "the scroll bar dragged to the end adds no page")
        let offset = Int(bar["offset"] ?? "") ?? 0, end = Int(bar["max"] ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(offset, end - 4, "the scroll bar took the note to its end")
        XCTAssertTrue((bar["seen"] ?? "").contains("drag1"), "the scroll bar dragged the note")

        // The note itself pulled up past its end, held, let go: a page added.
        at(size.width * 0.5, size.height * 0.85).press(forDuration: 0.05, thenDragTo: at(size.width * 0.5, size.height * 0.15),
                                                         withVelocity: 500, thenHoldForDuration: 0.6)
        sleep(3)
        shot("note-pulled")
        let pulled = probe(app, "note pulled")
        XCTAssertEqual(Int(pulled["pages"] ?? ""), pages + 1, "pulling the note itself adds a page")
    }
}
