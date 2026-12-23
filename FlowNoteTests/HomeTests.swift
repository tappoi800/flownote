import UIKit
import XCTest
@testable import FlowNote

/// The home screen's rules: list settings kept per page, sorting, favourites (by id, on this
/// device), dates, grid sizes, theme colours and duplicating a note. Every note is made here.
final class HomeTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!
    private var defaults: UserDefaults!
    private let suite = "HomeTests-\(UUID().uuidString)"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("HomeTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func entry(_ title: String, created: TimeInterval, modified: TimeInterval) -> NoteLibrary.Entry {
        NoteLibrary.Entry(url: URL(fileURLWithPath: "/notes/\(title).flownote"), id: UUID(), title: title,
                          created: Date(timeIntervalSince1970: created), modified: Date(timeIntervalSince1970: modified), pageCount: 1)
    }

    // MARK: Settings per page

    func testOptionsStartAsNameAscendingListAndAreKeptPerPage() {
        XCTAssertEqual(HomeViewOptions.load(.documents, from: defaults), HomeViewOptions())
        XCTAssertEqual(HomeViewOptions().sort, .name)
        XCTAssertTrue(HomeViewOptions().ascending)
        var grid = HomeViewOptions()
        grid.layout = .grid
        grid.choose(.modified)
        grid.save(.documents, to: defaults)
        XCTAssertEqual(HomeViewOptions.load(.documents, from: defaults), grid)
        XCTAssertEqual(HomeViewOptions.load(.favorites, from: defaults), HomeViewOptions(), "the other page keeps its own")
    }

    func testChoosingTheSortInUseTurnsItRound() {
        var options = HomeViewOptions()
        options.choose(.name)
        XCTAssertEqual(options.sort, .name)
        XCTAssertFalse(options.ascending)
        options.choose(.name)
        XCTAssertTrue(options.ascending)
        options.choose(.created)
        XCTAssertEqual(options.sort, .created)
        XCTAssertFalse(options.ascending, "dates start newest first")
    }

    func testArrangeSortsAndFilters() {
        let a = entry("b講義", created: 3, modified: 10)
        let b = entry("a講義", created: 1, modified: 30)
        let c = entry("講義10", created: 2, modified: 20)
        let d = entry("講義2", created: 4, modified: 0)
        var options = HomeViewOptions()
        XCTAssertEqual(options.arrange([a, b, c, d].map(HomeItem.note)).map(\.title), ["a講義", "b講義", "講義2", "講義10"], "names in natural order")
        options.choose(.modified)
        XCTAssertEqual(options.arrange([a, b, c, d].map(HomeItem.note)).map(\.title), ["a講義", "講義10", "b講義", "講義2"], "newest first")
        options.choose(.modified)
        XCTAssertEqual(options.arrange([a, b, c, d].map(HomeItem.note)).map(\.title), ["講義2", "b講義", "講義10", "a講義"])
        options.choose(.created)
        XCTAssertEqual(options.arrange([a, b, c, d].map(HomeItem.note)).map(\.title), ["講義2", "b講義", "講義10", "a講義"])
        // Folders first; the filter shows one kind.
        let folder = HomeItem.folder(NoteLibrary.Folder(url: URL(fileURLWithPath: "/x/z化学"), path: "z化学", name: "z化学", parent: "",
                                                       created: Date(timeIntervalSince1970: 0), modified: Date(timeIntervalSince1970: 0)))
        let items = [HomeItem.note(a), folder, .note(b)]
        options = HomeViewOptions()
        XCTAssertEqual(options.arrange(items).map(\.title), ["z化学", "a講義", "b講義"])
        options.filter = .folders
        XCTAssertEqual(options.arrange(items).map(\.title), ["z化学"])
        options.filter = .documents
        XCTAssertEqual(options.arrange(items).map(\.title), ["a講義", "b講義"])
    }

    // MARK: Favourites

    func testFavouritesAreKeptByIdOnThisDevice() {
        let favorites = HomeFavorites(defaults: defaults)
        let id = UUID()
        XCTAssertFalse(favorites.contains(id))
        XCTAssertFalse(favorites.contains(nil))
        favorites.set(id, starred: true)
        XCTAssertTrue(favorites.contains(id))
        XCTAssertTrue(HomeFavorites(defaults: defaults).contains(id), "kept")
        favorites.set(id, starred: false)
        XCTAssertFalse(HomeFavorites(defaults: defaults).contains(id))
    }

    private var gridByDate: HomeViewOptions {
        var options = HomeViewOptions()
        options.layout = .grid
        options.choose(.modified)
        options.filter = .documents
        return options
    }

    func testStarsAndTheFavouritesPageSettingsDoNotReplaceEachOther() {
        let first = UUID(), second = UUID()
        let favorites = HomeFavorites(defaults: defaults)
        gridByDate.save(.favorites, to: defaults)
        favorites.set(first, starred: true)
        XCTAssertEqual(HomeViewOptions.load(.favorites, from: defaults), gridByDate, "starring keeps the settings")
        XCTAssertEqual(HomeFavorites(defaults: defaults).ids, [first])

        var list = gridByDate
        list.layout = .list
        list.save(.favorites, to: defaults)
        XCTAssertEqual(HomeFavorites(defaults: defaults).ids, [first], "changing the settings keeps the stars")
        XCTAssertEqual(HomeViewOptions.load(.favorites, from: defaults), list)

        favorites.set(second, starred: true)
        XCTAssertEqual(HomeViewOptions.load(.favorites, from: defaults), list)
        XCTAssertEqual(HomeFavorites(defaults: defaults).ids, [first, second])
    }

    func testStarsUnderTheOldKeyMoveWhateverComesFirst() {
        let ids: Set<UUID> = [UUID(), UUID()]
        let old = "FlowNoteHome.favorites", list = ids.map(\.uuidString)

        defaults.set(list, forKey: old)
        XCTAssertEqual(HomeFavorites(defaults: defaults).ids, ids, "the stars read first")
        XCTAssertNil(defaults.object(forKey: old))
        XCTAssertEqual(HomeFavorites(defaults: defaults).ids, ids, "read again")

        defaults.removeObject(forKey: HomeFavorites.key)
        defaults.set(list, forKey: old)
        XCTAssertEqual(HomeViewOptions.load(.favorites, from: defaults), HomeViewOptions(), "the settings read first")
        XCTAssertEqual(HomeFavorites(defaults: defaults).ids, ids)

        defaults.removeObject(forKey: HomeFavorites.key)
        defaults.set(list, forKey: old)
        gridByDate.save(.favorites, to: defaults)
        XCTAssertEqual(HomeFavorites(defaults: defaults).ids, ids, "the settings written first")
        XCTAssertEqual(HomeViewOptions.load(.favorites, from: defaults), gridByDate)
    }

    func testStarsUnderTheOldKeyDoNotReplaceNewerOnes() {
        let newer = UUID()
        HomeFavorites(defaults: defaults).set(newer, starred: true)
        defaults.set([UUID().uuidString], forKey: "FlowNoteHome.favorites")
        XCTAssertEqual(HomeFavorites(defaults: defaults).ids, [newer])
    }

    func testSettingsUnderTheOldKeyStaySettings() {
        defaults.set(["layout": "grid", "sort": "modified", "ascending": "no", "filter": "documents"],
                     forKey: "FlowNoteHome.favorites")
        XCTAssertTrue(HomeFavorites(defaults: defaults).ids.isEmpty)
        XCTAssertEqual(HomeViewOptions.load(.favorites, from: defaults), gridByDate)
    }

    func testTheHomeScreensKeysAreAllDifferent() {
        let keys = HomePage.allCases.map { HomeViewOptions.key($0) } + [HomeFavorites.key, HomeFavorites.foldersKey]
        XCTAssertEqual(Set(keys).count, keys.count, "\(keys)")
        XCTAssertFalse(keys.contains { $0.hasPrefix(HomeViewOptions.folderPrefix) }, "nor a folder's")
    }

    // MARK: Dates

    func testDatesSayTodayYesterdayAndTheDayBefore() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
        }
        let now = date(2026, 12, 9, 10, 0)
        XCTAssertEqual(HomeDate.text(date(2026, 12, 9, 9, 5), now: now, calendar: calendar), "今日 9:05")
        XCTAssertEqual(HomeDate.text(date(2026, 12, 8, 23, 59), now: now, calendar: calendar), "昨日 23:59")
        XCTAssertEqual(HomeDate.text(date(2026, 12, 7, 13, 3), now: now, calendar: calendar), "一昨日 13:03")
        XCTAssertEqual(HomeDate.text(date(2025, 10, 14, 9, 11), now: now, calendar: calendar), "2025/10/14 9:11")
        XCTAssertEqual(HomeDate.text(date(2025, 10, 14, 9, 11), now: now, calendar: calendar, withTime: false), "2025/10/14")
        XCTAssertEqual(HomeDate.text(date(2026, 12, 9, 9, 5), now: now, calendar: calendar, withTime: false), "今日")
    }

    // MARK: Grid

    func testGridSizesFollowTheMeasuredScreens() {
        let beside = HomeGridMetrics.make(width: 576, narrow: false)
        XCTAssertEqual(beside.columns, 3)
        XCTAssertEqual(beside.pitch, 182, accuracy: 0.01)
        XCTAssertEqual(beside.box, CGSize(width: 144, height: 160))
        let narrow = HomeGridMetrics.make(width: 650, narrow: true)
        XCTAssertEqual(narrow.columns, 5)
        XCTAssertEqual(narrow.box.width, 92)
        XCTAssertTrue(narrow.narrow)
        XCTAssertGreaterThanOrEqual(HomeGridMetrics.make(width: 300, narrow: true).columns, 2)
    }

    func testCoversKeepTheirProportions() {
        let box = CGRect(x: 0, y: 0, width: 144, height: 160)
        let landscape = HomePreview.fit(CGSize(width: 842, height: 595), in: box, bottom: true)
        XCTAssertEqual(landscape.width, 144)
        XCTAssertEqual(landscape.maxY, 160, "at the bottom of the box")
        XCTAssertEqual(landscape.width / landscape.height, 842 / 595, accuracy: 0.02)
        let portrait = HomePreview.fit(CGSize(width: 595, height: 842), in: box, bottom: true)
        XCTAssertEqual(portrait.height, 160)
        XCTAssertEqual(portrait.midX, 72, accuracy: 0.5)
    }

    // MARK: Theme colours

    func testThemeColoursAreReadWithAlpha() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HomeTheme-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let json = """
        {"format": 1, "name": "t", "icons": {"home-plus": {"file": "p.svg"}},
         "colors": {"home.newButton": "#117BC5", "home.selectionCircleEmpty": "#78788033", "home.bad": "blue"}}
        """
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 20 20"><rect width="20" height="20"/></svg>"#
        let zip = Zip.write([(path: "theme.json", data: Data(json.utf8)), (path: "p.svg", data: Data(svg.utf8))])
        let theme = Theme(folder: folder)
        try theme.install(zip: zip)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        try XCTUnwrap(theme.color("home.newButton")).getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual([r, g, b, a].map { Int(($0 * 255).rounded()) }, [0x11, 0x7B, 0xC5, 255])
        try XCTUnwrap(theme.color("home.selectionCircleEmpty")).getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(Int((a * 255).rounded()), 0x33)
        XCTAssertNil(theme.color("home.bad"))
        XCTAssertNil(theme.color("home.label"), "not in the theme: the app's own colour")
        XCTAssertNotNil(Theme(folder: folder).color("home.newButton"), "kept")
        theme.reset()
        XCTAssertNil(theme.color("home.newButton"))
    }

    func testEveryHomeIconHasAPlace() {
        for id in ["home-documents", "home-favorites", "home-settings", "home-filter", "home-plus", "home-view-list",
                   "home-view-grid", "home-star", "home-star-filled", "home-chevron-down", "home-chevron-small",
                   "home-sort-up", "home-sort-down", "home-menu-select", "home-export", "home-duplicate", "home-move", "home-trash"] {
            XCTAssertNotNil(ThemeIcons.places[id], id)
            XCTAssertNotNil(ThemeIcons.fallback(id), "\(id) has an SF Symbol without a theme")
        }
    }

    // MARK: Duplicate

    func testDuplicateMakesANewNoteAndLeavesTheOriginalAsItWas() throws {
        let original = try library.createBlank(title: "講義", pages: 3)
        let tocFile = original.appendingPathComponent(NoteFormat.tocFile)
        let before = try Data(contentsOf: tocFile)
        let originalTOC = try NoteFileStore.readTOC(at: original)
        let copy = try library.duplicate(original)
        XCTAssertEqual(copy.deletingPathExtension().lastPathComponent, "講義 2")
        XCTAssertEqual(try Data(contentsOf: tocFile), before, "the original is only read")
        let copyTOC = try NoteFileStore.readTOC(at: copy)
        XCTAssertNotEqual(copyTOC.id, originalTOC.id)
        XCTAssertEqual(copyTOC.title, "講義 2")
        XCTAssertEqual(copyTOC.pages.map(\.id), originalTOC.pages.map(\.id))
        let listed = library.list()
        XCTAssertEqual(Set(listed.compactMap(\.id)), [originalTOC.id, copyTOC.id])
        let opened = try library.open(copy)
        XCTAssertEqual(opened.id, copyTOC.id)
        library.close(opened)
    }
}
