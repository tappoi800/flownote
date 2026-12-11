import UIKit
import XCTest
@testable import FlowNote

/// The home search, the move screen's rules, copying and shortcuts. Every note and folder here
/// is made by the test itself (PDFs drawn by the test).
final class HomeSearchMoveTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("HomeSearchMoveTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        NoteDocument.saveQueue.sync {}
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func scan() -> (entries: [NoteLibrary.Entry], folders: [NoteLibrary.Folder], shortcuts: [NoteLibrary.Entry]) {
        NoteLibrary.scanAll(root: root, open: [:], thumbnails: false)
    }

    private func id(_ url: URL) throws -> UUID { try NoteFileStore.readTOC(at: url).id }

    // MARK: - Shortcuts

    func testAShortcutIsTheSameNoteInASecondFolderAndFollowsItsTrash() throws {
        try library.createFolder(named: "化学")
        try library.createFolder(named: "物理")
        let note = try library.createBlank(title: "講義", pages: 2, in: "化学")
        let link = try library.makeShortcut(to: id(note), in: "物理")

        var listed = scan()
        XCTAssertEqual(listed.entries.map(\.title), ["講義"], "the note itself is listed once")
        XCTAssertEqual(listed.shortcuts.count, 1)
        XCTAssertEqual(listed.shortcuts[0].folder, "物理")
        XCTAssertEqual(NoteLibrary.key(listed.shortcuts[0].url), NoteLibrary.key(note), "opening it opens the note")
        XCTAssertEqual(listed.shortcuts[0].id, try id(note))
        XCTAssertEqual(listed.shortcuts[0].link.map(NoteLibrary.key), NoteLibrary.key(link))

        // Renaming one renames both (the shortcut has no name of its own).
        let renamed = try library.rename(note, to: "講義第1回")
        XCTAssertEqual(scan().shortcuts.first?.title, "講義第1回")

        // The note in the trash: the shortcut is not listed; restored: back.
        try library.delete(renamed)
        listed = scan()
        XCTAssertTrue(listed.shortcuts.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path), "the shortcut waits for the note")
        let trashed = try XCTUnwrap(library.trashed().first)
        try library.restore(trashed)
        XCTAssertEqual(scan().shortcuts.map(\.folder), ["物理"])

        // Deleted for good: the shortcut goes too.
        try library.delete(scan().entries[0].url)
        try library.deleteForever(XCTUnwrap(library.trashed().first))
        XCTAssertFalse(FileManager.default.fileExists(atPath: link.path))
    }

    func testAShortcutMovedOrTrashedIsOnlyThatPlacement() throws {
        try library.createFolder(named: "A")
        try library.createFolder(named: "B")
        let note = try library.createBlank(title: "ノート", pages: 1)
        let link = try library.makeShortcut(to: id(note), in: "A")
        let moved = try library.moveShortcut(link, into: "B")
        XCTAssertEqual(scan().shortcuts.map(\.folder), ["B"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path), "the note stays where it is")
        try library.removeShortcut(moved)
        XCTAssertTrue(scan().shortcuts.isEmpty)
        XCTAssertEqual(scan().entries.map(\.title), ["ノート"])
        XCTAssertTrue(library.trashed().isEmpty, "only the shortcut went, not into the trash")
    }

    /// A library from before shortcuts (and a build without them reading one that has them):
    /// notes and folders are read as before; a shortcut file is never taken for a folder.
    func testShortcutFilesLeaveNotesAndFoldersAsTheyWere() throws {
        try library.createFolder(named: "化学")
        let a = try library.createBlank(title: "A", pages: 1, in: "化学")
        try library.createBlank(title: "B", pages: 1)
        let before = NoteLibrary.scan(root: root, open: [:], thumbnails: false)
        try library.makeShortcut(to: id(a), in: "")
        let after = NoteLibrary.scan(root: root, open: [:], thumbnails: false)
        XCTAssertEqual(after.entries.map(\.url), before.entries.map(\.url))
        XCTAssertEqual(after.entries.map(\.folder), before.entries.map(\.folder))
        XCTAssertEqual(after.folders, before.folders)
        XCTAssertEqual(try NoteFileStore.readTOC(at: a).title, "A", "the note itself is not written")
    }

    // MARK: - Copying

    func testACopiedFolderHasEveryNoteAsANoteOfItsOwn() throws {
        try library.createFolder(named: "化学")
        try library.createFolder(named: "有機", in: "化学")
        try library.createFolder(named: "保管")
        let a = try library.createBlank(title: "A", pages: 1, in: "化学")
        let b = try library.createBlank(title: "B", pages: 1, in: "化学/有機")
        let copy = try library.copyFolder(library.directory("化学"), into: "保管")
        XCTAssertEqual(library.folderPath(of: copy), "保管/化学")
        let listed = scan()
        let copied = listed.entries.filter { $0.folder.hasPrefix("保管/") }
        XCTAssertEqual(Set(copied.map(\.title)), ["A", "B"])
        XCTAssertTrue(Set(copied.compactMap(\.id)).isDisjoint(with: [try id(a), try id(b)]), "new ids")
        XCTAssertEqual(listed.entries.filter { $0.folder.hasPrefix("化学") }.count, 2, "the original stays")
        XCTAssertThrowsError(try library.copyFolder(library.directory("化学"), into: "化学/有機"))
    }

    // MARK: - The move screen's rules

    func testWhatTheMoveScreenLetsBeChosen() throws {
        try library.createFolder(named: "化学")
        try library.createFolder(named: "有機", in: "化学")
        try library.createFolder(named: "物理")
        let note = try library.createBlank(title: "N", pages: 1)
        let other = try library.createBlank(title: "M", pages: 1)
        let listed = scan()
        let chemistry = try XCTUnwrap(listed.folders.first { $0.path == "化学" })
        let entry = try XCTUnwrap(listed.entries.first { $0.title == "N" })

        let folderMove = MoveScreen.allows(.items([.folder(chemistry)]))
        XCTAssertFalse(folderMove(.folder("化学")))
        XCTAssertFalse(folderMove(.folder("化学/有機")), "not into a folder inside it")
        XCTAssertTrue(folderMove(.folder("物理")))
        XCTAssertTrue(folderMove(.documents))
        XCTAssertFalse(folderMove(.note(other)), "with a folder, no note")

        let noteMove = MoveScreen.allows(.items([.note(entry)]))
        XCTAssertFalse(noteMove(.note(note)), "not into itself")
        XCTAssertTrue(noteMove(.note(other)))
        XCTAssertTrue(MoveSubject.items([.note(entry)]).canSync)
        XCTAssertFalse(MoveSubject.items([.note(entry), .folder(chemistry)]).canSync)
    }

    // MARK: - Pages

    func testPagesGoAfterTheLastPageOfAnotherNoteOrIntoANewNoteOfTheSameName() throws {
        try library.createFolder(named: "保管")
        let source = try library.createBlank(title: "第1回", pages: 4)
        let target = try library.createBlank(title: "まとめ", pages: 2)
        let document = try library.open(source)
        let moved = Array(document.toc.pages[1...2].map(\.id))

        let intoNote = expectation(description: "into a note")
        PageTransfer.send([1, 2], of: document, to: .note(target), copy: false, library: library) { result in
            if case .failure(let error) = result { XCTFail("into a note: \(error)") }
            intoNote.fulfill()
        }
        wait(for: [intoNote], timeout: 20)
        NoteDocument.saveQueue.sync {}
        let toc = try NoteFileStore.readTOC(at: target)
        XCTAssertEqual(toc.pages.count, 4, "after its last page")
        XCTAssertEqual(document.pageCount, 2, "they left the source")
        XCTAssertTrue(document.toc.pages.allSatisfy { !moved.contains($0.id) })

        let intoFolder = expectation(description: "into a folder")
        var made: URL?
        PageTransfer.send([0], of: document, to: .folder("保管"), copy: true, library: library) { result in
            made = try? result.get()
            intoFolder.fulfill()
        }
        wait(for: [intoFolder], timeout: 20)
        NoteDocument.saveQueue.sync {}
        let url = try XCTUnwrap(made)
        XCTAssertEqual(url.deletingPathExtension().lastPathComponent, "第1回", "the source's name")
        XCTAssertEqual(library.folderPath(of: url.deletingLastPathComponent()), "保管")
        XCTAssertEqual(try NoteFileStore.readTOC(at: url).pages.count, 1, "only the page (no blank page)")
        XCTAssertEqual(document.pageCount, 2, "copied: the source keeps it")
        library.close(document)
    }

    // MARK: - Search

    private func waitForText(_ text: LibraryText, _ entries: [NoteLibrary.Entry]) {
        let done = expectation(description: "text")
        text.update(entries) { done.fulfill() }
        wait(for: [done], timeout: 60)
    }

    func testResultsAreNamesFirstThenTextAndAShortcutIsOneResult() throws {
        let pdf = SearchTests.textPDF([(CGSize(width: 595, height: 842), ["電磁波の偏波について"]),
                                       (CGSize(width: 595, height: 842), ["円偏波と直線偏波"])])
        try library.createFolder(named: "偏波の資料")
        try library.createFolder(named: "講義")
        let byText = try library.create(title: "電磁気学", pdf: pdf, in: "講義")
        try library.createBlank(title: "偏波メモ", pages: 1)
        try library.createBlank(title: "関係ない", pages: 1)
        try library.makeShortcut(to: id(byText), in: "偏波の資料")
        let listed = scan()
        let text = LibraryText(folder: root.deletingLastPathComponent().appendingPathComponent("LibraryText-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: text.folder) }
        waitForText(text, listed.entries)

        let found = LibrarySearch.search("偏波", scope: .init(folder: nil), entries: listed.entries, shortcuts: listed.shortcuts,
                                         folders: listed.folders, text: text)
        XCTAssertEqual(found.map(\.item.title), ["偏波の資料", "偏波メモ", "電磁気学"])
        XCTAssertEqual(found.map(\.byName), [true, true, false])
        XCTAssertFalse(found[2].item.isShortcut, "the note itself, not its shortcut")
        XCTAssertEqual(LibrarySearch.search("ＥＮＰＡ", scope: .init(folder: nil), entries: listed.entries,
                                            shortcuts: listed.shortcuts, folders: listed.folders, text: text).count, 0)

        // Only the folder: the shortcut inside it stands for the note.
        let inFolder = LibrarySearch.search("円偏波", scope: .init(folder: "偏波の資料"), entries: listed.entries,
                                            shortcuts: listed.shortcuts, folders: listed.folders, text: text)
        XCTAssertEqual(inFolder.map(\.item.title), ["電磁気学"])
        XCTAssertTrue(inFolder[0].item.isShortcut)

        // A page's text never runs into the next page's.
        XCTAssertTrue(LibrarySearch.search("ついて円偏波", scope: .init(folder: nil), entries: listed.entries,
                                           shortcuts: listed.shortcuts, folders: listed.folders, text: text).isEmpty)
    }

    func testTheTrashIsNotSearched() throws {
        let url = try library.createBlank(title: "捨てたノート", pages: 1)
        try library.delete(url)
        let listed = scan()
        let text = LibraryText(folder: root.deletingLastPathComponent().appendingPathComponent("LibraryText-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: text.folder) }
        XCTAssertTrue(LibrarySearch.search("捨てた", scope: .init(folder: nil), entries: listed.entries, shortcuts: listed.shortcuts,
                                           folders: listed.folders, text: text).isEmpty)
    }

    func testHistoryIsNewestFirstWithEachWordOnce() {
        let defaults = UserDefaults(suiteName: "HomeSearchMoveTests-\(UUID().uuidString)")!
        let history = HomeSearchHistory(defaults: defaults)
        history.add("円偏波")
        history.add("電磁波")
        history.add("円偏波")
        history.add("  ")
        XCTAssertEqual(history.words, ["円偏波", "電磁波"])
        history.clear()
        XCTAssertEqual(history.words, [])
    }

    func testChipRowsSpreadToBothEdgesButTheLast() {
        let frames = HomeSearchRecentView.layout([67.5, 54.5, 115.5, 51.5, 147, 195, 99.5, 115.5, 115.5, 67.5], width: 576)
        XCTAssertEqual(frames.count, 10)
        // Rows 54 apart; each full row from 16 to 550.
        XCTAssertEqual(Set(frames.map(\.minY)), [0, 54, 108])
        for y in [CGFloat(0), 54] {
            let row = frames.filter { $0.minY == y }
            XCTAssertEqual(row.first?.minX, 16)
            XCTAssertEqual(row.last?.maxX ?? 0, 550, accuracy: 0.01)
        }
        let last = frames.filter { $0.minY == 108 }
        XCTAssertEqual(last[1].minX - last[0].maxX, 20, accuracy: 0.01, "the last row as it is")
    }
}
