import XCTest
@testable import FlowNote

/// Links to notes in text boxes, and the handwriting read for the search.
final class NoteLinkTests: XCTestCase {
    // MARK: - The text box format

    /// A version-3 box written before links existed (no "l") still reads, with no link.
    func testOldBoxWithoutLinksReads() throws {
        let json = #"{"x":10,"y":20,"text":[{"t":"Hello","font":"","size":12,"c":[0,0,0]}],"wrap":200}"#
        let element = try JSONDecoder().decode(PageElement.self, from: Data(json.utf8))
        XCTAssertEqual(element.string, "Hello")
        XCTAssertNil(element.text?.first?.l)
    }

    /// The link is kept by ids: written and read back as it was; a box without links writes no "l".
    func testLinkIsKeptInTheBox() throws {
        let note = UUID(), page = UUID()
        var plain = TextRun.defaultStyle
        plain.t = "see "
        var linked = plain
        linked.t = "講義（p.3）"
        linked.l = NoteLink(note: note, page: page)
        let element = PageElement(x: 0, y: 0, w: nil, h: nil, r: nil, image: nil, text: [plain, linked], wrap: 300, inset: nil)
        let data = try JSONEncoder().encode(element)
        let back = try JSONDecoder().decode(PageElement.self, from: data)
        XCTAssertEqual(back.text?[1].l, NoteLink(note: note, page: page))
        XCTAssertNil(back.text?[0].l)
        let plainData = try JSONEncoder().encode(plain)
        XCTAssertFalse(String(decoding: plainData, as: UTF8.self).contains("\"l\""))
    }

    /// Through the editor's text (attributes) and back: the link stays on its characters only.
    func testLinkSurvivesTheEditorsText() {
        let link = NoteLink(note: UUID(), page: nil)
        var a = TextRun.defaultStyle
        a.t = "abc"
        var b = a
        b.t = "ノート"
        b.l = link
        let text = PageText.attributed([a, b])
        XCTAssertEqual(text.attribute(.flowNoteLink, at: 4, effectiveRange: nil) as? URL, link.url)
        XCTAssertNil(text.attribute(.flowNoteLink, at: 1, effectiveRange: nil))
        let runs = PageText.runs(text, base: a)
        XCTAssertEqual(runs.map(\.t), ["abc", "ノート"])
        XCTAssertEqual(runs.map(\.l), [nil, link])
    }

    func testLinkURLAndTitle() {
        let link = NoteLink(note: UUID(), page: UUID())
        XCTAssertEqual(NoteLink(url: link.url), link)
        let noPage = NoteLink(note: UUID(), page: nil)
        XCTAssertEqual(NoteLink(url: noPage.url), noPage)
        XCTAssertNil(NoteLink(url: URL(string: "https://example.com")!))
        XCTAssertEqual(LinkScreen.title("講義", page: 11), "講義（p.12）")
        XCTAssertEqual(LinkScreen.title("講義", page: nil), "講義")
    }

    /// The text found for links: a note link, and a web address outside it.
    func testNoteLinksAndWebLinksAreFound() {
        let link = NoteLink(note: UUID(), page: nil)
        var a = TextRun.defaultStyle
        a.t = "www.example.org "
        var b = a
        b.t = "ノート"
        b.l = link
        let storage = NSTextStorage(attributedString: PageText.attributed([a, b]))
        let found = TextLinks.all(in: storage)
        XCTAssertTrue(found.contains { $0.url == link.url })
        XCTAssertTrue(found.contains { $0.url.host?.contains("example.org") == true })
    }

    /// The held box: the link goes at the end, in the look of the last characters.
    func testLinkAppendedToAHeldBox() {
        var run = TextRun.defaultStyle
        run.t = "memo "
        run.size = 20
        let element = PageElement(x: 0, y: 0, w: nil, h: nil, r: nil, image: nil, text: [run], wrap: 300, inset: nil)
        let selection = InkSelection(element: InkStroke(element: element), snapshot: [], isNew: false)
        let link = NoteLink(note: UUID(), page: nil)
        selection.appendLink("講義", to: link)
        let text = selection.strokes[0].element?.text ?? []
        XCTAssertEqual(text.map(\.t), ["memo ", "講義"])
        XCTAssertEqual(text.last?.l, link)
        XCTAssertEqual(text.last?.size, 20)
    }

    // MARK: - Handwriting in the search

    private func toc(_ pages: [NotePage], id: UUID) -> NoteTOC {
        NoteTOC(id: id, title: "t", created: Date(timeIntervalSince1970: 0), modified: Date(timeIntervalSince1970: 0),
                unitWidth: 595, pages: pages, attachments: [])
    }

