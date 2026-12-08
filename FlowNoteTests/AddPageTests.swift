import CoreGraphics
import UIKit
import XCTest
@testable import FlowNote

/// The add-page panel's data side: where new pages go, the recently used templates, the
/// "現在のテンプレート" copy, page sizes from templates, pictures as pages, and reading a whole
/// note to add it.
final class AddPageTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AddPageTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func strokes(_ seed: Int) -> [PageStroke] {
        (0..<2).map { i in
            PageStroke(p: [Float(seed * 10 + i), 20, Float(seed * 10 + i) + 30, 50], w: 1.5, c: [0.1, 0.2, 0.8])
        }
    }

    private func pdf(width: CGFloat, height: CGFloat, pages: Int = 1) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: height)).pdfData { context in
            for _ in 0..<pages { context.beginPage() }
        }
    }

    func testPositionIndex() {
        XCTAssertEqual(AddPagePosition.before.index(current: 2, pageCount: 5), 2)
        XCTAssertEqual(AddPagePosition.after.index(current: 2, pageCount: 5), 3)
        XCTAssertEqual(AddPagePosition.end.index(current: 2, pageCount: 5), 5)
        XCTAssertEqual(AddPagePosition.after.index(current: 4, pageCount: 5), 5)
        XCTAssertEqual(AddPagePosition.before.index(current: 0, pageCount: 1), 0)
    }

    func testRecentTemplatesNewestFirstWithoutRepeatsFilledWithPapers() throws {
        let suite = "AddPageTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recents = RecentTemplates(defaults: defaults)
        let papers = TemplateLibrary.builtIn
        let mine = TemplateLibrary.Item(id: UUID(), name: "自分の", paper: nil, file: "x.pdf")
        let gone = TemplateLibrary.Item(id: UUID(), name: "消した", paper: nil, file: "y.pdf")

        // Nothing used yet: the papers in their usual order.
        XCTAssertEqual(recents.shown(2, in: papers + [mine]).map(\.id), [papers[0].id, papers[1].id])

        recents.record(papers[2].id)
        recents.record(mine.id)
        recents.record(gone.id)
        recents.record(papers[2].id)
        XCTAssertEqual(recents.ids, [papers[2].id, gone.id, mine.id])
        // A deleted template is skipped.
        XCTAssertEqual(recents.shown(2, in: papers + [mine]).map(\.id), [papers[2].id, mine.id])
        XCTAssertEqual(recents.shown(3, in: papers + [mine]).map(\.id), [papers[2].id, mine.id, papers[0].id])

        for _ in 0..<20 { recents.record(UUID()) }
        XCTAssertEqual(recents.ids.count, RecentTemplates.kept)
    }

    func testPaperCopyHasThePaperOnly() throws {
        let url = try library.create(title: "PDF", pdf: pdf(width: 500, height: 700, pages: 2))
        let note = try library.open(url)
        note.apply([1: strokes(1)], origin: nil)
        let model = note.toc.pages[1]

        XCTAssertEqual(note.insertPaperCopy(of: 1, at: 2), 2)
        XCTAssertEqual(note.pageCount, 3)
        let copy = note.toc.pages[2]
        XCTAssertNotEqual(copy.id, model.id)
        XCTAssertEqual(copy.background, model.background, "the same PDF page or paper")
        XCTAssertEqual(copy.width, model.width)
        XCTAssertEqual(copy.height, model.height)
        XCTAssertTrue(note.ink(2).isEmpty, "no ink")
        XCTAssertEqual(note.ink(1).count, 2, "the page copied from keeps its ink")
        XCTAssertEqual(note.pageSize(2), CGSize(width: model.width, height: model.height))
        try note.saveNow()
        library.close(note)
    }

    func testPapersFollowTheCurrentPageTemplatesKeepTheirSize() throws {
        let loaded = expectation(description: "loaded")
        let templates = TemplateLibrary(root: root.appendingPathComponent("Templates")) { loaded.fulfill() }
        wait(for: [loaded], timeout: 10)
        let current = CGSize(width: 900, height: 640)
        XCTAssertEqual(templates.pageSize(of: TemplateLibrary.builtIn[1], current: current), current)

        let item = try templates.importPDF(pdf(width: 595, height: 842), name: "A4")
        XCTAssertEqual(templates.pageSize(of: item, current: current), CGSize(width: 595, height: 842))
        XCTAssertEqual(templates.item(item.id)?.name, "A4")
    }

    func testSizeNames() {
        XCTAssertEqual(AddPageViewController.sizeName(CGSize(width: 595, height: 842)), "A4")
        XCTAssertEqual(AddPageViewController.sizeName(CGSize(width: 842, height: 595)), "A4")
        XCTAssertEqual(AddPageViewController.sizeName(CGSize(width: 516, height: 729)), "B5")
        XCTAssertEqual(AddPageViewController.sizeName(CGSize(width: 612, height: 792)), "レター")
        XCTAssertEqual(AddPageViewController.sizeName(CGSize(width: 720, height: 540)), "254 × 191 mm")
    }

    func testPicturesBecomePagesAsWideAsTheOthersInOrder() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200), format: format).image { _ in }
        let tall = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 600), format: format).image { _ in }
        XCTAssertEqual(ImagePages.pageSize(of: wide, width: 600), CGSize(width: 600, height: 300))

        let data = ImagePages.pdf([wide, tall], width: 600)
        let document = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: data as CFData)!))
        XCTAssertEqual(document.numberOfPages, 2)
        XCTAssertEqual(document.page(at: 1)?.getBoxRect(.mediaBox).size, CGSize(width: 600, height: 300))
        XCTAssertEqual(document.page(at: 2)?.getBoxRect(.mediaBox).size, CGSize(width: 600, height: 1200))
    }

    func testAWholeNoteIsReadAndAddedWithItsInkAndPDF() throws {
        let fromURL = try library.create(title: "元", pdf: pdf(width: 400, height: 600, pages: 3))
        let from = try library.open(fromURL)
        from.apply([0: strokes(1), 2: strokes(2)], origin: nil)
        try from.saveNow()
        NoteDocument.saveQueue.sync {}
        library.close(from)

        let read = try PageClip.read(package: fromURL)
        XCTAssertEqual(read.clip.pages.count, 3)
        XCTAssertFalse(read.pdfs.isEmpty)

        let toURL = try library.createBlank(title: "先", pages: 2)
        let to = try library.open(toURL)
        XCTAssertEqual(to.paste(read.clip, pdfs: read.pdfs, at: 1), 3)
        XCTAssertEqual(to.pageCount, 5)
        XCTAssertEqual(to.ink(1).count, 2)
        XCTAssertTrue(to.ink(2).isEmpty)
        XCTAssertEqual(to.ink(3).count, 2)
        XCTAssertNotNil(to.pdfPage(1))
        try to.saveNow()
        library.close(to)
    }

    // MARK: - The place on screen when pages are added

    private func waitAMoment(_ seconds: TimeInterval = 0.9) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Every way of adding pages: before / after / at the end with a template, "現在のテンプレート",
    /// pasted pages, pictures or a file (both a PDF going in), and pulling past the last page.
    private func addPagesEveryWay(_ editor: InkNoteViewController, _ note: NoteDocument, check: (String) -> Void) throws {
        let current = editor.currentPageIndex
        editor.insertPage(TemplateLibrary.builtIn[1], at: AddPagePosition.before.index(current: current, pageCount: note.pageCount))
        check("template before")
        waitAMoment()
        check("template before, scrolled")
        editor.insertPage(TemplateLibrary.builtIn[2], at: AddPagePosition.end.index(current: current, pageCount: note.pageCount))
        waitAMoment()
        check("template at the end")
        editor.insertPaperCopy(at: AddPagePosition.after.index(current: editor.currentPageIndex, pageCount: note.pageCount))
        waitAMoment()
        check("current template")
        let clip = PageClip(unitWidth: note.toc.unitWidth, pages: [.init(page: note.toc.pages[0], strokes: strokes(3))],
                            templates: note.toc.templates, attachments: [], copied: Date())
        let pasted = note.paste(clip, pdfs: [:], at: 1)
        XCTAssertEqual(pasted, 1)
        editor.showPage(1, animated: true)
        waitAMoment()
        check("paste")
        try note.insertPDF(pdf(width: 600, height: 300, pages: 2), at: note.pageCount)
        editor.showPage(note.pageCount - 2, animated: true)
        waitAMoment()
        check("pictures / file")
        editor.showPage(note.pageCount - 1)
        editor.setPullArmed(true)
        editor.addPageFromPull()
        waitAMoment()
        check("pull at the end")
    }

    private func editor(pages: Int) throws -> (InkNoteViewController, NoteDocument) {
        let note = try library.open(try library.createBlank(title: "位置", pages: pages))
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        return (editor, note)
    }

    func testZoomedOutAddingPagesKeepsTheZoomAndThePagesCentred() throws {
        let (editor, note) = try editor(pages: 4)
        let zoom = (editor.minimumZoomForTesting + 1) / 2
        XCTAssertLessThan(zoom, 1)
        editor.setZoomForTesting(zoom)
        editor.showPage(1)
        let width = editor.scrollBoundsForTesting.width
        XCTAssertEqual(editor.contentFrameForTesting.midX, width / 2, accuracy: 0.5)
        try addPagesEveryWay(editor, note) { way in
            XCTAssertEqual(editor.zoomScaleNowForTesting, zoom, accuracy: 0.0001, "\(way): the zoom stays")
            XCTAssertEqual(editor.contentFrameForTesting.midX, width / 2, accuracy: 0.5, "\(way): the pages stay in the middle")
            XCTAssertEqual(editor.contentOffsetForTesting.x, 0, accuracy: 0.001, "\(way): no sideways scroll")
        }
        library.close(note)
    }

    func testZoomedInAddingPagesKeepsTheZoomAndTheSidewaysPlace() throws {
        let (editor, note) = try editor(pages: 4)
        editor.zoomForTesting(2)
        editor.showPage(1)
        let x = editor.contentOffsetForTesting.x
        XCTAssertGreaterThan(x, 100, "scrolled sideways")
        try addPagesEveryWay(editor, note) { way in
            XCTAssertEqual(editor.zoomScaleNowForTesting, 2, accuracy: 0.01, "\(way): the zoom stays")
            XCTAssertEqual(editor.contentOffsetForTesting.x, x, accuracy: 1, "\(way): the sideways place stays")
        }
        library.close(note)
    }

    func testAtFitWidthAddedPagesScrollOnlyDownToTheNewPage() throws {
        let (editor, note) = try editor(pages: 3)
        editor.insertPage(TemplateLibrary.builtIn[0], at: 2)
        waitAMoment()
        XCTAssertEqual(editor.contentOffsetForTesting.x, 0)
        XCTAssertEqual(editor.contentOffsetForTesting.y, editor.pageFramesForTesting[2].minY, accuracy: 1, "the new page at the top")
        library.close(note)
    }

    // MARK: - Pulling past the last page adds its paper, as "現在のテンプレート"

    /// Pulls past the last page (which has ink) and checks one page went in at the end with the
    /// same paper and size and no ink, the same page "現在のテンプレート" would add.
    private func checkPullAddsThePaperOnly(_ note: NoteDocument, _ kind: String, file: StaticString = #filePath, line: UInt = #line) {
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        let last = note.pageCount - 1
        note.apply([last: strokes(5)], origin: nil)
        let model = note.toc.pages[last]
        let expected = note.paperCopy(of: last)
        editor.showPage(last)
        editor.setPullArmed(true)
        editor.addPageFromPull()

        XCTAssertEqual(note.pageCount, last + 2, "\(kind): one page added", file: file, line: line)
        let added = note.toc.pages[last + 1]
        XCTAssertNotEqual(added.id, model.id, "\(kind): a new page", file: file, line: line)
        XCTAssertEqual(added.background, model.background, "\(kind): the same paper", file: file, line: line)
        XCTAssertEqual(added.background, expected.background, "\(kind): as 現在のテンプレート", file: file, line: line)
        XCTAssertEqual(added.width, model.width, "\(kind): the same width", file: file, line: line)
        XCTAssertEqual(added.height, model.height, "\(kind): the same height", file: file, line: line)
        XCTAssertNil(added.overlay, "\(kind): nothing pasted over it", file: file, line: line)
        XCTAssertTrue(note.ink(last + 1).isEmpty, "\(kind): no ink", file: file, line: line)
        XCTAssertEqual(note.ink(last).count, 2, "\(kind): the last page keeps its ink", file: file, line: line)
        waitAMoment()
        library.close(note)
    }

    func testPullingPastARuledLastPageAddsARuledPageWithoutInk() throws {
        let note = try library.open(try library.createBlank(title: "罫線", pages: 1))
        // Sideways, to see the size and direction are the last page's.
        note.insertPage(template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[1]),
                        size: CGSize(width: 842, height: 595), at: 1)
        let ruled = note.toc.pages[1].background
        XCTAssertEqual(ruled.kind, .template)
        XCTAssertEqual(note.toc.template(ruled.template)?.paper, TemplateLibrary.builtIn[1].paper)
        checkPullAddsThePaperOnly(note, "ruled")
    }

    func testPullingPastAPDFLastPageAddsThatPDFPageWithoutInk() throws {
        let note = try library.open(try library.create(title: "PDF", pdf: pdf(width: 500, height: 700, pages: 2)))
        XCTAssertEqual(note.toc.pages[1].background.kind, .pdf)
        checkPullAddsThePaperOnly(note, "PDF page")
        XCTAssertEqual(note.toc.pages[2].background.page, 1, "the last PDF page again")
    }

    func testPullingPastAUserTemplateLastPageAddsThatTemplateWithoutInk() throws {
        let loaded = expectation(description: "loaded")
        let templates = TemplateLibrary(root: root.appendingPathComponent("Templates")) { loaded.fulfill() }
        wait(for: [loaded], timeout: 10)
        let item = try templates.importPDF(pdf(width: 595, height: 842), name: "自分の")
        let note = try library.open(try library.createBlank(title: "自分の", pages: 1))
        note.insertPage(template: templates.noteTemplate(item), size: templates.pageSize(of: item, current: .zero), at: 1)
        let mine = try XCTUnwrap(note.toc.template(note.toc.pages[1].background.template))
        XCTAssertTrue(mine.isPDF)
        XCTAssertEqual(mine.source, item.id)
        checkPullAddsThePaperOnly(note, "user template")
    }

    // MARK: - Copied pages are kept 24 hours

    func testCopiedPagesGoAfter24HoursEvenIfTheAppWasClosed() throws {
        let suite = "AddPageTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = root.appendingPathComponent("clip")
        let copiedAt = Date(timeIntervalSince1970: 2_000_000_000)
        let clipboard = PageClipboard(folder: folder, defaults: defaults)
        clipboard.now = { copiedAt }

        let note = try library.open(try library.createBlank(title: "コピー元", pages: 2))
        let copied = expectation(description: "copied")
        clipboard.copy(note.clipSource([0])) { error in
            XCTAssertNil(error)
            copied.fulfill()
        }
        wait(for: [copied], timeout: 10)
        XCTAssertEqual(clipboard.count, 1)

        // The app closed and opened again 23 hours later: still there, and it pastes.
        let later = PageClipboard(folder: folder, defaults: defaults)
        later.now = { copiedAt.addingTimeInterval(23 * 3600) }
        XCTAssertEqual(later.count, 1)
        XCTAssertEqual(AddPageViewController.listItems(pasteShown: later.count > 0).count, 4)
        let read = expectation(description: "read")
        later.read(known: []) { result in
            if case .failure = result { XCTFail("not read before 24 hours") }
            read.fulfill()
        }
        wait(for: [read], timeout: 10)

        // Opened again 24 hours after copying: gone, folder and all; nothing to paste.
        let dayLater = PageClipboard(folder: folder, defaults: defaults)
        dayLater.now = { copiedAt.addingTimeInterval(24 * 3600) }
        dayLater.removeIfExpired()
        dayLater.waitForWork()
        XCTAssertEqual(dayLater.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(AddPageViewController.listItems(pasteShown: dayLater.count > 0).count, 3)
        let gone = expectation(description: "gone")
        dayLater.read(known: []) { result in
            if case .success = result { XCTFail("read after 24 hours") }
            gone.fulfill()
        }
        wait(for: [gone], timeout: 10)

        // While the app stays open, the same.
        clipboard.now = { copiedAt.addingTimeInterval(25 * 3600) }
        XCTAssertEqual(clipboard.count, 0)
        library.close(note)
    }
}
