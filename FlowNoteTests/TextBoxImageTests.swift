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

    /// Blank A4 pages.
    static func blankPDF(pages: Int = 1) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            for _ in 0..<pages { ctx.beginPage() }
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
        let insets = PageText.insets(e)
        return Int(((e.size.height - insets.top - insets.bottom) / font.lineHeight).rounded())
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

        // A tap elsewhere while writing: the box is done, and nothing more.
        let elsewhere = canvas(editor, note, CGPoint(x: 300, y: 500))
        editor.tapForTesting(at: elsewhere, pencil: true)
        XCTAssertFalse(editor.isWritingTextForTesting, "a tap while writing only ends it")
        XCTAssertEqual(try box(editor).string, "はじめての テキスト")
        XCTAssertEqual(editor.toolForTesting, .pen, "ended: back to the pen")
        editor.setToolForTesting(.text)
        // Not writing: a tap there makes a new box, its text starting at the tap.
        editor.tapForTesting(at: elsewhere, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting, "a tap, not writing, makes a new box there")
        XCTAssertEqual(try XCTUnwrap(editor.textEditingElementForTesting).x, Float(elsewhere.x) - Float(PageText.insets(try box(editor)).left),
                       accuracy: 1, "the new box's text starts at the tap")

        // A finger tap on empty space while the new box is empty: it goes, and no other is made.
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 300, y: 700)), pencil: false)
        XCTAssertFalse(editor.isWritingTextForTesting, "a finger tap while writing only ends it")
        XCTAssertEqual(editor.elementsForTesting.count, 1, "an empty box is not kept")
        XCTAssertEqual(editor.toolForTesting, .pen, "an empty box gone: back to the pen too")
        editor.setToolForTesting(.text)

        // A tap on the box: held as a block (no keyboard); a tap on its text again: written in.
        let written = try box(editor)
        editor.tapForTesting(at: written.center, pencil: true)
        XCTAssertFalse(editor.isWritingTextForTesting, "a tap on a box holds it, without the keyboard")
        XCTAssertNotNil(editor.heldElementForTesting)
        XCTAssertEqual(editor.selectionBarItemsForTesting, [.color, .copy, .cut, .duplicate, .link, .delete])
        // A tap outside while it is held: put down, and a new box written in there.
        editor.tapForTesting(at: elsewhere, pencil: true)
        XCTAssertNil(editor.heldElementForTesting)
        XCTAssertTrue(editor.isWritingTextForTesting, "a tap that puts a selection down makes a new box there")
        editor.endTextEditingForTesting()
        XCTAssertEqual(editor.elementsForTesting.count, 1)
        editor.tapForTesting(at: written.center, pencil: true)
        editor.tapForTesting(at: written.center, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting, "a second tap on the held box writes in it")
        // The caret went where it was tapped (the middle of the text): to the end, then typed.
        let view = try XCTUnwrap(editor.textViewForTesting)
        XCTAssertLessThan(view.selectedRange.location, view.attributedText.length, "the caret where the text was tapped")
        view.selectedRange = NSRange(location: view.attributedText.length, length: 0)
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
        let perPoint = editor.canvasPerTextPointForTesting(page: 0)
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
        editor.typeForTesting("右の端で折り返す長い文です。右の端で折り返す長い文です。右の端で折り返す長い文です。右の端で折り返す長い文です。右の端で折り返す長い文です。")
        editor.endTextEditingForTesting()
        let first = try box(editor)
        let wrap = CGFloat(try XCTUnwrap(first.wrap))
        let margin = PageText.insets(first)
        XCTAssertGreaterThan(margin.left, 0, "a new box has margins")
        XCTAssertEqual(wrap - margin.left - margin.right, page.maxX - CGFloat(first.x) - margin.left, accuracy: 0.5,
                       "its text wraps at the page's right edge")
        XCTAssertLessThanOrEqual(CGFloat(first.x) + first.size.width - margin.right, page.maxX + 0.5, "its text not past the page's edge")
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
        XCTAssertEqual(CGFloat(again.wrap ?? 0) - margin.right, page.maxX - CGFloat(again.x), accuracy: 0.5, "written in again, it wraps at the edge")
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

    func testPageFilesWithElementsAreTheNewerVersionAndOldPagesReadAsBefore() throws {
        var element = PageElement.textBox(at: CGPoint(x: 10, y: 20), wrap: 300, style: .defaultStyle)
        element.text?[0].t = "新しい箱"
        let picture = PageElement.picture("images/abc.png", frame: CGRect(x: 50, y: 60, width: 200, height: 100))
        let stroke = PageStroke(p: [0, 0, 10, 10], w: 2, c: [1, 0, 0], m: PageStroke.paintMode)
        let file = PageInkFile(strokes: [stroke, .element(element), .element(picture)])
        let data = try JSONEncoder().encode(file)

        // As an older app decodes it: the version says it is newer than it reads (it stops there).
        let old = try JSONDecoder().decode(OldPageInkFile.self, from: data)
        XCTAssertEqual(old.formatVersion, NoteFormat.elementsVersion, "a page file with elements: the newer version")
        XCTAssertGreaterThan(old.formatVersion, 2, "older apps (reading up to 2) refuse it")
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

    /// What an app before build 97 does on opening a note (`NoteTOC.decode` then: versions up to
    /// 2), its message included.
    private func openAsOlderApp(_ package: URL) -> String? {
        struct Header: Decodable { var format: String?; var formatVersion: Int }
        guard let data = try? Data(contentsOf: package.appendingPathComponent(NoteFormat.tocFile)),
              let header = try? JSONDecoder().decode(Header.self, from: data) else { return "読めない" }
        guard header.formatVersion <= 2 else {
            return NoteFileError.unsupportedVersion(header.formatVersion).errorDescription
        }
        return nil  // opened
    }

    private func tocVersion(_ package: URL) throws -> Int {
        struct Header: Decodable { var formatVersion: Int }
        return try JSONDecoder().decode(Header.self, from: Data(contentsOf: package.appendingPathComponent(NoteFormat.tocFile))).formatVersion
    }

    /// A page's list with one picture (file added to the note) and one text box, in page units.
    private func elements(_ note: NoteDocument) -> [PageStroke] {
        let file = note.images.add(Self.picturePNG())
        var text = PageElement.textBox(at: CGPoint(x: 100, y: 100), wrap: 400, style: .defaultStyle)
        text.text?[0].t = "古いアプリ"
        return [PageStroke(p: [0, 0, 50, 50], w: 2, c: [0, 0, 0]),
                .element(.picture(file, frame: CGRect(x: 100, y: 300, width: 200, height: 100))),
                .element(text)]
    }

    func testOnlyNotesWithTextBoxesOrPicturesAreANewerVersionForOlderApps() throws {
        // No text box, no picture: the version older apps open.
        let plainURL = try library.create(title: "線だけ", pdf: Self.blankPDF())
        let plain = try library.open(plainURL)
        plain.apply([0: [PageStroke(p: [0, 0, 50, 50], w: 2, c: [0, 0, 0], m: PageStroke.paintMode)]], origin: nil)
        try plain.saveNow()
        library.close(plain)
        XCTAssertEqual(try tocVersion(plainURL), 2)
        XCTAssertNil(openAsOlderApp(plainURL), "an older app opens a note with only lines")

        // With them: older apps refuse it with their message (and never save it without them).
        let url = try library.create(title: "箱あり", pdf: Self.blankPDF())
        var note = try library.open(url)
        note.apply([0: elements(note)], origin: nil)
        try note.saveNow()
        library.close(note)
        XCTAssertEqual(try tocVersion(url), 3)
        let message = openAsOlderApp(url)
        XCTAssertEqual(message, "新しい形式のノートです（形式 3）。アプリを更新してください")
        print("FORMAT older app on a note with text boxes: \(message ?? "opened")")
        // This app opens it, everything there.
        note = try library.open(url)
        XCTAssertEqual(note.ink(0).compactMap(\.e).count, 2)

        // All of them gone: the version older apps open again.
        note.apply([0: note.ink(0).filter { $0.e == nil }], origin: nil)
        try note.saveNow()
        library.close(note)
        XCTAssertEqual(try tocVersion(url), 2, "no text box or picture left: back to the version older apps open")
        XCTAssertNil(openAsOlderApp(url))

        // A page with them in the trash still counts (put back, an older app would lose them).
        let trashURL = try library.create(title: "ゴミ箱", pdf: Self.blankPDF(pages: 2))
        note = try library.open(trashURL)
        defer { library.close(note) }
        note.apply([0: elements(note)], origin: nil)
        XCTAssertTrue(note.trashPages([0]))
        try note.saveNow()
        XCTAssertEqual(try tocVersion(trashURL), 3, "a page in the trash with a picture keeps the newer version")
    }

    func testUnusedPictureFilesGoAfterSavingAndOnOpeningButNotThoseOfPagesInTheTrash() throws {
        let url = try library.create(title: "使わない画像", pdf: Self.blankPDF(pages: 2))
        var note = try library.open(url)
        let list = elements(note)
        let file = try XCTUnwrap(list.compactMap(\.e?.image).first)
        let path = url.appendingPathComponent(file).path
        note.apply([0: list], origin: nil)
        try note.saveNow()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "saved with the page")

        // Its page in the trash: the file stays (the page can come back).
        XCTAssertTrue(note.trashPages([0]))
        note.closeHistory()
        try note.saveNow()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "a page in the trash keeps its picture")
        library.close(note)
        NoteDocument.saveQueue.sync {}
        note = try library.open(url)
        NoteDocument.saveQueue.sync {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "kept on opening too")

        // The trash emptied: no page uses it any more, it goes with the save.
        note.emptyTrash()
        note.closeHistory()
        try note.saveNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "an unused picture goes after saving")
        library.close(note)

        // A picture file nothing uses (left by an earlier save): gone on opening.
        let stray = url.appendingPathComponent("\(NoteImages.directory)/\(String(repeating: "a", count: 64)).png")
        try FileManager.default.createDirectory(at: stray.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.picturePNG().write(to: stray)
        note = try library.open(url)
        defer { library.close(note) }
        NoteDocument.saveQueue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path), "an unused picture goes on opening")

        // Deleted but undo can bring it back: kept until then.
        let again = elements(note)
        let kept = try XCTUnwrap(again.compactMap(\.e?.image).first)
        note.apply([0: again], origin: nil)
        try note.saveNow()
        note.apply([0: []], origin: nil)
        try note.saveNow()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(kept).path), "undo can bring it back: kept")
    }

    func testTextBoxesAndPicturesPasteIntoAnotherNote() throws {
        InkClipboard.shared.clear()
        defer { InkClipboard.shared.clear() }
        let fromURL = try library.create(title: "コピー元", pdf: Self.blankPDF())
        let toURL = try library.create(title: "コピー先", pdf: Self.blankPDF())
        let from = try library.open(fromURL)
        let (editorA, windowA) = openEditor(from)
        editorA.addPictureForTesting(Self.picturePNG())
        let held = try XCTUnwrap(editorA.heldElementForTesting)
        let file = try XCTUnwrap(held.image)
        editorA.lassoActionForTesting(.copy)
        windowA.isHidden = true
        editorA.syncForTesting()
        try from.saveNow()
        library.close(from)

        let to = try library.open(toURL)
        let (editorB, windowB) = openEditor(to)
        let there = canvas(editorB, to, CGPoint(x: 300, y: 300))
        editorB.longPressForTesting(at: there)
        XCTAssertTrue(editorB.pasteMenuShownForTesting, "the paste menu in the other note")
        editorB.lassoActionForTesting(.paste)
        let pasted = try XCTUnwrap(editorB.heldElementForTesting, "pasted into the other note")
        XCTAssertEqual(pasted.image, file)
        XCTAssertEqual(pasted.size.width, held.size.width, accuracy: 1, "the same size on the page")
        editorB.placeSelectionForTesting()
        editorB.syncForTesting()
        try to.saveNow()
        windowB.isHidden = true
        library.close(to)
        XCTAssertTrue(FileManager.default.fileExists(atPath: toURL.appendingPathComponent(file).path), "the picture's file came with it")
    }

    func testCopiedPagesTakeTheirPicturesToAnotherNote() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TextBoxImageTests-\(UUID().uuidString)"))
        let clipboard = PageClipboard(folder: root.appendingPathComponent("Clip"), defaults: defaults)
        let fromURL = try library.create(title: "ページ元", pdf: Self.blankPDF())
        let from = try library.open(fromURL)
        let list = elements(from)
        let file = try XCTUnwrap(list.compactMap(\.e?.image).first)
        from.apply([0: list], origin: nil)
        try from.saveNow()
        let copied = expectation(description: "copied")
        clipboard.copy(from.clipSource([0])) { error in
            XCTAssertNil(error)
            copied.fulfill()
        }
        wait(for: [copied], timeout: 10)
        library.close(from)

        let toURL = try library.create(title: "ページ先", pdf: Self.blankPDF())
        let to = try library.open(toURL)
        defer { library.close(to) }
        let read = expectation(description: "read")
        var result: (clip: PageClip, pdfs: [String: Data])?
        clipboard.read(known: to.attachmentHashes) { r in
            result = try? r.get()
            read.fulfill()
        }
        wait(for: [read], timeout: 10)
        let (clip, pdfs) = try XCTUnwrap(result)
        XCTAssertEqual(clip.images, [file])
        XCTAssertEqual(to.paste(clip, pdfs: pdfs, at: 1), 1)
        try to.saveNow()
        XCTAssertTrue(FileManager.default.fileExists(atPath: toURL.appendingPathComponent(file).path), "the picture's file went with the page")
        XCTAssertEqual(to.ink(1).compactMap(\.e).count, 2, "its text box and picture too")
        XCTAssertEqual(to.toc.pages[1].images, [file])
    }

    /// A page counts as changed (and is saved) when a text box's or picture's contents change, or
    /// a line's style or way of drawing, not only when the number of entries or a line's points,
    /// width or colour change.
    func testAChangedTextBoxPictureOrLineStyleCountsAsAChange() {
        var e = PageElement.textBox(at: CGPoint(x: 10, y: 10), wrap: 200, style: .defaultStyle)
        e.text?[0].t = "前"
        let a = InkStroke(element: e)
        func check(_ change: (inout PageElement) -> Void, _ what: String) {
            var f = e
            change(&f)
            XCTAssertFalse(InkNoteViewController.same([a], [InkStroke(element: f)]), what)
        }
        XCTAssertTrue(InkNoteViewController.same([a], [InkStroke(element: e)]), "the same contents: no change")
        check({ $0.text?[0].t = "後" }, "text written again")
        check({ $0.x += 5 }, "moved")
        check({ $0.w = 120 }, "made wider")
        check({ $0.r = 0.5 }, "turned")
        check({ $0.text?[0].b = true }, "made bold")
        let p = PageElement.picture("images/x.png", frame: CGRect(x: 0, y: 0, width: 100, height: 50))
        var bigger = p
        bigger.w = 200
        XCTAssertFalse(InkNoteViewController.same([InkStroke(element: p)], [InkStroke(element: bigger)]), "a picture made bigger")

        let line = InkStroke(width: 2, color: SIMD3(0, 0, 0))
        line.points = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)]
        let dashed = line.transformed(.identity)
        dashed.style = .dashed
        XCTAssertFalse(InkNoteViewController.same([line], [dashed]), "a line's style")
        let painted = line.transformed(.identity)
        painted.paints = true
        XCTAssertFalse(InkNoteViewController.same([line], [painted]), "a line's way of drawing")
        XCTAssertTrue(InkNoteViewController.same([line], [line.transformed(.identity)]), "an equal copy")
    }
}
