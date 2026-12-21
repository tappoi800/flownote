import XCTest

/// Links to notes with real touches in the simulator: the text box bar's link button, the
/// screen to choose a note and a page, the link put in, a finger tap opening the viewer (× and a
/// tap outside close it; its tab button opens the note in a tab at the page shown), a pen tap
/// opening nothing. The app makes the notes (`-FlowNoteLinkProbe YES`: "リンク先ノート" of three
/// pages; the text selection probe's note with a text box). Runs only in the CI step "link".
final class NoteLinkUITests: XCTestCase {
    private var dir: String!

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard let dir = ProcessInfo.processInfo.environment["FLOWNOTE_LINK_DIR"] else { throw XCTSkip("only in the CI step link") }
        self.dir = dir
        XCUIDevice.shared.orientation = .portrait
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func probe(_ app: XCUIApplication, _ name: String) -> [String: String] {
        let element = app.descendants(matching: .any)["textSelectProbe"]
        guard element.waitForExistence(timeout: 5) else { XCTFail("\(name): no probe"); return [:] }
        print("LINK PROBE \(name): \(element.label)")
        var out: [String: String] = [:]
        for part in element.label.split(separator: ";", omittingEmptySubsequences: false) {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    private func point(_ values: [String: String], _ key: String) -> CGPoint? {
        let v = (values[key] ?? "").split(separator: ",").compactMap { Double($0) }
        return v.count == 2 ? CGPoint(x: v[0], y: v[1]) : nil
    }

    func testNoteLinks() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-FlowNoteOpenDemo", "YES", "-FlowNoteTextSelectProbe", "YES", "-FlowNoteLinkProbe", "YES",
                               "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launch()
        let window = app.windows.firstMatch
        func at(_ p: CGPoint) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)) }
        var values: [String: String] = [:]
        let end = Date().addingTimeInterval(25)
        repeat { sleep(1); values = probe(app, "start") } while point(values, "boxWord") == nil && Date() < end

        // The box held: the bar has the link button.
        app.buttons["probeHoldBox"].tap()
        let linkButton = app.descendants(matching: .any)["lasso-link"]
        let found = linkButton.waitForExistence(timeout: 5)
        _ = probe(app, "held")
        shot("l0-held")
        XCTAssertTrue(found, "the bar's link button")
        guard found else { return }
        shot("l1-bar")
        linkButton.tap()

        // The screen: 「リンク先を選択」, no copy / sync options; a note, then its pages.
        XCTAssertTrue(app.staticTexts["リンク先を選択"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["コピーして移動"].exists)
        XCTAssertFalse(app.staticTexts["コピー元と同期する"].exists)
        shot("l2-picker")
        // Notes are in Documents (the screen starts at the top: Documents, よく使う項目).
        let documents = app.descendants(matching: .any)["place.row.Documents"]
        if documents.waitForExistence(timeout: 5) { documents.tap() }
        let row = app.descendants(matching: .any)["place.row.リンク先ノート"]
        func rowsShown() -> String {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'place.'")).allElementsBoundByIndex
                .map(\.identifier).joined(separator: ", ")
        }
        if !row.waitForExistence(timeout: 3) {
            print("LINK PROBE picker after Documents: \(rowsShown())")
            shot("l2b-documents")
            let chevron = app.descendants(matching: .any)["place.chevron.Documents"]
            if chevron.exists { chevron.tap() }
        }
        if !row.waitForExistence(timeout: 3) { print("LINK PROBE picker after the chevron: \(rowsShown())"); shot("l2c-chevron") }
        XCTAssertTrue(row.exists, "the note in the screen")
        row.tap()
        let page = app.descendants(matching: .any)["linkPage.1"]
        XCTAssertTrue(page.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["linkNoPage"].exists, "「ページを指定しない」")
        sleep(1)
        shot("l3-pages")
        page.tap()
        sleep(2)
        values = probe(app, "inserted")
        XCTAssertTrue((values["boxText"] ?? "").hasSuffix("リンク先ノート（p.2）"), values["boxText"] ?? "")
        shot("l4-inserted")

        // Put down (a tap elsewhere with a finger), then the link tapped with a finger: the viewer.
        app.buttons["probeReset"].tap()
        at(try XCTUnwrap(point(values, "blank"))).tap()
        sleep(1)
        values = probe(app, "put down")
        let link = try XCTUnwrap(point(values, "noteLink"))
        at(link).tap()
        XCTAssertTrue(app.descendants(matching: .any)["linkViewer"].waitForExistence(timeout: 5), "a finger tap opens the viewer")
        sleep(1)
        values = probe(app, "viewer")
        XCTAssertEqual(values["viewer"], "リンク先ノート@1", "at the linked page")
        shot("l5-viewer")
        app.buttons["linkViewerClose"].tap()
        sleep(1)
        XCTAssertFalse(app.descendants(matching: .any)["linkViewer"].exists, "× closes it")

        // A tap outside closes it too.
        at(link).tap()
        XCTAssertTrue(app.descendants(matching: .any)["linkViewer"].waitForExistence(timeout: 5))
        sleep(1)
        at(CGPoint(x: 15, y: window.frame.height / 2)).tap()
        sleep(1)
        XCTAssertFalse(app.descendants(matching: .any)["linkViewer"].exists, "a tap outside closes it")

        // A pen tap: nothing opens.
        app.buttons["probePenTapLink"].tap()
        sleep(1)
        values = probe(app, "pen tap")
        XCTAssertEqual(values["viewer"], "", "a pen tap does not open it")

        // The tab button: the note in a tab, at the page shown.
        at(link).tap()
        XCTAssertTrue(app.descendants(matching: .any)["linkViewer"].waitForExistence(timeout: 5))
        sleep(1)
        app.buttons["linkViewerOpenTab"].tap()
        sleep(3)
        values = probe(app, "tab")
        XCTAssertEqual(values["viewer"], "")
        XCTAssertEqual(values["tab"], "リンク先ノート@1", "opened as a tab at the page")
        shot("l6-tab")
    }
}
