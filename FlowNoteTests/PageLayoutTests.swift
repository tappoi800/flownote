import UIKit
import XCTest
@testable import FlowNote

/// Pages laid out as Goodnotes does: the same width (or in proportion, centred), edge to edge at
/// fit width, a gap of 11 page units; zoomed out, centred; a double tap goes back to fit width;
/// ink only on its page. All data is generated.
final class PageLayoutTests: XCTestCase {
    private let a4 = CGSize(width: 595.28, height: 841.89)
    private let landscape = CGSize(width: 841.89, height: 595.28)
    private let slide = CGSize(width: 960, height: 540)

    private func sources(_ sizes: [CGSize]) -> [PDFLayout.Source] { sizes.map { PDFLayout.Source(ref: nil, size: $0) } }

    func testEveryPageTheSameWidthEdgeToEdgeWithAGapOf11() {
        let layout = PDFLayout(pages: sources([a4, landscape, slide]), width: 1000, pixel: 0.5)
        for page in layout.pages {
            XCTAssertEqual(page.frame.minX, 0)
            XCTAssertEqual(page.frame.width, 1000, accuracy: 0.001)
            XCTAssertEqual(page.frame.height / page.frame.width, page.pointSize.height / page.pointSize.width, accuracy: 0.001)
            XCTAssertEqual(page.scale, 1000 / page.pointSize.width, accuracy: 0.0001, "each page its own scale")
        }
        XCTAssertEqual(layout.pages[0].frame.minY, 11, accuracy: 0.5, "the gap above the first page")
        for (a, b) in zip(layout.pages, layout.pages.dropFirst()) {
            XCTAssertEqual(b.frame.minY - a.frame.maxY, 11, accuracy: 0.5, "the gap: 1.1% of the width")
        }
        XCTAssertEqual(layout.contentSize.width, 1000)
        XCTAssertEqual(layout.contentSize.height - layout.pages[2].frame.maxY, 11, accuracy: 0.5)
    }

    func testInProportionWhenWidthsAreNotEqualCentred() {
        let layout = PDFLayout(pages: sources([a4, landscape, slide]), width: 1000, pixel: 0.5, equalWidth: false)
        let k = 1000 / slide.width
        for page in layout.pages {
            XCTAssertEqual(page.frame.width, page.pointSize.width * k, accuracy: 0.001, "in proportion to the widest")
            XCTAssertEqual(page.frame.midX, 500, accuracy: 0.5, "centred")
            XCTAssertEqual(page.scale, k, accuracy: 0.0001)
        }
    }

    func testTheGapFollowsItsSetting() {
        let layout = PDFLayout(pages: sources([a4, a4]), width: 2000, pixel: 0.5, gap: 20)
        XCTAssertEqual(layout.pages[1].frame.minY - layout.pages[0].frame.maxY, 40, accuracy: 0.5)
    }

    func testOutsideThePagesIsEverythingVisibleButThePages() {
        let layout = PDFLayout(pages: sources([a4, landscape, slide]), width: 1000, pixel: 0.5, equalWidth: false)
        let visible = CGRect(x: -100, y: 0, width: 1200, height: layout.contentSize.height + 50)
        let outside = layout.outsidePages(in: visible)
        for rect in outside {
            for page in layout.pages { XCTAssertFalse(rect.intersects(page.frame.insetBy(dx: 0.01, dy: 0.01)), "\(rect) covers \(page.frame)") }
        }
        let area = outside.reduce(0) { $0 + $1.width * $1.height } + layout.pages.reduce(0) { $0 + $1.frame.width * $1.frame.height }
        XCTAssertEqual(area, visible.width * visible.height, accuracy: 1, "outside and pages cover the visible area")
    }

    // MARK: In the editor

    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PageLayoutTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeObject(forKey: InkNoteViewController.equalPageWidthKey)
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    private func editor(pages: Int = 2) throws -> (InkNoteViewController, NoteDocument) {
        let note = try library.open(try library.createBlank(title: "並べ方", pages: pages))
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        return (editor, note)
    }

    private func line(_ editor: InkNoteViewController, _ points: [CGPoint]) {
        editor.handle(.down, [.init(location: points[0], time: 1)])
        for (i, p) in points.enumerated().dropFirst().dropLast() { editor.handle(.move, [.init(location: p, time: 1 + Double(i) / 240)]) }
        editor.handle(.up, [.init(location: points[points.count - 1], time: 1 + Double(points.count) / 240)])
        editor.finishLiftsForTesting()
    }

