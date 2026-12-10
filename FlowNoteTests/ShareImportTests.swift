import UIKit
import XCTest
@testable import FlowNote

/// Files shared to FlowNote: the sheet 「FlowNoteに読み込む」, 「場所を選択」's tree and filter,
/// and reading the files into a folder or into a note. Every file here is made by the test.
final class ShareImportTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShareImportTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        defaults = UserDefaults(suiteName: "ShareImportTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func pdf(pages: Int, size: CGSize = CGSize(width: 400, height: 600)) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            for _ in 0..<pages { context.beginPage() }
        }
    }

    private func png(_ size: CGSize) -> Data {
        UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.pngData()!
    }

    /// Files as another app would hand them over (outside the library).
    private func outside(_ files: [(String, Data)]) throws -> [URL] {
        let folder = root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try files.map { name, data in
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
    }

    // MARK: 場所を選択

    private func tree() throws -> (folders: [NoteLibrary.Folder], notes: [NoteLibrary.Entry]) {
        let scan = NoteLibrary.scan(root: root, open: [:], thumbnails: false)
        return (scan.folders, scan.entries)
    }

    func testThePlaceTreeOpensLevelByLevel() throws {
        try library.createFolder(named: "化学")
        try library.createFolder(named: "有機", in: "化学")
        try library.createFolder(named: "物理")
        try library.createBlank(title: "講義", pages: 1)
        try library.createBlank(title: "演習", pages: 1, in: "化学")
        NoteDocument.saveQueue.sync {}
        let (folders, notes) = try tree()
        var options = PlaceOptions()
        func titles(_ expanded: Set<String>, zip: Bool = false) -> [String] {
            PlaceTree.rows(folders: folders, notes: notes, favoriteFolders: ["物理"], favoriteNotes: Set(notes.compactMap(\.id)),
                           expanded: expanded, options: options, zip: zip)
                .map { String(repeating: "-", count: $0.depth) + $0.title }
        }
        XCTAssertEqual(titles([]), ["Documents", "よく使う項目"], "both closed at first")
        XCTAssertEqual(titles([PlaceTree.documentsKey]), ["Documents", "-化学", "-物理", "-講義", "よく使う項目"])
        XCTAssertEqual(titles([PlaceTree.documentsKey, PlaceTree.documentsKey + "化学"]),
                       ["Documents", "-化学", "--有機", "--演習", "-物理", "-講義", "よく使う項目"])
        // よく使う項目: the starred folder and notes, opened on their own.
        XCTAssertEqual(titles([PlaceTree.favoritesKey]), ["Documents", "よく使う項目", "-物理", "-演習", "-講義"])

        let rows = PlaceTree.rows(folders: folders, notes: notes, favoriteFolders: [], favoriteNotes: [],
                                  expanded: [PlaceTree.documentsKey], options: options, zip: true)
        XCTAssertFalse(rows.first { $0.title == "講義" }!.selectable, "a zip goes into a folder only")
        XCTAssertTrue(rows.first { $0.title == "化学" }!.selectable)
        XCTAssertTrue(rows.first { $0.title == "化学" }!.expandable)
        XCTAssertFalse(rows.first { $0.title == "物理" }!.expandable, "nothing in it")
        let favorites = PlaceTree.rows(folders: folders, notes: notes, favoriteFolders: [], favoriteNotes: [],
                                       expanded: [], options: options, zip: false)[1]
        XCTAssertFalse(favorites.selectable, "よく使う項目 itself is not a place")

        options.show = .folders
        XCTAssertEqual(titles([PlaceTree.documentsKey, PlaceTree.documentsKey + "化学"]),
                       ["Documents", "-化学", "--有機", "-物理", "よく使う項目"])
        options.show = .all
        options.choose(.name)
        XCTAssertFalse(options.ascending, "the same sort again turns it round")
        XCTAssertEqual(titles([PlaceTree.documentsKey]), ["Documents", "-物理", "-化学", "-講義", "よく使う項目"])
        options.choose(.date)
        XCTAssertFalse(options.ascending, "the date starts with the newest")
    }

    func testThePlaceFilterIsKeptForTheScreen() {
        var options = PlaceOptions()
        options.show = .folders
        options.choose(.kind)
        options.save(defaults)
        XCTAssertEqual(PlaceOptions.load(defaults), options)
        XCTAssertEqual(PlaceOptions.load(UserDefaults(suiteName: "ShareImportTests-empty-\(UUID().uuidString)")!), PlaceOptions())
    }

    func testTheDestinationShowsItsNameAndWhereItIs() throws {
        try library.createFolder(named: "化学")
        try library.createFolder(named: "有機", in: "化学")
        XCTAssertTrue(ShareDestination.folder("").names(in: library) == ("Documents", nil))
        XCTAssertTrue(ShareDestination.folder("化学").names(in: library) == ("化学", "Documents"))
        XCTAssertTrue(ShareDestination.folder("化学/有機").names(in: library) == ("有機", "化学"))
        let note = try library.createBlank(title: "講義", pages: 1, in: "化学")
        XCTAssertEqual(ShareDestination.note(note).names(in: library).parent, "化学")
    }

    // MARK: The files

    func testSharedFilesAreCopiedAndRenamed() throws {
        let urls = try outside([("配布.pdf", pdf(pages: 2)), ("写真.png", png(CGSize(width: 40, height: 30))),
                                ("メモ.txt", Data("x".utf8))])
        let (files, skipped) = try SharedFiles.receive(urls, into: root.deletingLastPathComponent())
        defer { files.discard() }
        XCTAssertEqual(files.files.map(\.name), ["配布", "写真"])
        XCTAssertEqual(skipped, ["メモ.txt"])
        XCTAssertTrue(files.canGoIntoNote)
        XCTAssertFalse(files.hasZip)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[0].path), "the original is only read")
        files.rename(0, to: "第1回 資料")
        XCTAssertEqual(files.files[0].url.lastPathComponent, "第1回 資料.pdf")
        files.rename(1, to: "  ")
        XCTAssertEqual(files.files[1].name, "写真", "an empty name keeps the old one")
        let zipped = try SharedFiles.receive(try outside([("書類.zip", Data([0x50, 0x4B, 5, 6]))]), into: root.deletingLastPathComponent())
        defer { zipped.files.discard() }
        XCTAssertTrue(zipped.files.hasZip)
        XCTAssertFalse(zipped.files.canGoIntoNote)
    }

    func testPicturesSharedTogetherBecomeOneNoteBesideTheOthers() throws {
        let urls = try outside([("写真1.png", png(CGSize(width: 40, height: 30))), ("配布.pdf", pdf(pages: 2)),
                                ("写真2.png", png(CGSize(width: 30, height: 60)))])
        let batch = FileImportBatch(library: library)
        let finished = expectation(description: "finished")
        var outcome: FileImportBatch.Outcome?
        batch.finished = { outcome = $0; finished.fulfill() }
        batch.run(urls, into: "")
        wait(for: [finished], timeout: 30)
        XCTAssertEqual(outcome?.total, 2, "the pictures are one")
        XCTAssertEqual(outcome?.imported, 2)
        XCTAssertEqual(outcome?.notes.map(\.lastPathComponent), ["写真1.flownote", "配布.flownote"])
        let pictures = try NoteFileStore.readTOC(at: try XCTUnwrap(outcome?.notes.first))
        XCTAssertEqual(pictures.pages.count, 2)
        XCTAssertGreaterThan(pictures.pages[1].height / pictures.pages[1].width, pictures.pages[0].height / pictures.pages[0].width)
    }

    func testFilesGoIntoANoteAfterItsPagesInTheirOrder() throws {
        let url = try library.createBlank(title: "ノート", pages: 2)
        let note = try library.open(url)
        defer { library.close(note) }
        let urls = try outside([("a.pdf", pdf(pages: 3)), ("b.png", png(CGSize(width: 40, height: 30))),
                                ("c.png", png(CGSize(width: 40, height: 30))), ("d.zip", Data([1, 2]))])
        let done = expectation(description: "added")
        var result: (failures: [String], added: Int)?
        PageImport.add(urls, to: note, at: note.pageCount) { result = ($0, $1); done.fulfill() }
        wait(for: [done], timeout: 30)
        XCTAssertEqual(result?.added, 5, "3 pages of the PDF, then the 2 pictures")
        XCTAssertEqual(note.pageCount, 7)
        XCTAssertEqual(result?.failures.count, 1, "the zip cannot go into a note")
        XCTAssertEqual(PageImport.groups(urls).map(\.count), [1, 2, 1])
    }

    // MARK: The sheet

    func testEveryRowOfTheTreeHasItsOwnKey() throws {
        // Notes of the same name in two folders, and the same folder under よく使う項目.
        try library.createFolder(named: "化学")
        try library.createFolder(named: "物理")
        try library.createBlank(title: "演習", pages: 1, in: "化学")
        try library.createBlank(title: "演習", pages: 1, in: "物理")
        try library.createBlank(title: "演習", pages: 1)
        NoteDocument.saveQueue.sync {}
        let (folders, notes) = try tree()
        let all: Set<String> = [PlaceTree.documentsKey, PlaceTree.documentsKey + "化学", PlaceTree.documentsKey + "物理",
                                PlaceTree.favoritesKey, PlaceTree.favoritesKey + "化学"]
        let rows = PlaceTree.rows(folders: folders, notes: notes, favoriteFolders: ["化学"], favoriteNotes: Set(notes.compactMap(\.id)),
                                  expanded: all, options: PlaceOptions(), zip: false)
        XCTAssertEqual(rows.filter { $0.title == "演習" }.count, 7, "3 under Documents, 1 in the starred 化学, 3 starred")
        XCTAssertEqual(Set(rows.map(\.key)).count, rows.count, "rows come and go by their key")
    }

    func testTheChevronTurnsDownWhenOpenAndKeepsItsSize() {
        let closed = PlaceRow(kind: .folder("化学"), title: "化学", depth: 1, expandable: true, expanded: false, selectable: true, key: "D:化学")
        let open = PlaceRow(kind: .folder("化学"), title: "化学", depth: 1, expandable: true, expanded: true, selectable: true, key: "D:化学")
        let cell = PlaceCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 548, height: 44)
        cell.show(closed, icon: nil, chosen: false, last: false)
        let closedPicture = cell.chevronPicture
        XCTAssertEqual(cell.chevronAngle, 0, accuracy: 0.001)
        cell.show(open, icon: nil, chosen: false, last: false)
        XCTAssertEqual(cell.chevronAngle, .pi / 2, accuracy: 0.001, "the same > turned a quarter round")
        XCTAssertEqual(cell.chevronPicture?.size, closedPicture?.size, "one picture, one size")
    }

    func testOpeningARowMovesOnlyItsRowsAndTurnsItsChevron() {
        let picker = PlacePickerViewController(zip: false, chosen: .folder("")) { _ in }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 580, height: 640))
        window.rootViewController = picker
        window.makeKeyAndVisible()
        picker.view.layoutIfNeeded()
        let closedCount = picker.rows.count
        picker.toggle(picker.rows[0])
        XCTAssertEqual(picker.table.numberOfRows(inSection: 0), picker.rows.count)
        XCTAssertGreaterThanOrEqual(picker.rows.count, closedCount)
        picker.table.layoutIfNeeded()
        let documents = picker.table.cellForRow(at: IndexPath(row: 0, section: 0)) as? PlaceCell
        XCTAssertEqual(documents?.chevronAngle ?? 0, .pi / 2, accuracy: 0.001)
        // Closing it scrolled to the end, with layout pending (CI crashed here once).
        picker.table.setContentOffset(CGPoint(x: 0, y: max(picker.table.contentSize.height - picker.table.bounds.height, 0)), animated: false)
        picker.table.setNeedsLayout()
        picker.toggle(picker.rows[0])
        XCTAssertEqual(picker.rows.count, closedCount)
        XCTAssertEqual(picker.table.numberOfRows(inSection: 0), closedCount)
        window.isHidden = true
    }

    func testTheShareSheetIsAPanelInTheMiddle() throws {
        let urls = try outside([("配布.pdf", pdf(pages: 1))])
        let files = try SharedFiles.receive(urls, into: root.deletingLastPathComponent()).files
        defer { files.discard() }
        let stack = ShareImportViewController(files: files, editor: nil) { _, _ in }.inSheet()
        XCTAssertEqual(stack.modalPresentationStyle, .custom)
        XCTAssertTrue(stack.transitioningDelegate === PagePanelTransition.shared, "as the page list and the export screen")
        XCTAssertEqual((stack as? SizedPanel)?.panelSize, ShareImportViewController.sheet)
        XCTAssertTrue(stack.isModalInPresentation, "a tap beside it does not drop the files")
    }

    func testTheSheetOnTheHomeScreenHasNoSwitch() throws {
        let urls = try outside([("配布.pdf", pdf(pages: 1))])
        let files = try SharedFiles.receive(urls, into: root.deletingLastPathComponent()).files
        defer { files.discard() }
        let sheet = ShareImportViewController(files: files, editor: nil) { _, _ in }
        sheet.loadViewIfNeeded()
        XCTAssertFalse(sheet.showsSwitch)
        XCTAssertTrue(sheet.modeSwitch.isHidden)
        XCTAssertEqual(sheet.mode, .newDocument)
        XCTAssertEqual(sheet.readButton.accessibilityLabel, "「\(sheet.destination.names().name)」に読み込む")
    }

    // MARK: Where the files go first

    /// A home screen in a window of its own with `path` open (each folder pushed in turn, as
    /// tapping it does).
    private func home(opening path: String, on page: HomePage = .documents) -> (home: LibraryViewController, window: UIWindow) {
        let home = LibraryViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = home
        window.isHidden = false
        home.loadViewIfNeeded()
        home.select(page)
        var opened = ""
        for name in path.split(separator: "/") {
            opened = opened.isEmpty ? String(name) : opened + "/" + name
            home.stack(of: page)?.pushViewController(DocumentListViewController(page: page, library: home, folder: opened), animated: false)
        }
        return (home, window)
    }

    func testTheFolderOpenOnTheHomeScreenIsWhereFilesGoFirst() {
        XCTAssertEqual(home(opening: "").home.openFolder, "", "書類 itself: Documents")
        XCTAssertEqual(home(opening: "化学").home.openFolder, "化学")
        let deep = home(opening: "化学/化学熱力学/第1回")
        XCTAssertEqual(deep.home.openFolder, "化学/化学熱力学/第1回", "three folders down")
        deep.home.stack(of: .documents)?.pushViewController(SettingsViewController(style: .insetGrouped), animated: false)
        XCTAssertEqual(deep.home.openFolder, "化学/化学熱力学/第1回", "settings over the folder")
        deep.home.stack(of: .documents)?.popToRootViewController(animated: false)
        XCTAssertEqual(deep.home.openFolder, "", "back on 書類")
        XCTAssertEqual(home(opening: "", on: .favorites).home.openFolder, "", "よく使う項目 itself: Documents")
        XCTAssertEqual(home(opening: "物理", on: .favorites).home.openFolder, "物理", "a folder opened from よく使う項目")
        let switched = home(opening: "化学")
        switched.home.select(.favorites)
        XCTAssertEqual(switched.home.openFolder, "", "the page shown counts, not the other page's folder")
    }

    func testEachWindowStartsAtTheFolderItHasOpen() throws {
        let urls = try outside([("配布.pdf", pdf(pages: 1))])
        let files = try SharedFiles.receive(urls, into: root.deletingLastPathComponent()).files
        defer { files.discard() }
        let first = home(opening: "化学/化学熱力学"), second = home(opening: "物理/力学/第2回")
        for (window, folder, name) in [(first, "化学/化学熱力学", "化学熱力学"), (second, "物理/力学/第2回", "第2回")] {
            let sheet = ShareImportViewController(files: files, editor: nil, destination: .folder(window.home.openFolder)) { _, _ in }
            sheet.loadViewIfNeeded()
            sheet.update()
            XCTAssertEqual(sheet.destination, .folder(folder))
            XCTAssertEqual(sheet.readButton.accessibilityLabel, "「\(name)」に読み込む")
        }
        let plain = ShareImportViewController(files: files, editor: nil) { _, _ in }
        XCTAssertEqual(plain.destination, .folder(""), "nothing given: Documents (nothing remembered from before)")
    }

    func testThePlaceFieldsArrowsSitBesideTheValueInsideTheField() throws {
        let urls = try outside([("配布.pdf", pdf(pages: 1))])
        let files = try SharedFiles.receive(urls, into: root.deletingLastPathComponent()).files
        defer { files.discard() }
        let sheet = ShareImportViewController(files: files, editor: nil) { _, _ in }
        sheet.view.frame = CGRect(origin: .zero, size: ShareImportViewController.sheet)
        for place in ShareImportViewController.Place.allCases {
            sheet.choose(place)
            sheet.view.layoutIfNeeded()
            let (card, value, arrows) = sheet.placeParts
            XCTAssertEqual(value.text, place.title)
            let size = try XCTUnwrap(arrows.image).size
            // The picture as shown (centred in its frame), in the field.
            let shown = CGRect(x: arrows.frame.midX - size.width / 2, y: arrows.frame.midY - size.height / 2,
                               width: size.width, height: size.height)
            XCTAssertTrue(card.bounds.contains(shown), "\(place.title): ⌃⌄ inside the field (\(shown) in \(card.bounds))")
            XCTAssertLessThanOrEqual(size.width, arrows.frame.width + 0.01)
            XCTAssertEqual(arrows.frame.midY, value.frame.midY, accuracy: 0.01, "\(place.title): level with the value")
            XCTAssertEqual(arrows.frame.midY, card.bounds.midY, accuracy: 0.01)
            // As measured on Goodnotes (05): the value ends at x 535, ⌃⌄ centred on x 546 (the field starts at 16).
            XCTAssertEqual(card.frame.minX + value.frame.maxX, 535, accuracy: 0.01)
            XCTAssertEqual(card.frame.minX + arrows.frame.midX, 546, accuracy: 0.01)
            let needed = value.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 54)).width
            XCTAssertLessThanOrEqual(needed, value.frame.width, "\(place.title): the value fits (no ⌃⌄ pushed)")
        }
    }
}
