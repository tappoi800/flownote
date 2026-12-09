import UIKit
import XCTest
@testable import FlowNote

/// The … button's "詳細" (copy the page, put it in the trash) and search in the panel out of the
/// left edge (the strip left when it is closed with ×). Every PDF here is made by the test.
final class DetailAndSearchPanelTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("DetailSearchTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        SearchIndex.removeAll()
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func waitAMoment(_ seconds: TimeInterval = 0.8) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func editor(_ note: NoteDocument) -> InkNoteViewController {
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        return editor
    }

    private func strokes(_ seed: Int) -> [PageStroke] {
        (0..<2).map { i in PageStroke(p: [Float(seed * 10 + i), 20, Float(seed * 10 + i) + 30, 50], w: 1.5, c: [0.1, 0.2, 0.8]) }
    }

    // MARK: - Detail

    func testCopyThePageAsThePageListDoesSoItCanBePasted() throws {
        let note = try library.open(try library.createBlank(title: "コピー", pages: 3))
        note.apply([1: strokes(1)], origin: nil)
        let editor = editor(note)
        PageClipboard.shared.clear()
        PageClipboard.shared.waitForWork()
        editor.copyPage(1)
        let deadline = Date().addingTimeInterval(10)
        while PageClipboard.shared.count == 0, Date() < deadline { waitAMoment(0.1) }
        XCTAssertEqual(PageClipboard.shared.count, 1, "one page copied (24 hours, as the page list)")
        XCTAssertEqual(AddPageViewController.listItems(pasteShown: PageClipboard.shared.count > 0).map(\.id),
                       ["template", "paste", "image", "import"], "the add-page panel offers to paste it")
        let read = expectation(description: "read")
        PageClipboard.shared.read(known: []) { result in
            if case .success(let got) = result {
                XCTAssertEqual(got.clip.pages.count, 1)
                XCTAssertEqual(got.clip.pages.first?.strokes.count, 2, "with its ink")
            } else {
                XCTFail("not readable")
            }
            read.fulfill()
        }
        wait(for: [read], timeout: 10)
        PageClipboard.shared.clear()
        library.close(note)
    }

    func testTrashThePageIntoTheNotesTrashAndShowTheNextOne() throws {
        let note = try library.open(try library.createBlank(title: "ゴミ箱", pages: 4))
        note.apply([1: strokes(2)], origin: nil)
        let editor = editor(note)
        let gone = note.toc.pages[1].id, next = note.toc.pages[2].id
        editor.showPage(1)
        let trashed = expectation(description: "trashed")
        editor.trashPage(1) { trashed.fulfill() }
        wait(for: [trashed], timeout: 10)
        XCTAssertEqual(note.pageCount, 3)
        XCTAssertEqual(note.trash.map(\.page.id), [gone], "in the note's trash")
        XCTAssertEqual(editor.currentPageIndex, 1, "the page after it is shown")
        XCTAssertEqual(note.toc.pages[editor.currentPageIndex].id, next)

        // The last page: the one before it.
        editor.showPage(2)
        let last = expectation(description: "last")
        editor.trashPage(2) { last.fulfill() }
        wait(for: [last], timeout: 10)
        XCTAssertEqual(note.pageCount, 2)
        XCTAssertEqual(editor.currentPageIndex, 1)
        library.close(note)
    }

    // MARK: - Search panel

    func testMatchesInTheTextAreFoundAsSearchMatches() {
        let text = "・フーリエ級数展開とＦＯＵＲＩＥＲ ｆｏｕｒｉｅｒ"
        let ranges = SearchStyle.matchRanges(of: "フーリエ", in: text)
        XCTAssertEqual(ranges.map { (text as NSString).substring(with: $0) }, ["フーリエ"])
        let wide = SearchStyle.matchRanges(of: "fourier", in: text)
        XCTAssertEqual(wide.map { (text as NSString).substring(with: $0) }, ["ＦＯＵＲＩＥＲ", "ｆｏｕｒｉｅｒ"],
                       "full width and case do not matter, as in search")
        XCTAssertTrue(SearchStyle.matchRanges(of: " ", in: text).isEmpty)
        XCTAssertEqual(SearchStyle.messageText(10), "一致するものが10件見つかりました")
    }

    func testOnlyTheMatchingCharactersAreMarkedAndPagesMakeOneRowEach() throws {
        let pdf = SearchTests.textPDF([
            (CGSize(width: 595, height: 842), ["abcdefghij", "xx fourier yy", "no match here"]),
            (CGSize(width: 595, height: 842), ["nothing"]),
            (CGSize(width: 595, height: 842), ["fourier"]),
        ])
        let url = try library.create(title: "印", pdf: pdf)
        XCTAssertNotNil(SearchIndexer.indexNow(pdf))
        let toc = try NoteFileStore.readTOC(at: url)
        let hits = NoteSearch.search("cde", toc: toc)
        XCTAssertEqual(hits.count, 1)
        let line = try XCTUnwrap(hits.first?.rects.first), mark = try XCTUnwrap(hits.first?.marks.first)
        XCTAssertEqual(mark.minX, line.minX + line.width * 2 / 10, accuracy: 0.01, "from the 3rd of 10 characters")
        XCTAssertEqual(mark.width, line.width * 3 / 10, accuracy: 0.01, "3 characters wide")
        XCTAssertEqual(mark.minY, line.minY)
        XCTAssertEqual(mark.height, line.height)

        let more = NoteSearch.search("fourier", toc: toc)
        let rows = SearchPageRow.rows(NoteSearch.search("o", toc: toc))
        XCTAssertEqual(rows.map(\.pageIndex), [0, 1, 2], "one row per page with matches, in page order")
        XCTAssertEqual(more.map(\.pageIndex), [0, 2])
        let region = SearchPicture.region(around: mark, page: CGSize(width: 595, height: 842), side: 110)
        XCTAssertTrue(region.contains(mark), "the picture shows the match")
    }

    func testThePanelComesOutOnTheLeftAndTheNoteAndSubBarMoveRight() throws {
        let note = try library.open(try library.createBlank(title: "検索", pages: 3))
        let editor = editor(note)
        let zoom = editor.zoomScaleNowForTesting
        let pages = editor.pagesFrameForTesting
        XCTAssertEqual(pages.minX, 0)
        XCTAssertEqual(editor.subBarFrameForTesting.minX, 0)

        editor.chromeTapped(.search)
        waitAMoment()
        let panel = try XCTUnwrap(editor.searchPanel)
        let width = editor.searchPanelWidth
        XCTAssertTrue(editor.searchPanelShown)
        XCTAssertEqual(panel.frame.minX, 0, "out of the left edge")
        XCTAssertEqual(panel.frame.width, width)
        XCTAssertEqual(panel.frame.minY, ChromeStyle.toolBarHeight, "under the tool bar")
        XCTAssertEqual(editor.pagesFrameForTesting.minX, width, "the note right of the panel")
        XCTAssertEqual(editor.pagesFrameForTesting.width, pages.width, "as wide as before")
        XCTAssertEqual(editor.zoomScaleNowForTesting, zoom, accuracy: 0.0001, "the zoom stays")
        XCTAssertEqual(editor.subBarFrameForTesting.minX, width, accuracy: 0.5, "the sub bar right of the panel")
        XCTAssertEqual(editor.sideToolForTesting, .search, "the search button selected")

        // A word with no match, then ×: the panel goes, the strip stays (search goes on).
        panel.field.text = "zzz"
        panel.run("zzz")
        let deadline = Date().addingTimeInterval(5)
        while panel.query != "zzz", Date() < deadline { waitAMoment(0.1) }
        panel.onClose?()
        waitAMoment()
        XCTAssertFalse(editor.searchPanelShown)
        XCTAssertTrue(panel.isHidden || panel.frame.maxX <= 0, "gone to the left")
        XCTAssertTrue(editor.searchStripShown, "the strip at the bottom")
        let strip = try XCTUnwrap(editor.searchStrip)
        XCTAssertEqual(strip.frame.maxY, editor.view.bounds.height, accuracy: 0.5)
        XCTAssertEqual(strip.chip.title(for: .normal), "zzz")
        XCTAssertNil(editor.sideToolForTesting, "not selected while only the strip is shown")
        XCTAssertEqual(editor.pagesFrameForTesting.minX, 0)
        XCTAssertEqual(editor.subBarFrameForTesting.minX, 0)

        // The word's box: the panel again, the cursor in its field.
        strip.onReopen?()
        waitAMoment()
        XCTAssertTrue(editor.searchPanelShown)
        XCTAssertFalse(editor.searchStripShown)
        XCTAssertEqual(panel.field.text, "zzz")

        // × then "閉じる": the search ends.
        panel.onClose?()
        waitAMoment()
        strip.onEnd?()
        waitAMoment()
        XCTAssertFalse(editor.searchStripShown)
        XCTAssertTrue(editor.searchHitsForTesting.isEmpty)
        XCTAssertEqual(panel.field.text, "")
        library.close(note)
    }

    func testChoosingAResultAndStepping() throws {
        let pdf = SearchTests.textPDF([
            (CGSize(width: 595, height: 842), ["fourier one", "fourier two"]),
            (CGSize(width: 595, height: 842), ["nothing"]),
            (CGSize(width: 595, height: 842), ["fourier three"]),
        ])
        let url = try library.create(title: "結果", pdf: pdf)
        XCTAssertNotNil(SearchIndexer.indexNow(pdf))
        let note = try library.open(url)
        let editor = editor(note)
        editor.openSearchPanel(focus: false)
        let panel = try XCTUnwrap(editor.searchPanel)
        panel.field.text = "fourier"
        panel.run("fourier")
        let deadline = Date().addingTimeInterval(10)
        while editor.searchHitsForTesting.count < 3, Date() < deadline { waitAMoment(0.1) }
        XCTAssertEqual(editor.searchHitsForTesting.count, 3)
        XCTAssertEqual(panel.rows.count, 2, "pages 1 and 3")
        XCTAssertEqual(panel.messageLabel.text, "一致するものが3件見つかりました")
        XCTAssertNil(panel.chosenRow, "nothing chosen yet")

        panel.tableView(panel.table, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(editor.searchIndexForTesting, 2, "page 3's match")
        XCTAssertEqual(panel.chosenRow, 1)
        waitAMoment()
        XCTAssertEqual(editor.currentPageIndex, 2, "the note went there")

        panel.onStep?(1)
        XCTAssertEqual(editor.searchIndexForTesting, 0, "› after the last: the first")
        XCTAssertEqual(panel.chosenRow, 0, "the chosen row follows")
        panel.onStep?(-1)
        XCTAssertEqual(editor.searchIndexForTesting, 2)
        XCTAssertEqual(panel.chosenRow, 1)
        library.close(note)
    }
}
