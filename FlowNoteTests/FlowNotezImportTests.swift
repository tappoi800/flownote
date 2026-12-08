import UIKit
import XCTest
@testable import FlowNote

/// Reading `.flownotez` back in: a new note in the library (same contents as the note written
/// out), pages added to a note, and files that are broken, too new or missing parts. All data
/// is generated here.
final class FlowNotezImportTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!
    private var other: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("FlowNotezImportTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root.appendingPathComponent("notes"))
        other = NoteLibrary(root: root.appendingPathComponent("other"))
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: library.trash)
        try? FileManager.default.removeItem(at: other.trash)
    }

    // MARK: - Generated data

    private func strokes(_ seed: Int, count: Int = 4, style: LineStyle = .solid) -> [PageStroke] {
        (0..<count).map { i -> PageStroke in
            var p: [Float] = []
            for k in 0..<12 {
                p.append(Float(seed * 13 + i * 7) + Float(k) * 9.37)
                p.append(40 + Float(i) * 21.3 + sin(Float(k)) * 3.1)
            }
            return PageStroke(p: p, w: 1.2, c: [0.05, 0.33, 0.85], s: style == .solid ? nil : style.rawValue, ph: style == .solid ? nil : 1.5)
        }
    }

    private func makePDF(pages: Int) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            for i in 0..<pages {
                context.beginPage(withBounds: CGRect(x: 0, y: 0, width: 400 + CGFloat(i) * 100, height: 500), pageInfo: [:])
                "Page \(i + 1)".draw(at: CGPoint(x: 40, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
    }

    private func reread(_ url: URL) throws -> NoteDocument {
        NoteDocument.saveQueue.sync {}
        return try NoteDocument(url: url)
    }

    /// The notes' names in a library folder.
    private func names(_ library: NoteLibrary) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: library.root.path)) ?? [])
            .filter { $0.hasSuffix(".\(NoteFormat.fileExtension)") }
            .map { ($0 as NSString).deletingPathExtension }.sorted()
    }

    /// A note with PDF pages, a template page, solid / dashed / dotted ink and a page in the
    /// trash (with its ink), saved and written out as `.flownotez`.
    private func makeArchive(title: String = "講義ノート") throws -> (note: NoteDocument, url: URL, file: URL) {
        let url = try library.create(title: title, pdf: makePDF(pages: 3))
        let note = try library.open(url)
        note.insertPage(template: TemplateLibrary.shared.noteTemplate(TemplateLibrary.builtIn[3]),
                        size: CGSize(width: 595, height: 842), at: 1)
        note.apply([0: strokes(1), 1: strokes(2, style: .dashed), 2: strokes(3, style: .dotted) + strokes(4),
                    3: strokes(5)], origin: nil)
        XCTAssertTrue(note.trashPages([3]))
        try note.saveNow()
        let file = try library.exportArchive(url)
        return (note, url, file)
    }

    /// The archive's files, changed by `edit` (path → contents; nil removes it), zipped again.
    private func rezip(_ file: URL, _ edit: (inout [String: Data]) throws -> Void) throws -> Data {
        var files: [String: Data] = [:]
        for entry in try Zip.entries(Data(contentsOf: file)) { files[entry.name] = entry.data }
        try edit(&files)
        return Zip.write(files.sorted { $0.key < $1.key }.map { (path: $0.key, data: $0.value) })
    }

    private let tocPath = "\(NoteFormat.archiveFolder)/\(NoteFormat.tocFile)"

    private func editTOC(_ files: inout [String: Data], _ edit: (inout NoteTOC) -> Void) throws {
        var toc = try NoteTOC.decode(XCTUnwrap(files[tocPath]))
        edit(&toc)
        files[tocPath] = try NoteFormat.encoder().encode(toc)
    }

    private func writeFile(_ data: Data, _ name: String) throws -> URL {
        let url = root.appendingPathComponent("files", isDirectory: true).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    // MARK: - A new note in the library

    func testANoteWrittenOutReadsBackTheSame() throws {
        let (note, url, file) = try makeArchive()
        let imported = try other.importArchive(Data(contentsOf: file), name: "file name")
        XCTAssertEqual(imported.deletingPathExtension().lastPathComponent, "講義ノート", "named as the note inside")
        let back = try reread(imported)
        XCTAssertEqual(back.toc, note.toc, "pages, backgrounds (PDF, template), templates, attachments, trash, history")
        XCTAssertEqual(back.pageCount, 3)
        for i in 0..<note.pageCount { XCTAssertEqual(back.ink(i), note.ink(i), "page \(i + 1)") }
        XCTAssertEqual(back.ink(1).map(\.style), Array(repeating: .dashed, count: 4))
        XCTAssertEqual(Set(back.ink(2).map(\.style)), [.dotted, .solid])
        // The page in the trash, with its ink file, and the PDF and template.
        XCTAssertEqual(back.trash.count, 1)
        let trashed = try XCTUnwrap(back.trash.first?.page.ink)
        XCTAssertEqual(try NoteFileStore.readInk(at: imported, file: trashed), strokes(5))
        for attachment in note.toc.attachments {
            XCTAssertEqual(try Data(contentsOf: imported.appendingPathComponent(attachment.file)),
                           try Data(contentsOf: url.appendingPathComponent(attachment.file)))
        }
        XCTAssertEqual(back.toc.pages[1].background.kind, .template)
        XCTAssertNotNil(back.toc.template(back.toc.pages[1].background.template))
        library.close(note)
    }

    func testATakenNameGetsANumberAndNothingIsOverwritten() throws {
        let (note, _, file) = try makeArchive(title: "数学")
        let data = try Data(contentsOf: file)
        let first = try other.importArchive(data, name: "x")
        let second = try other.importArchive(data, name: "x")
        let third = try other.importArchive(data, name: "x")
        XCTAssertEqual(names(other), ["数学", "数学 2", "数学 3"])
        let ids = try [first, second, third].map { try NoteFileStore.readTOC(at: $0).id }
        XCTAssertEqual(Set(ids).count, 3, "each a note of its own")
        XCTAssertEqual(try NoteFileStore.readTOC(at: second).title, "数学 2", "the note's name matches its file")
        // Into the library the note came from: a copy beside it, the note itself unchanged.
        let copy = try library.importArchive(data, name: "x")
        XCTAssertEqual(names(library), ["数学", "数学 2"])
        XCTAssertNotEqual(try NoteFileStore.readTOC(at: copy).id, note.id)
        XCTAssertEqual(note.pageCount, 3)
        library.close(note)
    }

    func testMissingEarlierVersionsDoNotStopIt() throws {
        let (note, _, file) = try makeArchive()
        let pageID = note.toc.pages[0].id
        let ghost = NoteFormat.pageInkFile(page: pageID, revision: 1, device: "deadbeef")
        let data = try rezip(file) { files in
            try editTOC(&files) { toc in
                for i in toc.pages.indices { toc.pages[i].history = [toc.pages[i].inkMark, ghost, "", ghost] }
                toc.trash[0].page.history = [ghost]
            }
        }
        let imported = try reread(other.importArchive(data, name: "x"))
        XCTAssertEqual(imported.pageCount, 3)
        for i in 0..<note.pageCount { XCTAssertEqual(imported.ink(i), note.ink(i)) }
        XCTAssertEqual(imported.toc.pages[0].history?.count, 4, "kept as names; nothing tries to read them")
        library.close(note)
    }

    func testAMissingLatestVersionFallsBackToTheNewestEarlierOne() throws {
        let (note, _, file) = try makeArchive()
        let first = note.toc.pages[0]
        let latest = try XCTUnwrap(first.ink)
        let earlier = NoteFormat.pageInkFile(page: first.id, revision: 0, device: "cafe0001")
        let data = try rezip(file) { files in
            files[earlier] = nil
            files["\(NoteFormat.archiveFolder)/\(earlier)"] = try JSONEncoder().encode(PageInkFile(strokes: strokes(9)))
            files["\(NoteFormat.archiveFolder)/\(latest)"] = nil
            try editTOC(&files) { $0.pages[0].history = [latest, earlier] }
        }
        let imported = try reread(other.importArchive(data, name: "x"))
        XCTAssertEqual(imported.ink(0), strokes(9))
        XCTAssertEqual(imported.ink(1), note.ink(1))
        library.close(note)
    }

    // MARK: - Broken and newer files

    func testBrokenOrNewerFilesAreRefusedWithAReason() throws {
        let (note, _, file) = try makeArchive()
        let pdf = try XCTUnwrap(note.toc.attachments.first?.file)
        let ink = try XCTUnwrap(note.toc.pages[0].ink)
        let cases: [(String, Data)] = [
            ("not a zip", Data("hello, not a zip".utf8)),
            ("cut short", try Data(contentsOf: file).prefix(200)),
            ("no document.json", try rezip(file) { $0[self.tocPath] = nil }),
            ("document.json broken", try rezip(file) { $0[self.tocPath] = Data("{ \"formatVersion\": ".utf8) }),
            ("not a FlowNote note", try rezip(file) { $0[self.tocPath] = Data(#"{"format":"other","formatVersion":1}"#.utf8) }),
            ("newer note", try rezip(file) { files in try self.editTOC(&files) { $0.formatVersion = NoteFormat.currentVersion + 5 } }),
            ("newer page", try rezip(file) { files in
                files["\(NoteFormat.archiveFolder)/\(ink)"] = try JSONEncoder().encode(PageInkFile(formatVersion: NoteFormat.currentVersion + 5, strokes: []))
            }),
            ("PDF missing", try rezip(file) { $0["\(NoteFormat.archiveFolder)/\(pdf)"] = nil }),
        ]
        for (what, data) in cases {
            XCTAssertThrowsError(try other.importArchive(data, name: "x"), what) { error in
                XCTAssertFalse(error.localizedDescription.isEmpty, what)
            }
        }
        XCTAssertEqual(names(other), [], "nothing half-made is left in the library")
        // Too new: the reason says to update the app.
        XCTAssertThrowsError(try other.importArchive(cases[5].1, name: "x")) { error in
            XCTAssertTrue(error.localizedDescription.contains("アプリを更新"), error.localizedDescription)
        }
        // From the Files app (the same path as tapping a file): a reason, no note.
        let broken = try writeFile(cases[0].1, "壊れた.flownotez")
        let done = expectation(description: "import")
        other.importFile(broken) { result in
            if case .success = result { XCTFail("a broken file made a note") }
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        library.close(note)
    }

    // MARK: - Pages added to a note ("読み込む" in add page)

    private func assertScaled(_ got: [PageStroke], _ original: [PageStroke], _ scale: Float, _ what: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(got.count, original.count, what, file: file, line: line)
        for (g, o) in zip(got, original) {
            XCTAssertEqual(g.style, o.style, what, file: file, line: line)
            XCTAssertEqual(g.c, o.c, what, file: file, line: line)
            XCTAssertEqual(g.w, o.w * scale, accuracy: 0.01, what, file: file, line: line)
            XCTAssertEqual(g.p.count, o.p.count, what, file: file, line: line)
            for (a, b) in zip(g.p, o.p) { XCTAssertEqual(a, b * scale, accuracy: 0.01, what, file: file, line: line) }
        }
    }

    func testAddingPagesFromAFlownotezPutsEveryPageAtThePlaceChosen() throws {
        let (source, _, file) = try makeArchive()
        let ghost = NoteFormat.pageInkFile(page: source.toc.pages[0].id, revision: 1, device: "deadbeef")
        let data = try rezip(file) { files in
            try editTOC(&files) { $0.pages[0].history = [$0.pages[0].inkMark, ghost] }
        }
        let url = try writeFile(data, "足す.flownotez")
        let (clip, pdfs) = try AddPageFlow.readPages(url, extension: NoteFormat.archiveExtension, device: "test")
        XCTAssertEqual(clip.pages.count, 3, "the pages, not the trash")

        let target = try library.open(library.createBlank(title: "足し先", pages: 2))
        target.apply([0: strokes(20), 1: strokes(21)], origin: nil)
        XCTAssertEqual(target.paste(clip, pdfs: pdfs, at: 1), 3)
        XCTAssertEqual(target.pageCount, 5)
        XCTAssertEqual(target.ink(0), strokes(20))
        // Ink units follow each note's width (1000 = its unit width): the pasted ink is scaled.
        let scale = Float(source.toc.unitWidth / target.toc.unitWidth)
        for i in 0..<3 { assertScaled(target.ink(1 + i), source.ink(i), scale, "page \(i + 1) at \(2 + i)") }
        XCTAssertEqual(target.ink(4), strokes(21))
        XCTAssertEqual(target.toc.pages[1].background.kind, .pdf)
        XCTAssertEqual(target.toc.pages[2].background.kind, .template)
        try target.saveNow()
        let back = try reread(target.url)
        for i in 0..<5 { XCTAssertEqual(back.ink(i), target.ink(i)) }

        // A broken file: a reason, no pages.
        let broken = try writeFile(Data("nope".utf8), "壊れた.flownotez")
        XCTAssertThrowsError(try AddPageFlow.readPages(broken, extension: NoteFormat.archiveExtension, device: "test"))
        library.close(target)
        library.close(source)
    }
}
