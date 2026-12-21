import XCTest

/// A finger selecting text as in Safari (iOS's own handles, magnifier, menu), and links opened,
/// with real touches in the simulator. The app makes its note (`-FlowNoteTextSelectProbe YES`:
/// a PDF page of its own text and a web link, a text box with a web address) and writes where
/// things are and what happened into an element "textSelectProbe" ("TEXTSELECT PROBE ..."
/// printed). Runs only in the CI step "textselect" (`FLOWNOTE_TEXTSELECT_DIR`: the screenshots).
final class TextSelectUITests: XCTestCase {
    private var dir: String!

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard let dir = ProcessInfo.processInfo.environment["FLOWNOTE_TEXTSELECT_DIR"] else {
            throw XCTSkip("only in the CI step textselect")
        }
        self.dir = dir
        XCUIDevice.shared.orientation = .portrait
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func probe(_ app: XCUIApplication, _ name: String) -> [String: String] {
        let element = app.descendants(matching: .any)["textSelectProbe"]
        guard element.waitForExistence(timeout: 5) else {
            XCTFail("\(name): no probe")
            return [:]
        }
        let text = element.label
        print("TEXTSELECT PROBE \(name): \(text)")
        var out: [String: String] = [:]
        for part in text.split(separator: ";", omittingEmptySubsequences: false) {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    private func point(_ values: [String: String], _ key: String) -> CGPoint? {
        let v = (values[key] ?? "").split(separator: ",").compactMap { Double($0) }
        return v.count == 2 ? CGPoint(x: v[0], y: v[1]) : nil
    }

    /// The edit menu's items now (their labels).
    private func menu(_ app: XCUIApplication) -> [String] {
        (app.menuItems.allElementsBoundByIndex + app.collectionViews.buttons.allElementsBoundByIndex)
            .map(\.label).filter { !$0.isEmpty }
    }

    /// With the device in Japanese: the menus iOS shows (selection, paste) in Japanese. Then the
    /// frames while a handle moves slowly with the magnifier, on the PDF's text and a box's: the
    /// app measures them ("LOUPE METER"), and the CI step records a Time Profiler trace while
    /// "profile-<name>" is in the folder.
    func testBJapaneseMenusAndFramesWithTheMagnifier() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-FlowNoteOpenDemo", "YES", "-FlowNoteTextSelectProbe", "YES",
                               "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launchEnvironment["FLOWNOTE_SCREEN_DIR"] = dir
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let window = app.windows.firstMatch
        func at(_ p: CGPoint) -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y))
        }
        var values: [String: String] = [:]
        let end = Date().addingTimeInterval(25)
        repeat {
            sleep(1)
            values = probe(app, "ja start")
        } while (values["ready"] != "1" || point(values, "boxWord") == nil) && Date() < end
        let pdfWord = try XCTUnwrap(point(values, "pdfWord")), boxWord = try XCTUnwrap(point(values, "boxWord"))
        let blank = try XCTUnwrap(point(values, "blank"))

        at(pdfWord).press(forDuration: 1.2)
        sleep(1)
        let items = menu(app)
        print("TEXTSELECT MENU ja selection: \(items)")
        XCTAssertTrue(items.contains("コピー"), "the selection's menu in Japanese: \(items)")
        shot("j1-menu-ja")
        at(blank).tap()
        sleep(1)
        at(blank).press(forDuration: 1.2)
        sleep(1)
        print("TEXTSELECT MENU ja paste: \(menu(app))")
        shot("j2-paste-ja")
        at(blank).tap()
        sleep(1)

        func profile(_ name: String, word: CGPoint, by dx: CGFloat) {
            at(word).press(forDuration: 1.2)
            sleep(1)
            let v = probe(app, "\(name) selected")
            guard let e = point(v, "selEnd") else { return XCTFail("\(name): nothing selected") }
            try? Data().write(to: URL(fileURLWithPath: dir).appendingPathComponent("profile-\(name)"))
            sleep(7)  // the profiler attaching (the box's came too late after 4 s)
            // Slowly, so the magnifier shows for about four seconds.
            at(CGPoint(x: e.x + 1, y: e.y)).press(forDuration: 0.3, thenDragTo: at(CGPoint(x: e.x + dx, y: e.y)),
                                                  withVelocity: 50, thenHoldForDuration: 1)
            sleep(2)
            print("TEXTSELECT PROFILE \(name) done: \(probe(app, "\(name) dragged")["sel"] ?? "")")
            at(blank).tap()
            sleep(1)
        }
        profile("pdf", word: pdfWord, by: 180)
        profile("box", word: boxWord, by: 150)
    }

    func testAFingerSelectsTextAsInSafariAndOpensLinks() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-FlowNoteOpenDemo", "YES", "-FlowNoteTextSelectProbe", "YES"]
        app.launchEnvironment["FLOWNOTE_SCREEN_DIR"] = dir
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let window = app.windows.firstMatch
        func at(_ p: CGPoint) -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y))
        }
        var values: [String: String] = [:]
        let end = Date().addingTimeInterval(25)
        repeat {
            sleep(1)
            values = probe(app, "start")
        } while (values["ready"] != "1" || point(values, "boxWord") == nil) && Date() < end
        XCTAssertEqual(values["ready"], "1", "the page's text was read")
        shot("t0-note")
        let pdfWord = try XCTUnwrap(point(values, "pdfWord")), pdfJa = try XCTUnwrap(point(values, "pdfJa"))
        let pdfLink = try XCTUnwrap(point(values, "pdfLink")), boxWord = try XCTUnwrap(point(values, "boxWord"))
        let boxLink = try XCTUnwrap(point(values, "boxLink")), blank = try XCTUnwrap(point(values, "blank"))

        // A long press on the PDF's word: the word selected, handles, the menu.
        at(pdfWord).press(forDuration: 1.2)
        sleep(1)
        values = probe(app, "pdf word")
        XCTAssertEqual(values["sel"], "quick", "the word under the finger")
        let items = menu(app)
        print("TEXTSELECT PROBE menu: \(items)")
        XCTAssertTrue(items.contains { $0 == "Copy" || $0 == "コピー" }, "the menu has Copy: \(items)")
        shot("t1-pdf-word-selected")

        // Its end handle dragged right (the magnifier shows while it moves), held, let go.
        if let e = point(values, "selEnd") {
            at(CGPoint(x: e.x + 1, y: e.y)).press(forDuration: 0.25, thenDragTo: at(CGPoint(x: e.x + 140, y: e.y)),
                                                  withVelocity: 120, thenHoldForDuration: 2.5)
        }
        sleep(1)
        values = probe(app, "handle dragged")
        let widened = values["sel"] ?? ""
        XCTAssertTrue(widened.hasPrefix("quick") && widened.count > "quick".count, "widened by the handle: \(widened)")
        XCTAssertFalse((values["loupe"] ?? "").isEmpty, "the magnifier showed")
        shot("t2-handle-dragged")

        // Copy, from the menu.
        let copy = app.menuItems["Copy"].exists ? app.menuItems["Copy"] : app.menuItems["コピー"]
        if !copy.exists {
            // The menu is shown again with a tap on the selection.
            if let s = point(values, "selStart") { at(CGPoint(x: s.x + 8, y: s.y)).tap() }
            sleep(1)
        }
        let copyNow = app.menuItems["Copy"].exists ? app.menuItems["Copy"] : app.menuItems["コピー"]
        if copyNow.waitForExistence(timeout: 3) { copyNow.tap() }
        sleep(1)
        values = probe(app, "copied")
        XCTAssertEqual(values["copied"], widened, "Copy put the selected text on the clipboard")

        // A tap elsewhere ends it.
        at(blank).tap()
        sleep(1)
        values = probe(app, "tap elsewhere")
        XCTAssertEqual(values["sel"], "", "a tap elsewhere ended the selection")

        // Japanese text of the PDF; then the text box's word.
        at(pdfJa).press(forDuration: 1.2)
        sleep(1)
        values = probe(app, "pdf japanese")
        XCTAssertTrue((values["sel"] ?? "").contains("日本"), "Japanese selected: \(values["sel"] ?? "")")
        shot("t3-pdf-japanese")
        at(blank).tap()
        sleep(1)
        // Which of two things the box's word needs (each from the PDF's text, as a person would):
        // no caret at the text's start when nothing is selected; the PDF's text let go first.
        for (name, caret, reset) in [("caret, PDF kept", true, false), ("no caret, PDF kept", false, false),
                                     ("caret, PDF let go", true, true)] {
            app.buttons[caret ? "probeCaretOn" : "probeCaretOff"].tap()
            at(pdfJa).press(forDuration: 1.2)
            sleep(1)
            at(blank).tap()
            sleep(1)
            if reset {
                app.buttons["probeReset"].tap()
                sleep(1)
                print("TEXTSELECT AB \(name): after letting go source=\(probe(app, "let go")["source"] ?? "")")
            }
            at(boxWord).press(forDuration: 1.2)
            sleep(1)
            let v = probe(app, "box word, \(name)")
            print("TEXTSELECT AB \(name): '\(v["sel"] ?? "")' caret=\(v["caret"] ?? "") events=\(v["events"] ?? "")")
            at(blank).tap()
            sleep(1)
        }
        // As the app is (no caret), from the PDF's text again (iOS read the caret of the last case).
        app.buttons["probeCaretOff"].tap()
        at(pdfJa).press(forDuration: 1.2)
        sleep(1)
        at(blank).tap()
        sleep(1)
        at(boxWord).press(forDuration: 1.2)
        sleep(1)
        values = probe(app, "box word")
        XCTAssertEqual(values["sel"], "Visit", "the box's word")
        shot("t4-box-word")
        at(blank).tap()
        sleep(1)

        // Zoomed in: the word selected on its letters.
        let scroll = app.scrollViews["noteScroll"]
        if scroll.exists { scroll.pinch(withScale: 2.2, velocity: 2) } else { window.pinch(withScale: 2.2, velocity: 2) }
        sleep(2)
        values = probe(app, "zoomed")
        if point(values, "pdfWord") == point(["p": "\(Int(pdfWord.x)),\(Int(pdfWord.y))"], "p") {
            // Pinching did not zoom here: the app zooms in (the long press after it is real).
            print("TEXTSELECT PROBE pinch did not zoom (scroll view found: \(scroll.exists)); zoomed by the app")
            app.buttons["probeZoom"].tap()
            sleep(2)
            values = probe(app, "zoomed by the app")
        }
        if let w = point(values, "pdfWord") {
            at(w).press(forDuration: 1.2)
            sleep(1)
            values = probe(app, "zoomed word")
            XCTAssertEqual(values["sel"], "quick", "zoomed: the word")
            shot("t5-zoomed-word")
            if let w2 = point(values, "pdfWord"), let s = point(values, "selStart"), let e = point(values, "selEnd") {
                XCTAssertTrue(s.x < w2.x && w2.x < e.x && abs(s.y - w2.y) < 6, "the selection is on the word")
            }
            at(blank).tap()
        }
        window.doubleTap()
        sleep(2)
        values = probe(app, "back")

        // Links: a finger opens them (noted here, not opened).
        let pdfLinkNow = point(values, "pdfLink") ?? pdfLink, boxLinkNow = point(values, "boxLink") ?? boxLink
        at(pdfLinkNow).tap()
        sleep(1)
        at(boxLinkNow).tap()
        sleep(1)
        values = probe(app, "links")
        let opened = values["opened"] ?? ""
        XCTAssertTrue(opened.contains("https://example.com/flownote-link"), "the PDF's link: \(opened)")
        XCTAssertTrue(opened.contains("www.example.org/docs"), "the box's link: \(opened)")
        shot("t6-links-tapped")

        // A long press off text: the paste menu.
        let blankNow = point(values, "blank") ?? blank
        at(blankNow).press(forDuration: 1.2)
        sleep(1)
        values = probe(app, "paste")
        XCTAssertEqual(values["paste"], "1", "off text: the paste menu")
        XCTAssertEqual(values["sel"], "", "nothing selected")
        shot("t7-paste-menu")
    }
}
