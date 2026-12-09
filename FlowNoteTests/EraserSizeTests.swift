import UIKit
import XCTest
@testable import FlowNote

/// The eraser is a fixed size on the screen (25, 50, 100 points across, as Goodnotes): its circle
/// and what it takes away stay the same whatever the zoom, the window's width or the page.
final class EraserSizeTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!
    private var savedSize = 1

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("EraserSizeTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        savedSize = PenSettings.shared.eraserSize
    }

    override func tearDownWithError() throws {
        PenSettings.shared.setEraserSize(savedSize)
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    /// A note with a long thin line across the middle of page `page` (page 2 is a smaller page).
    private func editor(width: CGFloat = 1032, page: Int = 0) throws -> (NoteDocument, InkNoteViewController) {
        let note = try library.open(try library.createBlank(title: "消しゴム", pages: 1))
        // A second page half as wide (and so shown at another scale).
        let small = CGSize(width: note.pageSize(0).width / 2, height: note.pageSize(0).height / 2)
        note.insertPage(template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[0]), size: small, at: 1)
        note.apply([page: [PageStroke(p: [100, 300, 900, 300], w: 0.4, c: [0, 0, 0])]], origin: nil)
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: width, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        return (note, editor)
    }

    /// Erases once on the middle of the line: the circle's width on the screen and the gap left
    /// in the line (screen points), less the line's own width on the screen.
    private func eraseOnce(_ editor: InkNoteViewController, page: Int) -> (circle: CGFloat, gap: CGFloat) {
        let middle = editor.canvasRectForTesting(page: page, pageUnits: CGRect(x: 500, y: 300, width: 0, height: 0)).origin
        let circle = editor.eraseForTesting(at: middle)
        let pieces = editor.canvasStrokesForTesting
        XCTAssertEqual(pieces.count, 2, "cut in two")
        let left = pieces.flatMap(\.points).filter { $0.x < middle.x }.map(\.x).max() ?? middle.x
        let right = pieces.flatMap(\.points).filter { $0.x > middle.x }.map(\.x).min() ?? middle.x
        let k = editor.screenPerCanvasUnitForTesting
        let lineWidth = (pieces.first?.width ?? 0) * k
        return (circle, (right - left) * k - lineWidth)
    }

    func testTheCircleAndWhatGoesAreTheSameOnTheScreenWhateverTheZoomWindowOrPage() throws {
        for (step, diameter) in PenSettings.eraserDiameters.enumerated() {
            PenSettings.shared.setEraserSize(step)
            var gaps: [CGFloat] = []
            for (label, width, zoom, page) in [("as opened", 1032, 1, 0), ("zoomed in", 1032, 2, 0),
                                               ("narrow window", 700, 1, 0), ("a smaller page", 1032, 1, 1)]
                as [(String, CGFloat, CGFloat, Int)] {
                let (note, editor) = try editor(width: width, page: page)
                if zoom != 1 {
                    editor.setZoomForTesting(zoom)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                    XCTAssertEqual(editor.zoomScaleForTesting, zoom, accuracy: 0.01)
                }
                XCTAssertEqual(editor.eraserDiameterOnScreenForTesting, diameter, accuracy: 0.01, "\(label) \(diameter)")
                let result = eraseOnce(editor, page: page)
                XCTAssertEqual(result.circle, diameter, accuracy: 0.01, "\(label): the circle shown")
                gaps.append(result.gap)
                library.close(note)
            }
            // The circle plus the part taken along the line past it (10 points each side).
            for gap in gaps { XCTAssertEqual(gap, diameter + 20, accuracy: 1, "\(diameter): \(gaps)") }
        }
    }

    func testTheSubBarShowsTheKindAndTheThreeSizes() throws {
        let (note, editor) = try editor()
        editor.chromeTapped(.eraser)
        let views = editor.subBarContentForTesting
        let kind = views.compactMap { $0.subviews.first as? EraserKindButton }.first
        XCTAssertNotNil(kind, "普通 ⌄ first")
        XCTAssertEqual(kind?.title.text, "普通")
        XCTAssertEqual(views.count, 1 + PenSettings.eraserDiameters.count, "no adjust mark, no divider")
        library.close(note)
    }
}
