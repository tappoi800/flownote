import CoreGraphics
import UIKit
import XCTest
@testable import FlowNote

/// The library's file work runs off the main thread and comes back on it.
final class BackgroundIOTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BackgroundIOTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    private func wait<T>(_ start: (@escaping (T) -> Void) -> Void) -> T {
        let done = expectation(description: "done")
        var value: T?
        start { result in
            XCTAssertTrue(Thread.isMainThread, "results come back on the main thread")
            value = result
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return value!
    }

    func testOpeningReadsInTheBackgroundAndSharesOneInstance() throws {
        let url = try wait { done in library.createBlank(title: "非同期", pages: 3) { done($0) } }.get()
        // Two requests while the first read is running: one read, one shared instance.
        let both = expectation(description: "both")
        both.expectedFulfillmentCount = 2
        var notes: [NoteDocument] = []
        for _ in 0..<2 {
            library.open(url) { result in
                XCTAssertTrue(Thread.isMainThread)
                if let note = try? result.get() { notes.append(note) }
                both.fulfill()
            }
        }
        wait(for: [both], timeout: 10)
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes[0] === notes[1])
        XCTAssertEqual(notes[0].pageCount, 3)
        library.close(notes[0])
        library.close(notes[1])
    }

    func testListRenameExportAndDeleteWithoutWaiting() throws {
        let url = try wait { done in library.createBlank(title: "一覧", pages: 2) { done($0) } }.get()
        let entries = wait { done in library.refreshList { done($0) } }
        XCTAssertEqual(entries.map(\.title), ["一覧"])
        XCTAssertEqual(library.url(of: try XCTUnwrap(entries[0].id)).map(NoteLibrary.key), NoteLibrary.key(url))

        let note = try wait { done in library.open(url) { done($0) } }.get()
        note.apply([0: [PageStroke(p: [1, 2, 3, 4], w: 1, c: [0, 0, 0])]], origin: nil)
        let renamed = try wait { done in library.rename(url, to: "新しい名前") { done($0) } }.get()
        XCTAssertEqual(renamed.deletingPathExtension().lastPathComponent, "新しい名前")
        XCTAssertEqual(NoteLibrary.key(note.url), NoteLibrary.key(renamed))

        let archive = try wait { done in library.exportArchive(renamed) { done($0) } }.get()
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))

        // The open note's change was saved before the export.
        NoteDocument.saveQueue.sync {}
        let saved = try NoteDocument(url: renamed)
        XCTAssertEqual(saved.ink(0).count, 1)

        library.close(note)
        try wait { done in library.delete(renamed) { done($0) } }.get()
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamed.path))
        let trashed = wait { done in library.trashed { done($0) } }
        XCTAssertEqual(trashed.map(\.title), ["新しい名前"])
    }

    func testInsertingAPDFDoesNotWaitOnTheMainThread() throws {
        let url = try wait { done in library.createBlank(title: "PDF挿入", pages: 1) { done($0) } }.get()
        let note = try wait { done in library.open(url) { done($0) } }.get()
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for _ in 0..<2 { ctx.beginPDFPage(nil); ctx.endPDFPage() }
        ctx.closePDF()
        let error: Error? = wait { done in note.insertPDF(data as Data, at: 1) { done($0) } }
        XCTAssertNil(error)
        XCTAssertEqual(note.pageCount, 3)
        XCTAssertNotNil(note.pdfPage(1), "the new PDF is shown from memory until it is saved")
        library.close(note)
    }
}