    func testATabComesBackToItsPageAfterPagesMoved() throws {
        // Remembered on the third page, a little way down; then the last page is moved to the
        // front (as another device might): the tab comes back to the same page and place.
        let (editor, note) = try editor(pages: 4)
        editor.showPage(2)
        editor.scrollBy(150)
        let state = editor.currentViewState()
        XCTAssertEqual(state.page, note.toc.pages[2].id)
        let pageY = try XCTUnwrap(state.pageY)
        XCTAssertGreaterThan(pageY, 0)
        XCTAssertLessThan(pageY, 1)

        note.movePage(from: 3, to: 0)
        let again = InkNoteViewController(note: note, state: state)
        again.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        again.view.layoutIfNeeded()
        again.settleForTesting()
        let back = again.currentViewState()
        XCTAssertEqual(back.page, state.page, "the same page at the top")
        XCTAssertEqual(try XCTUnwrap(back.pageY), pageY, accuracy: 0.002, "at the same place on it")
        XCTAssertGreaterThan(again.contentOffsetForTesting.y, editor.contentOffsetForTesting.y, "one page further down now")

        // A tab remembered by an older version (no page): its place as before.
        var old = state
        old.page = nil
        old.pageY = nil
        let older = InkNoteViewController(note: note, state: old)
        older.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        older.view.layoutIfNeeded()
        older.settleForTesting()
        XCTAssertEqual(older.contentOffsetForTesting.y, editor.contentOffsetForTesting.y, accuracy: 1)
        library.close(note)
    }

    func testFitWidthPagesTouchTheScreenEdges() throws {
        let (editor, note) = try editor()
        let frames = editor.pageFramesForTesting
        XCTAssertEqual(frames[0].minX, 0)
        XCTAssertEqual(frames[0].width, editor.scrollBoundsForTesting.width, accuracy: 0.5)
        XCTAssertEqual(editor.zoomScaleNowForTesting, 1)
        XCTAssertEqual(editor.contentInsetForTesting, .zero, "no sideways room at fit width")
        library.close(note)
    }

    func testZoomedOutCentredAndDoubleTapGoesBackToFitWidthKeepingThePlace() throws {
        let (editor, note) = try editor(pages: 4)
        let zoom = (editor.minimumZoomForTesting + 1) / 2
        editor.setZoomForTesting(zoom)
        XCTAssertEqual(editor.contentInsetForTesting, .zero, "centred by placing the zoomed view, not by insets")
        XCTAssertEqual(editor.contentFrameForTesting.midX, editor.scrollBoundsForTesting.width / 2, accuracy: 0.5, "centred")
        // Tapped at canvas height 900: it stays where it was on the screen.
        let tap = CGPoint(x: 500, y: 900)
        let screenY = tap.y * zoom - editor.contentOffsetForTesting.y
        editor.fitWidthForTesting(tapAt: tap)
        XCTAssertEqual(editor.zoomScaleNowForTesting, 1)
        XCTAssertEqual(editor.contentOffsetForTesting.x, 0)
        XCTAssertEqual(editor.contentFrameForTesting.minX, 0, accuracy: 0.001)
        XCTAssertEqual(tap.y - editor.contentOffsetForTesting.y, screenY, accuracy: 1, "the place tapped stays where it was on the screen")
        library.close(note)
    }

    func testZoomOutLimitIsAbout113PagesOrFitWidth() {
        // A4 portrait, full iPad screen: 1.13 pages in the height below the toolbar.
        let portrait = InkNoteViewController.zoomOutLimit(availableHeight: 1316, pageHeight: 1032 * 841.89 / 595.28, pages: 1.13)
        XCTAssertEqual(portrait, 1316 / (1.13 * 1032 * 841.89 / 595.28), accuracy: 0.0001)
        XCTAssertLessThan(portrait, 1)
        // Slides in a narrow window: fit width comes first.
        XCTAssertEqual(InkNoteViewController.zoomOutLimit(availableHeight: 1300, pageHeight: 400 * 9 / 16, pages: 1.13), 1)
    }

