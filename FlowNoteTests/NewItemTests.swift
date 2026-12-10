import UIKit
import XCTest
@testable import FlowNote

/// ＋新規: a note with a cover (page 1) and its paper after it, the covers collection, the choices
/// remembered, new folders' names, reading files picked together, and a note made of pictures.
final class NewItemTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NewItemTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private var colourCover: TemplateLibrary.Item { TemplateLibrary.coverBuiltIn[2] }

    // MARK: Covers

    func testACoverIsPageOneAndThePaperFollows() throws {
        let covers = TemplateLibrary(root: root.appendingPathComponent("Covers"), builtIn: TemplateLibrary.coverBuiltIn)
        let paper = TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[1])
        let url = try library.createBlank(title: "表紙つき", pages: 3, template: paper, cover: covers.noteTemplate(colourCover))
        let toc = try NoteFileStore.readTOC(at: url)
        XCTAssertEqual(toc.pages.count, 4, "the cover, then 3 pages of paper")
        XCTAssertEqual(toc.templates.count, 2)
        let coverDef = try XCTUnwrap(toc.templates.first { $0.id == toc.pages[0].background.template })
        XCTAssertNotNil(coverDef.attachment, "the cover is a PDF template")
        XCTAssertEqual(coverDef.name, colourCover.name)
        let paperDef = try XCTUnwrap(toc.templates.first { $0.id == toc.pages[1].background.template })
        XCTAssertEqual(paperDef.paper, TemplateLibrary.builtIn[1].paper)
        XCTAssertTrue(toc.pages.dropFirst().allSatisfy { $0.background.template == paperDef.id })
        XCTAssertTrue(toc.pages.allSatisfy { $0.width == 595 && $0.height == 842 }, "A4 portrait")

        // The note opens, and page 1 is drawn in the cover's colour.
        let note = try library.open(url)
        let pdf = try XCTUnwrap(note.pdfPage(of: note.toc.pages[0]))
        XCTAssertEqual(PageArt.pdfSize(pdf), CGSize(width: 595, height: 842))
        XCTAssertNil(note.pdfPage(of: note.toc.pages[1]))
        let image = try XCTUnwrap(NoteThumbnail.image(page: note.toc.pages[0], paper: note.paper(of: note.toc.pages[0]), pdf: pdf,
                                                      fitPDF: true, ink: [], unitWidth: note.toc.unitWidth, width: 40))
        let colour = try XCTUnwrap(Self.colour(of: image, at: CGPoint(x: 20, y: 28)))
        let want = try XCTUnwrap(colourCover.color)
        XCTAssertEqual(colour.r, Int((want >> 16) & 0xFF), accuracy: 6)
        XCTAssertEqual(colour.g, Int((want >> 8) & 0xFF), accuracy: 6)
        XCTAssertEqual(colour.b, Int(want & 0xFF), accuracy: 6)
    }

    func testNoCoverStartsWithThePaper() throws {
        let url = try library.createBlank(title: "表紙なし", pages: 2, template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[2]))
        let toc = try NoteFileStore.readTOC(at: url)
        XCTAssertEqual(toc.pages.count, 2)
        XCTAssertEqual(toc.templates.count, 1)
        XCTAssertEqual(toc.templates[0].paper, TemplateLibrary.builtIn[2].paper)
        XCTAssertTrue(toc.attachments.isEmpty)
    }

    func testOwnCoverFromAPictureAndOldIndexFiles() throws {
        let folder = root.appendingPathComponent("Covers")
        // An index written before covers existed (no "color") still reads.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = #"[{"id":"\#(UUID().uuidString)","name":"昔の","paper":null}]"#
        try Data(old.utf8).write(to: folder.appendingPathComponent("index.json"))
        let loaded = expectation(description: "loaded")
        let covers = TemplateLibrary(root: folder, builtIn: TemplateLibrary.coverBuiltIn) { loaded.fulfill() }
        wait(for: [loaded], timeout: 5)
        XCTAssertEqual(covers.items.map(\.name), TemplateLibrary.coverBuiltIn.map(\.name) + ["昔の"])
        XCTAssertEqual(covers.items[0].id, TemplateLibrary.noCover.id, "表紙なし comes first")

        let picture = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400)).image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        }
        let own = try covers.importImage(picture, name: "自分の表紙")
        covers.waitForWrites()
        XCTAssertFalse(covers.isBuiltIn(own))
        XCTAssertTrue(covers.isBuiltIn(colourCover))
        let template = covers.noteTemplate(own)
        XCTAssertNotNil(template.pdfData)
        let url = try library.createBlank(title: "自分の表紙", pages: 1, cover: template)
        let toc = try NoteFileStore.readTOC(at: url)
        XCTAssertEqual(toc.pages.count, 2)
        XCTAssertEqual(toc.attachments.count, 1, "the cover's PDF is kept in the note")
        // The papers' collection is not changed by covers.
        XCTAssertFalse(TemplateLibrary.shared.items.contains { $0.name == "自分の表紙" })
    }

    /// Covers added from a PDF and a picture are there after the app starts again: the
    /// collection says when it has been read in (the lists then show them), and the settings
    /// list has 「PDF・画像から追加」 as its first row.
    func testOwnCoversAreListedAgainAfterARelaunch() throws {
        let folder = root.appendingPathComponent("Covers")
        let first = expectation(description: "first read")
        let covers = TemplateLibrary(root: folder, builtIn: TemplateLibrary.coverBuiltIn) { first.fulfill() }
        wait(for: [first], timeout: 5)
        XCTAssertTrue(covers.isLoaded)
        let announced = expectation(forNotification: TemplateLibrary.changed, object: covers)
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            context.beginPage()
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 595, height: 842))
        }
        try covers.importPDF(pdf, name: "PDFの表紙")
        wait(for: [announced], timeout: 1)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 40)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        }
        try covers.importImage(picture, name: "画像の表紙")
        covers.waitForWrites()

        // The app again: nothing of the user's until read in, then both, with their PDFs.
        let again = expectation(description: "read again")
        let relaunched = TemplateLibrary(root: folder, builtIn: TemplateLibrary.coverBuiltIn) { again.fulfill() }
        let readIn = expectation(forNotification: TemplateLibrary.changed, object: relaunched)
        wait(for: [again, readIn], timeout: 5)
        XCTAssertEqual(relaunched.items.suffix(2).map(\.name), ["PDFの表紙", "画像の表紙"])
        XCTAssertTrue(relaunched.items.suffix(2).allSatisfy { relaunched.pdfPage(of: $0) != nil })

        let screen = TemplatesViewController(library: relaunched, title: "表紙")
        screen.loadViewIfNeeded()
        XCTAssertEqual(screen.tableView.numberOfSections, 2)
        XCTAssertEqual(screen.tableView.numberOfRows(inSection: 0), 1)
        XCTAssertEqual(screen.tableView.numberOfRows(inSection: 1), TemplateLibrary.coverBuiltIn.count + 2)
        let add = screen.tableView(screen.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual(add.accessibilityIdentifier, "templates.add")
    }

    func testTheChoicesAreRememberedAndADeletedOneFallsBack() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "NewItemTests-\(UUID().uuidString)"))
        let covers = TemplateLibrary(root: root.appendingPathComponent("Covers"), builtIn: TemplateLibrary.coverBuiltIn)
        XCTAssertEqual(NewNoteChoices.paper(in: .shared, defaults: defaults).id, TemplateLibrary.builtIn[0].id, "白紙 at first")
        XCTAssertEqual(NewNoteChoices.cover(in: covers, defaults: defaults).id, TemplateLibrary.noCover.id, "表紙なし at first")
        NewNoteChoices.remember(paper: TemplateLibrary.builtIn[3], cover: colourCover, defaults: defaults)
        XCTAssertEqual(NewNoteChoices.paper(in: .shared, defaults: defaults).id, TemplateLibrary.builtIn[3].id)
        XCTAssertEqual(NewNoteChoices.cover(in: covers, defaults: defaults).id, colourCover.id)
        defaults.set(UUID().uuidString, forKey: NewNoteChoices.coverKey)  // a cover since deleted
        XCTAssertEqual(NewNoteChoices.cover(in: covers, defaults: defaults).id, TemplateLibrary.noCover.id)
    }

    func testTheNewNoteScreenNeedsANameAndShowsThePaperFirst() throws {
        let screen = NewNoteViewController(folder: "") { _ in }
        screen.loadViewIfNeeded()
        XCTAssertFalse(screen.doneButton.isEnabled, "no name yet")
        screen.nameField.text = "  "
        screen.nameField.sendActions(for: .editingChanged)
        XCTAssertFalse(screen.doneButton.isEnabled, "spaces are not a name")
        screen.nameField.text = "化学"
        screen.nameField.sendActions(for: .editingChanged)
        XCTAssertTrue(screen.doneButton.isEnabled)
        let paperColumn = try XCTUnwrap(screen.view.subviews.first { $0.accessibilityIdentifier == "newNote.paper" })
        XCTAssertTrue(paperColumn.accessibilityTraits.contains(.selected), "the paper is chosen when it opens")
    }

    // MARK: Folders

    func testAnEmptyFolderNameIsUntitledAndNumbered() throws {
        XCTAssertEqual(NewFolderViewController.folderName("  "), "名称未設定")
        XCTAssertEqual(NewFolderViewController.folderName(" 化学 "), "化学")
        let first = try library.createFolder(named: NewFolderViewController.folderName(""))
        let second = try library.createFolder(named: NewFolderViewController.folderName(nil))
        XCTAssertEqual(first.lastPathComponent, "名称未設定")
        XCTAssertEqual(second.lastPathComponent, "名称未設定 2")
    }

    /// The name field stays in sight over the keyboard: where Goodnotes has it with no keyboard
    /// (or one that does not reach it), just over the keyboard when it is up, the picture made
    /// smaller (or left out) when the window is too low, never under the buttons.
    func testTheFolderNameFieldStaysOverTheKeyboard() {
        typealias Screen = NewFolderViewController
        let landscape = CGRect(x: 0, y: 0, width: 1210, height: 834)
        let rest = Screen.layout(in: landscape, keyboardTop: nil)
        XCTAssertEqual(rest.field.minY, Screen.fieldTop)
        XCTAssertEqual(rest.picture.size, Screen.picture)
        XCTAssertEqual(Screen.layout(in: landscape, keyboardTop: 790).field.minY, Screen.fieldTop, "a keyboard bar below it")

        for (bounds, keyboard) in [(landscape, 420.0), (landscape, 360.0), (CGRect(x: 0, y: 0, width: 507, height: 834), 330.0),
                                   (landscape, 300.0), (CGRect(x: 0, y: 0, width: 700, height: 420), 160.0)] {
            let placed = Screen.layout(in: bounds, keyboardTop: keyboard)
            XCTAssertEqual(placed.field.maxY, keyboard - Screen.fieldGap, accuracy: 0.01, "just over the keyboard in \(bounds)")
            XCTAssertGreaterThanOrEqual(placed.field.minY, Screen.buttonsBottom)
            XCTAssertLessThanOrEqual(placed.picture.maxY, placed.field.minY)
            if placed.picture.height > 0 {
                XCTAssertGreaterThanOrEqual(placed.picture.minY, Screen.buttonsBottom - 0.01, "the picture under the buttons")
                XCTAssertEqual(placed.picture.width / placed.picture.height, Screen.picture.width / Screen.picture.height, accuracy: 0.01)
            }
        }
        XCTAssertLessThan(Screen.layout(in: landscape, keyboardTop: 300).picture.height, Screen.picture.height, "made smaller")
        XCTAssertEqual(Screen.layout(in: CGRect(x: 0, y: 0, width: 700, height: 420), keyboardTop: 160).picture.height, 0,
                       "no room: the field only")
    }

    // MARK: Reading files picked together

    private func file(_ name: String, _ data: Data) throws -> URL {
        let folder = root.deletingLastPathComponent().appendingPathComponent("picked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func pdf(pages: Int) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600)).pdfData { context in
            for _ in 0..<pages { context.beginPage() }
        }
    }

    private func goodnotes() -> Data {
        let size = CGSize(width: 1091.35, height: 1543.5)
        let page = GoodnotesTestFile.Page(pdf: nil, size: size, lines: [
            GoodnotesTestFile.Line(points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 120)], width: 3),
        ])
        return GoodnotesTestFile.make(pdfs: [], pages: [page])
    }

    private func run(_ urls: [URL], into folder: String = "") -> FileImportBatch.Outcome {
        let batch = FileImportBatch(library: library)
        let finished = expectation(description: "finished")
        var result: FileImportBatch.Outcome?
        batch.finished = { result = $0; finished.fulfill() }
        batch.run(urls, into: folder)
        wait(for: [finished], timeout: 60)
        return result!
    }

    private func tree() -> [String] {
        let (entries, folders) = NoteLibrary.scan(root: root, open: [:], thumbnails: false)
        return (folders.map { "📁\($0.path)" } + entries.map { "\($0.folder)|\($0.title)" }).sorted()
    }

    func testFilesPickedTogetherComeInAndOneBadFileDoesNotStopTheOthers() throws {
        try library.createFolder(named: "講義")
        let zip = Zip.write([(path: "化学/まとめ.goodnotes", data: goodnotes()), (path: "資料.pdf", data: pdf(pages: 1))], compress: false)
        let urls = [
            try file("配布資料.pdf", pdf(pages: 2)),
            try file("壊れた.goodnotes", Data("not a goodnotes file".utf8)),
            try file("講義ノート.goodnotes", goodnotes()),
            try file("フォルダ.zip", zip),
        ]
        let outcome = run(urls, into: "講義")
        XCTAssertEqual(outcome.total, 4)
        XCTAssertEqual(outcome.imported, 3)
        XCTAssertEqual(outcome.failed.count, 1)
        XCTAssertTrue(outcome.failed[0].hasPrefix("壊れた.goodnotes（"), outcome.failed[0])
        XCTAssertEqual(tree(), ["講義/化学|まとめ", "講義|資料", "講義|講義ノート", "講義|配布資料", "📁講義", "📁講義/化学"].sorted())
        let text = FileImportBatch.describe(outcome)
        XCTAssertTrue(text.hasPrefix("4件中3件を読み込みました。"), text)
        XCTAssertTrue(text.contains("壊れた.goodnotes"))
    }

    func testAZipOfOnlyUnreadableFilesMakesNothing() throws {
        let zip = Zip.write([(path: "メモ/読めない.txt", data: Data("text".utf8)), (path: "写真.heic", data: Data([1, 2, 3]))], compress: false)
        XCTAssertEqual(try FolderArchive.plan(zip).unsupported, 2)
        let outcome = run([try file("読めない.zip", zip)])
        XCTAssertEqual(outcome.total, 1)
        XCTAssertEqual(outcome.imported, 0)
        XCTAssertEqual(outcome.failed, ["読めない.zip（\(FileImportBatch.noReadableFiles)）"])
        XCTAssertEqual(tree(), [], "not even its folder is made")
    }

    func testAFlowNoteNoteComesInToo() throws {
        let source = try library.createBlank(title: "元", pages: 2)
        let written = expectation(description: "written")
        var archive: URL?
        library.exportArchive(source) { result in
            archive = try? result.get()
            written.fulfill()
        }
        wait(for: [written], timeout: 30)
        let outcome = run([try XCTUnwrap(archive)])
        XCTAssertEqual(outcome.imported, 1, outcome.failed.joined())
        XCTAssertEqual(outcome.notes.count, 1)
    }

    func testOnlyTheFourKindsCanBePicked() {
        let ids = Set(FileImportBatch.types.map(\.identifier))
        XCTAssertTrue(ids.contains("com.adobe.pdf"))
        XCTAssertTrue(ids.contains("public.zip-archive"))
        XCTAssertEqual(FileImportBatch.types.count, 4)
    }

    // MARK: A note of pictures

    func testPicturesBecomeOneNoteInTheirOrderAndShapes() throws {
        func picture(_ size: CGSize) -> UIImage {
            UIGraphicsImageRenderer(size: size).image { context in
                UIColor.orange.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
        }
        let images = [picture(CGSize(width: 400, height: 300)), picture(CGSize(width: 300, height: 600)), picture(CGSize(width: 500, height: 500))]
        let data = ImagePages.pdf(images, width: LibraryViewController.imagePageWidth)
        let url = try library.create(title: LibraryViewController.imageNoteTitle, pdf: data)
        let toc = try NoteFileStore.readTOC(at: url)
        XCTAssertEqual(toc.pages.map { $0.width }, [595, 595, 595])
        XCTAssertEqual(toc.pages.map { $0.height }, [446, 1190, 595], "each page the shape of its picture, in order")
    }

    // MARK: The bubble

    func testTheBubbleHasFourBlocksInZOrder() {
        XCTAssertEqual(NewItemKind.allCases.map(\.title), ["ノート", "フォルダ", "読み込む", "イメージ"])
        XCTAssertEqual(NewItemBubble.size, CGSize(width: 267, height: 248))
        let bubble = NewItemBubble { _ in }
        bubble.loadViewIfNeeded()
        bubble.view.frame = CGRect(origin: .zero, size: NewItemBubble.size)
        bubble.view.layoutIfNeeded()
        let blocks = NewItemKind.allCases.map { kind in bubble.view.subviews.first { $0.accessibilityIdentifier == "newItem.\(kind)" }! }
        XCTAssertEqual(blocks.map(\.frame.origin), [CGPoint(x: 16, y: 16), CGPoint(x: 141.5, y: 16),
                                                    CGPoint(x: 16, y: 132), CGPoint(x: 141.5, y: 132)])
        XCTAssertTrue(blocks.allSatisfy { $0.frame.size == NewItemBubble.block })
        for kind in NewItemKind.allCases { XCTAssertNotNil(NewItemBubble.icon(kind), "\(kind) has an icon without a theme") }
    }

    private static func colour(of image: UIImage, at point: CGPoint) -> (r: Int, g: Int, b: Int)? {
        guard let cg = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = CGFloat(cg.width) / image.size.width
        context.translateBy(x: -point.x * scale, y: -(CGFloat(cg.height) - point.y * scale - 1))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }
}
