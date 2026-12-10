import CoreGraphics
import PDFKit
import UIKit
import XCTest
@testable import FlowNote

/// Pages, PDF import, templates, export, trash and saving at once. All data is generated here.
final class NoteDataTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteDataTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    // MARK: - Generated data

    private func strokes(_ seed: Int, count: Int = 4) -> [PageStroke] {
        (0..<count).map { i -> PageStroke in
            var p: [Float] = []
            for k in 0..<12 {
                let x: Float = Float(seed * 13 + i * 7) + Float(k) * 9.37
                let y: Float = 40 + Float(i) * 21.3 + sin(Float(k)) * 3.1
                p.append(x)
                p.append(y)
            }
            return PageStroke(p: p, w: 1.2, c: [0.05, 0.33, 0.85])
        }
    }

    /// A PDF whose pages have different sizes and a line of text each (searchable).
    private func makePDF(pages: Int, text: String = "FlowNoteSearchToken") -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        return renderer.pdfData { context in
            for i in 0..<pages {
                let size = CGSize(width: 400 + CGFloat(i) * 100, height: 500 + CGFloat(i) * 37)
                context.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                (text + " \(i + 1)").draw(at: CGPoint(x: 40, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
    }

    private func reread(_ url: URL) throws -> NoteDocument {
        NoteDocument.saveQueue.sync {}
        return try NoteDocument(url: url)
    }

    // MARK: - Pages

    func testPageOperationsSurviveSaving() throws {
        let url = try library.createBlank(title: "ページ操作", pages: 3)
        let note = try library.open(url)
        note.apply([0: strokes(1), 2: strokes(3)], origin: nil)
        let ids = note.toc.pages.map(\.id)

        note.insertPage(template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[2]),  // grid
                        size: CGSize(width: 842, height: 595), at: 1)
        let inserted = note.toc.pages[1].id
        note.movePage(from: 0, to: 3)        // page with strokes(1) to the end
        note.duplicatePage(2)                 // copy of the page with strokes(3)
        let copy = note.toc.pages[3].id
        note.deletePage(1)                    // the original second blank page
        try note.saveNow()

        let back = try reread(url)
        XCTAssertEqual(back.toc.pages.map(\.id), [inserted, ids[2], copy, ids[0]])
        XCTAssertEqual(back.toc.pages[0].width, 842)
        XCTAssertEqual(back.paper(0), .grid)
        XCTAssertEqual(back.paper(1), .plain)
        XCTAssertEqual(back.ink(0), [])
        XCTAssertEqual(back.ink(1), strokes(3))
        XCTAssertEqual(back.ink(2), strokes(3), "a duplicated page keeps the ink")
        XCTAssertEqual(back.ink(3), strokes(1), "ink moves with its page")
        library.close(note)
    }

    func testPartialPDFInsertReferencesTheRightPages() throws {
        let url = try library.createBlank(title: "PDF挿入", pages: 2)
        let note = try library.open(url)
        let pdf = makePDF(pages: 4)
        try note.insertPDF(pdf, pages: [1, 3], at: 1)
        try note.insertPDF(pdf, pages: [0], at: 0)  // the same PDF again: no second copy
        try note.saveNow()

        let back = try reread(url)
        XCTAssertEqual(back.pageCount, 5)
        XCTAssertEqual(back.toc.pages.map(\.background.kind), [.pdf, .template, .pdf, .pdf, .template])
        XCTAssertEqual(back.toc.pages.compactMap(\.background.page), [0, 1, 3])
        XCTAssertEqual(back.toc.pages[2].width, 500)   // page 2 of the PDF: 400 + 100
        XCTAssertEqual(back.toc.pages[3].width, 700)   // page 4: 400 + 300
        XCTAssertEqual(back.toc.attachments.count, 1, "a PDF is stored once")
        XCTAssertEqual(Set(back.toc.pages.compactMap(\.background.attachment)).count, 1)
        XCTAssertEqual(back.pdfPage(3).map { PageArt.pdfSize($0).width }, 700)
        library.close(note)
    }

    // MARK: - Templates

    func testChangingTheTemplateCollectionDoesNotChangeNotes() throws {
        let templates = TemplateLibrary(root: root.appendingPathComponent("templates"))
        let item = try templates.importPDF(makePDF(pages: 1, text: "Template"), name: "自作")
        let url = try library.createBlank(title: "テンプレート", pages: 1)
        let note = try library.open(url)
        note.insertPage(template: templates.noteTemplate(item), size: CGSize(width: 595, height: 842), at: 1)
        note.insertPage(template: templates.noteTemplate(item), size: CGSize(width: 595, height: 842), at: 2)
        try note.saveNow()
        try templates.delete(item.id)

        let back = try reread(url)
        let defs = back.toc.templates.filter(\.isPDF)
        XCTAssertEqual(defs.count, 1, "the template is defined once")
        XCTAssertEqual(back.toc.pages[1].background.template, back.toc.pages[2].background.template)
        XCTAssertEqual(defs.first?.source, item.id)
        XCTAssertNotNil(back.pdfPage(1), "the note keeps its own copy of the PDF")
        XCTAssertTrue(back.fitsPDF(1))
        library.close(note)
    }

    func testVersion1NotesAreMigrated() throws {
        let url = root.appendingPathComponent("旧形式.flownote")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("pages"), withIntermediateDirectories: true)
        let page = UUID()
        let v1 = """
        {"format":"flownote","formatVersion":1,"id":"\(UUID().uuidString)","title":"旧形式","created":0,"modified":0,
         "unitWidth":595,"attachments":[],
         "pages":[{"id":"\(page.uuidString)","width":595,"height":842,
                   "background":{"kind":"template","paper":{"pattern":"grid","spacing":14.17,"lineWidth":0.4,
                     "lineColor":[0.62,0.71,0.82,1],"paperColor":[1,1,1,1],
                     "marginTop":0,"marginBottom":0,"marginLeft":0,"marginRight":0}}}]}
        """
        try Data(v1.utf8).write(to: url.appendingPathComponent(NoteFormat.tocFile))
        let note = try NoteDocument(url: url)
        XCTAssertEqual(note.toc.formatVersion, 2)
        XCTAssertEqual(note.toc.templates.count, 1)
        XCTAssertEqual(note.paper(0), .grid)
        try note.saveNow()
        let disk = try JSONSerialization.jsonObject(with: Data(contentsOf: url.appendingPathComponent(NoteFormat.tocFile))) as! [String: Any]
        XCTAssertEqual(disk["formatVersion"] as? Int, 2)
    }

    // MARK: - Export

    private func operatorCount(_ op: String, in page: CGPDFPage) -> Int {
        final class Box { var count = 0 }
        let box = Box()
        let table = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(table, op) { _, info in
            Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue().count += 1
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(box).toOpaque())
        CGPDFScannerScan(scanner)
        return box.count
    }

    private func hasImages(_ page: CGPDFPage) -> Bool {
        guard let dict = page.dictionary else { return false }
        var resources: CGPDFDictionaryRef?
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return false }
        final class Flag { var image = false }
        let flag = Flag()
        CGPDFDictionaryApplyBlock(xobjects, { _, object, info in
            var stream: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, .stream, &stream), let stream, let d = CGPDFStreamGetDictionary(stream) {
                var subtype: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(d, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" {
                    Unmanaged<Flag>.fromOpaque(info!).takeUnretainedValue().image = true
                }
            }
            return true
        }, Unmanaged.passUnretained(flag).toOpaque())
        return flag.image
    }

    func testPDFExportKeepsInkAsVectorsAndTextSearchable() throws {
        let url = try library.create(title: "書き出し", pdf: makePDF(pages: 2))
        let note = try library.open(url)
        note.insertPage(template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[1]),  // ruled
                        size: CGSize(width: 595, height: 842), at: 2)
        note.apply([0: strokes(1, count: 3), 1: strokes(2, count: 5), 2: strokes(3, count: 2)], origin: nil)

        let same = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note, width: .a4)))
        XCTAssertEqual(same.pageCount, 3)
        for i in 0..<3 {
            XCTAssertEqual(same.page(at: i)!.bounds(for: .mediaBox).width, 595.28, accuracy: 0.01, "same width, page \(i + 1)")
        }
        XCTAssertFalse(same.findString("FlowNoteSearchToken", withOptions: []).isEmpty, "the original text stays searchable")
        let cg = try XCTUnwrap(same.documentRef)
        for (i, count) in [3, 5, 2].enumerated() {
            let page = try XCTUnwrap(cg.page(at: i + 1))
            XCTAssertGreaterThanOrEqual(operatorCount("S", in: page), count, "ink as stroked paths, page \(i + 1)")
            XCTAssertFalse(hasImages(page), "no bitmaps, page \(i + 1)")
        }

        let original = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note, pages: [1, 2], width: .original)))
        XCTAssertEqual(original.pageCount, 2)
        XCTAssertEqual(original.page(at: 0)!.bounds(for: .mediaBox).width, 500, accuracy: 0.01)
        XCTAssertEqual(original.page(at: 1)!.bounds(for: .mediaBox).width, 595, accuracy: 0.01)
        let widest = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note, width: .widest)))
        XCTAssertEqual(widest.page(at: 0)!.bounds(for: .mediaBox).width, 595, accuracy: 0.01)
        library.close(note)
    }

    /// The test PDF of `makePDF`, with bookmarks (one inside another) and links: on page 1 one
    /// to page 3, one to page 2 and one to a web page.
    private func makeLinkedPDF() throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: makePDF(pages: 3)))
        let pages = (0..<3).map { document.page(at: $0)! }
        func bookmark(_ label: String, _ page: Int, y: CGFloat = 300) -> PDFOutline {
            let item = PDFOutline()
            item.label = label
            item.destination = PDFDestination(page: pages[page], at: CGPoint(x: 0, y: y))
            return item
        }
        let root = PDFOutline()
        let a = bookmark("A", 0)
        a.insertChild(bookmark("A1", 1), at: 0)
        let c = bookmark("C", 2, y: 500)
        c.insertChild(bookmark("C1", 2, y: 200), at: 0)
        root.insertChild(a, at: 0)
        root.insertChild(bookmark("B", 1), at: 1)
        root.insertChild(c, at: 2)
        document.outlineRoot = root
        let toThree = PDFAnnotation(bounds: CGRect(x: 40, y: 100, width: 100, height: 20), forType: .link, withProperties: nil)
        toThree.destination = PDFDestination(page: pages[2], at: CGPoint(x: 0, y: 500))
        pages[0].addAnnotation(toThree)
        let toTwo = PDFAnnotation(bounds: CGRect(x: 40, y: 200, width: 100, height: 20), forType: .link, withProperties: nil)
        toTwo.destination = PDFDestination(page: pages[1], at: CGPoint(x: 0, y: 400))
        pages[0].addAnnotation(toTwo)
        let web = PDFAnnotation(bounds: CGRect(x: 40, y: 300, width: 100, height: 20), forType: .link, withProperties: nil)
        web.url = URL(string: "https://example.com/flownote")
        pages[0].addAnnotation(web)
        return try XCTUnwrap(document.dataRepresentation())
    }

    private func destination(_ annotation: PDFAnnotation) -> PDFDestination? {
        annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination
    }

    func testExportedPDFKeepsTheTextAndPutsBackBookmarksAndLinks() throws {
        let url = try library.create(title: "目次", pdf: makeLinkedPDF())
        let note = try library.open(url)
        // Pages 1 and 3, as wide as the widest page (600): page 1 (400 wide) is scaled 1.5 times.
        let data = NoteExport.pdf(note.exportSource(pages: [0, 2]), width: .widest)
        let out = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(out.pageCount, 2)
        let text = out.string ?? ""
        XCTAssertTrue(text.contains("FlowNoteSearchToken 1"), "the original text stays text")
        XCTAssertTrue(text.contains("FlowNoteSearchToken 3"))
        XCTAssertFalse(text.contains("FlowNoteSearchToken 2"))

        // Bookmarks: B (page 2) goes; A stays without A1 (page 2); C keeps C1.
        let root = try XCTUnwrap(out.outlineRoot)
        let top = (0..<root.numberOfChildren).compactMap { root.child(at: $0) }
        XCTAssertEqual(top.map(\.label), ["A", "C"])
        XCTAssertEqual(top[0].numberOfChildren, 0)
        XCTAssertEqual(top[1].child(at: 0)?.label, "C1")
        XCTAssertEqual(top[0].destination?.page.map { out.index(for: $0) }, 0)
        XCTAssertEqual(top[1].destination?.page.map { out.index(for: $0) }, 1)
        XCTAssertEqual(try XCTUnwrap(top[1].destination?.point.y), 500, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(top[0].destination?.point.y), 450, accuracy: 0.5, "scaled with the page")

        // Links: to page 3 (now page 2) and the web page stay, scaled with the page; to page 2 goes.
        let links = try XCTUnwrap(out.page(at: 0)).annotations.filter { $0.type == "Link" }
        XCTAssertEqual(links.count, 2)
        let inside = try XCTUnwrap(links.first { destination($0) != nil })
        XCTAssertEqual(destination(inside)?.page.map { out.index(for: $0) }, 1)
        XCTAssertEqual(try XCTUnwrap(destination(inside)?.point.y), 500, accuracy: 0.5)
        XCTAssertEqual(inside.bounds.minX, 60, accuracy: 0.5)
        XCTAssertEqual(inside.bounds.minY, 150, accuracy: 0.5)
        XCTAssertEqual(inside.bounds.width, 150, accuracy: 0.5)
        XCTAssertEqual(inside.bounds.height, 30, accuracy: 0.5)
        let web = try XCTUnwrap(links.first { destination($0) == nil })
        XCTAssertEqual((web.url ?? (web.action as? PDFActionURL)?.url)?.absoluteString, "https://example.com/flownote")
        XCTAssertEqual(web.bounds.minY, 450, accuracy: 0.5)

        // At each page's own size nothing is scaled.
        let original = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note.exportSource(pages: [0, 2]), width: .original)))
        let link = try XCTUnwrap(original.page(at: 0)?.annotations.first { destination($0) != nil })
        XCTAssertEqual(link.bounds.minY, 100, accuracy: 0.5)
        library.close(note)
    }

    func testExportedPDFKeepsDashedAndDottedLinesAsLines() throws {
        let url = try library.create(title: "破線", pdf: makePDF(pages: 1))
        let note = try library.open(url)
        func line(_ y: Float, _ style: LineStyle) -> PageStroke {
            let p: [Float] = stride(from: Float(40), through: 360, by: 8).flatMap { [$0, y] }
            return PageStroke(p: p, w: 2, c: [0, 0, 0], s: style == .solid ? nil : style.rawValue, ph: 0)
        }
        note.apply([0: [line(100, .dashed), line(160, .dotted)]], origin: nil)
        let out = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note, width: .original)))
        let page = try XCTUnwrap(out.documentRef?.page(at: 1))
        XCTAssertFalse(hasImages(page), "no bitmaps")
        XCTAssertGreaterThanOrEqual(operatorCount("S", in: page), 2, "stroked as lines")
        XCTAssertGreaterThan(operatorCount("m", in: page), 10, "each dash and dot its own piece")

        // Without the handwriting: the paper only.
        let paper = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note.exportSource(pages: nil), width: .original, ink: false)))
        let bare = try XCTUnwrap(paper.documentRef?.page(at: 1))
        XCTAssertEqual(operatorCount("S", in: bare), 0)
        XCTAssertTrue(paper.string?.contains("FlowNoteSearchToken") == true)
        library.close(note)
    }

    func testImagesAndPartOfANoteExport() throws {
        let url = try library.create(title: "イメージ", pdf: makePDF(pages: 3))
        let note = try library.open(url)
        note.apply([0: strokes(1), 1: strokes(2, count: 6), 2: strokes(3)], origin: nil)

        func make(_ request: ExportRequest) throws -> [URL] {
            let made = expectation(description: "made")
            var files: Result<[URL], Error>?
            NoteExporter.make(request, note: note) { files = $0; made.fulfill() }
            wait(for: [made], timeout: 60)
            return try XCTUnwrap(files).get()
        }

        let images = try make(ExportRequest(format: .image, name: "講義", pages: [0, 2]))
        XCTAssertEqual(images.map(\.lastPathComponent), ["講義 1.jpg", "講義 2.jpg"])
        let first = try XCTUnwrap(UIImage(contentsOfFile: images[0].path))
        XCTAssertEqual(first.size.width * first.scale, 1500, accuracy: 1)
        let high = try make(ExportRequest(format: .image, name: "講義", pages: [1], highQuality: true))
        let big = try XCTUnwrap(UIImage(contentsOfFile: high[0].path))
        XCTAssertEqual(big.size.width * big.scale, 3000, accuracy: 1)
        let zipped = try make(ExportRequest(format: .image, name: "講義", pages: nil, zip: true))
        XCTAssertEqual(zipped.map(\.lastPathComponent), ["講義.zip"])
        XCTAssertEqual(try Zip.entries(Data(contentsOf: zipped[0])).map(\.name), ["講義 1.jpg", "講義 2.jpg", "講義 3.jpg"])

        // FlowNote, page 2 only: a note of its own with that page and its ink; the note is unchanged.
        let part = try make(ExportRequest(format: .flownote, name: "一部", pages: [1]))
        XCTAssertEqual(part.map(\.lastPathComponent), ["一部.flownotez"])
        let other = NoteLibrary(root: root.appendingPathComponent("other"))
        let imported = try reread(other.importArchive(Data(contentsOf: part[0]), name: "一部"))
        XCTAssertEqual(imported.pageCount, 1)
        XCTAssertEqual(imported.ink(0), note.ink(1))
        XCTAssertTrue(imported.trash.isEmpty)
        XCTAssertEqual(note.pageCount, 3)
        XCTAssertEqual(note.ink(0), strokes(1))
        library.close(note)
    }

    func testExportScreenTitleSizeAndDoneButton() throws {
        let url = try library.create(title: "画面", pdf: makePDF(pages: 3))
        let note = try library.open(url)
        let all = ExportViewController(note: note, pages: nil)
        XCTAssertEqual(all.titleText, "すべてを書き出す")
        XCTAssertEqual(all.request.name, "画面")
        XCTAssertEqual(all.request.format, .pdf)
        XCTAssertEqual(ExportViewController(note: note, pages: [0, 1, 2]).titleText, "すべてを書き出す")
        let some = ExportViewController(note: note, pages: [2, 0])
        XCTAssertEqual(some.titleText, "選択中のページを書き出す")
        XCTAssertEqual(some.request.pages, [0, 2])
        some.loadViewIfNeeded()
        let pdfHeight = some.panelSize.height
        some.chooseForTesting(.flownote)
        XCTAssertLessThan(some.panelSize.height, pdfHeight, "no options for FlowNote")
        some.chooseForTesting(.image)
        XCTAssertEqual(some.panelSize.height, pdfHeight)
        XCTAssertTrue(some.doneEnabledForTesting)
        some.setNameForTesting("  ")
        XCTAssertFalse(some.doneEnabledForTesting, "no file name: ✓ cannot be pressed")
        some.setNameForTesting("別名")
        XCTAssertTrue(some.doneEnabledForTesting)
        XCTAssertEqual(note.title, "画面", "the note keeps its name")
        library.close(note)
    }

    func testExportScreenForHomeNotes() {
        func entry(_ title: String) -> NoteLibrary.Entry {
            NoteLibrary.Entry(url: root.appendingPathComponent("\(title).flownote"), id: UUID(), title: title,
                              modified: Date(), pageCount: 1)
        }
        let one = ExportViewController(items: [.note(entry("講義"))])
        XCTAssertEqual(one.titleText, "書類を書き出す")
        XCTAssertEqual(one.request.name, "講義")
        XCTAssertNil(one.request.pages, "whole notes")
        one.loadViewIfNeeded()
        XCTAssertTrue(one.doneEnabledForTesting)
        let two = ExportViewController(items: [.note(entry("講義")), .note(entry("演習"))])
        XCTAssertEqual(two.titleText, "2個の書類を書き出す")
        XCTAssertEqual(two.request.name, "書類", "several items: one zip named 書類")
        two.loadViewIfNeeded()
        XCTAssertTrue(two.doneEnabledForTesting)
        let folder = NoteLibrary.Folder(url: root.appendingPathComponent("化学"), path: "化学", name: "化学", parent: "",
                                        created: Date(), modified: Date())
        let oneFolder = ExportViewController(items: [.folder(folder)])
        XCTAssertEqual(oneFolder.titleText, "フォルダを書き出す")
        XCTAssertEqual(oneFolder.request.name, "化学", "one folder: the zip has its name")
    }

    func testArchiveRoundTripIsIdentical() throws {
        let url = try library.create(title: "アーカイブ", pdf: makePDF(pages: 2))
        let note = try library.open(url)
        note.insertPage(template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[3]), size: CGSize(width: 595, height: 842), at: 1)
        note.apply([0: strokes(5), 1: strokes(6), 2: strokes(7)], origin: nil)
        try note.saveNow()

        let file = try library.exportArchive(url)
        XCTAssertEqual(file.pathExtension, "flownotez")
        let other = NoteLibrary(root: root.appendingPathComponent("other"))
        let imported = try other.importArchive(Data(contentsOf: file), name: "x")
        let back = try reread(imported)
        XCTAssertEqual(back.toc, note.toc)
        for i in 0..<note.pageCount { XCTAssertEqual(back.ink(i), note.ink(i)) }
        for attachment in note.toc.attachments {
            XCTAssertEqual(try Data(contentsOf: imported.appendingPathComponent(attachment.file)),
                           try Data(contentsOf: url.appendingPathComponent(attachment.file)))
        }
        // Importing it again into the same library makes a separate copy, nothing is overwritten.
        let copy = try other.importArchive(Data(contentsOf: file), name: "x")
        XCTAssertNotEqual(try NoteFileStore.readTOC(at: copy).id, note.id)
        library.close(note)
    }

    func testZipRejectsPathsOutsideTheTarget() throws {
        let evil = Zip.write([("../escape.txt", Data("x".utf8))])
        XCTAssertThrowsError(try Zip.extract(evil, to: root.appendingPathComponent("unzip")))
    }

    // MARK: - Saving

    func testOldPageVersionsDoNotPileUp() throws {
        let url = try library.createBlank(title: "版", pages: 3)
        let note = try library.open(url)
        for k in 0..<20 {
            note.apply([k % 3: strokes(k)], origin: nil)
            try note.saveNow()
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("pages").path)
        XCTAssertEqual(files.count, 3, "one file per page with ink, old versions removed")
        let all = try FileManager.default.subpathsOfDirectory(atPath: url.path)
        XCTAssertTrue(all.allSatisfy { !$0.contains(".tmp-") })
        library.close(note)
    }

    func testGoingToTheBackgroundSavesAtOnce() throws {
        let url = try library.createBlank(title: "即保存", pages: 2)
        let note = try library.open(url)
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        // A stroke the editor has not handed over yet, and an ink change not yet autosaved.
        editor.handle(.down, [.init(location: CGPoint(x: 200, y: 200), time: 1)])
        for i in 1...20 { editor.handle(.move, [.init(location: CGPoint(x: 200 + CGFloat(i) * 10, y: 210), time: 1 + Double(i) / 240)]) }
        editor.handle(.up, [.init(location: CGPoint(x: 400, y: 210), time: 1.2)])
        note.apply([1: strokes(9)], origin: nil)

        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        let back = try reread(url)
        XCTAssertEqual(back.ink(0).count, 1, "the editor's stroke is saved")
        XCTAssertEqual(back.ink(1), strokes(9))
        library.close(note)
    }

    // MARK: - Undoing page operations

    func testPageOperationsCanBeUndone() throws {
        let url = try library.createBlank(title: "取り消し", pages: 3)
        let note = try library.open(url)
        note.apply([1: strokes(1)], origin: nil)
        let ids = note.toc.pages.map(\.id)
        try note.saveNow()

        // Delete a page with ink, save (its file goes), undo: page and ink come back.
        note.deletePage(1)
        try note.saveNow()
        XCTAssertEqual(note.pageCount, 2)
        note.undo()
        XCTAssertEqual(note.toc.pages.map(\.id), ids)
        XCTAssertEqual(note.ink(1), strokes(1))
        try note.saveNow()
        XCTAssertEqual(try reread(url).ink(1), strokes(1), "the restored page is saved again")
        note.redo()
        XCTAssertEqual(note.pageCount, 2)
        note.undo()

        // Move, undo, redo.
        note.movePage(from: 0, to: 2)
        XCTAssertEqual(note.toc.pages.map(\.id), [ids[1], ids[2], ids[0]])
        note.undo()
        XCTAssertEqual(note.toc.pages.map(\.id), ids)
        note.redo()
        XCTAssertEqual(note.toc.pages.map(\.id), [ids[1], ids[2], ids[0]])
        note.undo()

        // Insert a PDF page, duplicate a page: each undone in turn, newest first.
        try note.insertPDF(makePDF(pages: 2), pages: [1], at: 0)
        note.duplicatePage(2)
        XCTAssertEqual(note.pageCount, 5)
        note.undo()
        XCTAssertEqual(note.pageCount, 4)
        note.undo()
        XCTAssertEqual(note.toc.pages.map(\.id), ids)
        note.redo()
        XCTAssertEqual(note.toc.pages.first?.background.kind, .pdf)
        try note.saveNow()
        XCTAssertNotNil(try reread(url).pdfPage(0), "the PDF of a page that came back is still there")

        // Ink undo still works after page operations (it follows the page, not its position).
        note.apply([3: strokes(4)], origin: nil)
        note.movePage(from: 3, to: 0)
        note.undo()  // the move
        note.undo()  // the ink
        XCTAssertEqual(note.ink(3), [])
        library.close(note)
    }

    // MARK: - Cleaning up and version 1 hashes

    func testClosingANoteRemovesAttachmentsKeptForUndo() throws {
        let url = try library.createBlank(title: "片付け", pages: 2)
        let note = try library.open(url)
        let pdf = makePDF(pages: 1)  // the same bytes every time (a new PDF has a new creation date)
        try note.insertPDF(pdf, at: 1)
        try note.saveNow()
        note.deletePage(1)  // the PDF page: its attachment stays while undo can bring it back
        try note.saveNow()
        let folder = url.appendingPathComponent("attachments")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
        library.close(note)
        let back = try reread(url)
        XCTAssertTrue(back.toc.attachments.isEmpty, "closed: nothing can bring the page back any more")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 0)
        // Not deleted yet: set aside for 7 days; the same PDF attached again takes it back.
        let unused = url.appendingPathComponent(NoteFileStore.unusedDirectory)
        func pdfs(_ dir: URL) throws -> Int { try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pdf") }.count }
        XCTAssertEqual(try pdfs(unused), 1)
        let again = try library.open(url)
        try again.insertPDF(pdf, at: 1)
        XCTAssertEqual(try pdfs(folder), 1, "taken back from the set-aside folder")
        XCTAssertEqual(try pdfs(unused), 0)
        again.deletePage(1)
        try again.saveNow()
        library.close(again)
        NoteDocument.saveQueue.sync {}
        NoteFileStore.purgeUnused(in: url, olderThan: 7 * 86_400, now: Date().addingTimeInterval(6 * 86_400))
        XCTAssertEqual(try pdfs(unused), 1, "kept within 7 days")
        NoteFileStore.purgeUnused(in: url, olderThan: 7 * 86_400, now: Date().addingTimeInterval(8 * 86_400))
        XCTAssertEqual(try pdfs(unused), 0, "gone after 7 days")
    }

    func testSetAsidePDFComesBackWhenTheTableOfContentsUsesItAgain() throws {
        let url = try library.createBlank(title: "戻す", pages: 1)
        let note = try library.open(url)
        try note.insertPDF(makePDF(pages: 1), at: 1)
        try note.saveNow()
        let tocFile = url.appendingPathComponent(NoteFormat.tocFile)
        let olderTOC = try Data(contentsOf: tocFile)  // still uses the PDF
        note.deletePage(1)
        try note.saveNow()
        library.close(note)
        NoteDocument.saveQueue.sync {}
        let attachments = url.appendingPathComponent("attachments")
        let unused = url.appendingPathComponent(NoteFileStore.unusedDirectory)
        func pdfs(_ dir: URL) -> Int {
            ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".pdf") }.count
        }
        XCTAssertEqual(pdfs(attachments), 0)
        XCTAssertEqual(pdfs(unused), 1, "set aside")

        // A table of contents that still uses the PDF arrives later (as sync might deliver it).
        try NoteFileStore.atomicWrite(olderTOC, to: tocFile)
        let back = try library.open(url)
        XCTAssertEqual(pdfs(attachments), 1, "moved back into attachments/")
        XCTAssertEqual(pdfs(unused), 0)
        XCTAssertNotNil(back.pdfPage(1), "the page shows its PDF again")
        library.close(back)
    }

    func testVersion1AttachmentsGetTheirHash() throws {
        let url = root.appendingPathComponent("旧形式PDF.flownote")
        let attachment = UUID()
        let pdf = makePDF(pages: 1)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try pdf.write(to: url.appendingPathComponent("attachments/\(attachment.uuidString).pdf"))
        let v1 = """
        {"format":"flownote","formatVersion":1,"id":"\(UUID().uuidString)","title":"旧形式PDF","created":0,"modified":0,
         "unitWidth":400,"attachments":[{"id":"\(attachment.uuidString)","file":"attachments/\(attachment.uuidString).pdf"}],
         "pages":[{"id":"\(UUID().uuidString)","width":400,"height":500,"background":{"kind":"pdf","attachment":"\(attachment.uuidString)","page":0}}]}
        """
        try Data(v1.utf8).write(to: url.appendingPathComponent(NoteFormat.tocFile))
        let note = try library.open(url)
        NoteDocument.saveQueue.sync {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(note.toc.attachments.first?.sha256, NoteDocument.sha256(pdf))
        try note.insertPDF(pdf, at: 1)
        XCTAssertEqual(note.toc.attachments.count, 1, "the same PDF is recognised and not stored again")
        library.close(note)
    }

    // MARK: - Page operations in an open editor

    func testAddingAPageKeepsTheLoadedInk() throws {
        let url = try library.createBlank(title: "差分", pages: 3)
        let note = try library.open(url)
        note.apply([0: strokes(1), 1: strokes(2)], origin: nil)
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        let count = editor.sceneStrokeCount
        XCTAssertGreaterThan(count, 0)
        note.insertPage(template: TemplateLibrary.builtInPlain, size: CGSize(width: 595, height: 842), at: 3)  // at the end
        XCTAssertEqual(editor.sceneStrokeCount, count)
        note.insertPage(template: TemplateLibrary.builtInPlain, size: CGSize(width: 595, height: 842), at: 0)  // before everything
        XCTAssertEqual(editor.sceneStrokeCount, count, "pages that moved keep their strokes")
        XCTAssertTrue(editor.loadedPages.contains(1))
        library.close(note)
    }

    // MARK: - Adding pages in the editor

    private func makeEditor(_ note: NoteDocument) -> InkNoteViewController {
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        return editor
    }

    func testMenuInsertStartsScrollingOnlyWhenTheNewPageIsDrawn() throws {
        let url = try library.createBlank(title: "挿入タイル", pages: 2)
        let note = try library.open(url)
        let editor = makeEditor(note)
        let started = expectation(description: "scroll started")
        var ready = false
        editor.onInsertScrollStart = { tilesReady in
            ready = tilesReady
            started.fulfill()
        }
        editor.insertPage(TemplateLibrary.builtIn[1], at: editor.currentPageIndex + 1)  // ruled: needs tiles
        wait(for: [started], timeout: 3)
        XCTAssertTrue(ready, "the ruled page's tiles were drawn before the scroll began")
        XCTAssertEqual(note.pageCount, 3)
        library.close(note)
    }

    func testPullingBackBeforeLettingGoAddsNoPage() throws {
        let url = try library.createBlank(title: "引っ張り", pages: 2)
        let note = try library.open(url)
        let editor = makeEditor(note)
        let scroll = UIScrollView()
        var target = CGPoint.zero
        // Pulled far enough, then pushed back (the hint went away), then let go: nothing added.
        editor.setPullArmed(true)
        editor.setPullArmed(false)
        editor.scrollViewWillEndDragging(scroll, withVelocity: .zero, targetContentOffset: &target)
        editor.scrollViewDidEndDragging(scroll, willDecelerate: false)
        XCTAssertEqual(note.pageCount, 2)
        // Pulled far enough and let go there: one page added.
        editor.setPullArmed(true)
        editor.scrollViewWillEndDragging(scroll, withVelocity: .zero, targetContentOffset: &target)
        editor.scrollViewDidEndDragging(scroll, willDecelerate: false)
        XCTAssertEqual(note.pageCount, 3)
        library.close(note)
    }

    // MARK: - Opening speed

    func testCoordinatedReadIsNotHeldUpByOpenNotes() throws {
        let url = try library.createBlank(title: "読み込み", pages: 2)
        let note = try library.open(url)  // registers a file presenter for the package
        Thread.sleep(forTimeInterval: 0.3)
        var times: [Double] = []
        for _ in 0..<5 {
            let start = CACurrentMediaTime()
            _ = try NoteFileStore.readTOCForOpening(at: url)
            times.append(CACurrentMediaTime() - start)
        }
        // For the record: a presenter answering on the main queue (as before this change).
        final class MainQueueProbe: NSObject, NSFilePresenter {
            let presentedItemURL: URL?
            let presentedItemOperationQueue = OperationQueue.main
            init(_ url: URL) { presentedItemURL = url }
        }
        let probe = MainQueueProbe(url)
        NSFileCoordinator.addFilePresenter(probe)
        Thread.sleep(forTimeInterval: 0.3)
        let start = CACurrentMediaTime()
        _ = try NoteFileStore.readTOCForOpening(at: url)
        let withMainQueuePresenter = CACurrentMediaTime() - start
        NSFileCoordinator.removeFilePresenter(probe)
        print(String(format: "COORDINATED READ with the note open: avg %.4fs max %.4fs; with a main-queue presenter: %.4fs",
                     times.reduce(0, +) / Double(times.count), times.max() ?? 0, withMainQueuePresenter))
        XCTAssertLessThan(times.max() ?? 1, 0.1)
        library.close(note)
    }

    // MARK: - Recently deleted

    func testDeletedNotesCanBeRestoredFor30Days() throws {
        let url = try library.createBlank(title: "削除", pages: 1)
        try library.delete(url)
        XCTAssertTrue(library.list().isEmpty)
        let entry = try XCTUnwrap(library.trashed().first)
        try library.restore(entry)
        XCTAssertEqual(library.list().map(\.title), ["削除"])

        try library.delete(library.list()[0].url)
        library.purgeTrash(now: Date().addingTimeInterval(29 * 86_400))
        XCTAssertEqual(library.trashed().count, 1)
        library.purgeTrash(now: Date().addingTimeInterval(31 * 86_400))
        XCTAssertTrue(library.trashed().isEmpty)
    }
}