    func testDoubleTapAtFitWidthZoomsOutToTheLimitAndBack() throws {
        let (editor, note) = try editor(pages: 4)
        let limit = editor.minimumZoomForTesting
        XCTAssertLessThan(limit, 1)
        // 1.13 A4 pages in the height below the toolbar (the editor's tallest page).
        let frames = editor.pageFramesForTesting
        XCTAssertEqual(limit * 1.13 * frames[0].height, editor.scrollBoundsForTesting.height, accuracy: 120,
                       "about the screen's height (less the toolbar)")
        editor.doubleTapForTesting(at: CGPoint(x: 500, y: 600))
        XCTAssertEqual(editor.zoomScaleNowForTesting, limit, accuracy: 0.002)
        XCTAssertEqual(editor.contentFrameForTesting.midX, editor.scrollBoundsForTesting.width / 2, accuracy: 0.5)
        editor.doubleTapForTesting(at: CGPoint(x: 500, y: 600))
        XCTAssertEqual(editor.zoomScaleNowForTesting, 1)
        library.close(note)
    }

    func testWhileZoomingOutTheInkAndThePagesStayTogetherAndCentred() throws {
        // Frame by frame from fit width to the limit: the place the render thread draws a canvas
        // point (ink, PDF, paper and shadows alike) is where UIKit has it, and the pages stay in
        // the middle (no back and forth).
        let (editor, note) = try editor(pages: 4)
        let frames = editor.pageFramesForTesting
        let points = [CGPoint(x: frames[0].minX, y: frames[0].minY), CGPoint(x: frames[0].midX, y: frames[0].midY),
                      CGPoint(x: frames[0].maxX, y: frames[0].maxY), CGPoint(x: 300, y: 700)]
        var zoom: CGFloat = 1
        while zoom > editor.minimumZoomForTesting {
            editor.setZoomForTesting(zoom)
            for p in points {
                let (drawn, uikit) = editor.screenPointsForTesting(p)
                XCTAssertEqual(drawn.x, uikit.x, accuracy: 0.5, "zoom \(zoom), \(p)")
                XCTAssertEqual(drawn.y, uikit.y, accuracy: 0.5, "zoom \(zoom), \(p)")
            }
            let middle = editor.screenPointsForTesting(CGPoint(x: frames[0].midX, y: frames[0].midY)).drawn
            XCTAssertEqual(middle.x, editor.scrollBoundsForTesting.width / 2, accuracy: 0.5, "centred at zoom \(zoom)")
            zoom -= 0.01
        }
        library.close(note)
    }

    func testThePenDrawsOnlyOnAPage() throws {
        let (editor, note) = try editor()
        let frames = editor.pageFramesForTesting
        let gapY = (frames[0].maxY + frames[1].minY) / 2
        // Touching down between the pages: nothing.
        line(editor, (0...40).map { CGPoint(x: 200 + CGFloat($0) * 5, y: gapY) })
        XCTAssertEqual(editor.sceneStrokeCount, 0)
        // Down on page 1 and on past its bottom edge: the stroke ends at the edge.
        let x: CGFloat = 300
        line(editor, (0...60).map { CGPoint(x: x, y: frames[0].maxY - 30 + CGFloat($0)) })
        XCTAssertEqual(editor.sceneStrokeCount, 1)
        let ink = try XCTUnwrap(editor.committedPointsForTesting.last)
        XCTAssertLessThanOrEqual(ink.map(\.y).max() ?? 0, frames[0].maxY)
        XCTAssertGreaterThan(ink.map(\.y).max() ?? 0, frames[0].maxY - 2, "up to the edge")
        library.close(note)
    }

    func testAStrokeThatLeavesThePageAndComesBackKeepsItsPartsOnThePage() throws {
        // Off the page and back on: two strokes, each ending and starting at the page's edge.
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let line = (0...40).map { CGPoint(x: 10 + CGFloat($0) * 2, y: 80 + 25 * sin(CGFloat($0) * .pi / 40)) }
        let runs = InkNoteViewController.pieces(of: line, inside: frame)
        XCTAssertEqual(runs.count, 2)
        for run in runs { for p in run { XCTAssertTrue(frame.insetBy(dx: -0.01, dy: -0.01).contains(p), "\(p)") } }
        XCTAssertEqual(runs[0].last!.y, 100, accuracy: 0.01, "ends at the edge")
        XCTAssertEqual(runs[1].first!.y, 100, accuracy: 0.01, "starts again at the edge")
        // Never off the page: one stroke, as it was.
        let inside = (0...10).map { CGPoint(x: 10 + CGFloat($0), y: 50) }
        XCTAssertEqual(InkNoteViewController.pieces(of: inside, inside: frame), [inside])
    }

