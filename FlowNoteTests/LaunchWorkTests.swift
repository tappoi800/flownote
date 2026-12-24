import XCTest
@testable import FlowNote

/// What the app does (and does not do) after it opens: the library kept from the last run is
/// trusted, looked over once in pieces a touch can stop, iCloud's first word changes only what is
/// different, covers are drawn for what is shown; and the last tab's closing.
final class LaunchWorkTests: XCTestCase {
    private var root: URL!
    private var kept: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("launch-\(UUID().uuidString)")
        kept = root.appendingPathExtension("json")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        library = nil
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: kept)
    }

    private func refresh(_ library: NoteLibrary) {
        let done = expectation(description: "read")
        library.refreshList { _ in done.fulfill() }
        wait(for: [done], timeout: 20)
    }

    private func wait(until done: () -> Bool, atMost seconds: TimeInterval = 10) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// The library as a new start of the app finds it: only what was kept.
    private func startAgain() -> NoteLibrary {
        let file = kept!
        library.listing.keep(in: file, root: root)
        let next = NoteLibrary(root: root, keepsListingIn: { _ in file })
        next.use(root: root, trash: next.trash, policy: .local)
        wait(until: { !next.entries.isEmpty })
        return next
    }

    /// The same as reading everything.
    private func assertRight(_ library: NoteLibrary, _ message: String = "", line: UInt = #line) {
        let truth = NoteLibrary.scanAll(root: root, open: [:], thumbnails: true)
        XCTAssertEqual(library.entries.map(\.key), truth.entries.map(\.key), message, line: line)
        XCTAssertEqual(library.entries, truth.entries, message, line: line)
        XCTAssertEqual(library.folders.map(\.path), truth.folders.map(\.path), message, line: line)
        XCTAssertEqual(library.shortcuts, truth.shortcuts, message, line: line)
    }

    private func makeLibrary() throws {
        for folder in ["化学", "物理", "数学"] { try library.createFolder(named: folder) }
        try library.createFolder(named: "有機", in: "化学")
        for (i, folder) in ["", "", "化学", "化学", "化学/有機", "化学/有機", "物理", "物理", "数学", "数学"].enumerated() {
            try library.createBlank(title: "ノート\(i)", pages: 1, in: folder)
        }
        refresh(library)
        try library.makeShortcut(to: XCTUnwrap(library.entries.first { $0.title == "ノート6" }?.id), in: "数学")
        refresh(library)
    }

    /// As the Files app (or another device) does it: the note's files changed.
    private func write(_ url: URL, pages: Int) throws {
        var toc = try NoteFileStore.readTOC(at: url)
        while toc.pages.count < pages { toc.pages.append(NotePage(id: UUID(), width: 595, height: 842, background: toc.pages[0].background, ink: nil)) }
        toc.modified = Date(timeIntervalSinceNow: 50)
        try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: url.appendingPathComponent(NoteFormat.tocFile))
    }

    private func place(_ path: String) -> URL { root.appendingPathComponent(path + ".flownote", isDirectory: true) }

    // MARK: The library kept, and looked over once

    /// The kept library is shown as it is and nothing is read; the one look over, stopped again and
    /// again by touches, finds what changed while the app was closed, all at once at its end.
    func testTheKeptLibraryIsTrustedAndLookedOverInPieces() throws {
        try makeLibrary()
        let next = startAgain()
        XCTAssertEqual(next.entries.count, 10)
        XCTAssertFalse(next.isFresh)
        pause(0.5)
        XCTAssertEqual(next.looksForTesting.whole, 0, "nothing is read at the start")
        XCTAssertEqual(next.looksForTesting.parts, 0)

        // While it was closed: one added, one changed, one renamed, one moved, one deleted; a folder renamed.
        let fm = FileManager.default
        try fm.copyItem(at: place("ノート0"), to: place("足した"))
        var toc = try NoteFileStore.readTOC(at: place("足した"))
        toc.id = UUID()
        try NoteFormat.encoder().encode(toc).write(to: place("足した").appendingPathComponent(NoteFormat.tocFile))
        try write(place("化学/ノート2"), pages: 4)
        try fm.moveItem(at: place("化学/ノート3"), to: place("化学/新しい名前"))
        try fm.moveItem(at: place("物理/ノート7"), to: place("数学/ノート7"))
        try fm.removeItem(at: place("数学/ノート8"))
        try fm.moveItem(at: root.appendingPathComponent("化学/有機"), to: root.appendingPathComponent("化学/無機"))
        let read = NoteSummaries.shared.readCount

        // (Its folders are watched only once it is looked over: nothing changed by itself yet but at the top.)
        var turns = 0
        let end = Date().addingTimeInterval(20)
        while !next.isFresh, Date() < end {
            turns += 1
            pause(0.01)
            let turn = BackgroundWork.Turn("test"), ended = expectation(description: "turn")
            if turns % 2 == 1 { DispatchQueue.global().asyncAfter(deadline: .now() + 0.0004) { turn.stop() } }
            next.goOnChecking(turn) { _ in ended.fulfill() }
            wait(for: [ended], timeout: 10)
        }
        XCTAssertTrue(next.isFresh)
        XCTAssertEqual(next.looksForTesting.whole, 0)
        XCTAssertLessThanOrEqual(NoteSummaries.shared.readCount - read, 2, "only the added and the changed note are opened")
        assertRight(next)
        XCTAssertEqual(next.entries.first { $0.title == "ノート2" }?.pageCount, 4)
        XCTAssertNotNil(next.entries.first { $0.title == "新しい名前" })
        XCTAssertEqual(next.entries.first { $0.title == "ノート7" }?.folder, "数学")
        XCTAssertEqual(next.listing.notes(in: "化学/無機").count, 2)
        XCTAssertEqual(next.shortcuts.map(\.title), ["ノート6"])
    }

    /// The check left off after every few files and gone on with comes to the same as in one go.
    func testTheCheckGoesOnWhereItWasLeftOff() throws {
        try makeLibrary()
        let looker = LibraryLooker(root: root, open: [:])
        for every in [1, 2, 3, 7] {
            let check = LibraryCheck()
            var asked = 0, goes = 0
            while !check.go(looker, entering: { _ in }, { asked += 1; return asked % (every + 1) != 0 }) {
                goes += 1
                guard goes < 1000 else { return XCTFail("never ends") }
            }
            XCTAssertGreaterThan(goes, 1)
            XCTAssertTrue(NoteListing.empty.changed(by: check.found).shows(sameAs: library.listing), "\(every)")
        }
    }

    /// Folders renamed, moved and deleted here while the check is left off half way: nothing of
    /// their old places comes back at its end.
    func testChangesWhileTheCheckIsLeftOffAreNotUndone() throws {
        try makeLibrary()
        for stopAfter in [2, 5, 8, 11, 14, 17] {
            let next = startAgain()
            // Left off after so many files.
            let check = LibraryCheck(), looker = LibraryLooker(root: root, open: [:])
            var asked = 0
            guard !check.go(looker, entering: { _ in }, { asked += 1; return asked <= stopAfter }) else { continue }
            let folder = next.folders.contains { $0.path == "物理" } ? "物理" : "力学", other = folder == "物理" ? "力学" : "物理"
            try FileManager.default.moveItem(at: root.appendingPathComponent(folder), to: root.appendingPathComponent(other))
            var look = LibraryLooker.Found()
            looker.look(in: "", into: &look, known: { $0 != other && next.folder($0) != nil })
            let base = next.listing.changed(by: look)
            check.putIn(look)
            while !check.go(looker, entering: { _ in }, { true }) {}
            let truth = NoteLibrary.scanAll(root: root, open: [:], thumbnails: true), end = base.changed(by: check.found)
            XCTAssertEqual(end.folders.map(\.path), truth.folders.map(\.path), "\(stopAfter)")
            XCTAssertEqual(end.entries.map(\.key), truth.entries.map(\.key), "\(stopAfter)")
            refresh(library)
        }
    }

    /// Nothing is read before it is known where the notes are; then the kept library is shown.
    func testNothingIsReadBeforeThePlaceIsKnown() throws {
        try makeLibrary()
        library.listing.keep(in: kept, root: root)
        let file = kept!, next = NoteLibrary(root: root, keepsListingIn: { _ in file })
        next.awaitsPlace = true
        next.lookWhenShown()
        pause(0.4)
        XCTAssertTrue(next.entries.isEmpty)
        next.use(root: root, trash: next.trash, policy: .local)
        wait(until: { !next.entries.isEmpty })
        pause(0.4)
        XCTAssertEqual(next.looksForTesting.whole, 0)
        // Nothing kept: read at once, as it is shown.
        try FileManager.default.removeItem(at: kept)
        let bare = NoteLibrary(root: root, keepsListingIn: { _ in file })
        bare.awaitsPlace = true
        bare.lookWhenShown()
        bare.use(root: root, trash: bare.trash, policy: .local)
        wait(until: { !bare.entries.isEmpty })
        XCTAssertEqual(bare.looksForTesting.whole, 1)
        assertRight(bare)
    }

    // MARK: Single changes

    /// Each change here (and in the Files app, in a folder watched) looks only at where it was.
    func testChangesLookOnlyWhereTheyAre() throws {
        try makeLibrary()
        let whole = library.looksForTesting.whole
        func settle() { pause(1.2) }
        settle()
        try library.createBlank(title: "新しい", pages: 2, in: "物理")
        settle()
        assertRight(library, "added")
        _ = try library.rename(place("物理/新しい"), to: "名前を変えた")
        settle()
        assertRight(library, "renamed")
        _ = try library.move(place("物理/名前を変えた"), into: "化学/有機")
        settle()
        assertRight(library, "moved")
        _ = try library.move(root.appendingPathComponent("化学/有機"), into: "数学")
        settle()
        assertRight(library, "a folder moved with what is in it")
        _ = try library.renameFolder(root.appendingPathComponent("数学"), to: "算数")
        settle()
        assertRight(library, "a folder renamed")
        try library.delete(place("物理/ノート6"))
        settle()
        assertRight(library, "deleted (its shortcut with it)")
        XCTAssertTrue(library.shortcuts.isEmpty)
        try library.restore(XCTUnwrap(library.trashed().first))
        settle()
        assertRight(library, "put back")
        XCTAssertEqual(library.shortcuts.count, 1)
        try library.deleteFolder(root.appendingPathComponent("算数/有機"))
        settle()
        assertRight(library, "a folder deleted")
        // From outside, one after another.
        for n in 0..<5 { try FileManager.default.copyItem(at: place("ノート0"), to: place("化学/写し\(n)")) }
        settle()
        assertRight(library, "copied in by the Files app")
        XCTAssertEqual(library.looksForTesting.whole, whole, "the whole library was never read again")
    }

    /// The first word from iCloud in a run (made up here): notes known and as they were are no
    /// news, whatever iCloud's own state of them; new, changed, renamed, moved and deleted ones are.
    func testICloudsFirstWordIsOnlyNewsWhereSomethingIsDifferent() {
        typealias Item = CloudWatcher.Item
        func item(_ changed: Double, _ size: Int64 = 10, here: String = "current", uploading: Bool = false) -> Item {
            Item(here: here, changed: Date(timeIntervalSince1970: changed), size: size, uploading: uploading)
        }
        let keys = (0..<1570).map { "/n/\($0).flownote" }
        let last = Dictionary(uniqueKeysWithValues: keys.map { ($0, item(1)) })
        XCTAssertEqual(CloudWatcher.firstNews(last, kept: last, listed: Set(keys)), [])
        // Nothing kept of iCloud's last word (the first run of this build): the library knows them all.
        XCTAssertEqual(CloudWatcher.firstNews(last, kept: [:], listed: Set(keys)), [])
        // On their way up: no news.
        XCTAssertEqual(CloudWatcher.firstNews(last.mapValues { _ in item(1, uploading: true) }, kept: last, listed: Set(keys)), [])
        XCTAssertEqual(CloudWatcher.firstNews(last, kept: last, listed: Set(keys), unread: ["/n/8.flownote"]), ["/n/8.flownote"], "it may have arrived")
        XCTAssertEqual(CloudWatcher.firstNews([:], kept: last, listed: Set(keys)), [], "iCloud not ready is not a library emptied")

        var now = last
        now["/n/new.flownote"] = item(5)
        now["/n/3.flownote"] = item(9)                       // changed on another device
        now["/n/4.flownote"] = item(1, 11)
        now["/n/5.flownote"] = nil                           // deleted
        now["/n/6.flownote"] = nil                           // renamed
        now["/n/renamed.flownote"] = item(1)
        now["/n/7.flownote"] = nil                           // moved
        now["/n/棚/7.flownote"] = item(1)
        XCTAssertEqual(CloudWatcher.firstNews(now, kept: last, listed: Set(keys)),
                       ["/n/new.flownote", "/n/3.flownote", "/n/4.flownote", "/n/5.flownote", "/n/6.flownote", "/n/renamed.flownote", "/n/7.flownote", "/n/棚/7.flownote"])

        // Later in the run: how far an upload is changes nothing here.
        XCTAssertFalse(item(1, uploading: true).isNews(after: item(1)))
        XCTAssertTrue(item(2).isNews(after: item(1)))
        XCTAssertTrue(item(1).isNews(after: item(1, here: "not downloaded")), "it has arrived")
        XCTAssertTrue(item(1).isNews(after: nil))
    }

    /// iCloud's news reaches the library note by note, and comes to what is really there.
    func testNewsOfSingleNotesIsPutIn() throws {
        try makeLibrary()
        pause(0.8)
        let whole = library.looksForTesting.whole, before = library.listing, told = expectation(description: "told")
        told.isInverted = true
        let observer = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { _ in told.fulfill() }
        // News of every note, nothing really different: looked at, nothing told.
        library.notesChanged(keys: Set(library.entries.map(\.key)))
        wait(for: [told], timeout: 1.5)
        NotificationCenter.default.removeObserver(observer)
        XCTAssertTrue(library.listing === before)

        let fm = FileManager.default
        try write(place("化学/ノート2"), pages: 3)
        try fm.moveItem(at: place("物理/ノート7"), to: place("数学/ノート7"))
        try fm.removeItem(at: place("数学/ノート8"))
        try fm.createDirectory(at: root.appendingPathComponent("新しい棚/中"), withIntermediateDirectories: true)
        try fm.copyItem(at: place("ノート1"), to: place("新しい棚/中/来たノート"))
        library.notesChanged(keys: Set(["化学/ノート2", "物理/ノート7", "数学/ノート7", "数学/ノート8", "新しい棚/中/来たノート"].map { NoteLibrary.key(place($0)) }))
        pause(1.5)
        assertRight(library)
        XCTAssertEqual(library.looksForTesting.whole, whole)

        // What iCloud last said is kept by places.
        let file = root.appendingPathExtension("cloud"), key = NoteLibrary.key(place("化学/ノート2"))
        defer { try? fm.removeItem(at: file) }
        let item = CloudWatcher.Item(here: "current", changed: Date(timeIntervalSince1970: 3.25), size: 7, uploading: false)
        CloudWatcher.keep([key: item], root, in: file)
        XCTAssertEqual(CloudWatcher.kept(root, in: file), [key: item])
        XCTAssertEqual(CloudWatcher.kept(URL(fileURLWithPath: "/else"), in: file).keys.first, "/else/化学/ノート2.flownote")
    }

    // MARK: One job at a time

    func testJobsRunOneAtATimeInOrderAndStopForATouch() {
        let work = BackgroundWork()
        work.screenShown()
        UserActivity.shared.touched(down: true)
        var log: [String] = [], running = 0
        func job(_ name: String, steps: Int) -> BackgroundWork.Job {
            var left = steps
            return .init(quiet: { 0.3 }, run: { turn, done in
                running += 1
                XCTAssertEqual(running, 1, "never two at once")
                DispatchQueue.global().async {
                    while left > 0, turn.mayGoOn {
                        usleep(20_000)
                        left -= 1
                    }
                    DispatchQueue.main.async {
                        running -= 1
                        log.append("\(name) \(left == 0 ? "done" : "left")")
                        done(left == 0)
                    }
                }
            })
        }
        work.add(.tidying, job("tidy", steps: 2))
        work.add(.libraryCheck, job("check", steps: 30))
        work.add(.cloudCheck, job("cloud", steps: 2))
        pause(0.6)
        XCTAssertEqual(log, [], "touched: nothing starts")
        UserActivity.shared.touched(down: false)
        wait(until: { work.isWorkingForTesting })
        pause(0.15)
        UserActivity.shared.moved()
        wait(until: { !log.isEmpty })
        XCTAssertEqual(log, ["check left"])
        wait(until: { log.count >= 4 })
        XCTAssertEqual(log, ["check left", "check done", "cloud done", "tidy done"])
        // What needs charging waits for it.
        var may = false
        work.add(.leftCovers, .init(quiet: { 0 }, allowed: { may }, run: { _, done in log.append("covers"); done(true) }))
        pause(0.5)
        XCTAssertEqual(log.count, 4)
        may = true
        work.look()
        wait(until: { log.count == 5 })
        XCTAssertEqual(log.last, "covers")
    }

    // MARK: Covers

    /// A cover that is stopped is not written; drawn, only that note's picture changes.
    func testACoverStoppedIsNotWritten() throws {
        try makeLibrary()
        pause(1.2)  // (what was told of the folders made is looked at)
        let entry = try XCTUnwrap(library.entries.first)
        try? FileManager.default.removeItem(at: entry.thumbnailURL)
        var asked = 0
        XCTAssertFalse(NoteThumbnail.writeMissing(for: entry.url, mayGoOn: { asked += 1; return asked < 3 }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.thumbnailURL.path))
        XCTAssertTrue(NoteThumbnail.writeMissing(for: entry.url))
        var changed = 0, covers = Set<String>()
        let all = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { _ in changed += 1 }
        let one = NotificationCenter.default.addObserver(forName: .flowNoteCoversChanged, object: library, queue: .main) { covers.formUnion($0.userInfo?["notes"] as? Set<String> ?? []) }
        defer { [all, one].forEach(NotificationCenter.default.removeObserver) }
        let parts = library.looksForTesting.parts
        library.coverDrawn(entry.url)
        wait(until: { !covers.isEmpty })
        XCTAssertEqual(covers, [entry.key])
        XCTAssertNotNil(library.entry(at: entry.url)?.cover)
        XCTAssertEqual(changed, 0, "the lists are not made again")
        XCTAssertEqual(library.looksForTesting.parts, parts, "nothing is looked at")
    }

    // MARK: The record of the start

    func testNothingIsRecordedWhenItIsOff() {
        XCTAssertFalse(LaunchLog.isOn)
        XCTAssertNil(LaunchLog.begin("x"))
        XCTAssertEqual(LaunchLog.section("y") { 3 }, 3)
    }

    // MARK: The last tab closed

    private func window(_ id: String) -> (UIWindow, RootViewController) {
        let root = RootViewController(sessionID: id)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        window.rootViewController = root
        window.isHidden = false
        return (window, root)
    }

    /// The last tab's close button: the same fade as the home button, the home screen without the
    /// tab, what was just written saved. Another note opened during the fade is shown.
    func testClosingTheLastTabFadesLikeTheHomeButton() throws {
        let shared = NoteLibrary.shared, store = TabSessionStore(defaults: .standard)
        let last = UserDefaults.standard.data(forKey: TabSessionStore.lastKey), id = "閉じる試験"
        defer {
            for entry in shared.list() where entry.title.hasPrefix("閉じる試験") { try? shared.delete(entry.url) }
            store.forget(window: id)
            UserDefaults.standard.set(last, forKey: TabSessionStore.lastKey)
        }
        store.forget(window: id)
        UserDefaults.standard.removeObject(forKey: TabSessionStore.lastKey)
        let urls = try (1...3).map { try shared.createBlank(title: "閉じる試験\($0)", pages: 2) }
        let (window, root) = window(id)
        defer { window.isHidden = true }
        wait(until: { !root.ciRestoring })
        func open(_ url: URL) {
            let opened = expectation(description: "open")
            root.openNote(at: url) { opened.fulfill() }
            wait(for: [opened], timeout: 20)
            pause(0.6)
        }
        func write() throws {
            let editor = try XCTUnwrap(root.ciEditor), at = CGPoint(x: editor.view.bounds.midX, y: editor.view.bounds.midY)
            func sample(_ i: Int) -> PencilStrokeRecognizer.Sample {
                .init(location: CGPoint(x: at.x + CGFloat(i) * 6, y: at.y + CGFloat(i % 2) * 5), time: CACurrentMediaTime() + Double(i) * 0.008, force: 0.5)
            }
            editor.handle(.down, [sample(0)])
            for i in 1..<14 { editor.handle(.move, [sample(i)]) }
            editor.handle(.up, [sample(14)])
        }
        func strokes(_ url: URL) throws -> Int {
            NoteDocument.saveQueue.sync {}
            return try NoteDocument(url: url).toc.pages.indices.reduce(0) { try $0 + NoteDocument(url: url).ink($1).count }
        }

        // Two tabs: the one closed goes, the other is shown, with no fade.
        open(urls[0])
        open(urls[1])
        root.ciTapClose(1)
        XCTAssertFalse(root.fadeForCI.running)
        wait(until: { root.ciTabs.titles.count == 1 })
        XCTAssertEqual(root.ciTabs.selected, 0)

        // The last one, right after a stroke: it fades, the home screen has no tab, the stroke is kept.
        pause(0.5)
        try write()
        root.ciTapClose(0)
        root.ciTapClose(0)  // (tapped twice)
        var faded = false
        wait(until: { faded = faded || root.fadeForCI.running; return faded && root.ciTabs.titles.isEmpty }, atMost: 5)
        XCTAssertTrue(faded, "as with the home button")
        XCTAssertEqual(root.ciTabs.titles, [])
        XCTAssertNil(root.ciTabs.selected)
        wait(until: { !root.fadeForCI.running })
        XCTAssertFalse(root.fadeForCI.running)
        pause(0.5)
        XCTAssertEqual(try strokes(urls[0]), 1, "what was just written is there")

        // Another note opened while it fades.
        open(urls[1])
        root.ciTapClose(0)
        wait(until: { root.fadeForCI.running && root.ciTabs.titles.isEmpty }, atMost: 5)
        open(urls[2])
        XCTAssertEqual(root.ciTabs.titles, ["閉じる試験3"])
        XCTAssertEqual(root.ciOpenNote?.title, "閉じる試験3")
        XCTAssertFalse(root.fadeForCI.running && root.ciEditor == nil)

        // Closed, and another one opened before the fade begins: that one is shown.
        root.ciTapClose(0)
        open(urls[1])
        wait(until: { root.ciTabs.titles == ["閉じる試験2"] })
        XCTAssertEqual(root.ciTabs.titles, ["閉じる試験2"])
        XCTAssertEqual(root.ciOpenNote?.title, "閉じる試験2")
        root.ciCloseAllTabs()
    }

    /// Tabs closed one right after another: always the ones whose close marks were pressed.
    func testTabsClosedQuicklyAreTheOnesPressed() throws {
        let shared = NoteLibrary.shared, store = TabSessionStore(defaults: .standard)
        let last = UserDefaults.standard.data(forKey: TabSessionStore.lastKey), id = "続けて閉じる"
        defer {
            for entry in shared.list() where entry.title.hasPrefix("続けて閉じる") { try? shared.delete(entry.url) }
            store.forget(window: id)
            UserDefaults.standard.set(last, forKey: TabSessionStore.lastKey)
        }
        store.forget(window: id)
        UserDefaults.standard.removeObject(forKey: TabSessionStore.lastKey)
        let urls = try (1...5).map { try shared.createBlank(title: "続けて閉じる\($0)", pages: 1) }
        let (window, root) = window(id)
        defer { window.isHidden = true }
        wait(until: { !root.ciRestoring })
        for url in urls {
            let opened = expectation(description: "open")
            root.openNote(at: url, newTab: true) { opened.fulfill() }
            wait(for: [opened], timeout: 20)
            pause(0.3)
        }
        let ids = root.ciTabIDs
        XCTAssertEqual(ids.count, 5)
        root.ciTapClose(id: ids[1])
        root.ciTapClose(id: ids[1])  // (tapped twice: the next one stays)
        root.ciTapClose(id: ids[2])
        root.ciTapClose(id: ids[4])  // the open one
        wait(until: { root.ciTabIDs.count == 2 && root.ciTabs.selected == 1 })
        pause(0.5)
        XCTAssertEqual(root.ciTabs.titles, ["続けて閉じる1", "続けて閉じる4"])
        XCTAssertEqual(root.ciOpenNote?.title, "続けて閉じる4")
        root.ciCloseAllTabs()
    }

    /// A tab that is not the open one closed: the note on screen is not touched.
    func testClosingAnotherTabLeavesTheScreenAlone() throws {
        let shared = NoteLibrary.shared, store = TabSessionStore(defaults: .standard)
        let last = UserDefaults.standard.data(forKey: TabSessionStore.lastKey), id = "ほかを閉じる"
        defer {
            for entry in shared.list() where entry.title.hasPrefix("ほかを閉じる") { try? shared.delete(entry.url) }
            store.forget(window: id)
            UserDefaults.standard.set(last, forKey: TabSessionStore.lastKey)
        }
        store.forget(window: id)
        UserDefaults.standard.removeObject(forKey: TabSessionStore.lastKey)
        let urls = try (1...3).map { try shared.createBlank(title: "ほかを閉じる\($0)", pages: 6) }
        let (window, root) = window(id)
        defer { window.isHidden = true }
        wait(until: { !root.ciRestoring })
        // The second note open in two tabs, the last one shown.
        for url in [urls[0], urls[1], urls[2], urls[1]] {
            let opened = expectation(description: "open")
            root.openNote(at: url, newTab: true) { opened.fulfill() }
            wait(for: [opened], timeout: 20)
            pause(0.3)
        }
        root.ciSelect(1)
        pause(0.5)
        let editor = try XCTUnwrap(root.ciEditor), note = try XCTUnwrap(root.ciOpenNote)
        let at = CGPoint(x: editor.view.bounds.midX, y: editor.view.bounds.midY)
        func sample(_ i: Int, down: CGFloat = 0) -> PencilStrokeRecognizer.Sample {
            .init(location: CGPoint(x: at.x + CGFloat(i) * 6, y: at.y + down + CGFloat(i % 2) * 5), time: CACurrentMediaTime() + Double(i) * 0.008, force: 0.5)
        }
        editor.handle(.down, [sample(0)])
        for i in 1..<14 { editor.handle(.move, [sample(i)]) }
        editor.handle(.up, [sample(14)])
        editor.finishLiftsForTesting()
        editor.flushEdits()
        XCTAssertTrue(note.canUndo)
        editor.setZoomForTesting(1.5)
        editor.contentOffsetForTesting = CGPoint(x: 40, y: 900)
        // A stroke half written goes on.
        let strokes = editor.sceneStrokeCount
        editor.handle(.down, [sample(0, down: 200)])
        for i in 1..<7 { editor.handle(.move, [sample(i, down: 200)]) }

        let ids = root.ciTabIDs
        for (gone, selected) in [(ids[3], 1), (ids[0], 0), (ids[2], 0)] {
            root.ciTapClose(id: gone)
            XCTAssertFalse(root.ciTabIDs.contains(gone))
            XCTAssertEqual(root.ciTabs.selected, selected)
            XCTAssertTrue(root.ciEditor === editor)
            XCTAssertTrue(root.ciOpenNote === note)
            XCTAssertEqual(editor.contentOffsetForTesting, CGPoint(x: 40, y: 900))
            XCTAssertEqual(editor.zoomScaleNowForTesting, 1.5, accuracy: 0.001)
            XCTAssertTrue(note.canUndo)
            XCTAssertTrue(editor.isWriting)
        }
        for i in 7..<14 { editor.handle(.move, [sample(i, down: 200)]) }
        editor.handle(.up, [sample(14, down: 200)])
        editor.finishLiftsForTesting()
        XCTAssertEqual(editor.sceneStrokeCount, strokes + 1)
        pause(0.3)
        XCTAssertTrue(shared.openDocument(note.id) === note, "still open, though its other tab was closed")
        root.ciCloseAllTabs()
    }
}
