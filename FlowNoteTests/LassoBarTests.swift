import simd
import UIKit
import XCTest
@testable import FlowNote

/// The lasso's button bar: its colour button (one colour / the rainbow), recolouring and undo,
/// where the bar goes (above, below, kept on screen), and the bar while transforming.
final class LassoBarTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LassoBarTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func waitAMoment(_ seconds: TimeInterval = 0.5) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private static let black: [Float] = [29 / 255, 27 / 255, 28 / 255]
    private static let red: [Float] = [193 / 255, 39 / 255, 27 / 255]

    /// Two lines on page 1, 300 and 380 page units down (colours given).
    private func editor(colors: [[Float]], down: Float = 300) throws -> (NoteDocument, InkNoteViewController) {
        let note = try library.open(try library.createBlank(title: "投げ縄", pages: 2))
        let strokes = colors.enumerated().map { i, c in
            PageStroke(p: [100, down + Float(i) * 80, 300, down + Float(i) * 80 + 20], w: 2, c: c)
        }
        note.apply([0: strokes], origin: nil)
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        waitAMoment()
        return (note, editor)
    }

    /// The whole of page 1 circled.
    private func lassoPage(_ editor: InkNoteViewController) {
        let page = editor.pageFramesForTesting[0]
        editor.lassoForTesting(page.insetBy(dx: 2, dy: 2))
    }

    // MARK: - The colour button

    func testOneColourShowsThatColourAndSeveralShowTheRainbow() throws {
        let (note, one) = try editor(colors: [Self.red, Self.red])
        lassoPage(one)
        XCTAssertEqual(one.selectionForTesting?.strokes.count, 2)
        XCTAssertEqual(one.lassoBarForTesting.color, .single(SIMD3(Self.red[0], Self.red[1], Self.red[2])))
        XCTAssertFalse(one.lassoBarForTesting.colorDot.rainbow)
        one.placeSelectionForTesting()
        library.close(note)

        let (other, mixed) = try editor(colors: [Self.black, Self.red])
        lassoPage(mixed)
        XCTAssertEqual(mixed.lassoBarForTesting.color, .mixed)
        XCTAssertTrue(mixed.lassoBarForTesting.colorDot.rainbow, "two colours: the rainbow")
        mixed.placeSelectionForTesting()
        library.close(other)
    }

    func testTheRainbowAsMeasured() {
        // Red at the bottom, cyan at the top, green to the right, blue-violet to the left; white in the middle.
        func near(_ c: SIMD3<Double>, _ r: Double, _ g: Double, _ b: Double, _ tolerance: Double = 0.02) -> Bool {
            simd_reduce_max(abs(c - SIMD3(r, g, b) / 255)) < tolerance
        }
        XCTAssertTrue(near(RainbowDot.color(angle: 180, fraction: 19.5 / 22.5), 242, 24, 36, 0.05))
        let top = RainbowDot.color(angle: 0, fraction: 1)
        XCTAssertGreaterThan(top.y, 0.85); XCTAssertGreaterThan(top.z, 0.85); XCTAssertLessThan(top.x, 0.05)
        let right = RainbowDot.color(angle: 70, fraction: 1)
        XCTAssertGreaterThan(right.y, 0.85); XCTAssertLessThan(right.x, 0.05); XCTAssertLessThan(right.z, 0.05)
        let middle = RainbowDot.color(angle: 123, fraction: 0)
        XCTAssertGreaterThan(min(middle.x, middle.y, middle.z), 0.95, "white in the middle")
        let image = RainbowDot.image(diameter: 28, scale: 2)
        XCTAssertEqual(image.size, CGSize(width: 28, height: 28))
    }

    func testThePaletteOffersOnlyThePensColours() {
        let palette = LassoColorsViewController(colors: PenSettings.builtInColors, current: .single(PenSettings.builtInColors[2]))
        palette.loadViewIfNeeded()
        XCTAssertEqual(palette.dots.count, PenSettings.builtInColors.count, "no + and no system picker")
        XCTAssertEqual(palette.dots.map(\.chosen), PenSettings.builtInColors.indices.map { $0 == 2 })
        let mixed = LassoColorsViewController(colors: PenSettings.builtInColors, current: .mixed)
        mixed.loadViewIfNeeded()
        XCTAssertFalse(mixed.dots.contains(where: \.chosen))
    }

    func testRecolourThenUndo() throws {
        let (note, editor) = try editor(colors: [Self.black, Self.red])
        lassoPage(editor)
        let blue = PenSettings.builtInColors[1]
        editor.lassoActionForTesting(.color(blue))
        XCTAssertEqual(editor.lassoBarForTesting.color, .single(blue), "the button takes the new colour")
        XCTAssertTrue(editor.undoEnabledForTesting, "undo is offered while the selection is held")
        // Undo while still selected: as before it was taken.
        editor.undo()
        XCTAssertNil(editor.selectionForTesting)
        editor.syncForTesting()
        XCTAssertEqual(note.ink(0).map(\.c), [Self.black, Self.red])
        // Recoloured and put down, then undone.
        lassoPage(editor)
        editor.lassoActionForTesting(.color(blue))
        editor.placeSelectionForTesting()
        editor.syncForTesting()
        XCTAssertEqual(note.ink(0).map(\.c), [[blue.x, blue.y, blue.z], [blue.x, blue.y, blue.z]])
        editor.undo()
        XCTAssertEqual(Set(note.ink(0).map(\.c)), Set([Self.black, Self.red]), "back to black and red")
        library.close(note)
    }

    func testCutAndDeleteCanBeUndone() throws {
        let (note, editor) = try editor(colors: [Self.black])
        for action in [SelectionOverlay.Action.cut, .delete] {
            lassoPage(editor)
            editor.lassoActionForTesting(action)
            editor.syncForTesting()
            XCTAssertTrue(note.ink(0).isEmpty, "\(action)")
            editor.undo()
            XCTAssertEqual(note.ink(0).count, 1, "\(action) undone")
        }
        library.close(note)
    }

    func testCopyPutsTheSelectionDownAndTheBarGoes() throws {
        let (note, editor) = try editor(colors: [Self.black, Self.red])
        lassoPage(editor)
        XCTAssertNotNil(editor.lassoBarFrameForTesting)
        editor.lassoActionForTesting(.copy)
        XCTAssertNil(editor.selectionForTesting, "copied, then let go")
        XCTAssertNil(editor.lassoBarFrameForTesting, "the bar goes")
        editor.syncForTesting()
        XCTAssertEqual(note.ink(0).count, 2, "the strokes stay where they were")
        library.close(note)
    }

    func testToolsWithNothingToSetLeaveTheSubBarEmpty() throws {
        let (note, editor) = try editor(colors: [Self.black])
        for tool in [ChromeTool.lasso, .image, .laser, .sticker] {
            editor.chromeTapped(tool)
            XCTAssertTrue(editor.subBarContentForTesting.isEmpty, "\(tool): no name shown")
        }
        // The text tool has its own bar (colours, size, font, bold, italic, alignment).
        editor.chromeTapped(.textBox)
        XCTAssertFalse(editor.subBarContentForTesting.isEmpty, "the text tool has its bar")
        editor.chromeTapped(.pen)
        XCTAssertFalse(editor.subBarContentForTesting.isEmpty, "the pen still has its bar")
        library.close(note)
    }

    // MARK: - Where the bar goes

    func testPlacedAboveCentredAndKeptOnScreen() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: LassoStyle.barWidth(buttons: 7), height: LassoStyle.barHeight)
        XCTAssertEqual(size.width, 317)
        let above = LassoStyle.place(size, around: CGRect(x: 400, y: 300, width: 200, height: 100), in: bounds)
        XCTAssertFalse(above.below)
        XCTAssertEqual(above.frame.maxY, 300 - LassoStyle.gap)
        XCTAssertEqual(above.frame.midX, 500)
        // No room above: below.
        let below = LassoStyle.place(size, around: CGRect(x: 400, y: 30, width: 200, height: 100), in: bounds)
        XCTAssertTrue(below.below)
        XCTAssertEqual(below.frame.minY, 130 + LassoStyle.gap)
        // Near the left and right edges: kept inside.
        XCTAssertEqual(LassoStyle.place(size, around: CGRect(x: 0, y: 300, width: 40, height: 40), in: bounds).frame.minX, LassoStyle.margin)
        XCTAssertEqual(LassoStyle.place(size, around: CGRect(x: 980, y: 300, width: 20, height: 40), in: bounds).frame.maxX,
                       1000 - LassoStyle.margin)
    }

    func testTheBarGoesBelowWhenTheSelectionIsAtTheTopAndFollowsAMove() throws {
        let (note, editor) = try editor(colors: [Self.black], down: 300)
        // Round the line only (300 page units down).
        let line = editor.canvasRectForTesting(page: 0, pageUnits: CGRect(x: 80, y: 280, width: 240, height: 60))
        editor.lassoForTesting(line)
        let shown = try XCTUnwrap(editor.lassoBarFrameForTesting)
        let lassoTop = editor.screenPointForTesting(CGPoint(x: line.midX, y: line.minY)).y
        XCTAssertFalse(editor.lassoBarBelowForTesting)
        XCTAssertEqual(shown.maxY, lassoTop - LassoStyle.gap, accuracy: 0.5, "above, 14 from the lasso")
        XCTAssertEqual(shown.midX, editor.screenPointForTesting(CGPoint(x: line.midX, y: line.midY)).x, accuracy: 0.5)
        // Moved: hidden while it moves, then back above where it is now.
        editor.moveSelectionForTesting(by: CGPoint(x: 0, y: 200))
        XCTAssertNil(editor.lassoBarFrameForTesting, "hidden while moving")
        editor.endManipulationForTesting()
        let moved = try XCTUnwrap(editor.lassoBarFrameForTesting)
        XCTAssertGreaterThan(moved.minY, shown.minY + 50)
        // Moved up to the very top of what is shown: the bar goes below.
        let top = editor.screenPointForTesting(CGPoint(x: line.midX, y: line.minY + 200)).y
        let pagesTop = editor.pagesFrameForTesting.minY
        let perCanvas = editor.screenPointForTesting(CGPoint(x: 1, y: 0)).x - editor.screenPointForTesting(.zero).x
        editor.moveSelectionForTesting(by: CGPoint(x: 0, y: -(top - pagesTop - 10) / perCanvas))
        editor.endManipulationForTesting()
        _ = editor.lassoBarFrameForTesting
        XCTAssertTrue(editor.lassoBarBelowForTesting, "no room above: below")
        editor.placeSelectionForTesting()
        library.close(note)
    }

    // MARK: - Transforming

    func testWhileTransformingTheTransformButtonGoes() throws {
        let (note, editor) = try editor(colors: [Self.black])
        lassoPage(editor)
        XCTAssertEqual(editor.lassoBarForTesting.items, [.color, .transform, .copy, .cut, .duplicate, .element, .delete])
        editor.lassoActionForTesting(.transform)
        _ = editor.lassoBarFrameForTesting
        XCTAssertEqual(editor.lassoBarForTesting.items, [.color, .copy, .cut, .duplicate, .element, .delete],
                       "the same order, without transform")
        XCTAssertEqual(editor.lassoBarFrameForTesting?.width, LassoStyle.barWidth(buttons: 6))
        // Making an element does nothing yet.
        editor.lassoActionForTesting(.element)
        XCTAssertNotNil(editor.selectionForTesting)
        editor.placeSelectionForTesting()
        library.close(note)
    }

    func testTheBarsIconsHaveSFSymbols() {
        for name in ["selection.pin.in.out", "scissors", "seal", "doc.on.doc", "plus.square.on.square", "trash"] {
            XCTAssertNotNil(UIImage(systemName: name), name)
        }
        for id in ["lasso-transform", "lasso-cut", "lasso-element"] {
            XCTAssertNotNil(ThemeIcons.places[id], id)
        }
    }
}
