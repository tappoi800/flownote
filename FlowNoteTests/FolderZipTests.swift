import UIKit
import XCTest
@testable import FlowNote

/// Zips of folders: Goodnotes' folder export (made here in its layout, from generated notes) and
/// FlowNote's own, read back into the library.
final class FolderZipTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderZipTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private let a4 = CGSize(width: 595.28 * 1091.35 / 595.28, height: 841.89 * 1091.35 / 595.28)

    /// A small generated `.goodnotes`: one blank page with `lines` lines.
    private func goodnotes(_ lines: Int) -> Data {
        let page = GoodnotesTestFile.Page(pdf: nil, size: a4, lines: (0..<lines).map { i in
            GoodnotesTestFile.Line(points: [CGPoint(x: 100, y: 100 + 20 * i), CGPoint(x: 300, y: 120 + 20 * i)], width: 3)
        })
        return GoodnotesTestFile.make(pdfs: [], pages: [page])
    }

    private func nfd(_ s: String) -> String { s.decomposedStringWithCanonicalMapping }

    /// As Goodnotes writes them: stored, the file names with dakuten decomposed (NFD), the paths
    /// in `.goodnotesmeta` composed (NFC), the list in the middle, empty folders only listed.
    private func goodnotesZip() -> Data {
        let meta: [String: Any] = ["compatibilityVersion": 1, "items": [
            ["path": "化学", "color": "blue", "symbol": "none"],
            ["path": "化学/有機化学基礎", "color": "blue", "symbol": "none"],
            ["path": "化学/無機化学", "color": "red", "symbol": "none"],   // empty
            ["path": "ガイダンス", "color": "blue", "symbol": "none"],
            ["path": "ガイダンス/データ", "color": "blue", "symbol": "none"],  // empty, dakuten
        ]]
        let entries: [(path: String, data: Data)] = [
            (nfd("化学/有機化学基礎/1.有機化合物の合成.goodnotes"), goodnotes(2)),
            ("化学/まとめ.goodnotes", goodnotes(1)),
            (".goodnotesmeta", try! JSONSerialization.data(withJSONObject: meta)),
            (nfd("ガイダンス/グループ分け.goodnotes"), goodnotes(3)),
            (nfd("ガイダンス/壊れたノート.goodnotes"), Data("not a goodnotes file".utf8)),
            ("一番上.goodnotes", goodnotes(1)),
        ]
        return Zip.write(entries, compress: false)
    }

    private func tree(_ directory: URL) -> [String] {
        let (entries, folders) = NoteLibrary.scan(root: directory, open: [:], thumbnails: false)
        return (folders.map { "📁\($0.path)" } + entries.map { "\($0.folder)|\($0.title)" }).sorted()
    }

    func testGoodnotesFolderZipIsRebuiltInNFCWithEmptyFolders() throws {
        try library.createFolder(named: "講義")
        var steps: [Int] = []
        let outcome = try FolderZipImporter.run(goodnotesZip(), name: "化学", library: library, into: "講義") { done, all in
            XCTAssertEqual(all, 5)
            steps.append(done)
        }
        XCTAssertEqual(steps, [1, 2, 3, 4, 5], "progress for every note")
        XCTAssertEqual(outcome.total, 5)
        XCTAssertEqual(outcome.imported, 4, "one bad note does not stop the others")
        XCTAssertEqual(outcome.failed, ["ガイダンス/壊れたノート"])
        XCTAssertNil(outcome.error)
        XCTAssertEqual(tree(root), [
            "講義/ガイダンス|グループ分け", "講義/化学/有機化学基礎|1.有機化合物の合成", "講義/化学|まとめ", "講義|一番上",
            "📁講義", "📁講義/ガイダンス", "📁講義/ガイダンス/データ", "📁講義/化学", "📁講義/化学/有機化学基礎", "📁講義/化学/無機化学",
        ].sorted())
        // Every name on storage is NFC (one folder for "ガイダンス", not two).
        let (entries, folders) = NoteLibrary.scan(root: root, open: [:], thumbnails: false)
        for name in folders.map(\.path) + entries.map(\.url.path) {
            XCTAssertEqual(name, name.precomposedStringWithCanonicalMapping)
        }
        // The notes open with their ink.
        let guidance = try XCTUnwrap(entries.first { $0.title == "グループ分け" })
        XCTAssertEqual(try library.open(guidance.url).ink(0).count, 3)
        // Nothing hidden is left behind.
        XCTAssertFalse(((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).contains { $0.hasPrefix(".flownote-import-") })
    }

    func testAZipComingInAgainGetsNumberedNames() throws {
        _ = try FolderZipImporter.run(goodnotesZip(), name: "a", library: library, into: "")
        _ = try FolderZipImporter.run(goodnotesZip(), name: "b", library: library, into: "")
        let folders = NoteLibrary.scan(root: root, open: [:], thumbnails: false).folders.filter { $0.parent.isEmpty }.map(\.name)
        XCTAssertEqual(Set(folders), ["化学", "化学 2", "ガイダンス", "ガイダンス 2"])
    }

    /// A crash while a zip is read leaves only the hidden folder, cleared at the next start.
    /// Imported notes have no cover until one is drawn from their files (they are never opened).
    func testImportedNotesGetACoverDrawn() throws {
        _ = try FolderZipImporter.run(goodnotesZip(), name: "a", library: library, into: "")
        let notes = NoteLibrary.scan(root: root, open: [:], thumbnails: false).entries
        XCTAssertFalse(notes.isEmpty)
        for note in notes {
            try? FileManager.default.removeItem(at: note.thumbnailURL)
            XCTAssertTrue(NoteThumbnail.writeMissing(for: note.url), note.title)
            let cover = try XCTUnwrap(UIImage(contentsOfFile: note.thumbnailURL.path), note.title)
            XCTAssertGreaterThan(cover.size.width, 0, note.title)
            XCTAssertFalse(NoteThumbnail.writeMissing(for: note.url), "drawn once: \(note.title)")
        }
    }

    func testHalfReadZipLeavesNothingAfterACrash() throws {
        let staging = try library.makeStaging()
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("化学/半端.flownote"), withIntermediateDirectories: true)
        XCTAssertEqual(tree(root), [], "a half-made import is not listed")
        let next = NoteLibrary(root: root)  // the next start
        let deadline = Date().addingTimeInterval(20)
        while FileManager.default.fileExists(atPath: staging.path), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        withExtendedLifetime(next) {}
    }

    /// FlowNote's own folder zip comes back as it was (empty folders too).
    func testFlowNoteFolderZipRoundTrips() throws {
        try library.createFolder(named: "理科")
        try library.createFolder(named: "化学", in: "理科")
        try library.createFolder(named: "空", in: "理科/化学")
        try library.createBlank(title: "講義", pages: 1, in: "理科/化学")
        try library.createBlank(title: "まとめ", pages: 1, in: "理科")
        let loose = try library.createBlank(title: "メモ", pages: 1)
        let (entries, folders) = NoteLibrary.scan(root: root, open: [:], thumbnails: false)

        // The folder 理科 and the note メモ, chosen together.
        let chosen = try XCTUnwrap(folders.first { $0.path == "理科" })
        let layout = FolderArchive.layout(notes: entries.filter { NoteLibrary.key($0.url) == NoteLibrary.key(loose) },
                                          folders: [chosen], allNotes: entries, allFolders: folders)
        XCTAssertEqual(layout.name, "書類")
        XCTAssertEqual(Set(layout.folders), ["理科", "理科/化学", "理科/化学/空"])
        var used = Set<String>()
        var files: [(path: String, url: URL)] = []
        for job in layout.jobs {
            files += FolderArchive.paths(for: [try library.exportArchive(job.entry.url)], title: job.entry.title,
                                         directory: job.directory, used: &used)
        }
        XCTAssertEqual(Set(files.map(\.path)), ["メモ.flownotez", "理科/まとめ.flownotez", "理科/化学/講義.flownotez"])
        let zip = root.appendingPathExtension("zip"), big = root.appendingPathExtension("big.zip")
        defer { [zip, big].forEach { try? FileManager.default.removeItem(at: $0) } }
        // The Zip64 form (as over 4 GB and 65,534 files), then the plain one.
        try FolderArchive.zip(files, folders: layout.folders, to: big, limits: Zip.Limits(size: 50, count: 2))
        try FolderArchive.zip(files, folders: layout.folders, to: zip, removing: true)
        XCTAssertFalse(files.contains { FileManager.default.fileExists(atPath: $0.url.path) }, "each deleted once it is in")

        // One folder alone: the zip has its name; inner folders keep their places.
        let inner = try XCTUnwrap(folders.first { $0.path == "理科/化学" })
        let single = FolderArchive.layout(notes: [], folders: [inner], allNotes: entries, allFolders: folders)
        XCTAssertEqual(single.name, "化学")
        XCTAssertEqual(Set(single.folders), ["化学", "化学/空"])
        XCTAssertEqual(single.jobs.map(\.directory), ["化学"])

        for made in [zip, big] {
            let other = FileManager.default.temporaryDirectory.appendingPathComponent("FolderZipTests-back-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: other) }
            let back = NoteLibrary(root: other)
            let outcome = try FolderZipImporter.run(.file(ZipFile(made)), name: "書類", library: back, into: "")
            XCTAssertEqual(outcome.imported, 3)
            XCTAssertEqual(tree(other), ["理科/化学|講義", "理科|まとめ", "|メモ", "📁理科", "📁理科/化学", "📁理科/化学/空"].sorted())
            // Every note as it was.
            for entry in NoteLibrary.scan(root: other, open: [:], thumbnails: false).entries {
                let original = try XCTUnwrap(entries.first { $0.title == entry.title })
                XCTAssertEqual(try NoteFileStore.readTOC(at: entry.url), try NoteFileStore.readTOC(at: original.url))
            }
        }
    }
}
