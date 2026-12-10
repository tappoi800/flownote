import UIKit
import XCTest
@testable import FlowNote

/// Folders in the library, and the library from before folders existed carried over as it is.
/// Every note here is made by the test itself.
final class FolderTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func strokes(_ seed: Int) -> [PageStroke] {
        let base = Float(seed) * 3.1
        let blue = Float(seed % 5) / 5
        return (0..<12).map { (i: Int) -> PageStroke in
            let row = Float(i)
            var points: [Float] = []
            for k in 0..<20 {
                let step = Float(k)
                let x: Float = base + row * 7.7 + step * 1.37
                let y: Float = step * 2.9 + row
                points.append(x)
                points.append(y)
            }
            return PageStroke(p: points, w: 1.5, c: [0.1, 0.2, blue])
        }
    }

    /// A note with ink on its first page, written and closed.
    @discardableResult
    private func note(_ title: String, in folder: String = "", seed: Int = 1, library: NoteLibrary? = nil) throws -> URL {
        let library = library ?? self.library!
        let url = try library.createBlank(title: title, pages: 2, in: folder)
        let document = try library.open(url)
        document.apply([0: strokes(seed)], origin: nil)
        try document.saveNow()
        library.close(document)
        NoteDocument.saveQueue.sync {}
        return url
    }

    private func names(_ directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    // MARK: - The library from before folders

    /// A library as the builds before folders left it (notes directly in the folder, a note in
    /// "Recently Deleted" without where it was, other files beside the notes) is read by this
    /// build as it is: every note at the top, opening with its ink, nothing on storage changed.
    func testLibraryFromBeforeFoldersIsCarriedOverUntouched() throws {
        // Made with the library of the build before folders (the notes' format did not change).
        let old = NoteLibrary(root: root)
        let urls = try ["講義", "ガイダンス", "ノート 2"].enumerated().map { i, title in try note(title, seed: i + 1, library: old) }
        let deletedSource = try note("消したノート", seed: 9, library: old)
        let trashFolder = old.trash.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: deletedSource, to: trashFolder.appendingPathComponent(deletedSource.lastPathComponent))
        try JSONSerialization.data(withJSONObject: ["deleted": Date().timeIntervalSince1970])
            .write(to: trashFolder.appendingPathComponent("info.json"))
        // What else iOS and the app keep in Documents.
        try Data("x".utf8).write(to: root.appendingPathComponent("bubble-views.txt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        let before = try urls.map { try CloudMigration.manifest(of: $0) }
        let namesBefore = names(root)

        // This build starts on it.
        let library = NoteLibrary(root: root, trash: old.trash)
        let (entries, folders) = NoteLibrary.scan(root: root, open: [:], thumbnails: false)
        XCTAssertEqual(Set(entries.map(\.title)), ["講義", "ガイダンス", "ノート 2"])
        XCTAssertTrue(entries.allSatisfy { $0.folder.isEmpty }, "every note is at the top")
        XCTAssertEqual(folders, [], "Inbox and hidden directories are not folders")
        for (i, url) in urls.enumerated() {
            let document = try library.open(url)
            XCTAssertEqual(document.ink(0), strokes(i + 1), "\(url.lastPathComponent) opens with its ink")
            XCTAssertEqual(document.toc.pages.count, 2)
            library.close(document)
        }
        NoteDocument.saveQueue.sync {}
        XCTAssertEqual(try urls.map { try CloudMigration.manifest(of: $0) }, before, "nothing in the notes is rewritten")
        XCTAssertEqual(names(root), namesBefore, "nothing in the library is moved or deleted")

        // The note deleted before goes back to the top.
        let trashed = library.trashed()
        XCTAssertEqual(trashed.count, 1)
        XCTAssertNil(trashed[0].parent)
        XCTAssertFalse(trashed[0].isFolder)
        let restored = try library.restore(trashed[0])
        XCTAssertEqual(NoteLibrary.key(restored.deletingLastPathComponent()), NoteLibrary.key(root))
        XCTAssertEqual(try library.open(restored).ink(0), strokes(9))
    }

    /// The top keeps the view settings the documents page had before folders.
    func testTopKeepsTheDocumentsPageViewSettings() throws {
        let defaults = UserDefaults(suiteName: "FolderTests-\(UUID().uuidString)")!
        var options = HomeViewOptions()
        options.layout = .grid
        options.sort = .modified
        options.ascending = false
        defaults.set(["layout": "grid", "sort": "modified", "ascending": "no", "filter": "all"], forKey: "FlowNoteHome.documents")
        XCTAssertEqual(HomeViewOptions.load(.documents, folder: "", from: defaults), options)
        // A folder opened for the first time: a list.
        XCTAssertEqual(HomeViewOptions.load(.documents, folder: "化学", from: defaults).layout, .list)
        var chemistry = HomeViewOptions()
        chemistry.sort = .created
        chemistry.save(.documents, folder: "化学", to: defaults)
        XCTAssertEqual(HomeViewOptions.load(.documents, folder: "化学", from: defaults), chemistry)
        XCTAssertEqual(HomeViewOptions.load(.documents, folder: "", from: defaults), options, "each folder has its own")
        HomeViewOptions.moveFolder(from: "化学", to: "理科/化学", in: defaults)
        XCTAssertEqual(HomeViewOptions.load(.documents, folder: "理科/化学", from: defaults), chemistry)
    }

    // MARK: - Folders

    func testFoldersNestAndNamesNeverClash() throws {
        try library.createFolder(named: "化学")
        XCTAssertEqual(try library.createFolder(named: "化学").lastPathComponent, "化学 2")
        try library.createFolder(named: "有機", in: "化学")
        try library.createFolder(named: "空", in: "化学/有機")
        let inner = try note("1.合成", in: "化学/有機")
        XCTAssertEqual(NoteLibrary.key(inner.deletingLastPathComponent()), NoteLibrary.key(root.appendingPathComponent("化学/有機")))
        // Notes and folders are kept apart: a note 「化学」 beside the folders 「化学」.
        XCTAssertEqual(try note("化学").lastPathComponent, "化学.flownote")
        XCTAssertEqual(try library.createFolder(named: "  ").lastPathComponent, "フォルダ")
        XCTAssertEqual(try library.createFolder(named: ".x.flownote").lastPathComponent, "x")

        let (entries, folders) = NoteLibrary.scan(root: root, open: [:], thumbnails: false)
        XCTAssertEqual(Set(folders.map(\.path)), ["化学", "化学 2", "化学/有機", "化学/有機/空", "フォルダ", "x"])
        XCTAssertEqual(folders.first { $0.path == "化学/有機/空" }?.parent, "化学/有機")
        XCTAssertEqual(entries.first { $0.title == "1.合成" }?.folder, "化学/有機")
        XCTAssertEqual(entries.first { $0.title == "化学" }?.folder, "")
        // Copies stay beside the note.
        let copy = try library.duplicate(inner)
        XCTAssertEqual(copy.lastPathComponent, "1.合成 2.flownote")
        XCTAssertEqual(NoteLibrary.key(copy.deletingLastPathComponent()), NoteLibrary.key(inner.deletingLastPathComponent()))
        XCTAssertThrowsError(try library.createBlank(title: "x", in: "ない"))
    }

    /// A number follows a name only when a note meets a note (or a folder a folder) of that name:
    /// made, renamed, copied, read in, moved (dragged), put back from the trash, or brought in
    /// from a zip.
    func testFoldersAndNotesKeepTheirNamesApart() throws {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 100, height: 140)).pdfData { $0.beginPage() }
        // Made.
        try note("化学")
        XCTAssertEqual(try library.createFolder(named: "化学").lastPathComponent, "化学")
        XCTAssertEqual(try note("化学").lastPathComponent, "化学 2.flownote")
        XCTAssertEqual(try library.createFolder(named: "化学").lastPathComponent, "化学 2")
        // Read in (a PDF made a note).
        try library.createFolder(named: "物理")
        XCTAssertEqual(try library.create(title: "物理", pdf: pdf).lastPathComponent, "物理.flownote")
        XCTAssertEqual(try library.create(title: "物理", pdf: pdf).lastPathComponent, "物理 2.flownote")
        // Renamed.
        let folder = try library.createFolder(named: "仮")
        XCTAssertEqual(try library.renameFolder(folder, to: "物理 2").lastPathComponent, "物理 2")
        XCTAssertEqual(try library.renameFolder(root.appendingPathComponent("物理 2"), to: "化学").lastPathComponent, "化学 3")
        let draft = try note("下書き")
        XCTAssertEqual(try library.rename(draft, to: "化学 3").lastPathComponent, "化学 3.flownote")
        // Copied (a folder of the copy's name does not take it).
        try library.createFolder(named: "生物 2")
        let biology = try note("生物")
        XCTAssertEqual(try library.duplicate(biology).lastPathComponent, "生物 2.flownote")
        // Moved (also what a drag does): into a folder holding a folder of the note's name.
        try library.createFolder(named: "棚")
        try library.createFolder(named: "生物", in: "棚")
        XCTAssertEqual(try library.move(biology, into: "棚").lastPathComponent, "生物.flownote")
        let shelfFolder = try library.createFolder(named: "地学")
        try note("地学", in: "棚")
        XCTAssertEqual(try library.move(shelfFolder, into: "棚").lastPathComponent, "地学")
        try library.createFolder(named: "地学")
        XCTAssertEqual(try library.move(root.appendingPathComponent("地学"), into: "棚").lastPathComponent, "地学 2")
        // Back from the trash: a note beside a folder of its name, a folder beside a note.
        let lost = try note("数学")
        try library.delete(lost)
        try library.createFolder(named: "数学")
        XCTAssertEqual(try library.restore(library.trashed()[0]).lastPathComponent, "数学.flownote")
        let lostFolder = try library.createFolder(named: "英語")
        try library.deleteFolder(lostFolder)
        try note("英語")
        XCTAssertEqual(try library.restore(library.trashed()[0]).lastPathComponent, "英語")
        // Brought in from a zip (built in a staging folder, then moved in).
        let staging = try library.makeStaging()
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("数学"), withIntermediateDirectories: true)
        let other = NoteLibrary(root: staging)
        _ = try other.createBlank(title: "英語", pages: 1)
        NoteDocument.saveQueue.sync {}
        let adopted = try library.adoptStaged(staging, into: "").map(\.lastPathComponent)
        XCTAssertEqual(Set(adopted), ["数学 2", "英語 2.flownote"])

        let (entries, folders) = NoteLibrary.scan(root: root, open: [:], thumbnails: false)
        XCTAssertEqual(Set(folders.map(\.path)), ["化学", "化学 2", "化学 3", "物理", "生物 2", "棚", "棚/生物", "棚/地学", "棚/地学 2",
                                                 "数学", "数学 2", "英語"])
        XCTAssertEqual(Set(entries.map { $0.folder.isEmpty ? $0.title : "\($0.folder)/\($0.title)" }),
                       ["化学", "化学 2", "化学 3", "物理", "物理 2", "生物 2", "棚/生物", "棚/地学", "数学", "英語", "英語 2"])
    }

    func testRenamingAndMovingAFolderTakesItsOpenNotesAlong() throws {
        let folder = try library.createFolder(named: "化学")
        let url = try note("講義", in: "化学", seed: 3)
        let document = try library.open(url)
        defer { library.close(document) }

        let renamed = try library.renameFolder(folder, to: "理科")
        XCTAssertEqual(renamed.lastPathComponent, "理科")
        XCTAssertEqual(NoteLibrary.key(document.url), NoteLibrary.key(root.appendingPathComponent("理科/講義.flownote")))
        document.apply([1: strokes(4)], origin: nil)
        try document.saveNow()
        NoteDocument.saveQueue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "nothing written at the old place")

        // Into another folder (its name taken there: a number after it).
        try library.createFolder(named: "まとめ")
        try library.createFolder(named: "理科", in: "まとめ")
        let moved = try library.move(renamed, into: "まとめ")
        XCTAssertEqual(moved.lastPathComponent, "理科 2")
        XCTAssertEqual(NoteLibrary.key(document.url), NoteLibrary.key(root.appendingPathComponent("まとめ/理科 2/講義.flownote")))
        try document.saveNow()
        let back = try NoteLibrary(root: root).open(document.url)
        XCTAssertEqual(back.ink(1), strokes(4))

        // A note moved into a folder where its name is taken gets a number inside too.
        let other = try note("講義", seed: 5)
        let movedNote = try library.move(other, into: "まとめ/理科 2")
        XCTAssertEqual(movedNote.lastPathComponent, "講義 2.flownote")
        XCTAssertEqual(try NoteFileStore.readTOC(at: movedNote).title, "講義 2")
    }

    func testAFolderNeverGoesIntoItself() throws {
        let top = try library.createFolder(named: "化学")
        try library.createFolder(named: "有機", in: "化学")
        XCTAssertThrowsError(try library.move(top, into: "化学"))
        XCTAssertThrowsError(try library.move(top, into: "化学/有機"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: top.path))
        // Moving to where it already is changes nothing.
        XCTAssertEqual(NoteLibrary.key(try library.move(top, into: "")), NoteLibrary.key(top))
    }

    func testAFolderGoesToTheTrashWithEverythingInItAndComesBack() throws {
        try library.createFolder(named: "理科")
        let folder = try library.createFolder(named: "化学", in: "理科")
        try library.createFolder(named: "空", in: "理科/化学")
        try note("講義", in: "理科/化学", seed: 6)

        try library.deleteFolder(folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        var trashed = library.trashed()
        XCTAssertEqual(trashed.count, 1)
        XCTAssertTrue(trashed[0].isFolder)
        XCTAssertEqual(trashed[0].title, "化学")
        XCTAssertEqual(trashed[0].parent, "理科")

        // Back where it was, with what was in it (the empty folder too).
        let restored = try library.restore(trashed[0])
        XCTAssertEqual(NoteLibrary.key(restored), NoteLibrary.key(folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("空").path))
        XCTAssertEqual(try library.open(folder.appendingPathComponent("講義.flownote")).ink(0), strokes(6))
        library.saveAllAndWait()

        // Where it was is gone: to the top; its name taken there: a number.
        try library.deleteFolder(folder)
        try FileManager.default.removeItem(at: root.appendingPathComponent("理科"))
        try library.createFolder(named: "化学")
        trashed = library.trashed()
        let again = try library.restore(trashed[0])
        XCTAssertEqual(again.lastPathComponent, "化学 2")
        XCTAssertEqual(NoteLibrary.key(again.deletingLastPathComponent()), NoteLibrary.key(root))
        XCTAssertTrue(library.trashed().isEmpty)
    }

    func testANoteDeletedFromAFolderGoesBackThere() throws {
        try library.createFolder(named: "化学")
        let url = try note("講義", in: "化学")
        try library.delete(url)
        let trashed = library.trashed()
        XCTAssertEqual(trashed.first?.parent, "化学")
        let restored = try library.restore(trashed[0])
        XCTAssertEqual(NoteLibrary.key(restored), NoteLibrary.key(url))
    }

    /// Moving the library to iCloud Drive keeps the folders (empty ones too).
    func testMovingToICloudKeepsFolders() throws {
        let local = CloudStorage.Location(root: root.appendingPathComponent("local"), trash: root.appendingPathComponent("local-trash"), isCloud: false)
        let cloud = CloudStorage.Location(root: root.appendingPathComponent("cloud/Documents"),
                                          trash: root.appendingPathComponent("cloud/Recently Deleted"), isCloud: true)
        let localLibrary = NoteLibrary(root: local.root, trash: local.trash)
        try localLibrary.createFolder(named: "化学")
        try localLibrary.createFolder(named: "空", in: "化学")
        try note("講義", in: "化学", seed: 7, library: localLibrary)
        try note("上", seed: 8, library: localLibrary)
        let summary = CloudMigration.moveAll(from: local, to: cloud, backup: root.appendingPathComponent("backup"), now: Date())
        XCTAssertEqual(summary.moved, 2)
        XCTAssertEqual(summary.failed, 0)
        let (entries, folders) = NoteLibrary.scan(root: cloud.root, open: [:], thumbnails: false)
        XCTAssertEqual(Set(folders.map(\.path)), ["化学", "化学/空"])
        XCTAssertEqual(Set(entries.map { "\($0.folder)|\($0.title)" }), ["化学|講義", "|上"])
    }
}
