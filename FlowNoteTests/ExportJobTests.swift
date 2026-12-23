import UIKit
import XCTest
@testable import FlowNote

/// Exports: how far they say they are, stopping them, and zips written piece by piece (their
/// Zip64 form made with small limits, no big files). Every note is made here.
final class ExportJobTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ExportJobTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root.appendingPathComponent("notes"))
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
    }

    private func makeNotes() throws -> FolderArchive.Layout {
        try library.createFolder(named: "化学")
        try library.createBlank(title: "短い", pages: 1)
        try library.createBlank(title: "長い", pages: 6, in: "化学")
        try library.createBlank(title: "ふつう", pages: 3, in: "化学")
        let (entries, folders) = NoteLibrary.scan(root: library.root, open: [:], thumbnails: false)
        return FolderArchive.layout(notes: entries.filter { $0.folder.isEmpty }, folders: folders, allNotes: entries, allFolders: folders)
    }

    /// Every file of the notes but the covers.
    private func contents() -> [String: Data] {
        NoteDocument.saveQueue.sync {}
        var found: [String: Data] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: library.root.path)) ?? [] {
            guard !path.contains("thumbnail"), !path.contains("cover") else { continue }
            if let data = try? Data(contentsOf: library.root.appendingPathComponent(path)) { found[path] = data }
        }
        return found
    }

    private func export(_ request: ExportRequest, _ layout: FolderArchive.Layout, _ job: ExportJob) -> Result<[URL], Error> {
        let made = expectation(description: "made")
        var result: Result<[URL], Error> = .failure(NoteFileError.io("no answer"))
        NoteExporter.makeZip(request, layout: layout, library: library, job: job) {
            result = $0
            made.fulfill()
        }
        wait(for: [made], timeout: 60)
        return result
    }

    func testProgressOnlyGrowsAndEndsAtTheWhole() throws {
        let layout = try makeNotes()
        for format in ExportRequest.Format.allCases {
            let job = ExportJob(in: root)
            var seen: [ExportJob.State] = []
            job.onChange = { seen.append($0) }
            let files = try export(ExportRequest(format: format, name: "全部", pages: nil), layout, job).get()
            XCTAssertEqual(files.map(\.lastPathComponent), ["全部.zip"])
            XCTAssertEqual(seen.map(\.fraction), seen.map(\.fraction).sorted(), "never back")
            XCTAssertEqual(seen.last?.fraction, 1)
            XCTAssertEqual(seen.filter { $0.fraction >= 1 }.count, 1, "the whole only when everything is made")
            XCTAssertEqual(Set(seen.map(\.note)), [0, 1, 2])
            XCTAssertEqual(Set(seen.map(\.notes)), [3])
            XCTAssertEqual(Set(seen.map(\.title)), ["短い", "長い", "ふつう"])
            XCTAssertTrue(seen.contains { $0.isPacking && $0.fraction < 1 })
            // Weighed by pages: the long note takes the most.
            if format == .pdf {
                let long = seen.filter { $0.title == "長い" && !$0.isPacking }.map(\.fraction)
                XCTAssertGreaterThan((long.max() ?? 0) - (long.min() ?? 0), 0.4)
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: job.folder.path), ["全部.zip"], "only the zip is left")
            job.cleanUp()
        }
    }

    func testStoppingLeavesNothingAndCanBeDoneAgain() throws {
        let layout = try makeNotes()
        let before = contents()
        XCTAssertFalse(before.isEmpty)
        for format in ExportRequest.Format.allCases {
            let request = ExportRequest(format: format, name: "全部", pages: nil)
            // In the middle of a note, between notes, and while the zip is written.
            let moments: [(ExportJob.State) -> Bool] = [
                { $0.title == "長い" && $0.fraction > 0.15 }, { $0.note == 2 }, { $0.isPacking },
            ]
            for (i, moment) in moments.enumerated() {
                let job = ExportJob(in: root)
                job.onChange = { [unowned job] state in if moment(state) { job.cancel() } }
                let result = export(request, layout, job)
                XCTAssertTrue(job.isCancelled, "\(format) \(i)")
                XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is ExportJob.Cancelled, "\($0)") }
                XCTAssertFalse(FileManager.default.fileExists(atPath: job.folder.path), "\(format) \(i)")
            }
            XCTAssertEqual(contents(), before, "the notes are as they were")
            let again = ExportJob(in: root)
            let files = try export(request, layout, again).get()
            XCTAssertEqual(try Zip.entries(Data(contentsOf: files[0])).count > 3, true)
        }
    }

    /// The screen: stopped, it is as it was, and ✓ makes the file.
    func testTheScreenAfterStopping() throws {
        let note = try library.open(library.createBlank(title: "画面", pages: 5))
        defer { library.close(note) }
        let screen = ExportViewController(note: note, pages: nil)
        screen.loadViewIfNeeded()
        screen.chooseForTesting(.image)
        screen.setNameForTesting("別名")
        screen.onMade = { _ in XCTFail("stopped") }
        screen.export()
        XCTAssertTrue(screen.isWorking)
        screen.stop()
        XCTAssertFalse(screen.isWorking)
        XCTAssertEqual(screen.request.format, .image)
        XCTAssertEqual(screen.request.name, "別名")
        XCTAssertTrue(screen.doneEnabledForTesting)
        let made = expectation(description: "made")
        screen.onMade = { files in
            XCTAssertEqual(files.count, 5)
            XCTAssertEqual(files.first?.lastPathComponent, "別名 1.jpg")
            made.fulfill()
        }
        screen.export()
        wait(for: [made], timeout: 60)
        XCTAssertFalse(screen.isWorking)
    }

    func testAFullDiskIsSaidPlainly() {
        let full = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                           userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        XCTAssertTrue(ExportJob.plain(full).localizedDescription.contains("空き容量が足りません"))
        XCTAssertTrue(ExportJob.plain(CocoaError(.fileWriteOutOfSpace)).localizedDescription.contains("空き容量が足りません"))
        XCTAssertEqual(ExportJob.plain(NoteFileError.io("ほか")).localizedDescription, "ほか")
    }

    // MARK: Zips

    private func write(_ files: [(path: String, data: Data)], limits: Zip.Limits = Zip.Limits(), small: UInt64 = 8 << 20) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let zip = root.appendingPathComponent("\(UUID().uuidString).zip")
        let writer = try ZipWriter(zip, limits: limits, small: small)
        for (i, file) in files.enumerated() {
            let source = root.appendingPathComponent("source-\(i)")
            try file.data.write(to: source)
            try writer.add(contentsOf: source, path: file.path)
        }
        try writer.finish()
        return zip
    }

    private func assertHolds(_ zip: URL, _ files: [(path: String, data: Data)], line: UInt = #line) throws {
        let data = try Data(contentsOf: zip)
        let entries = try Zip.entries(data)
        XCTAssertEqual(entries.map(\.name), files.map(\.path), line: line)
        XCTAssertEqual(entries.map(\.data), files.map(\.data), line: line)
        let file = try ZipFile(zip)
        XCTAssertEqual(try Zip.index(file).map { try Zip.content($0, in: file) }, files.map(\.data), line: line)
    }

    private func files() -> [(path: String, data: Data)] {
        var state: UInt64 = 7
        let noise = Data((0..<1_300_000).map { _ -> UInt8 in
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return UInt8(truncatingIfNeeded: state >> 40)
        })
        return [("化学/本文.txt", Data(String(repeating: "くり返しの多い文章。", count: 45_000).utf8)), ("雑音.bin", noise),
                ("空.txt", Data()), ("短い.txt", Data("短い".utf8))]
    }

    func testAZipWrittenByPiecesIsThePlainFormWithinTheLimits() throws {
        let files = files()
        let whole = try write(files)
        XCTAssertEqual(try Data(contentsOf: whole), Zip.write(files), "the same bytes as before")
        try assertHolds(whole, files)
        // Read and packed a piece at a time.
        let pieces = try write(files, small: 0)
        try assertHolds(pieces, files)
        XCTAssertEqual(try Zip.index(Data(contentsOf: pieces)).map(\.method), [8, 0, 0, 0], "what does not get smaller is stored")
    }

    func testTheZip64FormReadsBack() throws {
        let files = files()
        for limits in [Zip.Limits(size: 1000, count: 0xffff), Zip.Limits(size: 0xffff_ffff, count: 3), Zip.Limits(size: 1, count: 1)] {
            for small: UInt64 in [0, 8 << 20] {
                let zip = try write(files, limits: limits, small: small)
                try assertHolds(zip, files)
                // The end says to look at the Zip64 record.
                XCTAssertEqual([UInt8](try Data(contentsOf: zip).suffix(22))[8..<12], [0xff, 0xff, 0xff, 0xff])
            }
        }
        XCTAssertEqual(try Zip.entries(Zip.write(files, limits: Zip.Limits(size: 1, count: 1))).map(\.data), files.map(\.data))
    }
}
