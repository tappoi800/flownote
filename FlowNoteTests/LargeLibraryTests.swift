import XCTest
@testable import FlowNote

/// What keeps a library of thousands of notes light: only changed notes are read again, lists are
/// told once and change only the rows that differ, covers are kept up to a limit.
final class LargeLibraryTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("large-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        library = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func refresh() {
        let done = expectation(description: "read")
        library.refreshList { _ in done.fulfill() }
        wait(for: [done], timeout: 20)
    }

    private func wait(until done: () -> Bool, atMost seconds: TimeInterval = 10) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    // MARK: Reading the library

    func testOnlyChangedNotesAreReadAgain() throws {
        try library.createFolder(named: "化学")
        let urls = try (0..<12).map { try library.createBlank(title: "ノート\($0)", pages: 1, in: $0 % 2 == 0 ? "化学" : "") }
        _ = library.list()
        let before = NoteSummaries.shared.readCount
        XCTAssertEqual(library.list().count, 12)
        XCTAssertEqual(NoteSummaries.shared.readCount, before, "nothing changed: nothing is read")

        // One note written by someone else (the Files app, another device): only it is read.
        var toc = try NoteFileStore.readTOC(at: urls[3])
        toc.modified = Date(timeIntervalSinceNow: 100)
        toc.pages.append(toc.pages[0])
        try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: urls[3].appendingPathComponent(NoteFormat.tocFile))
        let now = library.list()
        XCTAssertEqual(NoteSummaries.shared.readCount, before + 1)
        XCTAssertEqual(now.first?.title, "ノート3", "newest first")
        XCTAssertEqual(now.first?.pageCount, 2)

        // Moved with its folder: the same files, nothing to read.
        try FileManager.default.moveItem(at: root.appendingPathComponent("化学"), to: root.appendingPathComponent("物理"))
        XCTAssertEqual(library.list().filter { $0.folder == "物理" }.count, 6)
        XCTAssertEqual(NoteSummaries.shared.readCount, before + 1)
    }

    /// The summaries kept between runs say what the files say.
    func testSummariesAreKeptBetweenRuns() throws {
        let url = try library.createBlank(title: "保存", pages: 3)
        let file = root.appendingPathComponent(".summaries.json")
        let first = NoteSummaries(file: file)
        let made = try XCTUnwrap(first.summary(of: url))
        XCTAssertEqual(made.pages, 3)
        wait(until: { FileManager.default.fileExists(atPath: file.path) })
        let second = NoteSummaries(file: file)
        XCTAssertEqual(second.summary(of: url), made)
        XCTAssertEqual(second.readCount, 0, "from the file, not from the note")
        XCTAssertEqual(try NoteFileStore.readTOC(at: url).id, made.id)
    }

    func testListsAreToldOnceForManyChangesAndNotForNone() throws {
        try library.createBlank(title: "A", pages: 1)
        refresh()
        wait(until: { self.library.entries.first?.cover != nil })  // its cover drawn
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        var told = 0
        let observer = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { _ in told += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        for _ in 0..<10 { library.changed() }
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(told, 0, "nothing is different")
        refresh()

        // Twenty notes put in one after another from outside (the Files app): shown by themselves.
        let source = library.entries[0].url
        for n in 0..<20 {
            let copy = root.appendingPathComponent("写し\(n).\(NoteFormat.fileExtension)")
            try FileManager.default.copyItem(at: source, to: copy)
            var toc = try NoteFileStore.readTOC(at: copy)
            toc.id = UUID()
            try NoteFormat.encoder().encode(toc).write(to: copy.appendingPathComponent(NoteFormat.tocFile))
        }
        wait(until: { self.library.entries.count == 21 })
        XCTAssertEqual(library.entries.count, 21)
        XCTAssertLessThanOrEqual(told, 3, "not once for each note")
    }

    func testNotesAreFoundByIdPlaceAndFolder() throws {
        try library.createFolder(named: "化学")
        let inside = try library.createBlank(title: "有機", pages: 1, in: "化学")
        let top = try library.createBlank(title: "予定", pages: 1)
        refresh()
        let id = try XCTUnwrap(library.id(of: inside))
        XCTAssertEqual(library.url(of: id).map(NoteLibrary.key), NoteLibrary.key(inside))
        XCTAssertEqual(library.entry(at: top)?.title, "予定")
        XCTAssertEqual(library.listing.notes(in: "化学").map(\.title), ["有機"])
        XCTAssertEqual(library.listing.notes(in: "").map(\.title), ["予定"])
        XCTAssertEqual(library.folder("化学")?.name, "化学")
        XCTAssertNil(library.url(of: UUID()))
        XCTAssertFalse(library.contains(note: UUID()))

        // A shortcut is its note's entry in the other folder, and goes with the note.
        try library.makeShortcut(to: id, in: "")
        refresh()
        let shortcut = try XCTUnwrap(library.listing.shortcuts(in: "").first)
        XCTAssertEqual(shortcut.id, id)
        XCTAssertTrue(shortcut.isShortcut)
        XCTAssertNotEqual(HomeItem.note(shortcut).key, HomeItem.note(try XCTUnwrap(library.entry(id))).key)
        try library.delete(inside)
        refresh()
        XCTAssertTrue(library.shortcuts.isEmpty)
        XCTAssertNil(library.url(of: id))
    }

    /// The order by the names' places is the order by the names.
    func testTheOrderIsTheSameWithPlaces() throws {
        try library.createFolder(named: "第2回")
        for name in ["第10回", "第2回 b", "第2回 a", "abc", "ABC 2", "あ", "ア", "漢字", "Z", "10", "9"] { try library.createBlank(title: name, pages: 1) }
        refresh()
        let items = library.folders.map(HomeItem.folder) + library.entries.map(HomeItem.note)
        XCTAssertFalse(items.contains { $0.namePlace < 0 })
        let plain = items.map { item -> HomeItem in
            switch item {
            case .note(var entry): entry.namePlace = -1; return .note(entry)
            case .folder(var folder): folder.namePlace = -1; return .folder(folder)
            }
        }
        for sort in HomeSort.allCases {
            for ascending in [true, false] {
                var options = HomeViewOptions()
                options.sort = sort
                options.ascending = ascending
                XCTAssertEqual(options.arrange(items).map(\.title), options.arrange(plain).map(\.title), "\(sort) \(ascending)")
            }
        }
    }

    // MARK: Kept between runs

    func testTheListingIsKeptBetweenRuns() throws {
        try library.createFolder(named: "化学")
        try library.createFolder(named: "有機", in: "化学")
        let inside = try library.createBlank(title: "講義 第2回", pages: 2, in: "化学/有機")
        try library.createBlank(title: "予定", pages: 1)
        refresh()
        try library.makeShortcut(to: try XCTUnwrap(library.id(of: inside)), in: "")
        refresh()
        let file = root.deletingLastPathComponent().appendingPathComponent("kept-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        library.listing.keep(in: file, root: library.root)
        let kept = try XCTUnwrap(NoteListing(kept: file, root: library.root))
        XCTAssertTrue(kept.shows(sameAs: NoteListing(entries: library.entries, folders: library.folders.sorted { $0.path < $1.path },
                                                     shortcuts: library.shortcuts)) || kept.shows(sameAs: library.listing))
        XCTAssertEqual(kept.entry(at: NoteLibrary.key(inside))?.pageCount, 2)
        XCTAssertEqual(kept.shortcuts(in: "").map(\.title), ["講義 第2回"])
        // The app's own folder has another path after an update: the same notes there.
        let elsewhere = URL(fileURLWithPath: "/another/Documents")
        XCTAssertEqual(NoteListing(kept: file, root: elsewhere)?.notes(in: "化学/有機").first?.key, "/another/Documents/化学/有機/講義 第2回.flownote")
        // Damaged, of another form, missing: as none.
        try Data("{\"form\":1,\"notes\":[{".utf8).write(to: file)
        XCTAssertNil(NoteListing(kept: file, root: library.root))
        try Data("{\"form\":2,\"notes\":[],\"folders\":[],\"shortcuts\":[]}".utf8).write(to: file)
        XCTAssertNil(NoteListing(kept: file, root: library.root))
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(NoteListing(kept: file, root: library.root))
    }

    /// Each window gets its own tabs back, in order, with only the shown one's note opened; tabs
    /// remembered by an earlier build (ids only) come back too; notes moved or deleted meanwhile.
    func testWindowsGetTheirTabsBack() throws {
        let shared = NoteLibrary.shared
        let store = TabSessionStore(defaults: .standard), last = UserDefaults.standard.data(forKey: TabSessionStore.lastKey)
        let windows = ["窓試験-1", "窓試験-2", "窓試験-3"]
        defer {
            for entry in shared.list() where entry.title.hasPrefix("窓試験") { try? shared.delete(entry.url) }
            try? FileManager.default.removeItem(at: shared.root.appendingPathComponent("窓試験の棚"))
            windows.forEach(store.forget)
            UserDefaults.standard.set(last, forKey: TabSessionStore.lastKey)
        }
        try? FileManager.default.removeItem(at: shared.root.appendingPathComponent("窓試験の棚"))
        try shared.createFolder(named: "窓試験の棚")
        let urls = try (1...5).map { try shared.createBlank(title: "窓試験\($0)", pages: 3) }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var made: [UIWindow] = []
        func window(_ id: String) -> RootViewController {
            let root = RootViewController(sessionID: id)
            let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
            window.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
            window.rootViewController = root
            window.isHidden = false
            made.append(window)
            return root
        }
        func close(_ root: RootViewController) {
            // As the app being closed: what it had open is let go, its memory stays.
            root.view.window?.isHidden = true
            root.view.window?.rootViewController = nil
        }
        func open(_ root: RootViewController, _ url: URL) {
            let opened = expectation(description: url.lastPathComponent)
            root.openNote(at: url, newTab: true) { opened.fulfill() }
            wait(for: [opened], timeout: 20)
        }
        let one = window(windows[0]), two = window(windows[1])
        wait(until: { !one.ciRestoring && !two.ciRestoring })
        for i in [0, 1, 2] { open(one, urls[i]) }
        for i in [3, 1] { open(two, urls[i]) }
        one.ciSelect(1)
        one.saveSession()
        two.saveSession()
        close(one)
        close(two)

        // The next run: each its own.
        let again = window(windows[0]), other = window(windows[1])
        XCTAssertEqual(again.ciTabs.titles, ["窓試験1", "窓試験2", "窓試験3"], "the names at once")
        wait(until: { again.ciTabs.selected != nil && other.ciTabs.selected != nil })
        XCTAssertEqual(again.ciTabs.titles, ["窓試験1", "窓試験2", "窓試験3"])
        XCTAssertEqual(again.ciTabs.selected, 1)
        XCTAssertEqual(again.ciOpenNote?.title, "窓試験2")
        XCTAssertEqual(again.ciOpenedTabs, 1, "only the one shown")
        XCTAssertEqual(other.ciTabs.titles, ["窓試験4", "窓試験2"])
        XCTAssertEqual(other.ciTabs.selected, 1)
        // Another tab chosen: its note is opened then.
        again.ciSelect(2)
        wait(until: { again.ciTabs.selected == 2 })
        XCTAssertEqual(again.ciOpenNote?.title, "窓試験3")
        XCTAssertEqual(again.ciOpenedTabs, 2)
        again.ciSelect(1)
        again.saveSession()
        close(again)
        close(other)

        // Tabs of a build before (only ids), the chosen note moved, another one deleted.
        let data = try XCTUnwrap(store.load(window: windows[0], firstWindow: false))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["tabs"] = (json["tabs"] as? [[String: Any]])?.map { tab in tab.filter { $0.key != "place" && $0.key != "title" } }
        store.save(try JSONSerialization.data(withJSONObject: json), window: windows[2])
        let place = "窓試験の棚/" + urls[1].lastPathComponent
        NoteDocument.saveQueue.sync {}
        for document in shared.openNotes.values.map(\.document) where document.title.hasPrefix("窓試験") {
            while shared.openDocument(document.id) != nil { shared.close(document) }
        }
        NoteDocument.saveQueue.sync {}
        try FileManager.default.moveItem(at: urls[1], to: shared.root.appendingPathComponent(place))
        try FileManager.default.removeItem(at: urls[0])
        for id in [windows[0], windows[2]] {
            let root = window(id)
            wait(until: { root.ciTabs.selected != nil && root.ciTabs.titles.count == 2 }, atMost: 20)
            XCTAssertEqual(root.ciTabs.titles, ["窓試験2", "窓試験3"], id)
            XCTAssertEqual(root.ciTabs.selected, 0, id)
            XCTAssertEqual((root.ciOpenNote?.url).flatMap(shared.place(of:)), place, id)
            root.ciCloseAllTabs()
            close(root)
        }
        withExtendedLifetime(made) {}
    }

    // MARK: What a list changes

    func testListChangesMakeTheNewListOfTheOld() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            let old = (0..<Int.random(in: 0...40, using: &random)).map { "n\($0)" }.shuffled()
            var new = old
            for _ in 0..<Int.random(in: 0...5) where !new.isEmpty {
                switch Int.random(in: 0...2) {
                case 0: new.remove(at: Int.random(in: new.indices))
                case 1: new.insert("x\(UUID().uuidString)", at: Int.random(in: 0...new.count))
                default:
                    let moved = new.remove(at: Int.random(in: new.indices))
                    new.insert(moved, at: Int.random(in: 0...new.count))
                }
            }
            guard let changes = ListChanges.between(old, new) else { return XCTFail("a few changes are always found") }
            // As a collection view does it: rows out by the old places, then in by the new ones.
            var made = old
            for i in changes.out.reversed() { made.remove(at: i) }
            for i in changes.into { made.insert(new[i], at: i) }
            XCTAssertEqual(made, new)
        }
        let long = (0..<1570).map(String.init)
        XCTAssertNil(ListChanges.between(long, long.reversed()), "another order: the list is made anew")
        let first = ListChanges.between(long, ["1569"] + long.dropLast())
        XCTAssertEqual(first?.out, [1569])
        XCTAssertEqual(first?.into, [0])
    }

    // MARK: On the home screen

    /// Added, renamed, moved and deleted notes are in the list by themselves, as rows of their
    /// own; a list not on screen follows when it is shown; no change draws nothing.
    func testTheHomeListFollowsTheLibrary() throws {
        let shared = NoteLibrary.shared
        let names = ["一覧試験A", "一覧試験B", "一覧試験C"], folderName = "一覧試験"
        defer {
            for entry in shared.list() where entry.title.hasPrefix("一覧試験") { try? shared.delete(entry.url) }
            try? FileManager.default.removeItem(at: shared.root.appendingPathComponent(folderName))
        }
        try? FileManager.default.removeItem(at: shared.root.appendingPathComponent(folderName))
        try shared.createFolder(named: folderName)
        var urls = try names.map { try shared.createBlank(title: $0, pages: 1, in: folderName) }
        let home = LibraryViewController()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        window.rootViewController = home
        window.isHidden = false
        defer { window.isHidden = true }
        wait(until: { shared.folder(folderName) != nil && shared.listing.notes(in: folderName).allSatisfy { $0.cover != nil } })
        home.showFolder(folderName)
        let list = try XCTUnwrap(home.stack(of: .documents)?.topViewController as? DocumentListViewController)
        wait(until: { list.titlesForTesting == names })
        XCTAssertEqual(list.titlesForTesting, names)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))

        // Nothing different: nothing is drawn again.
        let whole = list.changesForTesting.whole, single = list.changesForTesting.single
        for _ in 0..<5 { home.reload() }
        shared.changed()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(list.changesForTesting.whole, whole)
        XCTAssertEqual(list.changesForTesting.single, single)

        // Added, renamed, taken away (as another window or the Files app does it: no one tells the list).
        let added = Date()
        urls.append(try shared.createBlank(title: "一覧試験D", pages: 1, in: folderName))
        wait(until: { list.titlesForTesting.count == 4 })
        print("LIST: a new note shown after \(Int(Date().timeIntervalSince(added) * 1000)) ms")
        XCTAssertEqual(list.titlesForTesting, names + ["一覧試験D"])
        _ = try shared.rename(urls[0], to: "一覧試験Z")
        wait(until: { list.titlesForTesting.last == "一覧試験Z" })
        XCTAssertEqual(list.titlesForTesting, ["一覧試験B", "一覧試験C", "一覧試験D", "一覧試験Z"])
        _ = try shared.move(urls[1], into: "")
        wait(until: { list.titlesForTesting.count == 3 })
        try shared.delete(urls[2])
        wait(until: { list.titlesForTesting.count == 2 })
        XCTAssertEqual(list.titlesForTesting, ["一覧試験D", "一覧試験Z"])
        XCTAssertEqual(list.changesForTesting.whole, whole, "rows changed one by one")

        // The list under it (書類) was not on screen: it is right when it is shown.
        home.stack(of: .documents)?.popToRootViewController(animated: false)
        let top = try XCTUnwrap(home.stack(of: .documents)?.topViewController as? DocumentListViewController)
        wait(until: { top.titlesForTesting.contains("一覧試験B") })
        XCTAssertTrue(top.titlesForTesting.contains("一覧試験B"))
        XCTAssertTrue(top.titlesForTesting.contains(folderName))
    }

    /// The app's window keeps the keyboard's focus search out of the home screen and notes, not
    /// out of sheets; a field in it is typed in as always.
    func testTheWindowIsOnlySearchedForFocusUnderASheet() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ActivityWindow(windowScene: scene), root = UIViewController(), field = UITextField(frame: CGRect(x: 10, y: 100, width: 200, height: 40))
        root.view.addSubview(field)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        XCTAssertNil(window.focusItemContainer)
        XCTAssertTrue(field.becomeFirstResponder())
        XCTAssertTrue(field.isFirstResponder)
        field.insertText("講義")
        XCTAssertEqual(field.text, "講義")
        root.present(UIViewController(), animated: false)
        wait(until: { root.presentedViewController != nil })
        XCTAssertNotNil(window.focusItemContainer)
    }

    // MARK: Covers

    func testCoversAreSmallAndKeptUpToALimit() throws {
        for n in 0..<6 { try library.createBlank(title: "表紙\(n)", pages: 1) }
        for entry in library.list() { XCTAssertTrue(NoteThumbnail.writeMissing(for: entry.url)) }
        refresh()
        let entries = library.entries
        XCTAssertFalse(entries.contains { $0.cover == nil })
        // Room for two covers (320 pixels high, 226 wide).
        let store = CoverStore(limit: 2 * 330 * 1000)
        var images: [UIImage] = []
        for entry in entries {
            let come = expectation(description: entry.title)
            _ = store.load(entry) { image in
                if let image { images.append(image) }
                come.fulfill()
            }
            wait(for: [come], timeout: 10)
        }
        XCTAssertEqual(images.count, 6)
        XCTAssertFalse(images.contains { max($0.size.width, $0.size.height) > CGFloat(CoverStore.side) })
        // (NSCache keeps about its limit, not exactly.)
        let kept = entries.compactMap { store.kept($0) }
        print("LIST: covers kept \(kept.count) of 6, \(kept.map { ($0.cgImage?.bytesPerRow ?? 0) * ($0.cgImage?.height ?? 0) }) bytes")
        XCTAssertLessThan(kept.count, 6, "older ones are let go")
        // Cancelled: it does not come.
        var came = false
        store.load(entries[0]) { _ in came = true }?.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertFalse(came)
        // Drawn again: another cover.
        let one = try XCTUnwrap(entries.last)
        try FileManager.default.removeItem(at: one.thumbnailURL)
        XCTAssertTrue(NoteThumbnail.writeMissing(for: one.url))
        refresh()
        XCTAssertNotEqual(library.entry(at: one.url)?.cover, one.cover)
    }

    /// iCloud saying how far an upload is does not make the library be read again; a note that
    /// came or changed does.
    func testUploadsAreNoNews() {
        let waiting = CloudWatcher.Item(state: .syncing, here: "current", changed: Date(timeIntervalSince1970: 1), size: 10, uploading: false)
        var going = waiting
        going.uploading = true
        var done = waiting
        done.state = .synced
        XCTAssertFalse(going.isNews(after: waiting))
        XCTAssertFalse(going.isNews(after: going))
        XCTAssertFalse(done.isNews(after: going))
        XCTAssertTrue(done.isNews(after: nil), "a note that came")
        var newer = done
        newer.changed = Date(timeIntervalSince1970: 2)
        XCTAssertTrue(newer.isNews(after: done), "changed on another device")
        var away = done
        away.here = "not downloaded"
        XCTAssertTrue(done.isNews(after: away), "it has arrived")
    }
}
