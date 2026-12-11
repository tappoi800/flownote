import XCTest

/// CI only (the workflow's window check sets FLOWNOTE_WINDOWS_FILE and FLOWNOTE_SHARE_LINK):
/// a file shared to FlowNote with one window open, with two, and with FlowNote not running.
/// No new window may come, and the file goes to the window used last. The link is a
/// `flownote-ci:` link (a type only CI builds have) standing for a shared file; iOS asks
/// "Open in FlowNote?" for it, which is answered here. The app shows its windows on a label.
final class ShareWindowsUITests: XCTestCase {
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Taps the first element called `label` in any of `apps` (Files, its share sheet, SpringBoard).
    @discardableResult
    private func tap(_ label: String, in apps: [XCUIApplication], timeout: TimeInterval = 8, long: Bool = false) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for app in apps {
                let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
                if let element = matches.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                    if long { element.press(forDuration: 1.2) } else { element.tap() }
                    return true
                }
            }
            usleep(300_000)
        } while Date() < end
        print("WINDOWS files: no \"\(label)\" on screen")
        return false
    }

    /// Files → On My iPad → FlowNote → ci-share (held) → Share → FlowNote.
    private func shareFromFiles() {
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        files.launch()
        sleep(4)
        shot("files-1-launched")
        tap("Browse", in: [files], timeout: 3)
        tap("On My iPad", in: [files])
        sleep(2)
        tap("FlowNote", in: [files])
        sleep(3)
        shot("files-2-folder")
        guard tap("ci-share", in: [files], long: true) else { return shot("files-x-no-file") }
        sleep(2)
        shot("files-3-menu")
        guard tap("Share", in: [files]) else { return shot("files-x-no-share") }
        sleep(3)
        shot("files-4-sheet")
        if !tap("FlowNote", in: [files, springboard]) { shot("files-x-no-flownote") }
        sleep(2)
        if springboard.buttons["Open"].exists { springboard.buttons["Open"].tap() }
        shot("files-5-after")
    }

    func testSharedFilesGoIntoTheWindowUsedLast() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["FLOWNOTE_WINDOWS_FILE"] != nil, let text = env["FLOWNOTE_SHARE_LINK"], let link = URL(string: text) else {
            throw XCTSkip("the workflow's window check only")
        }
        continueAfterFailure = true
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

        // The app shows its windows on a tiny label on each window (CI builds only).
        func state() -> [String: String] {
            let label = app.staticTexts["ci-windows"].firstMatch
            guard label.waitForExistence(timeout: 5) else { return [:] }
            let line = label.label
            var values: [String: String] = [:]
            for part in line.split(separator: " ") {
                let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
            }
            return values
        }
        func number(_ values: [String: String], _ key: String) -> Int { Int(values[key] ?? "") ?? -1 }

        func share(_ name: String, before: [String: String], start: String) {
            XCUIDevice.shared.system.open(link)
            let open = springboard.buttons["Open"]
            if open.waitForExistence(timeout: 8) { open.tap() }
            sleep(10)
            let after = state()
            print("WINDOWS \(name): windows \(number(before, "connected")) -> \(number(after, "connected")), "
                  + "sessions \(number(before, "sessions")) -> \(number(after, "sessions")), "
                  + "received in \(after["received"] ?? "-"), used last \(before["lastActive"] ?? "-"), "
                  + "started at \(after["start"] ?? "-") (expected \(start)), folders opened \(after["ciFolder"] ?? "-"), "
                  + "tabs read back \(before["restore"] ?? "-") -> \(after["restore"] ?? "-")")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "windows-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertFalse((after["received"] ?? "").isEmpty, "\(name): the shared file reached FlowNote")
            XCTAssertLessThanOrEqual(number(after, "sessions"), number(before, "sessions"), "\(name): no new window")
            XCTAssertEqual(after["start"], start, "\(name): 読み込み先 starts at the folder open in the window that took it")
            if name != "notRunning" {
                XCTAssertLessThanOrEqual(number(after, "connected"), number(before, "connected"), "\(name): no new window")
                XCTAssertEqual(after["received"], before["lastActive"], "\(name): taken in the window used last")
            }
        }

        // A PDF shared from the Files app (FlowNote's own folder there has ci-share.pdf, put by
        // the workflow): Share → FlowNote, as a user does it.
        app.launchArguments = ["-FlowNoteWindowWatch", "YES"]
        app.launch()
        sleep(8)
        let beforeFiles = state()
        shareFromFiles()
        sleep(10)
        app.activate()
        let afterFiles = state()
        print("WINDOWS files: windows \(number(beforeFiles, "connected")) -> \(number(afterFiles, "connected")), "
              + "sessions \(number(beforeFiles, "sessions")) -> \(number(afterFiles, "sessions")), "
              + "received in \(afterFiles["received"] ?? "-"), used last \(beforeFiles["lastActive"] ?? "-"), "
              + "started at \(afterFiles["start"] ?? "-") (expected Documents)")
        XCTAssertEqual(afterFiles["start"], "Documents", "files: 書類 itself shown: Documents")
        XCTAssertFalse((afterFiles["received"] ?? "").isEmpty, "files: the shared PDF reached FlowNote")
        XCTAssertLessThanOrEqual(number(afterFiles, "sessions"), number(beforeFiles, "sessions"), "files: no new window")
        XCTAssertEqual(afterFiles["received"], beforeFiles["lastActive"], "files: taken in the window used last")

        // One window with a folder three down open: that folder.
        let deep = "化学/化学熱力学/第1回"
        app.terminate()
        app.launchArguments = ["-FlowNoteWindowWatch", "YES", "-FlowNoteCIOpenFolders", deep]
        app.launch()
        // The folder opens once the remembered tabs are back (slow with a library of 400 notes).
        var one = state()
        for _ in 0..<90 where !(one["ciFolder"] ?? "").hasPrefix("opened") {
            sleep(1)
            one = state()
        }
        XCTAssertEqual(one["lastActiveStart"], deep, "one: the folder is open (\(one["ciFolder"] ?? "-"), tabs read back \(one["restore"] ?? "-"))")
        share("one", before: one, start: deep)

        app.terminate()
        // Two windows, each with a folder of its own open: the one of the window used last.
        let other = "物理/力学"
        app.launchArguments = ["-FlowNoteWindowWatch", "YES", "-FlowNoteCISecondWindow", "YES",
                               "-FlowNoteCIOpenFolders", "\(deep)|\(other)"]
        app.launch()
        sleep(12)
        let two = state()
        XCTAssertEqual(number(two, "connected"), 2, "two windows open")
        let twoStart = two["lastActiveStart"] ?? "-"
        XCTAssertTrue([deep, other].contains(twoStart), "two: the window used last has its folder open (\(twoStart))")
        share("two", before: two, start: twoStart)

        let last = state()
        app.terminate()
        sleep(2)
        // Not running: it starts on 書類 (no folder open): Documents.
        share("notRunning", before: last, start: "Documents")
        app.terminate()
    }
}
