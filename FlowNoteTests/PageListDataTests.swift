import CoreGraphics
import UIKit
import XCTest
@testable import FlowNote

/// The page list's data side: the note's trash (put in, back where it was, undo, emptied,
/// gone after 30 days, saved, merged), copying pages between notes, and the thickness marks.
final class PageListDataTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PageListDataTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func strokes(_ seed: Int) -> [PageStroke] {
        (0..<3).map { i in
            var p: [Float] = []
            for k in 0..<8 {
                p.append(Float(seed * 11 + i * 5) + Float(k) * 7.5)
                p.append(30 + Float(i) * 17 + Float(k))
            }
            return PageStroke(p: p, w: 1.5, c: [0.1, 0.2, 0.8])
        }
    }

    private func reread(_ url: URL) throws -> NoteDocument {
        NoteDocument.saveQueue.sync {}
        return try NoteDocument(url: url)
    }

    private func pdf(pages: Int, width: CGFloat) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: 700)).pdfData { context in
            for i in 0..<pages {
                context.beginPage()
                "page \(i + 1)".draw(at: CGPoint(x: 30, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
    }

    // MARK: - Trash

    func testTrashedPagesComeBackWhereTheyWereWithTheirInk() throws {
        let url = try library.createBlank(title: "ゴミ箱", pages: 5)
        let note = try library.open(url)
        note.apply([1: strokes(1), 3: strokes(3)], origin: nil)
        let ids = note.toc.pages.map(\.id)

        XCTAssertTrue(note.trashPages([1, 3]))
        XCTAssertEqual(note.toc.pages.map(\.id), [ids[0], ids[2], ids[4]])
        XCTAssertEqual(note.trash.map(\.page.id).sorted { $0.uuidString < $1.uuidString },
                       [ids[1], ids[3]].sorted { $0.uuidString < $1.uuidString })

        // Saved (unsaved ink included) and read again: still in the trash, ink kept.
        try note.saveNow()
        let back = try reread(url)
        XCTAssertEqual(Set(back.trash.map(\.page.id)), [ids[1], ids[3]])
        library.close(note)

        // Back where they were, in either order.
        XCTAssertEqual(back.restoreTrashed([ids[3]]).count, 1)
        XCTAssertEqual(back.toc.pages.map(\.id), [ids[0], ids[2], ids[3], ids[4]])
        back.restoreTrashed([ids[1]])
        XCTAssertEqual(back.toc.pages.map(\.id), ids)
        XCTAssertEqual(back.ink(1), strokes(1))
        XCTAssertEqual(back.ink(3), strokes(3))
        XCTAssertTrue(back.trash.isEmpty)
    }

    func testTrashingCanBeUndoneAndKeepsAtLeastOnePage() throws {
        let url = try library.createBlank(title: "取り消し", pages: 3)
        let note = try library.open(url)
        let ids = note.toc.pages.map(\.id)
        XCTAssertFalse(note.trashPages([0, 1, 2]), "the last page is never put in the trash")
        XCTAssertEqual(note.pageCount, 3)

        XCTAssertTrue(note.trashPages([0]))
        XCTAssertEqual(note.trash.count, 1)
        note.undo()
        XCTAssertEqual(note.toc.pages.map(\.id), ids)
        XCTAssertTrue(note.trash.isEmpty)
        note.redo()
        XCTAssertEqual(note.toc.pages.map(\.id), [ids[1], ids[2]])
        XCTAssertEqual(note.trash.map(\.page.id), [ids[0]])
        library.close(note)
    }

    func testARestoredPageWhosePlaceIsGoneGoesToTheEnd() throws {
        let url = try library.createBlank(title: "場所", pages: 4)
        let note = try library.open(url)
        let ids = note.toc.pages.map(\.id)
        note.trashPages([2])            // after ids[1]
        note.trashPages([1])            // its predecessor, trashed too
        note.emptyTrash([ids[1]])       // and gone for good
        note.restoreTrashed([ids[2]])
        XCTAssertEqual(note.toc.pages.map(\.id), [ids[0], ids[3], ids[2]])

        // The first page goes back to the front.
        note.trashPages([0])
        note.restoreTrashed([ids[0]])
        XCTAssertEqual(note.toc.pages.first?.id, ids[0])
        library.close(note)
    }

    func testEmptiedAndExpiredPagesAreDeletedWithTheirFiles() throws {
        let url = try library.createBlank(title: "空にする", pages: 4)
        let note = try library.open(url)
        note.apply([1: strokes(1), 2: strokes(2)], origin: nil)
        try note.saveNow()
        let ids = note.toc.pages.map(\.id)
        let old = Date().addingTimeInterval(-31 * 86_400)
        note.trashPages([1], now: old)
        note.trashPages([1])   // ids[2], now
        try note.saveNow()
        NoteDocument.saveQueue.sync {}
        let inkFile = try XCTUnwrap(note.trash.first { $0.page.id == ids[1] }?.page.ink)
        library.close(note)

        // Opened again: the page put there 31 days ago is gone, with its ink file.
        let back = try reread(url)
        XCTAssertEqual(back.trash.map(\.page.id), [ids[2]])
        try back.saveNow()
        NoteDocument.saveQueue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent(inkFile).path))

        back.emptyTrash()
        XCTAssertTrue(back.trash.isEmpty)
        try back.saveNow()
        XCTAssertTrue(try reread(url).trash.isEmpty)
    }

    func testNotesWithoutATrashFieldStillOpen() throws {
        let url = try library.createBlank(title: "古い形式", pages: 2)
        let note = try library.open(url)
        try note.saveNow()
        library.close(note)
        NoteDocument.saveQueue.sync {}
        let file = url.appendingPathComponent("document.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json.removeValue(forKey: "trash")
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let back = try reread(url)
        XCTAssertEqual(back.pageCount, 2)
        XCTAssertTrue(back.trash.isEmpty)
    }

    func testMergeKeepsTrashThatIsNotUndoneElsewhere() throws {
        let url = try library.createBlank(title: "同期", pages: 4)
        let note = try library.open(url)
        let base = note.toc
        let ids = base.pages.map(\.id)
        library.close(note)

        // Ours trashed page 2; theirs trashed page 3: both stay in the trash, out of the pages.
        var ours = base, theirs = base
        ours.trash = [TrashedPage(page: ours.pages.remove(at: 1), trashed: Date(timeIntervalSince1970: 10), after: ids[0])]
        theirs.trash = [TrashedPage(page: theirs.pages.remove(at: 2), trashed: Date(timeIntervalSince1970: 20), after: ids[1])]
        let merged = NoteMerge.merge(base: base, ours: ours, theirs: theirs).toc
        XCTAssertEqual(merged.pages.map(\.id), [ids[0], ids[3]])
        XCTAssertEqual(merged.trash.map(\.page.id), [ids[1], ids[2]])

        // A page emptied from the trash on one side is not brought back by the other.
        var emptied = ours
        emptied.trash = []
        let after = NoteMerge.merge(base: ours, ours: ours, theirs: emptied).toc
        XCTAssertTrue(after.trash.isEmpty)
        XCTAssertFalse(after.pages.contains { $0.id == ids[1] })
    }

    // MARK: - Copy and paste

    func testCopiedPagesPasteIntoAnotherNoteInOrderWithScaledInk() throws {
        let clipFolder = root.appendingPathComponent("clip")
        let suite = "PageListDataTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clipboard = PageClipboard(folder: clipFolder, defaults: defaults)

        let fromURL = try library.create(title: "元", pdf: pdf(pages: 3, width: 400))
        let from = try library.open(fromURL)
        from.apply([0: strokes(1), 2: strokes(2)], origin: nil)
        let copied = expectation(description: "copied")
        clipboard.copy(from.clipSource([2, 0])) { error in
            XCTAssertNil(error)
            copied.fulfill()
        }
        wait(for: [copied], timeout: 10)
        XCTAssertEqual(clipboard.count, 2)

        let toURL = try library.createBlank(title: "先", pages: 2)
        let to = try library.open(toURL)
        let scale = Float(from.toc.unitWidth / to.toc.unitWidth)
        let read = expectation(description: "read")
        clipboard.read(known: to.attachmentHashes) { result in
            guard case .success(let clip) = result else { return XCTFail("not read") }
            XCTAssertEqual(to.paste(clip.clip, pdfs: clip.pdfs, at: 1), 2)
            read.fulfill()
        }
        wait(for: [read], timeout: 10)

        XCTAssertEqual(to.pageCount, 4)
        let originals = from.toc.pages.map(\.id)
        XCTAssertTrue(Set(to.toc.pages.map(\.id)).isDisjoint(with: originals), "pasted pages get new ids")
        // In page order (1 then 3), the ink scaled to this note's unit.
        for (index, seed) in [(1, 1), (2, 2)] {
            let ink = to.ink(index)
            XCTAssertEqual(ink.count, strokes(seed).count)
            for (got, want) in zip(ink, strokes(seed)) {
                for (a, b) in zip(got.p, want.p) { XCTAssertEqual(a, b * scale, accuracy: 0.01) }
                XCTAssertEqual(got.w, want.w * scale, accuracy: 0.001)
            }
        }
        XCTAssertNotNil(to.pdfPage(1), "the PDF came along")
        try to.saveNow()
        XCTAssertEqual(try reread(toURL).pageCount, 4)
        library.close(from)
        library.close(to)
    }

    // MARK: - Page grid

    func testEveryPageFillsTheSameBox() {
        let box = PagePanelStyle.box
        let slide = PageGridCell.fit(CGSize(width: 1024, height: 768), in: box)
        XCTAssertEqual(slide.width, box.width, "a slide is as wide as the box")
        XCTAssertLessThan(slide.height, box.height)
        let a4 = PageGridCell.fit(CGSize(width: 595, height: 842), in: box)
        XCTAssertEqual(a4.height, box.height, "a portrait page is as high as the box")
        XCTAssertLessThan(a4.width, box.width)
        let square = PageGridCell.fit(CGSize(width: 500, height: 500), in: box)
        XCTAssertEqual(square.width, box.width)

        // A 580 wide panel: three boxes as measured; narrower: scaled, then two columns.
        let full = PagePanelStyle.grid(width: 580)
        XCTAssertEqual(full.count, 3)
        XCTAssertEqual(full.box, box)
        XCTAssertEqual(full.rowPitch, 264)
        XCTAssertEqual(PagePanelStyle.grid(width: 480).count, 3)
        XCTAssertEqual(PagePanelStyle.grid(width: 380).count, 2)
    }

    // MARK: - Thickness marks

    func testThicknessMarksSplitEvenly() {
        let L = ChromeStyle.widthMarkLength
        for t in stride(from: CGFloat(1), through: 8, by: 0.25) {
            for style in [LineStyle.dashed, .dotted] {
                guard let p = WidthSlotButton.pieces(style, thickness: t, length: L) else { return XCTFail("no pieces") }
                XCTAssertEqual(CGFloat(p.count) * p.piece + CGFloat(p.count - 1) * p.gap, L, accuracy: 0.0001)
                let (many, few) = style == .dotted ? (4, 3) : (3, 2)
                XCTAssertTrue([many, few].contains(p.count), "never fewer than \(few) (\(style) \(t))")
                XCTAssertGreaterThanOrEqual(p.gap, WidthSlotButton.minGap - 0.0001, "the pieces stay apart")
                XCTAssertLessThanOrEqual(p.width, t + 0.0001)
                if style == .dotted { XCTAssertEqual(p.width, p.piece, accuracy: 0.0001, "round dots") }
                if style == .dashed {
                    XCTAssertGreaterThanOrEqual(p.piece, WidthSlotButton.dashLength * p.width - 0.0001, "a dash, not a dot")
                }
                if p.count == many { XCTAssertGreaterThanOrEqual(p.gap, t - 0.0001, "not crowded") }
                // Drawn: as many separate pieces as counted.
                let mark = WidthSlotButton.mark(style, thickness: t, in: CGRect(x: 0, y: 0, width: 37, height: 37))
                var moves = 0
                mark.path.applyWithBlock { if $0.pointee.type == .moveToPoint { moves += 1 } }
                XCTAssertEqual(moves, p.count)
            }
        }
        XCTAssertEqual(WidthSlotButton.pieces(.dashed, thickness: 1, length: L)?.count, 3)
        XCTAssertEqual(WidthSlotButton.pieces(.dotted, thickness: 1, length: L)?.count, 4)
        XCTAssertEqual(WidthSlotButton.pieces(.dotted, thickness: 4, length: L)?.count, 3)
        XCTAssertEqual(WidthSlotButton.pieces(.dotted, thickness: 6, length: L)?.count, 3, "thick dots: still 3, a little smaller")
        XCTAssertEqual(WidthSlotButton.pieces(.dashed, thickness: 6, length: L)?.count, 2)
        XCTAssertNil(WidthSlotButton.pieces(.solid, thickness: 2, length: L))
    }
    // MARK: - Pressing a page

    /// Only the picture opens (or chooses) a page: its box's margins, the gaps between pages, the
    /// number and the chevron do nothing.
    func testOnlyThePictureOpensAPage() throws {
        let url = try library.createBlank(title: "当たり判定", pages: 4)
        let note = try library.open(url)
        var opened: [Int] = []
        let list = PageListViewController(note: note, current: 0) { opened.append($0) }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 580, height: 660))
        window.rootViewController = list
        window.isHidden = false
        defer { window.isHidden = true }
        list.view.layoutIfNeeded()
        let grid = try XCTUnwrap(list.view.subviews.compactMap { $0 as? UICollectionView }.first)
        grid.setContentOffset(.zero, animated: false)
        grid.layoutIfNeeded()

        // Where the first two pages' boxes are (the list's layout), and the pictures in them
        // (A4 portrait fitted in 157 × 171, at the bottom, in the middle).
        let first = try XCTUnwrap(grid.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))).frame
        let second = try XCTUnwrap(grid.layoutAttributesForItem(at: IndexPath(item: 1, section: 0))).frame
        let box = PageGridCell.boxHeight(width: first.width)
        let size = PageGridCell.fit(CGSize(width: 595, height: 842), in: CGSize(width: first.width, height: box))
        XCTAssertLessThan(size.width, first.width - 20, "a portrait page leaves margins in its box")
        let picture = CGRect(x: first.minX + (first.width - size.width) / 2, y: first.minY + box - size.height,
                             width: size.width, height: size.height)

        let misses: [(String, CGPoint)] = [
            ("the box's left margin", CGPoint(x: first.minX + 3, y: picture.midY)),
            ("the box's right margin", CGPoint(x: first.maxX - 3, y: picture.midY)),
            ("the gap between pages", CGPoint(x: (first.maxX + second.minX) / 2, y: picture.midY)),
            ("the number", CGPoint(x: picture.minX + 3, y: first.minY + box + 14)),
            ("the chevron", CGPoint(x: picture.maxX - 7, y: first.minY + box + 17.5)),
            ("below the labels", CGPoint(x: picture.midX, y: first.minY + box + 60)),
        ]
        for (name, point) in misses {
            XCTAssertNil(list.pageIndex(at: point), name)
            list.tap(at: point)
            XCTAssertEqual(opened, [], "a tap on \(name) opens nothing")
        }

        // Choosing pages: the same, only the picture.
        list.setSelecting(true)
        grid.layoutIfNeeded()
        for (_, point) in misses { list.tap(at: point) }
        XCTAssertEqual(list.chosen, [], "taps outside the pictures choose nothing")
        list.tap(at: CGPoint(x: picture.midX, y: picture.midY))
        XCTAssertEqual(list.chosen, [note.toc.pages[0].id], "a tap on the picture chooses the page")
        list.tap(at: CGPoint(x: picture.midX, y: picture.midY))
        XCTAssertEqual(list.chosen, [])
        list.setSelecting(false)
        grid.layoutIfNeeded()

        // The picture, at its middle and just inside its corners.
        XCTAssertEqual(list.pageIndex(at: CGPoint(x: picture.minX + 2, y: picture.minY + 2)), 0)
        XCTAssertEqual(list.pageIndex(at: CGPoint(x: picture.maxX - 2, y: picture.maxY - 2)), 0)
        XCTAssertEqual(list.pageIndex(at: CGPoint(x: second.midX, y: picture.midY)), 1)
        list.tap(at: CGPoint(x: picture.midX, y: picture.midY))
        XCTAssertEqual(opened, [0], "a tap on the picture opens the page")
    }

    // MARK: Sweeping in selection mode

    func testASweepChoosesInPageOrderAndGoesBack() {
        let pages = (0..<10).map { _ in UUID() }
        var sweep = PageSweep(pages: pages, chosen: [pages[8]], from: 5)
        XCTAssertTrue(sweep.adds)
        XCTAssertTrue(sweep.move(to: 2))
        XCTAssertFalse(sweep.move(to: 2), "nothing new")
        XCTAssertEqual(sweep.chosen, [pages[8]] + pages[2...5])
        _ = sweep.move(to: 9)
        XCTAssertEqual(Set(sweep.chosen), Set(pages[5...9]), "the other way; chosen before stays, once")
        XCTAssertEqual(sweep.chosen.count, 5)
        _ = sweep.move(to: 5)
        XCTAssertEqual(sweep.chosen, [pages[8], pages[5]], "gone back: as before the sweep")
        // The list scrolls near its top and bottom, the faster the nearer.
        XCTAssertEqual(PageSweep.scrollSpeed(fingerY: 300, height: 600), 0)
        XCTAssertLessThan(PageSweep.scrollSpeed(fingerY: 5, height: 600), PageSweep.scrollSpeed(fingerY: 60, height: 600))
        XCTAssertGreaterThan(PageSweep.scrollSpeed(fingerY: 595, height: 600), PageSweep.scrollSpeed(fingerY: 540, height: 600))
    }

    func testSweepingOverTheList() throws {
        let note = try library.open(try library.createBlank(title: "なぞる", pages: 10))
        defer { library.close(note) }
        let list = PageListViewController(note: note, current: 0) { _ in }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 580, height: 660))
        window.rootViewController = list
        window.isHidden = false
        defer { window.isHidden = true }
        list.setSelecting(true)
        list.view.layoutIfNeeded()
        let grid = try XCTUnwrap(list.view.subviews.compactMap { $0 as? UICollectionView }.first)
        grid.setContentOffset(.zero, animated: false)
        grid.layoutIfNeeded()
        let ids = note.toc.pages.map(\.id)
        func box(_ i: Int) throws -> CGRect { try XCTUnwrap(grid.layoutAttributesForItem(at: IndexPath(item: i, section: 0))).frame }
        func middle(_ i: Int) throws -> CGPoint { let b = try box(i); return CGPoint(x: b.midX, y: b.midY) }
        func chosen() -> [Int] { list.chosen.compactMap { ids.firstIndex(of: $0) }.sorted() }

        for i in ids.indices { XCTAssertEqual(list.nearestPage(to: try middle(i)), i) }
        let first = try box(0), second = try box(1), last = try box(9)
        XCTAssertTrue([0, 1].contains(list.nearestPage(to: CGPoint(x: (first.maxX + second.minX) / 2, y: first.midY))), "the gap")
        XCTAssertEqual(list.nearestPage(to: CGPoint(x: last.maxX + 200, y: last.midY)), 9, "the last row's empty places")
        XCTAssertEqual(list.nearestPage(to: CGPoint(x: 5, y: last.maxY + 300)), 9)
        XCTAssertEqual(list.nearestPage(to: CGPoint(x: 5, y: -300)), 0)

        // Sideways, then down: the rows between too. Back up: let go again.
        XCTAssertTrue(list.beginSweep(at: try middle(1)))
        list.moveSweep(to: try middle(2))
        XCTAssertEqual(chosen(), [1, 2])
        list.moveSweep(to: try middle(7))
        XCTAssertEqual(chosen(), Array(1...7))
        for case let cell as PageGridCell in grid.visibleCells {
            XCTAssertEqual(cell.check.isChecked, cell.pageID.map(list.chosen.contains) ?? false)
        }
        list.moveSweep(to: try middle(4))
        XCTAssertEqual(chosen(), Array(1...4))
        list.endSweep()
        // From a chosen page: let go.
        list.beginSweep(at: try middle(3))
        list.moveSweep(to: try middle(5))
        list.endSweep()
        XCTAssertEqual(chosen(), [1, 2])
        // Another sweep adds to it; a tap goes on as before.
        list.beginSweep(at: try middle(8))
        list.moveSweep(to: try middle(6))
        list.endSweep()
        XCTAssertEqual(chosen(), [1, 2, 6, 7, 8])
        list.setSelecting(false)
        XCTAssertFalse(list.beginSweep(at: try middle(0)), "only in selection mode")
        XCTAssertTrue(list.chosen.isEmpty)
    }
}
