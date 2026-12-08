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
}