    func testOffThePageAndBackTheStrokeGoesOnInPieces() throws {
        let (editor, note) = try editor()
        let frames = editor.pageFramesForTesting
        // Down on page 1, over its bottom edge into the gap and back up onto it.
        let bottom = frames[0].maxY
        let points = (0...80).map { i -> CGPoint in
            let t = CGFloat(i) / 80
            return CGPoint(x: 200 + t * 300, y: bottom - 20 + 26 * sin(t * .pi))
        }
        line(editor, points)
        let ink = editor.committedPointsForTesting
        XCTAssertEqual(ink.count, 2, "the parts on the page, each its own stroke")
        for stroke in ink { for p in stroke { XCTAssertLessThanOrEqual(p.y, bottom) } }
        XCTAssertGreaterThan(ink[1].map(\.x).max() ?? 0, 480, "goes on after coming back")
        library.close(note)
    }

    func testAScratchOutOverThePageEdgeStillErases() throws {
        // A line near the bottom of the page, scratched out with swings that go over the edge.
        let (editor, note) = try editor()
        let bottom = editor.pageFramesForTesting[0].maxY
        line(editor, (0...40).map { CGPoint(x: 200 + CGFloat($0), y: bottom - 6) })
        XCTAssertEqual(editor.sceneStrokeCount, 1)
        var zigzag: [CGPoint] = []
        for i in 0..<20 {
            let x0 = 195 + CGFloat(i) * 2.5
            for k in 0...30 {
                let y = i % 2 == 0 ? bottom - 21 + CGFloat(k) : bottom + 9 - CGFloat(k)
                zigzag.append(CGPoint(x: x0 + 2.5 * CGFloat(k) / 30, y: y))
            }
        }
        line(editor, zigzag)
        XCTAssertEqual(editor.sceneStrokeCount, 0, "the line erased; none of the scratch-out's pieces kept")
        library.close(note)
    }

    func testSwitchingEqualWidthsChangesOnlyHowPagesAreShown() throws {
        let (editor, note) = try editor()
        note.insertPage(template: TemplateLibrary.builtInPlain, size: landscape, at: 1)
        editor.settleForTesting()
        let frames = editor.pageFramesForTesting
        XCTAssertEqual(frames[1].width, frames[0].width, accuracy: 0.5, "a landscape page as wide as the others")
        line(editor, (0...40).map { CGPoint(x: frames[1].minX + 100 + CGFloat($0) * 4, y: frames[1].minY + 120) })
        editor.syncToNote()
        let before = note.ink(1)
        XCTAssertEqual(before.count, 1)
        // The ink in page units: 1000 = the note's unit width (A4), so this landscape page is wider.
        let k = frames[1].width / landscape.width * CGFloat(note.toc.unitWidth) / 1000
        XCTAssertEqual(CGFloat(before[0].p[0]), 100 / k, accuracy: 0.01)
        UserDefaults.standard.set(false, forKey: InkNoteViewController.equalPageWidthKey)
        NotificationCenter.default.post(name: .flowNotePageLayoutChanged, object: nil)
        editor.settleForTesting()
        let proportional = editor.pageFramesForTesting
        XCTAssertGreaterThan(proportional[1].width, proportional[0].width + 1, "in proportion: the landscape page is wider")
        editor.syncToNote()
        XCTAssertEqual(note.ink(1), before, "the ink is not changed")
        library.close(note)
    }

    func testTuningValuesAreRemembered() {
        let key = TuningSlider.key("testRemembered")
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let slider = TuningSlider(title: "t", range: 0...40, value: 11, identifier: "testRemembered")
        slider.slider.value = 23
        slider.slider.sendActions(for: .valueChanged)
        XCTAssertEqual(TuningSlider(title: "t", range: 0...40, value: 11, identifier: "testRemembered").value, 23)
    }
}
