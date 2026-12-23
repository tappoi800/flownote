import UIKit
import XCTest
@testable import FlowNote

/// Few or low pages in the window: how far out one can zoom, pages shorter than the window in its
/// middle, and the current page at the note's ends. All notes are made here.
final class PagePlacementTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!
    private let portrait = CGSize(width: 1032, height: 1376), landscape = CGSize(width: 1376, height: 1032)
    private let a4 = CGSize(width: 595, height: 842), slide = CGSize(width: 960, height: 540), low = CGSize(width: 3000, height: 300)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PagePlacementTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func note(_ size: CGSize, pages: Int) throws -> NoteDocument {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            for _ in 0..<pages { context.beginPage() }
        }
        return try library.open(library.create(title: "置き方", pdf: pdf))
    }

    private func editor(_ note: NoteDocument, window: CGSize, state: NoteViewState? = nil) -> InkNoteViewController {
        let editor = state.map { InkNoteViewController(note: note, state: $0) } ?? InkNoteViewController(note: note)
        resize(editor, window)
        editor.settleForTesting()
        return editor
    }

    private func resize(_ editor: InkNoteViewController, _ size: CGSize) {
        editor.view.frame = CGRect(origin: .zero, size: size)
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
    }

    /// The pen's place, the ink's (as drawn) and UIKit's are one.
    private func assertInkIsUnderThePen(_ editor: InkNoteViewController, line: UInt = #line) {
        let page = editor.pageFramesForTesting[0]
        let count = editor.sceneStrokeCount
        let points = (0...30).map { CGPoint(x: page.midX - 60 + CGFloat($0) * 4, y: page.midY) }
        editor.handle(.down, [.init(location: points[0], time: 1)])
        for (i, p) in points.enumerated().dropFirst() { editor.handle(.move, [.init(location: p, time: 1 + Double(i) / 240)]) }
        editor.handle(.up, [.init(location: points[30], time: 1.2)])
        editor.finishLiftsForTesting()
        XCTAssertEqual(editor.sceneStrokeCount, count + 1, line: line)
        for p in points + [CGPoint(x: page.minX, y: page.minY), CGPoint(x: page.maxX, y: page.maxY)] {
            let (drawn, uikit) = editor.screenPointsForTesting(p)
            XCTAssertEqual(drawn.x, uikit.x, accuracy: 0.5, line: line)
            XCTAssertEqual(drawn.y, uikit.y, accuracy: 0.5, line: line)
            let back = editor.canvasForScreenPointForTesting(editor.screenPointForTesting(p))
            XCTAssertEqual(back.y, p.y, accuracy: 0.5, line: line)
        }
    }

    func testTheLimitAndTheShiftAsNumbers() {
        XCTAssertEqual(PagePlacement.zoomOutLimit(0.78, visibleHeight: 1200, contentHeight: 1500), 0.8, accuracy: 0.0001)
        XCTAssertEqual(PagePlacement.zoomOutLimit(0.78, visibleHeight: 1200, contentHeight: 9000), 0.78, "many pages: as before")
        XCTAssertEqual(PagePlacement.zoomOutLimit(1, visibleHeight: 1200, contentHeight: 600), 1, "fit width comes first")
        XCTAssertEqual(PagePlacement.shift(contentHeight: 600, height: 1200), 300)
        XCTAssertEqual(PagePlacement.shift(contentHeight: 1200, height: 1200), 0)
        XCTAssertEqual(PagePlacement.shift(contentHeight: 1300, height: 1200), 0)
        // Under a floating bar: no jump where the pages just fit.
        XCTAssertEqual(PagePlacement.shift(contentHeight: 1100, height: 1200, covered: 100), 100)
        XCTAssertEqual(PagePlacement.shift(contentHeight: 1100.5, height: 1200, covered: 100), 99.5)
    }

    func testOnePortraitPageStopsWhenAllOfItShows() throws {
        let note = try note(a4, pages: 1)
        let editor = editor(note, window: portrait)
        let height = editor.scrollBoundsForTesting.height
        XCTAssertLessThan(editor.minimumZoomForTesting, 1)
        editor.doubleTapForTesting(at: CGPoint(x: 500, y: 600))
        XCTAssertEqual(editor.zoomScaleNowForTesting, editor.minimumZoomForTesting, accuracy: 0.001)
        XCTAssertEqual(editor.contentFrameForTesting.height, height, accuracy: 1.5, "no desk left under the page")
        XCTAssertEqual(editor.contentFrameForTesting.minY, 0, accuracy: 0.5)
        XCTAssertEqual(editor.contentFrameForTesting.midX, portrait.width / 2, accuracy: 0.5)
        XCTAssertEqual(editor.contentInsetForTesting, .zero)
        assertInkIsUnderThePen(editor)
        // Remembered further out by an older version: opened at the limit.
        let old = NoteViewState(zoom: 0.6, x: 0, y: 0)
        let again = self.editor(note, window: portrait, state: old)
        XCTAssertEqual(again.zoomScaleNowForTesting, again.minimumZoomForTesting, accuracy: 0.001)
        library.close(note)
    }

    func testShortPagesAreInTheMiddle() throws {
        for pages in [1, 2] {
            let note = try note(slide, pages: pages)
            let editor = editor(note, window: portrait)
            let height = editor.scrollBoundsForTesting.height
            XCTAssertEqual(editor.minimumZoomForTesting, 1, "fit width")
            XCTAssertLessThan(editor.contentFrameForTesting.height, height)
            XCTAssertEqual(editor.contentFrameForTesting.midY, height / 2, accuracy: 0.5, "\(pages)")
            XCTAssertEqual(editor.contentOffsetForTesting.y, 0)
            assertInkIsUnderThePen(editor)
            // Zoomed in until it scrolls: no jump on the way, and the middle is let go.
            var top = editor.contentFrameForTesting.minY, zoom: CGFloat = 1
            while zoom < 3 {
                zoom += 0.01
                editor.setZoomForTesting(zoom)
                let now = editor.contentFrameForTesting.minY
                XCTAssertLessThanOrEqual(now, top + 0.01)
                XCTAssertLessThan(top - now, 8, "zoom \(zoom)")
                top = now
            }
            XCTAssertEqual(top, 0, accuracy: 0.01)
            assertInkIsUnderThePen(editor)
            editor.fitWidthForTesting(tapAt: CGPoint(x: 500, y: 300))
            XCTAssertEqual(editor.contentFrameForTesting.midY, height / 2, accuracy: 0.5)
            // Turned: worked out again.
            resize(editor, landscape)
            let turned = editor.scrollBoundsForTesting.height, content = editor.contentFrameForTesting
            XCTAssertEqual(content.minY, max((turned - content.height) / 2, 0), accuracy: 0.5)
            resize(editor, portrait)
            XCTAssertEqual(editor.contentFrameForTesting.midY, height / 2, accuracy: 0.5)
            library.close(note)
        }
    }

    func testPagesAddedAndTakenAway() throws {
        let note = try note(slide, pages: 1)
        let editor = editor(note, window: portrait)
        XCTAssertGreaterThan(editor.contentFrameForTesting.minY, 100)
        note.insertPages((0..<4).map { _ in note.paperCopy(of: 0) }, at: 1)
        XCTAssertEqual(editor.contentFrameForTesting.minY, 0, accuracy: 0.01, "more than the window shows: scrolled as ever")
        XCTAssertEqual(editor.contentOffsetForTesting.y, 0, accuracy: 0.5)
        note.trashPages([1, 2, 3, 4])
        XCTAssertEqual(editor.contentFrameForTesting.midY, editor.scrollBoundsForTesting.height / 2, accuracy: 0.5)
        assertInkIsUnderThePen(editor)
        library.close(note)
    }

    func testManyPagesAsBefore() throws {
        let note = try note(a4, pages: 10)
        let editor = editor(note, window: portrait)
        let tallest = try XCTUnwrap(editor.pageFramesForTesting.map(\.height).max())
        XCTAssertEqual(editor.minimumZoomForTesting,
                       InkNoteViewController.zoomOutLimit(availableHeight: editor.scrollBoundsForTesting.height, pageHeight: tallest, pages: 1.13),
                       accuracy: 0.001)
        editor.setZoomForTesting(editor.minimumZoomForTesting)
        XCTAssertEqual(editor.contentFrameForTesting.minY, 0, accuracy: 0.01)
        library.close(note)
    }

    // MARK: The current page

    private func range(_ editor: InkNoteViewController) -> CGFloat { editor.maxContentOffsetForTesting }

    func testLowPagesAllHaveTheirTurn() throws {
        let note = try note(low, pages: 10)
        let editor = editor(note, window: landscape)
        XCTAssertGreaterThan(range(editor), 100)
        var seen: [Int] = []
        for y in stride(from: 0, through: range(editor), by: 0.5) {
            editor.contentOffsetForTesting = CGPoint(x: 0, y: y)
            let page = editor.currentPageIndex
            if seen.last != page { seen.append(page) }
        }
        editor.contentOffsetForTesting = CGPoint(x: 0, y: range(editor))
        if seen.last != editor.currentPageIndex { seen.append(editor.currentPageIndex) }
        XCTAssertEqual(seen, Array(0..<10), "1 to 10, each once, in order")
        // Pulled past the ends: still the end's page.
        editor.contentOffsetForTesting = CGPoint(x: 0, y: -120)
        XCTAssertEqual(editor.currentPageIndex, 0)
        editor.contentOffsetForTesting = CGPoint(x: 0, y: range(editor) + 120)
        XCTAssertEqual(editor.currentPageIndex, 9)
        // Gone to: that page, until scrolled by hand.
        for page in [8, 1, 9, 0] {
            editor.showPage(page)
            XCTAssertEqual(editor.currentPageIndex, page)
        }
        library.close(note)
    }

    func testOrdinaryNotesAsBefore() throws {
        for (size, window) in [(a4, portrait), (a4, landscape), (slide, landscape)] {
            let note = try note(size, pages: 6)
            let editor = editor(note, window: window)
            for zoom in [editor.minimumZoomForTesting, (editor.minimumZoomForTesting + 1) / 2, 1, 1.7, 4] {
                editor.setZoomForTesting(zoom)
                for y in stride(from: -100, through: range(editor) + 100, by: 7) {
                    editor.contentOffsetForTesting = CGPoint(x: 0, y: y)
                    guard editor.currentPageIndex != editor.middlePageForTesting else { continue }
                    XCTFail("\(size) in \(window), zoom \(zoom), at \(y): \(editor.currentPageIndex), was \(editor.middlePageForTesting)")
                    break
                }
            }
            library.close(note)
        }
    }

    func testAllPagesInTheWindowTheMiddleOne() throws {
        let note = try note(low, pages: 3)
        let editor = editor(note, window: portrait)
        XCTAssertGreaterThan(editor.contentFrameForTesting.minY, 0)
        XCTAssertEqual(editor.currentPageIndex, 1)
        library.close(note)
    }
}
