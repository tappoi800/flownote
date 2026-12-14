import UIKit
import XCTest
@testable import FlowNote

/// Text boxes and pictures on a page, through the editor as it is used: the text tool makes,
/// picks and writes in a text box; a tap that ends writing or puts a selection down makes none;
/// an empty box goes; a box wraps at the page's right edge, keeps that when moved, wraps again
/// when written in again, and keeps a width set by its side handles; a picture is put in the
/// middle of the page and held; a finger tap picks a picture, the Pencil does not; the paste
/// menu puts what was copied where it was pressed; all of it is saved and read back the same.
/// Also: a page file with text boxes and pictures read as an older app reads it. Every page and
/// picture here is made by the test.
final class TextBoxImageTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TextBoxImageTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    /// A blank A4 page.
    static func blankPDF() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            ctx.beginPage()
        }
    }

    /// A picture made here: 400 x 200 pixels, a red half and a blue half.
    static func picturePNG() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200), format: format).pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
        }
    }

    private func openEditor(_ note: NoteDocument) -> (InkNoteViewController, UIWindow) {
        let editor = InkNoteViewController(note: note)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        window.rootViewController = editor
        window.isHidden = false
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        return (editor, window)
    }

    /// Canvas point of a page point (PDF points) on page 0.
    private func canvas(_ editor: InkNoteViewController, _ note: NoteDocument, _ p: CGPoint) -> CGPoint {
        let k = 1000 / note.toc.unitWidth
        return editor.canvasRectForTesting(page: 0, pageUnits: CGRect(x: p.x * k, y: p.y * k, width: 0, height: 0)).origin
    }

    private func spin() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    /// The only text box on the canvas.
    private func box(_ editor: InkNoteViewController, file: StaticString = #filePath, line: UInt = #line) throws -> PageElement {
        let boxes = editor.elementsForTesting.filter(\.isText)
        XCTAssertEqual(boxes.count, 1, "text boxes", file: file, line: line)
        return try XCTUnwrap(boxes.first, file: file, line: line)
    }

    private func lines(_ e: PageElement) -> Int {
        let font = PageText.font(e.text?.first ?? .defaultStyle)
        return Int((e.size.height / font.lineHeight).rounded())
    }

    // MARK: - Text boxes

    func testATextBoxIsMadePickedWrittenInAndSaved() throws {
        let url = try library.create(title: "テキスト", pdf: Self.blankPDF())
        var note = try library.open(url)
        let (editor, window) = openEditor(note)
        editor.setToolForTesting(.text)

        // A tap on the page with nothing selected: a new box, written in.
        let at = canvas(editor, note, CGPoint(x: 80, y: 120))
        editor.tapForTesting(at: at, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting, "a tap makes a text box and writes in it")
        XCTAssertNotNil(editor.textViewForTesting?.window, "the system's text view is on screen")
        editor.typeForTesting("はじめての テキスト")
        spin()

        // A tap elsewhere while writing: writing ends, no new box.
        let elsewhere = canvas(editor, note, CGPoint(x: 300, y: 500))
        editor.tapForTesting(at: elsewhere, pencil: true)
        XCTAssertFalse(editor.isWritingTextForTesting, "a tap while writing only ends it")
        XCTAssertEqual(try box(editor).string, "はじめての テキスト")

        // A tap on empty space again: a new box; left empty, it goes.
        editor.tapForTesting(at: elsewhere, pencil: false)
        XCTAssertTrue(editor.isWritingTextForTesting, "a finger tap on empty space makes a box too")
        editor.endTextEditingForTesting()
        XCTAssertEqual(editor.elementsForTesting.count, 1, "an empty box is not kept")

        // A tap on the box: held as a block (no keyboard); a tap on its text again: written in.
        let written = try box(editor)
        editor.tapForTesting(at: written.center, pencil: true)
        XCTAssertFalse(editor.isWritingTextForTesting, "a tap on a box holds it, without the keyboard")
        XCTAssertNotNil(editor.heldElementForTesting)
        XCTAssertEqual(editor.selectionBarItemsForTesting, [.color, .copy, .cut, .duplicate, .delete])
        // A tap outside while it is held: only put down.
        editor.tapForTesting(at: elsewhere, pencil: true)
        XCTAssertNil(editor.heldElementForTesting)
        XCTAssertFalse(editor.isWritingTextForTesting, "a tap that puts a selection down makes no box")
        XCTAssertEqual(editor.elementsForTesting.count, 1)
        editor.tapForTesting(at: written.center, pencil: true)
        editor.tapForTesting(at: written.center, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting, "a second tap on the held box writes in it")
        editor.typeForTesting("！")
        editor.endTextEditingForTesting()
        XCTAssertEqual(try box(editor).string, "はじめての テキスト！")

        // The look: bigger by 2 points and bold, on the whole box while it is held.
        let before = try box(editor)
        editor.tapForTesting(at: before.center, pencil: true)
        editor.applyTextStyleForTesting(.size(2))
        editor.applyTextStyleForTesting(.bold)
        editor.placeSelectionForTesting()
        let styled = try box(editor)
        let perPoint = editor.canvasPerPointForTesting(page: 0)
        let pointsBefore = CGFloat(before.text?.first?.size ?? 0) / perPoint
        let pointsAfter = CGFloat(styled.text?.first?.size ?? 0) / perPoint
        XCTAssertEqual(pointsAfter, pointsBefore + 2, accuracy: 0.05, "the size goes up by 2 points")
        XCTAssertEqual(styled.text?.allSatisfy(\.bold), true)

        // Saved and read back: the same box (page units), in the page file's elements.
        editor.syncForTesting()
        try note.saveNow()
        let saved = note.ink(0).compactMap(\.e)
        window.isHidden = true
        library.close(note)
        NoteDocument.saveQueue.sync {}
        note = try library.open(url)
        defer { library.close(note) }
        let reread = note.ink(0).compactMap(\.e)
        XCTAssertEqual(reread.count, 1)
        XCTAssertEqual(reread, saved, "the text box reads back as it was saved")
        XCTAssertEqual(reread.first?.string, "はじめての テキスト！")
        let file = try XCTUnwrap(note.toc.pages[0].ink)
        let ink = try JSONDecoder().decode(PageInkFile.self, from: Data(contentsOf: url.appendingPathComponent(file)))
        XCTAssertEqual(ink.elements?.count, 1, "kept in the page file's elements")
        XCTAssertTrue(ink.strokes.allSatisfy { $0.e == nil }, "not among the strokes")
        print("TEXTBOX saved: \(String(data: try JSONEncoder().encode(reread), encoding: .utf8) ?? "")")
    }

    func testATextBoxWrapsAtThePageEdgeKeepsItWhenMovedAndWrapsAgainWhenWrittenIn() throws {
        let url = try library.create(title: "折り返し", pdf: Self.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }
        editor.setToolForTesting(.text)
        let page = editor.pageFrameForTesting(0)

        let at = canvas(editor, note, CGPoint(x: 420, y: 200))
        editor.tapForTesting(at: at, pencil: true)
        editor.typeForTesting("右の端で折り返す長い文です。右の端で折り返す長い文です。右の端で折り返す長い文です。")
        editor.endTextEditingForTesting()
        let first = try box(editor)
        let wrap = CGFloat(try XCTUnwrap(first.wrap))
        XCTAssertEqual(wrap, page.maxX - CGFloat(first.x), accuracy: 0.5, "it wraps at the page's right edge")
        XCTAssertLessThanOrEqual(CGFloat(first.x) + first.size.width, page.maxX + 0.5, "not past the page's edge")
        let linesThere = lines(first)
        XCTAssertGreaterThan(linesThere, 2, "a long text wraps on several lines")
        XCTAssertNil(first.w, "its width is not set")

        // Moved to the left: the same wrap and the same lines.
        editor.tapForTesting(at: first.center, pencil: true)
        let dx = -300 * editor.canvasPerPointForTesting(page: 0)
        editor.moveSelectionForTesting(by: CGPoint(x: dx, y: 0))
        editor.endManipulationForTesting()
        editor.placeSelectionForTesting()
        let moved = try box(editor)
        XCTAssertEqual(CGFloat(moved.x), CGFloat(first.x) + dx, accuracy: 0.5)
        XCTAssertEqual(CGFloat(moved.wrap ?? 0), wrap, accuracy: 0.01, "moving keeps where it wraps")
        XCTAssertEqual(lines(moved), linesThere, "moving keeps the lines")

        // Written in again: it wraps at the right edge from where it is now.
        editor.tapForTesting(at: moved.center, pencil: true)
        editor.tapForTesting(at: moved.center, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting)
        editor.endTextEditingForTesting()
        let again = try box(editor)
        XCTAssertEqual(CGFloat(again.wrap ?? 0), page.maxX - CGFloat(again.x), accuracy: 0.5, "written in again, it wraps at the edge")
        XCTAssertLessThan(lines(again), linesThere, "with more room, fewer lines")
        print("TEXTBOX wrap: lines \(linesThere) -> moved \(lines(moved)) -> again \(lines(again))")
    }

    func testATextBoxsWidthIsSetByItsSides() throws {
        let url = try library.create(title: "幅", pdf: Self.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }
        editor.setToolForTesting(.text)

        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 60, y: 300)), pencil: true)
        editor.typeForTesting("幅を決めた箱は、その幅で折り返します。幅を決めた箱は、その幅で折り返します。")
        editor.endTextEditingForTesting()
        let start = try box(editor)
        let sizeBefore = start.text?.first?.size
        editor.tapForTesting(at: start.center, pencil: true)
        let width = 150 * editor.canvasPerPointForTesting(page: 0)
        editor.dragTextSideForTesting(1, to: CGPoint(x: CGFloat(start.x) + width, y: start.center.y))
        editor.placeSelectionForTesting()
        let fixed = try box(editor)
        XCTAssertEqual(CGFloat(fixed.w ?? 0), width, accuracy: 0.5, "the right side sets its width")
        XCTAssertEqual(fixed.size.width, width, accuracy: 0.5)
        XCTAssertEqual(fixed.text?.first?.size, sizeBefore, "the text's size does not change")
        XCTAssertGreaterThan(lines(fixed), lines(start), "narrower: more lines")

        // Written in again: the width stays.
        editor.tapForTesting(at: fixed.center, pencil: true)
        editor.tapForTesting(at: fixed.center, pencil: true)
        editor.typeForTesting("もっと")
        editor.endTextEditingForTesting()
        XCTAssertEqual(CGFloat(try box(editor).w ?? 0), width, accuracy: 0.5, "a width set stays when written in")
    }

    // MARK: - Pictures

    func testAPictureGoesInTheMiddleOfThePageAndOnlyAFingerTapPicksIt() throws {
        let url = try library.create(title: "画像", pdf: Self.blankPDF())
        var note = try library.open(url)
        let (editor, window) = openEditor(note)
        let page = editor.pageFrameForTesting(0)

        editor.addPictureForTesting(Self.picturePNG())
        let held = try XCTUnwrap(editor.heldElementForTesting, "the picture is held as a block")
        XCTAssertEqual(editor.selectionBarItemsForTesting, [.copy, .cut, .duplicate, .delete], "no colour for a picture")
        let size = held.size
        XCTAssertEqual(size.width / size.height, 2, accuracy: 0.01, "its proportions kept")
        XCTAssertEqual(size.width, page.width * 0.6, accuracy: 0.5, "as wide as 60 % of the page (the limit it meets first)")
        XCTAssertLessThanOrEqual(size.height, page.height * 0.6 + 0.5)
        XCTAssertEqual(held.center.x, page.midX, accuracy: 0.5)
        XCTAssertEqual(held.center.y, page.midY, accuracy: 0.5, "in the middle of the page")
        editor.placeSelectionForTesting()
        XCTAssertEqual(editor.elementsForTesting.filter(\.isImage).count, 1)

        // The pen: a Pencil tap on it does not pick it.
        editor.setToolForTesting(.pen)
        editor.tapForTesting(at: held.center, pencil: true)
        XCTAssertNil(editor.heldElementForTesting, "the Pencil does not pick a picture")
        // A finger drag starting on it scrolls (nothing held to take it).
        XCTAssertFalse(editor.fingerDragForTesting(from: held.center, to: CGPoint(x: held.center.x, y: held.center.y + 200)))
        // A finger tap picks it, whatever the tool.
        for tool in [InkNoteViewController.Tool.pen, .eraser, .lasso, .text] {
            editor.setToolForTesting(tool)
            editor.tapForTesting(at: held.center, pencil: false)
            XCTAssertNotNil(editor.heldElementForTesting, "a finger tap picks the picture (\(tool))")
            editor.placeSelectionForTesting()
        }

        // The paste menu: copied, then pasted where the page is pressed.
        editor.tapForTesting(at: held.center, pencil: false)
        editor.lassoActionForTesting(.copy)
        editor.placeSelectionForTesting()
        let there = canvas(editor, note, CGPoint(x: 300, y: 150))
        editor.longPressForTesting(at: there)
        spin()
        XCTAssertTrue(editor.pasteMenuShownForTesting, "a long press shows the paste menu")
        editor.lassoActionForTesting(.paste)
        let pasted = try XCTUnwrap(editor.heldElementForTesting, "pasted and held as a block")
        XCTAssertEqual(pasted.center.x, there.x, accuracy: 0.5)
        XCTAssertEqual(pasted.center.y, there.y, accuracy: 0.5, "pasted where it was pressed")
        XCTAssertEqual(pasted.image, held.image, "the same picture file")
        editor.placeSelectionForTesting()
        XCTAssertEqual(editor.elementsForTesting.filter(\.isImage).count, 2)

        // Saved: the picture file once in the note, read back the same.
        editor.syncForTesting()
        try note.saveNow()
        let saved = note.ink(0).compactMap(\.e)
        window.isHidden = true
        library.close(note)
        NoteDocument.saveQueue.sync {}
        let file = try XCTUnwrap(held.image)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(file).path), "the picture's file is in the note")
        let files = try FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(NoteImages.directory).path)
        XCTAssertEqual(files.count, 1, "kept once for both")
        note = try library.open(url)
        defer { library.close(note) }
        XCTAssertEqual(note.ink(0).compactMap(\.e), saved)
        XCTAssertEqual(note.images.pixelSize(file), CGSize(width: 400, height: 200))
        print("IMAGE saved: \(saved.count) pictures, file \(file)")
    }

    // MARK: - Older notes and older apps

    /// A page file as the app before build 97 reads it (its own types, as they were).
    private struct OldPageStroke: Codable {
        var p: [Float]
        var w: Float
        var c: [Float]
        var s: Int? = nil
        var ph: Float? = nil
    }

    private struct OldPageInkFile: Codable {
        var formatVersion: Int
        var strokes: [OldPageStroke]
    }

    func testOlderAppsReadNewPagesAndNewAppsReadOldOnes() throws {
        var element = PageElement.textBox(at: CGPoint(x: 10, y: 20), wrap: 300, style: .defaultStyle)
        element.text?[0].t = "新しい箱"
        let picture = PageElement.picture("images/abc.png", frame: CGRect(x: 50, y: 60, width: 200, height: 100))
        let stroke = PageStroke(p: [0, 0, 10, 10], w: 2, c: [1, 0, 0], m: PageStroke.paintMode)
        let file = PageInkFile(strokes: [stroke, .element(element), .element(picture)])
        let data = try JSONEncoder().encode(file)

        // An older app: reads the strokes, the version it knows, and leaves the rest.
        let old = try JSONDecoder().decode(OldPageInkFile.self, from: data)
        XCTAssertEqual(old.formatVersion, NoteFormat.currentVersion)
        XCTAssertLessThanOrEqual(old.formatVersion, 2, "the format version is not raised (older apps open the note)")
        XCTAssertEqual(old.strokes.count, 1)
        XCTAssertEqual(old.strokes.first?.p, [0, 0, 10, 10])

        // This app: everything back.
        let new = try JSONDecoder().decode(PageInkFile.self, from: data)
        XCTAssertEqual(new.content.count, 3)
        XCTAssertEqual(new.content.compactMap(\.e), [element, picture])

        // A page written by an older app: read as before, no elements.
        let older = OldPageInkFile(formatVersion: 2, strokes: [OldPageStroke(p: [1, 2, 3, 4], w: 1, c: [0, 0, 1])])
        let read = try JSONDecoder().decode(PageInkFile.self, from: JSONEncoder().encode(older))
        XCTAssertNil(read.elements)
        XCTAssertEqual(read.content.count, 1)
        XCTAssertNil(read.content.first?.m, "an old stroke is still darkened")
        print("FORMAT new page file: \(String(data: data, encoding: .utf8) ?? "")")
    }
}
