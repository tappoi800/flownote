import CoreGraphics
import CoreText
import PDFKit
import UIKit
import XCTest
@testable import FlowNote

/// Goodnotes elements FlowNote cannot edit yet are pasted on the page as pictures, looking as they
/// did; lines whose width changes are split without visible joints. Every file here is generated
/// by the test; no real Goodnotes file is used.
final class GoodnotesPastedTests: XCTestCase {
    private var root: URL!
    private let a4 = CGSize(width: 1091.35, height: 1543.47)   // Goodnotes units
    private let perPoint: CGFloat = 1091.35 / 595.28

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("GoodnotesPastedTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    private func build(_ data: Data) throws -> (NoteDocument, GoodnotesImport.Report) {
        let folder = root.appendingPathComponent("built-\(UUID().uuidString).flownote")
        let report = try GoodnotesImport.build(data, name: "取り込み", into: folder)
        return (try NoteDocument(url: folder), report)
    }

    // MARK: Pictures

    func testImagesStickyNotesAndTextBoxesArePastedWhereTheyWereAndKept() throws {
        let teal = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 160), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }()).jpegData(withCompressionQuality: 0.9) { context in
            UIColor(red: 0, green: 0.5, blue: 0.5, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 160))
        }
        // Under the sticky note (written before it), and over it (written after).
        let under = GoodnotesTestFile.Line(points: [CGPoint(x: 0, y: 420), CGPoint(x: 400, y: 420)], width: 4)
        let over = GoodnotesTestFile.Line(points: [CGPoint(x: 0, y: 450), CGPoint(x: 400, y: 450)], width: 4)
        // Written on the sticky note (its record first): drawn over it, 60 units left of where it
        // was written (the sticky note was at x 100 then, it is at 40 now).
        let onSticky = GoodnotesTestFile.Line(points: [CGPoint(x: 150, y: 480), CGPoint(x: 200, y: 480)], width: 4)
        let page = GoodnotesTestFile.Page(pdf: nil, size: a4, lines: [under], image: 0, sticky: "付箋の文字",
                                          textBox: "文字ボックス", linesOnTop: [over], onSticky: [onSticky])
        let (note, report) = try build(GoodnotesTestFile.make(pdfs: [], images: [teal], pages: [.init(pdf: nil, size: a4), page]))

        // The report: the image and the text box came in as FlowNote's own; the sticky note was pasted.
        XCTAssertEqual(report.pasted.map(\.page), [2])
        XCTAssertEqual(report.pasted.map(\.kind), ["付箋"])
        XCTAssertEqual(report.converted?.map(\.kind), ["画像", "文字ボックス"])
        XCTAssertEqual(report.strokesInPictures, 2, "the line under the sticky note, the one written on it")
        XCTAssertTrue(report.skipped.isEmpty)
        XCTAssertEqual(ImportResultsViewController.pastedRows(report.pasted), ["2ページ：絵として貼った要素 付箋1"])

        // The picture is the page's overlay, kept when the note is opened (not an unused attachment).
        XCTAssertNil(note.toc.pages[0].overlay)
        let overlay = try XCTUnwrap(note.toc.pages[1].overlay)
        XCTAssertTrue(note.toc.attachments.contains { $0.id == overlay.attachment })
        XCTAssertNotNil(note.overlayPage(1))
        // The line under the sticky note is in the picture; the one over it is ink; the image and
        // the text box are elements (editable), in their order.
        XCTAssertEqual(note.ink(1).filter { $0.e == nil }.count, 1)
        let placed = note.ink(1).compactMap(\.e)
        XCTAssertEqual(placed.map(\.isImage), [true, false])
        XCTAssertEqual(placed[1].string, "文字ボックス")
        XCTAssertEqual(note.toc.pages[1].elements, 2)
        XCTAssertEqual(note.toc.pages[1].images?.count, 1)

        // Exported: everything where it was (page 2, points; 1 point = 1.8333 Goodnotes units).
        let pdf = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note, pages: [1], width: .original))?.page(at: 0)?.pageRef)
        let scale: CGFloat = 3
        let picture = raster(pdf, region: CGRect(x: 0, y: 0, width: 595.28, height: 400), scale: scale)
        func color(_ x: CGFloat, _ y: CGFloat) -> [Int] { picture.rgb(x / perPoint, y / perPoint) }
        func near(_ got: [Int], _ want: [Int], _ tolerance: Int, _ what: String) {
            XCTAssertTrue(zip(got, want).allSatisfy { abs($0 - $1) <= tolerance }, "\(what): \(got), expected \(want)")
        }
        near(color(100, 90), [0, 128, 128], 12, "the image (50, 50, 100 x 80)")
        near(color(280, 350), [250, 231, 120], 4, "the sticky note (40, 300, 256 x 256), its colour")
        near(color(280, 420), [250, 231, 120], 4, "the line under the sticky note is hidden by it")
        near(color(20, 420), [0, 0, 0], 40, "the line under the sticky note, outside it")
        near(color(280, 450), [0, 0, 0], 40, "the line over the sticky note")
        near(color(115, 480), [0, 0, 0], 40, "the line written on the sticky note, where the sticky note is now")
        near(color(180, 480), [250, 231, 120], 4, "not where it was written")
        near(color(5, 200), [255, 255, 255], 2, "the paper")
        XCTAssertGreaterThan(picture.dark(in: CGRect(x: 40 + 8, y: 300 + 8, width: 120, height: 30), perPoint: perPoint), 20,
                             "the sticky note's text")
        XCTAssertGreaterThan(picture.dark(in: CGRect(x: 300 + 10, y: 500 + 10, width: 120, height: 30), perPoint: perPoint), 20,
                             "the text box's text")
        XCTAssertEqual(picture.dark(in: CGRect(x: 300 + 10, y: 500 + 40, width: 120, height: 30), perPoint: perPoint), 0,
                       "one line of text")

        // The originals, for making these editable later.
        let kept = note.url.appendingPathComponent("imported/goodnotes")
        let elements = try JSONDecoder().decode([GoodnotesImport.KeptElement].self,
                                                from: Data(contentsOf: note.url.appendingPathComponent(GoodnotesImport.elementsFile)))
        XCTAssertEqual(elements.map(\.kind), ["image", "sticky", "textBox"])
        XCTAssertEqual(elements.map { $0.converted ?? false }, [true, false, true])
        XCTAssertEqual(elements.map(\.page), [2, 2, 2])
        XCTAssertEqual(elements[1].text, "付箋の文字")
        XCTAssertEqual(elements[1].strokes?.count, 1, "the line written on it is kept with it")
        XCTAssertEqual(elements[1].font, "Helvetica Neue")
        XCTAssertEqual(elements[1].fill?[0] ?? 0, 0.98, accuracy: 0.001)
        XCTAssertEqual(elements[2].text, "文字ボックス")
        XCTAssertEqual(elements[0].frame[0], 50 / Double(perPoint), accuracy: 0.01)
        XCTAssertEqual(elements[2].frame[2], 164 / Double(perPoint), accuracy: 0.01, "text 6 x 24 wide and 10 on each side")
        let image = try XCTUnwrap(elements[0].file)
        XCTAssertEqual(try Data(contentsOf: note.url.appendingPathComponent(image)), teal, "the image file as it was")
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.appendingPathComponent("page-2.pb").path))

        // Saved and opened again: the picture is still there.
        note.apply([0: [PageStroke(p: [10, 10, 20, 20], w: 2, c: [0, 0, 0])]], origin: nil)
        note.closeHistory()
        try note.saveNow()
        NoteDocument.saveQueue.sync {}
        let again = try NoteDocument(url: note.url)
        XCTAssertNotNil(again.overlayPage(1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.url.appendingPathComponent(
            try XCTUnwrap(again.toc.attachments.first { $0.id == overlay.attachment }).file).path))
    }

    // MARK: Made editable

    private func teal() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 200, height: 160), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }()).pngData { context in
            UIColor(red: 0, green: 0.5, blue: 0.5, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 160))
        }
    }

    /// The text box as FlowNote's own: where it was, its size, font, colour, margins.
    func testTextBoxKeepsItsLook() throws {
        let page = GoodnotesTestFile.Page(pdf: nil, size: a4, textBox: "文字ボックス")
        let (note, _) = try build(GoodnotesTestFile.make(pdfs: [], pages: [page]))
        let box = try XCTUnwrap(note.ink(0).compactMap(\.e).first)
        let k = 1000 / CGFloat(note.toc.unitWidth)
        XCTAssertEqual(CGFloat(box.x), 300 / perPoint * k, accuracy: 0.01)
        // Raised by as much as TextKit puts the first line lower than the picture did.
        let lower = GoodnotesElements.firstBaseline(box) - CTFontGetAscent(GoodnotesImport.Overlay.font(nil, size: CGFloat(box.text?.first?.size ?? 0)))
        XCTAssertGreaterThanOrEqual(lower, 0)
        XCTAssertEqual(CGFloat(box.y), (500 / perPoint - lower) * k, accuracy: 0.01)
        XCTAssertEqual(CGFloat(box.inset?[0] ?? 0), 10 / perPoint * k, accuracy: 0.01)
        let run = try XCTUnwrap(box.text?.first)
        XCTAssertEqual(run.font, "Helvetica Neue")
        XCTAssertEqual(run.c[0], 0.12, accuracy: 0.001)
        XCTAssertNil(box.r)
    }

    /// A note imported before: opened, its text box and image become elements once; the picture
    /// is drawn without them; reverted, the picture comes back and the elements go.
    func testNotesFromBeforeAreConvertedOnceAndCanBeReverted() throws {
        GoodnotesImport.convertsElements = false
        defer { GoodnotesImport.convertsElements = true }
        let page = GoodnotesTestFile.Page(pdf: nil, size: a4, image: 0, sticky: "付箋の文字", textBox: "文字ボックス")
        let folder = root.appendingPathComponent("old.flownote")
        _ = try GoodnotesImport.build(GoodnotesTestFile.make(pdfs: [], images: [teal()], pages: [page]), name: "前", into: folder)
        GoodnotesImport.convertsElements = true
        let oldOverlay = try XCTUnwrap(NoteFileStore.readTOC(at: folder).pages[0].overlay?.attachment)
        XCTAssertTrue(try NoteFileStore.readTOC(at: folder).pages[0].elements == nil)

        // As the app opens a note: in the background (never on the main thread).
        let prepared = expectation(description: "prepared")
        var failure: Error?
        NoteDocument.saveQueue.async {
            do { _ = try NoteDocument.prepare(folder) } catch { failure = error }
            prepared.fulfill()
        }
        wait(for: [prepared], timeout: 30)
        if let failure { throw failure }
        let marker = try XCTUnwrap(GoodnotesUpgrade.marker(folder))
        XCTAssertEqual(marker.state, "done")
        XCTAssertEqual(marker.kept, 1, "the sticky note stays a picture")
        let note = try NoteDocument(url: folder)
        XCTAssertEqual(note.ink(0).compactMap(\.e).map(\.isImage), [true, false])
        XCTAssertEqual(note.toc.pages[0].overlay?.attachment, marker.newOverlay)
        XCTAssertNotEqual(marker.newOverlay, oldOverlay)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(GoodnotesImport.elementsFile).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("imported/goodnotes/before/overlay.pdf").path))
        // The picture without them: the image's place is paper there now (the element draws it).
        let picture = try XCTUnwrap(note.overlayPage(0))
        let raster = raster(picture, region: CGRect(x: 0, y: 0, width: 595.28, height: 400), scale: 3)
        XCTAssertGreaterThan(raster.rgb(100 / perPoint, 90 / perPoint).first ?? 0, 250, "the image cut out of the picture")
        XCTAssertEqual(raster.dark(in: CGRect(x: 300 + 10, y: 500 + 10, width: 120, height: 30), perPoint: perPoint), 0,
                       "the text box's text is not in the picture")
        // Once: opened again, nothing changes.
        XCTAssertNil(GoodnotesUpgrade.runIfNeeded(folder))

        try GoodnotesUpgrade.revert(folder)
        let back = try NoteDocument(url: folder)
        XCTAssertTrue(back.ink(0).compactMap(\.e).isEmpty)
        XCTAssertEqual(back.toc.pages[0].overlay?.attachment, oldOverlay)
        XCTAssertEqual(GoodnotesUpgrade.marker(folder)?.state, "reverted")
        XCTAssertNil(GoodnotesUpgrade.runIfNeeded(folder), "not converted again")
    }

    /// The same page imported as pictures (before) and as FlowNote's own (after): it looks the
    /// same. The two pictures and their difference are saved when `FLOWNOTE_SCREEN_DIR` is set.
    func testConvertedElementsLookAsBefore() throws {
        let line = GoodnotesTestFile.Line(points: [CGPoint(x: 60, y: 900), CGPoint(x: 700, y: 900)], width: 4)
        let page = GoodnotesTestFile.Page(pdf: nil, size: a4, lines: [line], image: 0, textBox: "文字ボックス Text 123")
        func picture(_ converts: Bool) throws -> Raster {
            GoodnotesImport.convertsElements = converts
            defer { GoodnotesImport.convertsElements = true }
            let (note, _) = try build(GoodnotesTestFile.make(pdfs: [], images: [teal()], pages: [page]))
            let pdf = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note, pages: [0], width: .original))?.page(at: 0)?.pageRef)
            return raster(pdf, region: CGRect(x: 0, y: 0, width: 595.28, height: 600), scale: 2)
        }
        let before = try picture(false), after = try picture(true)
        let made = try XCTUnwrap(GoodnotesElements.textBox(frame: CGRect(x: 0, y: 0, width: 200, height: 40), text: "文字ボックス Text 123",
                                                         font: nil, fontSize: 12, textColor: nil, fill: nil, inset: 0, inkPerPoint: 1))
        print("GOODNOTES BASELINE: FlowNote \(GoodnotesElements.firstBaseline(made.element)) Core Text ascent \(CTFontGetAscent(GoodnotesImport.Overlay.font(nil, size: 12))) moved up \(-made.element.y)")
        XCTAssertEqual(before.width, after.width)
        var differ = 0, inked = 0
        var diff = [UInt8](repeating: 255, count: before.pixels.count)
        for y in 0..<before.height {
            for x in 0..<before.width {
                let i = (y * before.width + x) * 4
                let d = (0..<3).map { abs(Int(before.pixels[i + $0]) - Int(after.pixels[i + $0])) }.max() ?? 0
                if before.gray(x, y) < 250 || after.gray(x, y) < 250 { inked += 1 }
                if d > 64 { differ += 1; diff[i] = 230; diff[i + 1] = 0; diff[i + 2] = 0 }
                else if before.gray(x, y) < 250 { diff[i] = 180; diff[i + 1] = 180; diff[i + 2] = 180 }
            }
        }
        print("GOODNOTES BEFORE/AFTER: \(differ) of \(inked) drawn pixels differ by more than a quarter")
        if let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for (name, pixels) in [("goodnotes-1-before", before.pixels), ("goodnotes-2-after", after.pixels), ("goodnotes-3-diff", diff)] {
                if let png = Self.png(pixels, before.width, before.height) {
                    try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
                }
            }
        }
        XCTAssertLessThan(Double(differ), Double(inked) * 0.03, "the page looks as before")
    }

    private static func png(_ rgba: [UInt8], _ width: Int, _ height: Int) -> Data? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: image).pngData()
    }

    /// Goodnotes' reading of the handwriting comes in for the search, with where each word is.
    func testGoodnotesHandwritingIsSearched() throws {
        let word = CGRect(x: 200, y: 300, width: 110, height: 40)
        let pages = [GoodnotesTestFile.Page(pdf: nil, size: a4,
                                            lines: [GoodnotesTestFile.Line(points: [CGPoint(x: 200, y: 320), CGPoint(x: 300, y: 320)], width: 3)],
                                            words: [("微分", word), ("方程式", word.offsetBy(dx: 120, dy: 0))]),
                     GoodnotesTestFile.Page(pdf: nil, size: a4,
                                            lines: [GoodnotesTestFile.Line(points: [CGPoint(x: 10, y: 20), CGPoint(x: 90, y: 20)], width: 3)])]
        let (note, report) = try build(GoodnotesTestFile.make(pdfs: [], pages: pages))
        XCTAssertEqual(report.handwritingPages, 1)
        XCTAssertEqual(report.handwritingWords, 2)
        let hits = NoteSearch.search("方程", toc: note.toc)
        XCTAssertEqual(hits.map(\.pageIndex), [0])
        XCTAssertEqual(hits.first?.source, "goodnotes")
        let rect = try XCTUnwrap(hits.first?.rects.first)
        XCTAssertEqual(rect.minX, 320 / perPoint, accuracy: 0.5)
        XCTAssertEqual(rect.minY, 300 / perPoint, accuracy: 0.5)
        XCTAssertEqual(NoteSearch.search("微分方程式", toc: note.toc).count, 1, "across words")
        // Not read again (the same ink file); the page without Goodnotes' reading is marked.
        XCTAssertEqual(HandwritingIndex.shared.page(note.id, note.toc.pages[0].id)?.ink, note.toc.pages[0].ink)
        XCTAssertEqual(HandwritingReader.shared.marked[note.id], [note.toc.pages[1].id])
    }

    // MARK: Lines whose width changes

    /// FlowNote's strokes have one width each, so a pressure line becomes short strokes of
    /// near-equal width. Drawn, it must match the line drawn with its width changing all along
    /// (as Goodnotes does): no gap at the joints, nothing thicker there, no visible step.
    func testPressureLinesHaveNoVisibleJoints() throws {
        let straightPoints: [CGPoint] = (0...90).map { i -> CGPoint in CGPoint(x: 100 + CGFloat(i) * 10, y: 300) }
        let straightWidths: [CGFloat] = (0...90).map { i -> CGFloat in 2 + 18 * CGFloat(i) / 90 }
        let straight = GoodnotesTestFile.Line(points: straightPoints, width: 1, widths: straightWidths)
        let wavePoints: [CGPoint] = (0...180).map { i -> CGPoint in
            let x: CGFloat = 100 + CGFloat(i) * 5
            let y: CGFloat = 1000 + 80 * sin(x / 60)
            return CGPoint(x: x, y: y)
        }
        let waveWidths: [CGFloat] = (0...180).map { i -> CGFloat in
            let t: CGFloat = 0.5 + 0.5 * sin(CGFloat(i) * 5 / 37)
            return 3 + 12 * t
        }
        let wave = GoodnotesTestFile.Line(points: wavePoints, width: 1, widths: waveWidths)
        let data = GoodnotesTestFile.make(pdfs: [], pages: [.init(pdf: nil, size: a4, lines: [straight, wave])])
        let (note, _) = try build(data)
        XCTAssertGreaterThan(note.ink(0).count, 10, "split into many strokes")

        // The reference: each piece of the line with its own width, as Goodnotes draws it.
        let strokes = try GoodnotesFile.read(data).pages[0].elements.compactMap { element -> GoodnotesFile.Stroke? in
            if case .stroke(let stroke) = element { return stroke }
            return nil
        }
        let overlay = GoodnotesImport.Overlay()
        _ = overlay.begin(size: CGSize(width: 595.28, height: 841.89), scale: 1 / perPoint)
        for stroke in strokes { overlay.draw(stroke) }
        overlay.end()
        let reference = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: try XCTUnwrap(overlay.finish()) as CFData)!)?.page(at: 1))
        let flownote = try XCTUnwrap(PDFDocument(data: NoteExport.pdf(note, width: .original))?.page(at: 0)?.pageRef)

        let scale: CGFloat = 4
        for (name, region) in [("straight", CGRect(x: 40, y: 150, width: 520, height: 30)),
                               ("wave", CGRect(x: 40, y: 480, width: 520, height: 120))] {
            let want = raster(reference, region: region, scale: scale)
            let got = raster(flownote, region: region, scale: scale)
            // No gaps: inside the reference line (all 8 neighbours dark), FlowNote is dark too.
            var holes = 0, thick = 0
            for y in 1..<(want.height - 1) {
                for x in 1..<(want.width - 1) {
                    let inside = (-1...1).allSatisfy { dy in (-1...1).allSatisfy { dx in want.gray(x + dx, y + dy) < 128 } }
                    if inside, got.gray(x, y) >= 200 { holes += 1 }
                }
            }
            // Nothing thicker: no FlowNote ink more than 2 pixels (half a point) off the reference line.
            for y in 0..<got.height {
                for x in 0..<got.width where got.gray(x, y) < 128 {
                    let close = (-2...2).contains { dy in (-2...2).contains { dx in want.gray(x + dx, y + dy) < 128 } }
                    if !close { thick += 1 }
                }
            }
            XCTAssertEqual(holes, 0, "\(name): gaps")
            XCTAssertEqual(thick, 0, "\(name): thicker than the line")
        }

        // No step: across the straight line, the thickness column by column follows the
        // reference within a pixel and a half and never jumps.
        let region = CGRect(x: 100 / perPoint + 12, y: 150, width: 900 / perPoint - 24, height: 30)
        let want = raster(reference, region: region, scale: scale).columns()
        let got = raster(flownote, region: region, scale: scale).columns()
        var worst = 0, jump = 0
        for x in want.indices {
            worst = max(worst, abs(got[x] - want[x]))
            if x > 0 { jump = max(jump, abs(got[x] - got[x - 1])) }
        }
        XCTAssertLessThanOrEqual(worst, 2, "thickness off the reference (pixels at 4 per point)")
        XCTAssertLessThanOrEqual(jump, 2, "a step in the thickness (pixels at 4 per point)")
    }

    // MARK: Pictures as pixels

    private struct Raster {
        let width: Int, height: Int
        let pixels: [UInt8]       // RGBA, row 0 at the top
        let region: CGRect, scale: CGFloat

        func gray(_ x: Int, _ y: Int) -> Int {
            guard x >= 0, y >= 0, x < width, y < height else { return 255 }
            let i = (y * width + x) * 4
            return (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
        }

        /// The colour at a point of the page (points, y down).
        func rgb(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            let px = Int((x - region.minX) * scale), py = Int((y - region.minY) * scale)
            let i = (py * width + px) * 4
            return [Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2])]
        }

        /// Dark pixels in a rectangle given in Goodnotes units.
        func dark(in rect: CGRect, perPoint: CGFloat) -> Int {
            var count = 0
            let x0 = Int((rect.minX / perPoint - region.minX) * scale), x1 = Int((rect.maxX / perPoint - region.minX) * scale)
            let y0 = Int((rect.minY / perPoint - region.minY) * scale), y1 = Int((rect.maxY / perPoint - region.minY) * scale)
            for y in y0..<y1 { for x in x0..<x1 where gray(x, y) < 128 { count += 1 } }
            return count
        }

        /// Dark pixels in each column.
        func columns() -> [Int] {
            (0..<width).map { x in (0..<height).filter { gray(x, $0) < 128 }.count }
        }
    }

    /// `region` of a PDF page (points, y down) at `scale` pixels per point, on white.
    private func raster(_ page: CGPDFPage, region: CGRect, scale: CGFloat) -> Raster {
        let width = Int(region.width * scale), height = Int(region.height * scale)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let box = page.getBoxRect(.mediaBox)
        pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // Page y-up; the region's top-left at the bitmap's top-left.
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -region.minX, y: -(box.height - region.maxY))
            ctx.drawPDFPage(page)
        }
        return Raster(width: width, height: height, pixels: pixels, region: region, scale: scale)
    }
}
