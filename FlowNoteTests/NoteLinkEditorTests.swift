import UIKit
import XCTest
@testable import FlowNote

/// Links to notes in the editor: put in from the bar (a held box: at the end; while writing: at
/// the caret), plain text after them, a finger tap opens them (a pen tap does not), a missing
/// note is only told.
final class NoteLinkEditorTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteLinkEditorTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        InkNoteViewController.linkLibraryForTesting = library
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        InkNoteViewController.linkLibraryForTesting = nil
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

    private func canvas(_ editor: InkNoteViewController, _ note: NoteDocument, _ p: CGPoint) -> CGPoint {
        let k = 1000 / note.toc.unitWidth
        return editor.canvasRectForTesting(page: 0, pageUnits: CGRect(x: p.x * k, y: p.y * k, width: 0, height: 0)).origin
    }

    private func box(_ editor: InkNoteViewController) throws -> PageElement {
        try XCTUnwrap(editor.elementsForTesting.first(where: \.isText))
    }

    /// The canvas point of the middle of the box's last character.
    private func lastCharacter(_ e: PageElement) -> CGPoint {
        let (manager, container, storage) = PageText.layout(e, width: PageText.layoutWidth(e))
        return withExtendedLifetime(storage) {
            let glyph = manager.glyphIndexForCharacter(at: storage.length - 1)
            let r = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            let insets = PageText.insets(e)
            return CGPoint(x: CGFloat(e.x) + insets.left + r.midX, y: CGFloat(e.y) + insets.top + r.midY)
        }
    }

    func testLinksArePutInAndOpenWithAFinger() throws {
        let target = try library.createBlank(title: "リンク先", pages: 3)
        let targetNote = try library.open(target)
        let link = NoteLink(note: targetNote.id, page: targetNote.toc.pages[1].id)
        library.close(targetNote)
        // The library's list read again (the note is looked for there).
        let listed = expectation(description: "list")
        library.refreshList { _ in listed.fulfill() }
        wait(for: [listed], timeout: 10)

        let url = try library.create(title: "リンク元", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        let (editor, window) = openEditor(note)
        editor.linkChooserForTesting = { done in done(link, "リンク先（p.2）") }
        var opened: [NoteLink] = []
        editor.onNoteLink = { opened.append($0) }

        // A box "memo", held: the link goes at its end.
        editor.setToolForTesting(.text)
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 80, y: 120)), pencil: true)
        editor.typeForTesting("memo ")
        editor.endTextEditingForTesting()
        let made = try box(editor)
        editor.tapForTesting(at: made.center, pencil: true)
        XCTAssertNotNil(editor.heldElementForTesting)
        editor.linkButtonForTesting()
        let held = try XCTUnwrap(editor.heldElementForTesting)
        XCTAssertEqual(held.text?.map(\.t), ["memo ", "リンク先（p.2）"])
        XCTAssertEqual(held.text?.last?.l, link)
        editor.placeSelectionForTesting()
        editor.setToolForTesting(.pen)

        // A finger tap: the note opens, with any tool. (Where the link is drawn: the box's text
        // as the editor lays it out.)
        let drawn = try XCTUnwrap(editor.lastBoxTextForTesting)
        let linkRect = try XCTUnwrap(drawn.lineRects(drawn.string.range(of: "リンク先（p.2）")).first)
        let onLink = CGPoint(x: linkRect.midX, y: linkRect.midY).applying(drawn.toCanvas)
        print("LINK TEST tap at \(onLink), box \(try box(editor).box), text \(drawn.string)")
        editor.tapForTesting(at: onLink, pencil: false)
        XCTAssertEqual(opened, [link], "a finger tap opens it")
        editor.setToolForTesting(.eraser)
        editor.tapForTesting(at: onLink, pencil: false)
        XCTAssertEqual(opened.count, 2)
        editor.setToolForTesting(.pen)
        // A pen tap on it: nothing opens (it writes a dot there).
        editor.tapForTesting(at: onLink, pencil: true)
        XCTAssertEqual(opened.count, 2, "a pen tap does not open the link")
        editor.undo()

        // Saved and read back: the link is kept by ids.
        editor.syncForTesting()
        note.closeHistory()
        try note.saveNow()
        let again = try NoteFileStore.readInk(at: url, file: try XCTUnwrap(note.toc.pages[0].ink))
        XCTAssertEqual(again.compactMap(\.e).first?.text?.last?.l, link)

        // Written in: the link goes in at the caret; what is typed after it is plain.
        editor.setToolForTesting(.text)
        let b = try box(editor)
        editor.tapForTesting(at: b.center, pencil: true)
        editor.tapForTesting(at: b.center, pencil: true)
        let view = try XCTUnwrap(editor.textViewForTesting)
        view.selectedRange = NSRange(location: 2, length: 0)
        let second = NoteLink(note: targetNote.id, page: nil)
        editor.linkChooserForTesting = { done in done(second, "リンク先") }
        editor.selectionActionForTesting(.link)
        XCTAssertTrue(view.text.hasPrefix("meリンク先mo "), view.text)
        editor.typeForTesting("X")
        let runs = PageText.runs(view.attributedText, base: .defaultStyle)
        XCTAssertEqual(runs.first { $0.t.contains("リンク先") && !$0.t.contains("p.") }?.l, second)
        XCTAssertNil(runs.first { $0.t.contains("X") }?.l, "typed after the link: plain")
        editor.endTextEditingForTesting()
        withExtendedLifetime(window) {}
    }

    /// A link to a note that is gone: no viewer, a short notice.
    func testAMissingNoteIsOnlyTold() throws {
        let url = try library.create(title: "リンク元", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        let (editor, window) = openEditor(note)
        let gone = NoteLink(note: UUID(), page: nil)
        editor.linkChooserForTesting = { done in done(gone, "なくなったノート") }
        var opened = 0
        editor.onNoteLink = { _ in opened += 1 }
        editor.setToolForTesting(.text)
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 80, y: 120)), pencil: true)
        editor.typeForTesting("x")
        editor.selectionActionForTesting(.link)
        editor.endTextEditingForTesting()
        editor.setToolForTesting(.pen)
        let drawn = try XCTUnwrap(editor.lastBoxTextForTesting)
        let r = try XCTUnwrap(drawn.lineRects(drawn.string.range(of: "なくなったノート")).first)
        editor.tapForTesting(at: CGPoint(x: r.midX, y: r.midY).applying(drawn.toCanvas), pencil: false)
        XCTAssertEqual(opened, 0)
        // (The trash is looked through in the background.)
        let end = Date().addingTimeInterval(5)
        while editor.noticeForTesting != "リンク先のノートが見つかりません", Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertEqual(editor.noticeForTesting, "リンク先のノートが見つかりません")
        withExtendedLifetime(window) {}
    }

    /// The viewer: only to read, at the linked page.
    func testTheViewerOnlyReads() throws {
        let target = try library.createBlank(title: "リンク先", pages: 3)
        let note = try library.open(target)
        let viewer = LinkViewerViewController(note: note, page: 2, window: CGSize(width: 1032, height: 1376))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        window.rootViewController = viewer
        window.isHidden = false
        viewer.view.frame = CGRect(origin: .zero, size: viewer.panelSize)
        viewer.view.layoutIfNeeded()
        viewer.reader.settleForTesting()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(viewer.panelSize, CGSize(width: 1032 - 80, height: 1376 - 80))
        XCTAssertEqual(viewer.reader.currentPageIndex, 2)
        XCTAssertTrue(viewer.reader.isViewer)
        // A pen stroke writes nothing.
        let page = viewer.reader.pageFrameForTesting(2)
        viewer.reader.tapForTesting(at: CGPoint(x: page.midX, y: page.midY), pencil: true)
        viewer.reader.syncForTesting()
        XCTAssertTrue(note.ink(2).isEmpty)
        library.close(note)
        withExtendedLifetime(window) {}
    }
}