    /// Lines read from handwriting are found by the note's search, at their place on the page.
    func testHandwritingIsSearched() {
        let note = UUID(), first = UUID(), second = UUID()
        let pages = [first, second].map {
            NotePage(id: $0, width: 595, height: 842, background: NoteBackground(kind: .template, template: nil), ink: "x")
        }
        let line = SearchIndex.Line(text: "フーリエ変換", key: SearchIndex.normalize("フーリエ変換"), x: 100, y: 200, w: 120, h: 30, source: "ink")
        HandwritingIndex.shared.set([second: HandwritingIndex.Page(ink: "x", strokes: "h", source: "ink", located: true, lines: [line])], note: note)
        let hits = NoteSearch.search("変換", toc: toc(pages, id: note))
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.pageID, second)
        XCTAssertEqual(hits.first?.pageIndex, 1)
        XCTAssertEqual(hits.first?.source, "ink")
        XCTAssertEqual(hits.first?.rects.first, CGRect(x: 100, y: 200, width: 120, height: 30))
        // The home search's text has it too.
        let text = LibraryText.text(of: toc(pages, id: note), note: FileManager.default.temporaryDirectory)
        XCTAssertTrue(text.contains(SearchIndex.normalize("変換")))
    }

    /// Vision reads block letters written as strokes (made here) on this device.
    func testVisionReadsStrokes() {
        // H E L L O in straight lines, 60 x 100 ink units each.
        let letters: [[(Float, Float, Float, Float)]] = [
            [(0, 0, 0, 100), (60, 0, 60, 100), (0, 50, 60, 50)],
            [(0, 0, 0, 100), (0, 0, 60, 0), (0, 50, 45, 50), (0, 100, 60, 100)],
            [(0, 0, 0, 100), (0, 100, 60, 100)],
            [(0, 0, 0, 100), (0, 100, 60, 100)],
            [(0, 0, 60, 0), (60, 0, 60, 100), (60, 100, 0, 100), (0, 100, 0, 0)],
        ]
        var strokes: [PageStroke] = []
        for (i, letter) in letters.enumerated() {
            let x0 = 100 + Float(i) * 90, y0: Float = 300
            for (ax, ay, bx, by) in letter {
                strokes.append(PageStroke(p: [x0 + ax, y0 + ay, x0 + bx, y0 + by], w: 8, c: [0, 0, 0]))
            }
        }
        let lines = HandwritingRecognizer.read(strokes, page: CGSize(width: 595, height: 842), unitWidth: 595)
        print("HANDWRITING VISION read: \(lines.map(\.text))")
        XCTAssertFalse(lines.isEmpty, "Vision read nothing")
        // On the page where the letters are (ink units are points here: unit width 595).
        if let rect = lines.first?.rect {
            // Ink units: 1000 = the page's width (595 points here).
            let k: CGFloat = 595.0 / 1000
            XCTAssertTrue(rect.intersects(CGRect(x: 100 * k, y: 300 * k, width: 420 * k, height: 100 * k)), "\(rect)")
        }
    }

    // MARK: - When it is read

    private var root: URL!
    private var library: NoteLibrary!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hw-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        HandwritingReader.shared.resetForTesting()
        HandwritingReader.shared.library = library
    }

    override func tearDown() {
        HandwritingReader.shared.library = NoteLibrary.shared
        HandwritingReader.quiet = 3
        HandwritingReader.shared.resetForTesting()
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// A stroke marks only its page; nothing is read while the pen is down, nor until the
    /// quiet time after it; then only that page is read. The mark is on disk at once.
    func testOnlyTheWrittenPageIsReadAfterThePen() throws {
        HandwritingReader.quiet = 1
        let url = try library.createBlank(title: "hw", pages: 3)
        let note = try library.open(url)
        let stroke = PageStroke(p: [100, 100, 200, 100], w: 6, c: [0, 0, 0])
        HandwritingReader.shared.penWentDown()
        note.apply([1: [stroke]], origin: nil)
        XCTAssertEqual(HandwritingReader.shared.marked[note.id], [note.toc.pages[1].id])
        HandwritingReader.shared.marksWrittenForTesting()
        let saved = try Data(contentsOf: HandwritingIndex.shared.folder.appendingPathComponent("pending.json"))
        XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains(note.toc.pages[1].id.uuidString))
        try note.saveNow()
        HandwritingReader.shared.readSoon("test")
        wait(0.6)
        XCTAssertTrue(HandwritingReader.shared.readLog.isEmpty, "read while the pen was down")
        HandwritingReader.shared.penWentUp()
        wait(0.5)
        XCTAssertTrue(HandwritingReader.shared.readLog.isEmpty, "read within the quiet time")
        // Read from then (Vision's first use can take seconds on CI).
        let end = Date().addingTimeInterval(20)
        while HandwritingReader.shared.readLog.isEmpty, Date() < end { wait(0.2) }
        XCTAssertEqual(HandwritingReader.shared.readLog.map { $0.page }, [note.toc.pages[1].id])
        XCTAssertTrue(HandwritingReader.shared.marked.isEmpty)
        // Read again with nothing changed: nothing to do (the same ink file).
        HandwritingReader.shared.mark(note: note.id, pages: [note.toc.pages[1].id])
        HandwritingReader.shared.readSoon("again")
        let again = Date().addingTimeInterval(10)
        while !HandwritingReader.shared.marked.isEmpty, Date() < again { wait(0.2) }
        wait(0.3)
        XCTAssertEqual(HandwritingIndex.shared.page(note.id, note.toc.pages[1].id)?.ink, note.toc.pages[1].ink)
        library.close(note)
    }

    /// Changes not saved yet wait: the page is read once it is saved.
    func testUnsavedPagesWait() throws {
        HandwritingReader.quiet = 0
        let url = try library.createBlank(title: "hw2", pages: 1)
        let note = try library.open(url)
        note.apply([0: [PageStroke(p: [10, 10, 90, 90], w: 6, c: [0, 0, 0])]], origin: nil)
        HandwritingReader.shared.readSoon("unsaved")
        wait(1)
        XCTAssertTrue(HandwritingReader.shared.readLog.isEmpty)
        try note.saveNow()
        HandwritingReader.shared.readSoon("saved")
        let end = Date().addingTimeInterval(20)
        while HandwritingReader.shared.readLog.isEmpty, Date() < end { wait(0.2) }
        XCTAssertEqual(HandwritingReader.shared.readLog.count, 1)
        library.close(note)
    }
}
