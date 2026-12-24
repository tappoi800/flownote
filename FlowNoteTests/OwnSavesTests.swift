import UIKit
import XCTest
@testable import FlowNote

/// One device writing a note in a shared folder (iCloud Drive): whatever the order of writing,
/// saves, and reads of the folder, its own earlier versions never come back as another device's.
/// All notes are made here.
final class OwnSavesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("OwnSavesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    private final class Hand: NoteObserver {
        var writing = false
        func note(_ note: NoteDocument, didChangePages pages: Set<Int>) {}
        func noteHistoryDidChange(_ note: NoteDocument) {}
        func noteWillChangeStructure(_ note: NoteDocument) {}
        func noteDidChangeStructure(_ note: NoteDocument) {}
        func noteCanTakeChangesNow(_ note: NoteDocument) -> Bool { !writing }
    }

    private func start() -> NoteLibrary {
        var policy = StoragePolicy()
        policy.device = "aaaa"
        policy.shared = true
        return NoteLibrary(root: root, policy: policy)
    }

    private func open(_ library: NoteLibrary, _ url: URL) throws -> NoteDocument {
        var result: Result<NoteDocument, Error>?
        library.open(url) { result = $0 }
        settle { result != nil }
        return try XCTUnwrap(result).get()
    }

    private func pump(_ seconds: TimeInterval) {
        let until = Date().addingTimeInterval(seconds)
        repeat { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002)) } while Date() < until
    }

    private func settle(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { pump(0.005) }
    }

    private func stroke(_ y: Float) -> PageStroke { PageStroke(p: [10, y, 200, y], w: 1.5, c: [0, 0, 0]) }

    private func write(_ y: Float, on page: Int, of note: NoteDocument) {
        note.apply([page: note.ink(page) + [stroke(y)]], origin: nil)
    }

    private func lines(_ note: NoteDocument) -> [Float] {
        (0..<note.pageCount).flatMap { note.ink($0).map { $0.p[1] } }.sorted()
    }

    /// The note as a fresh start reads it from storage.
    private func stored(_ url: URL) throws -> (pages: Int, lines: [Float]) {
        NoteDocument.saveQueue.sync {}
        let note = try NoteDocument(url: url)
        return (note.pageCount, lines(note))
    }

    /// Line 1 saved; line 2 being saved while line 3 is written; the folder read then; line 3
    /// saved; what was read comes in once the hand stops.
    private func writeWhileSaving(_ note: NoteDocument, _ hand: Hand) {
        note.addObserver(hand)
        pump(0.1)
        write(1, on: 0, of: note)
        note.save()
        settle { !note.hasUnsavedChanges }
        hand.writing = true
        write(2, on: 0, of: note)
        note.save()
        write(3, on: 0, of: note)
        settle { !note.isSaving }
        note.storageChanged()  // iCloud's notice about the save of line 2
        note.save()
        settle { !note.hasUnsavedChanges }
        pump(0.1)
    }

    func testAnOwnSaveReadLateDoesNotTakeThePageBack() throws {
        let library = start()
        let url = try library.createBlank(title: "巻き戻し", pages: 2)
        let note = try open(library, url), hand = Hand()
        writeWhileSaving(note, hand)
        hand.writing = false
        pump(0.8)
        XCTAssertEqual(note.pageCount, 2, "OWN rollback pages")
        XCTAssertEqual(lines(note), [1, 2, 3], "OWN rollback lines")
        try note.saveNow()
        library.close(note)
        let after = try stored(url)
        XCTAssertEqual(after.pages, 2)
        XCTAssertEqual(after.lines, [1, 2, 3])
    }

    func testAnOwnSaveReadLateDoesNotBecomeAPageOfItsOwn() throws {
        let library = start()
        let url = try library.createBlank(title: "複製", pages: 2)
        let note = try open(library, url), hand = Hand()
        writeWhileSaving(note, hand)
        write(4, on: 0, of: note)
        hand.writing = false
        pump(0.6)
        XCTAssertEqual(note.pageCount, 2, "OWN duplicate pages")
        try note.saveNow()
        library.close(note)
        let after = try stored(url)
        XCTAssertEqual(after.pages, 2)
        XCTAssertEqual(after.lines, [1, 2, 3, 4], "OWN duplicate lines")
    }

    func testSavingAtOnceRightAfterABackgroundSave() throws {
        let library = start()
        let url = try library.createBlank(title: "続けて保存", pages: 2)
        let note = try open(library, url)
        pump(0.1)
        write(1, on: 0, of: note)
        note.save()
        write(2, on: 0, of: note)
        try note.saveNow()  // the main thread has not heard yet how the first one ended
        XCTAssertEqual(note.pageCount, 2, "OWN saveNow pages")
        XCTAssertEqual(lines(note), [1, 2])
        pump(0.3)
        write(3, on: 0, of: note)
        try note.saveNow()
        library.close(note)
        let after = try stored(url)
        XCTAssertEqual(after.pages, 2)
        XCTAssertEqual(after.lines, [1, 2, 3])
    }

    func testPagesMovedAndTrashedDuringASaveAreSaved() throws {
        let library = start()
        let url = try library.createBlank(title: "保存中の並べ替え", pages: 4)
        let note = try open(library, url)
        pump(0.1)
        write(1, on: 0, of: note)
        note.save()
        note.movePage(from: 0, to: 3)
        XCTAssertTrue(note.trashPages([0]))
        let order = note.toc.pages.map(\.id)
        settle { !note.isSaving }
        XCTAssertTrue(note.hasUnsavedChanges, "OWN structure: the change made meanwhile is still to be saved")
        settle { !note.hasUnsavedChanges }
        library.close(note)
        NoteDocument.saveQueue.sync {}
        let back = try NoteDocument(url: url)
        XCTAssertEqual(back.toc.pages.map(\.id), order)
        XCTAssertEqual(back.trash.count, 1)
        XCTAssertEqual(lines(back), [1])
    }

    func testClosedWhileASaveRunsAndOpenedAgain() throws {
        let library = start()
        let url = try library.createBlank(title: "すぐ開き直す", pages: 2)
        var note = try open(library, url)
        for round in 0..<4 {
            pump(0.05)
            write(Float(round * 2 + 1), on: 0, of: note)
            note.save()
            if round % 2 == 1 { write(Float(round * 2 + 2), on: 0, of: note) }
            library.close(note)
            note = try open(library, url)
            XCTAssertEqual(note.pageCount, 2, "OWN reopened pages, round \(round)")
        }
        settle { !note.hasUnsavedChanges }
        XCTAssertEqual(lines(note), [1, 3, 4, 5, 7, 8], "OWN reopened lines")
        library.close(note)
        let after = try stored(url)
        XCTAssertEqual(after.pages, 2)
        XCTAssertEqual(after.lines, [1, 3, 4, 5, 7, 8])
    }

    /// The app ends after a save got through, before the copy kept for it went.
    func testEndingRightAfterASaveBringsNothingBackTwice() throws {
        let first = start()
        let url = try first.createBlank(title: "保存の直後に終わる", pages: 2)
        let note = try open(first, url)
        pump(0.1)
        write(1, on: 0, of: note)
        note.save()
        settle { !note.hasUnsavedChanges }
        write(2, on: 0, of: note)
        note.save()
        NoteDocument.saveQueue.sync {}
        let kept = try XCTUnwrap(UnsavedChanges.read(note.id, device: "aaaa"))
        note.isDeleted = true  // this one never writes again
        pump(0.1)
        NoteDocument.saveQueue.sync {}
        UnsavedChanges.write(kept)

        let again = start()
        let back = try open(again, url)
        XCTAssertEqual(back.pageCount, 2, "OWN crash after pages")
        XCTAssertEqual(lines(back), [1, 2], "OWN crash after lines")
        write(3, on: 0, of: back)
        try back.saveNow()
        again.close(back)
        pump(0.1)
        let after = try stored(url)
        XCTAssertEqual(after.pages, 2)
        XCTAssertEqual(after.lines, [1, 2, 3])
        XCTAssertNil(UnsavedChanges.read(note.id, device: "aaaa"))
    }

    /// The app ends in the middle of a save, with a line written during the save before.
    func testEndingInTheMiddleOfASaveKeepsEveryLine() throws {
        let first = start()
        let url = try first.createBlank(title: "保存の途中で終わる", pages: 2)
        let note = try open(first, url)
        pump(0.1)
        write(1, on: 0, of: note)
        note.save()
        write(2, on: 0, of: note)
        settle { !note.isSaving }
        NoteFileStore.faultAfterWrites = 1  // the page's file, not the table of contents
        note.save()
        settle { !note.isSaving }
        XCTAssertNotNil(note.lastSaveError)
        note.isDeleted = true
        XCTAssertEqual(try stored(url).lines, [1], "the save before is whole")

        let again = start()
        let back = try open(again, url)
        XCTAssertEqual(back.pageCount, 2, "OWN crash middle pages")
        XCTAssertEqual(lines(back), [1, 2], "OWN crash middle lines")
        settle { !back.hasUnsavedChanges }
        again.close(back)
        let after = try stored(url)
        XCTAssertEqual(after.pages, 2)
        XCTAssertEqual(after.lines, [1, 2])
    }

    /// Writing, saving, reading the folder and taking it in, in many orders.
    func testInAnyOrderPagesNeverIncreaseAndLinesNeverDecrease() throws {
        struct Dice {
            var state: UInt64
            mutating func roll(_ n: Int) -> Int {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Int((state >> 33) % UInt64(n))
            }
        }
        var broken = 0
        for seed in 1...30 {
            var dice = Dice(state: UInt64(seed) &* 0x9E3779B97F4A7C15)
            var library = start()
            let url = try library.createBlank(title: "順番 \(seed)", pages: 3)
            var note = try open(library, url)
            let hand = Hand()
            note.addObserver(hand)
            var written: [Float] = [], steps: [String] = [], held = false
            func hold(_ on: Bool) {
                guard on != held else { return }
                held = on
                if on { NoteDocument.saveQueue.suspend() } else { NoteDocument.saveQueue.resume() }
            }
            func check() -> Bool {
                note.pageCount == 3 && note.trash.isEmpty && lines(note) == written
            }
            for _ in 0..<45 {
                switch dice.roll(16) {
                case 0...4:
                    written.append(Float(written.count + 1))
                    write(written.last!, on: dice.roll(4) == 0 ? dice.roll(3) : 0, of: note)
                    steps.append("write")
                case 5...7: note.save(); steps.append("save")
                case 8, 9: note.storageChanged(); steps.append("notice")
                case 10: hand.writing.toggle(); steps.append("hand \(hand.writing)")
                case 11: hold(!held); steps.append("queue \(held)")
                case 12: hold(false); try note.saveNow(); steps.append("saveNow")
                case 13: note.movePage(from: dice.roll(3), to: dice.roll(3)); steps.append("move")
                case 14: pump(0.35); steps.append("wait")
                default:
                    guard dice.roll(3) == 0 else { break }
                    // Closed and opened again (a new start of the app every other time).
                    hold(false)
                    note.removeObserver(hand)
                    library.close(note)
                    if dice.roll(2) == 0 { settle { library.openNotes.isEmpty }; library = start() }
                    note = try open(library, url)
                    note.addObserver(hand)
                    steps.append("reopen")
                }
                pump(Double(dice.roll(4)) * 0.004)
                if !check() { break }
            }
            hold(false)
            hand.writing = false
            pump(0.35)
            if check() {
                try note.saveNow()
                library.close(note)
                let after = try stored(url)
                if after.pages != 3 || after.lines != written { steps.append("on storage: \(after)") ; broken += 1; XCTFail("OWN order \(seed): \(steps.suffix(12))") }
            } else {
                broken += 1
                XCTFail("OWN order \(seed): pages \(note.pageCount), lines \(lines(note).count) of \(written.count): \(steps.suffix(12))")
                note.isDeleted = true
            }
            NoteDocument.saveQueue.sync {}
        }
        print("OWN orders broken: \(broken) of 30")
    }
}
