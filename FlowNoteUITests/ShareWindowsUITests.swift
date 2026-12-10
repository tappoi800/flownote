import XCTest

/// CI only (the workflow's window check sets FLOWNOTE_WINDOWS_FILE and FLOWNOTE_SHARE_LINK):
/// a file shared to FlowNote with one window open, with two, and with FlowNote not running.
/// No new window may come, and the file goes to the window used last. The link is a
/// `flownote-ci:` link (a type only CI builds have) standing for a shared file; iOS asks
/// "Open in FlowNote?" for it, which is answered here. The app writes its windows to the file.
final class ShareWindowsUITests: XCTestCase {
    func testSharedFilesGoIntoTheWindowUsedLast() throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["FLOWNOTE_WINDOWS_FILE"], let text = env["FLOWNOTE_SHARE_LINK"], let link = URL(string: text) else {
            throw XCTSkip("the workflow's window check only")
        }
        continueAfterFailure = true
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

        func state() -> [String: String] {
            guard let line = try? String(contentsOfFile: file, encoding: .utf8) else { return [:] }
            var values: [String: String] = [:]
            for part in line.split(separator: " ") {
                let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
            }
            return values
        }
        func number(_ values: [String: String], _ key: String) -> Int { Int(values[key] ?? "") ?? -1 }

        func share(_ name: String, before: [String: String]) {
            XCUIDevice.shared.system.open(link)
            let open = springboard.buttons["Open"]
            if open.waitForExistence(timeout: 8) { open.tap() }
            sleep(10)
            let after = state()
            print("WINDOWS \(name): windows \(number(before, "connected")) -> \(number(after, "connected")), "
                  + "sessions \(number(before, "sessions")) -> \(number(after, "sessions")), "
                  + "received in \(after["received"] ?? "-"), used last \(before["lastActive"] ?? "-")")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "windows-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertFalse((after["received"] ?? "").isEmpty, "\(name): the shared file reached FlowNote")
            XCTAssertLessThanOrEqual(number(after, "sessions"), number(before, "sessions"), "\(name): no new window")
            if name != "notRunning" {
                XCTAssertLessThanOrEqual(number(after, "connected"), number(before, "connected"), "\(name): no new window")
                XCTAssertEqual(after["received"], before["lastActive"], "\(name): taken in the window used last")
            }
        }

        try? FileManager.default.removeItem(atPath: file)
        app.launchArguments = ["-FlowNoteWindowWatch", "YES"]
        app.launch()
        sleep(8)
        share("one", before: state())

        app.terminate()
        try? FileManager.default.removeItem(atPath: file)
        app.launchArguments = ["-FlowNoteWindowWatch", "YES", "-FlowNoteCISecondWindow", "YES"]
        app.launch()
        sleep(12)
        let two = state()
        XCTAssertEqual(number(two, "connected"), 2, "two windows open")
        share("two", before: two)

        let last = state()
        app.terminate()
        try? FileManager.default.removeItem(atPath: file)
        sleep(2)
        share("notRunning", before: last)
        app.terminate()
    }
}
