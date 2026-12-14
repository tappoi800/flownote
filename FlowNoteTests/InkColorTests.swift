import Metal
import UIKit
import XCTest
@testable import FlowNote

/// The pen's colour over what is under it: a stroke written now shows the pen's colour whatever
/// the page has under it (a dark band, grey, a photo, white paper), on the screen and in an
/// exported PDF; where a stroke crosses itself it is no darker; strokes saved before (and the
/// lines brought in from Goodnotes) are still darkened, so a highlighter never hides the text
/// under it. Every PDF and picture here is made by the test.
final class InkColorTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!
    private var savedColor = 0
    private var savedWidth: Float = 0

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("InkColorTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        savedColor = PenSettings.shared.selectedColor
        savedWidth = PenSettings.shared.width
    }

    override func tearDownWithError() throws {
        RenderCore.captureForTesting = nil
        PenSettings.shared.selectColor(savedColor)
        PenSettings.shared.setWidth(savedWidth)
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - The page (PDF points, 595 x 842)

    static let navy = SIMD3<Float>(20, 30, 80) / 255
    static let grey = SIMD3<Float>(128, 128, 128) / 255
    /// Bands, top to bottom: navy, grey, a made-up photo (a coloured gradient with speckles),
    /// white paper. A black block (standing for printed text) in the white band.
    static let bands: [(name: String, top: CGFloat, bottom: CGFloat)] = [
        ("紺", 40, 180), ("灰色", 200, 340), ("写真", 360, 500), ("白", 520, 660),
    ]
    static let textBlock = CGRect(x: 380, y: 700, width: 160, height: 60)

    static func pagePDF() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            ctx.beginPage()
            let cg = ctx.cgContext
            func fill(_ c: SIMD3<Float>, _ r: CGRect) {
                cg.setFillColor(CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1))
                cg.fill(r)
            }
            fill(navy, CGRect(x: 0, y: 40, width: 595, height: 140))
            fill(grey, CGRect(x: 0, y: 200, width: 595, height: 140))
            // The "photo": a gradient from brown to teal with a pattern of light and dark specks.
            for i in 0..<60 {
                let t = Float(i) / 59
                fill(SIMD3(0.55 - 0.4 * t, 0.35 + 0.2 * t, 0.2 + 0.4 * t), CGRect(x: CGFloat(i) * 10, y: 360, width: 10, height: 140))
            }
            for k in 0..<400 {
                let x = CGFloat((k * 97) % 595), y = 360 + CGFloat((k * 53) % 140)
                fill(k % 2 == 0 ? SIMD3(0.9, 0.85, 0.7) : SIMD3(0.1, 0.12, 0.1), CGRect(x: x, y: y, width: 3, height: 3))
            }
            fill(SIMD3(0, 0, 0), textBlock)
        }
    }

    // MARK: - Helpers

    private func openEditor(_ note: NoteDocument) -> (InkNoteViewController, UIWindow) {
        let editor = InkNoteViewController(note: note)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        // Narrow enough for the whole page to be on the screen at fit width.
        window.frame = CGRect(x: 0, y: 0, width: 760, height: 1376)
        window.rootViewController = editor
        window.isHidden = false
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        // The pen (the editor opens with the tool used last, which another test may have left).
        editor.setToolForTesting(.pen)
        return (editor, window)
    }

    /// Canvas point of a page point (PDF points) on page 0.
    private func canvas(_ editor: InkNoteViewController, _ note: NoteDocument, _ p: CGPoint) -> CGPoint {
        let k = 1000 / note.toc.unitWidth
        let r = editor.canvasRectForTesting(page: 0, pageUnits: CGRect(x: p.x * k, y: p.y * k, width: 0, height: 0))
        return r.origin
    }

    private func write(_ editor: InkNoteViewController, _ points: [CGPoint]) {
        editor.handle(.down, [.init(location: points[0], time: 1)])
        for (i, p) in points.enumerated().dropFirst() {
            editor.handle(.move, [.init(location: p, time: 1 + Double(i) / 240)])
        }
        editor.handle(.up, [.init(location: points.last!, time: 1 + Double(points.count) / 240)])
        // The stroke goes in once the scratch-out test (off the main thread) is done.
        editor.finishLiftsForTesting()
    }

    /// A straight line from a to b (canvas units) in many samples.
    private func line(_ a: CGPoint, _ b: CGPoint, samples: Int = 60) -> [CGPoint] {
        (0...samples).map { i in
            let t = CGFloat(i) / CGFloat(samples)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    /// The next frames drawn: waits until `ready` says the frame is the one wanted.
    private func frame(_ editor: InkNoteViewController, until ready: (Frame) -> Bool, timeout: TimeInterval = 10) throws -> Frame {
        let lock = NSLock()
        var latest: MTLTexture?
        RenderCore.captureForTesting = { texture in
            lock.lock()
            latest = texture
            lock.unlock()
        }
        let end = Date().addingTimeInterval(timeout)
        var last: Frame?
        while Date() < end {
            editor.redrawForTesting()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            lock.lock()
            let texture = latest
            latest = nil
            lock.unlock()
            if let texture {
                let f = Frame(texture)
                last = f
                if ready(f) { return f }
            }
        }
        return try XCTUnwrap(last, "no frame was drawn")
    }

    struct Frame {
        let width: Int, height: Int
        let bytes: [UInt8]  // BGRA

        init(_ texture: MTLTexture) {
            width = texture.width
            height = texture.height
            var data = [UInt8](repeating: 0, count: width * height * 4)
            texture.getBytes(&data, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            bytes = data
        }

        func rgb(_ p: CGPoint) -> SIMD3<Float> {
            let x = max(0, min(width - 1, Int(p.x))), y = max(0, min(height - 1, Int(p.y)))
            let i = (y * width + x) * 4
            return SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255
        }
    }

    private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float = 4 / 255) -> Bool {
        max(Swift.abs(a.x - b.x), Swift.abs(a.y - b.y), Swift.abs(a.z - b.z)) <= tolerance
    }

    private func text(_ c: SIMD3<Float>) -> String {
        "(\(Int((c.x * 255).rounded())), \(Int((c.y * 255).rounded())), \(Int((c.z * 255).rounded())))"
    }

    /// Page 1 of a PDF drawn at `scale` pixels per point (sRGB, BGRA bytes as `Frame`).
    private func exported(_ pdf: Data, scale: CGFloat) throws -> (rgb: (CGPoint) -> SIMD3<Float>, size: CGSize) {
        let doc = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: pdf as CFData)!))
        let page = try XCTUnwrap(doc.page(at: 1))
        let box = page.getBoxRect(.mediaBox)
        let w = Int(box.width * scale), h = Int(box.height * scale)
        var data = [UInt8](repeating: 255, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        data.withUnsafeMutableBytes { raw in
            let cg = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
            cg.scaleBy(x: scale, y: scale)
            cg.drawPDFPage(page)
        }
        let rgb: (CGPoint) -> SIMD3<Float> = { p in
            // Page points (y down from the top) -> bitmap rows (the context's y is up, rows go down).
            let x = max(0, min(w - 1, Int(p.x * scale))), y = max(0, min(h - 1, Int(p.y * scale)))
            let i = (y * w + x) * 4
            return SIMD3(Float(data[i + 2]), Float(data[i + 1]), Float(data[i])) / 255
        }
        return (rgb, box.size)
    }

    // MARK: - Tests

    func testThePensColourShowsOverEveryBackgroundOnScreenAndInThePDF() throws {
        let url = try library.create(title: "ペンの色", pdf: Self.pagePDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        let settings = PenSettings.shared
        settings.setWidth(PenSettings.width(millimetres: 1.2))
        // Red, blue, green (the pen's built-in colours).
        let pens: [(name: String, index: Int)] = [("赤", 0), ("青", 1), ("緑", 3)]
        var checks: [(band: String, pen: String, color: SIMD3<Float>, middle: CGPoint)] = []  // middle: page points
        for band in Self.bands {
            let y = (band.top + band.bottom) / 2
            for (i, pen) in pens.enumerated() {
                settings.selectColor(pen.index)
                let x0 = 40 + CGFloat(i) * 185, x1 = x0 + 150
                write(editor, line(canvas(editor, note, CGPoint(x: x0, y: y)), canvas(editor, note, CGPoint(x: x1, y: y))))
                checks.append((band.name, pen.name, settings.color, CGPoint(x: (x0 + x1) / 2, y: y)))
            }
        }
        // A stroke that goes over itself (there and back, a little lower) on the navy band and on white.
        settings.selectColor(0)
        let red = settings.color
        var overlaps: [CGPoint] = []
        for y in [CGFloat(80), 600] {
            let a = canvas(editor, note, CGPoint(x: 120, y: y)), b = canvas(editor, note, CGPoint(x: 470, y: y))
            let c = canvas(editor, note, CGPoint(x: 120, y: y + 1.2))
            write(editor, line(a, b) + line(b, c).dropFirst())
            overlaps.append(CGPoint(x: 300, y: y + 0.6))
        }
        editor.syncForTesting()

        XCTAssertEqual(note.ink(0).count, checks.count + overlaps.count, "every line written is in the note")
        XCTAssertTrue(note.ink(0).allSatisfy(\.paints), "written now: painted")

        // On the screen: the middle of each line is the pen's colour. Waited for until the page's
        // pictures (drawn in the background, in pieces) are all there, or 10 s.
        let probe = canvas(editor, note, CGPoint(x: 590, y: 110))  // navy, no ink
        let photo = canvas(editor, note, CGPoint(x: 590, y: 430))  // the photo, no ink
        let shown = try frame(editor) { f in
            self.near(f.rgb(editor.framePixelForTesting(probe, frameWidth: f.width)), Self.navy, 6 / 255)
                && !self.near(f.rgb(editor.framePixelForTesting(photo, frameWidth: f.width)), SIMD3(1, 1, 1), 6 / 255)
                && checks.allSatisfy { check in
                    self.near(f.rgb(editor.framePixelForTesting(self.canvas(editor, note, check.middle), frameWidth: f.width)), check.color)
                }
        }
        var failures: [String] = []
        for check in checks {
            let p = editor.framePixelForTesting(canvas(editor, note, check.middle), frameWidth: shown.width)
            let got = shown.rgb(p)
            if !near(got, check.color) {
                failures.append("画面: \(check.band)の上の\(check.pen) \(text(got))、ペンの色 \(text(check.color))")
            }
        }
        // Where the stroke goes over itself: the pen's colour, and nothing darker than it around.
        for (n, o) in overlaps.enumerated() {
            let centre = editor.framePixelForTesting(canvas(editor, note, o), frameWidth: shown.width)
            if !near(shown.rgb(centre), red) {
                failures.append("画面: 重なったところ \(text(shown.rgb(centre)))、ペンの色 \(text(red))")
            }
            // On white (the second), the edges go from the pen's colour to white: never darker.
            guard n == 1 else { continue }
            for dy in -8...8 {
                let c = shown.rgb(CGPoint(x: centre.x, y: centre.y + CGFloat(dy)))
                if c.x + 3 / 255 < red.x {
                    failures.append("画面: 重なったところの縁が濃い \(text(c))（ペンの色 \(text(red))）")
                    break
                }
            }
        }

        // The exported PDF: the same.
        let pdf = NoteExport.pdf(note)
        let page = try exported(pdf, scale: 4)
        let k = page.size.width / 595
        for check in checks {
            let got = page.rgb(CGPoint(x: check.middle.x * k, y: check.middle.y * k))
            if !near(got, check.color, 5 / 255) {
                failures.append("PDF: \(check.band)の上の\(check.pen) \(text(got))、ペンの色 \(text(check.color))")
            }
        }
        for o in overlaps {
            let got = page.rgb(CGPoint(x: o.x * k, y: o.y * k))
            if !near(got, red, 5 / 255) { failures.append("PDF: 重なったところ \(text(got))、ペンの色 \(text(red))") }
        }
        print("INK COLOR checked \(checks.count) lines and \(overlaps.count) overlaps; failures: \(failures.count)")
        for f in failures { print("INK COLOR FAIL \(f)") }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// Strokes saved before (no `m`) and Goodnotes lines: darkened as before. A light highlighter
    /// line over the black block leaves it black (on the screen and in the PDF); the same red
    /// darkened over navy is nearly black: the look the pens had before this change.
    func testSavedAndImportedStrokesStillDarken() throws {
        let url = try library.create(title: "蛍光ペン", pdf: Self.pagePDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let k = Float(1000 / note.toc.unitWidth)
        let highlighter = SIMD3<Float>(1, 0.93, 0.45)
        let red = InkColors.all[0].rgb
        func stroke(_ y: Float, _ x0: Float, _ x1: Float, _ c: SIMD3<Float>, width: Float) -> PageStroke {
            PageStroke(p: stride(from: x0, through: x1, by: 4).flatMap { [$0 * k, y * k] }, w: width * k, c: [c.x, c.y, c.z])
        }
        let textY = Float(Self.textBlock.midY)
        note.apply([0: [stroke(textY, 340, 560, highlighter, width: 20), stroke(110, 60, 260, red, width: 4)]], origin: nil)
        XCTAssertTrue(note.ink(0).allSatisfy { !$0.paints }, "strokes with no m are darkened")
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        let onText = canvas(editor, note, CGPoint(x: Self.textBlock.midX, y: CGFloat(textY)))
        let onWhite = canvas(editor, note, CGPoint(x: 350, y: CGFloat(textY)))
        let onNavy = canvas(editor, note, CGPoint(x: 160, y: 110))
        let expectedOnNavy = pointwiseMin(red, Self.navy)
        // Waited for until the page's pictures (drawn in the background, in pieces) are there.
        let shown = try frame(editor) { f in
            self.near(f.rgb(editor.framePixelForTesting(onWhite, frameWidth: f.width)), highlighter, 6 / 255)
                && self.near(f.rgb(editor.framePixelForTesting(onNavy, frameWidth: f.width)), expectedOnNavy, 6 / 255)
                && max(f.rgb(editor.framePixelForTesting(onText, frameWidth: f.width)).max(), 0) <= 8 / 255
        }
        var failures: [String] = []
        let text = shown.rgb(editor.framePixelForTesting(onText, frameWidth: shown.width))
        if max(text.x, max(text.y, text.z)) > 8 / 255 { failures.append("画面: 蛍光ペンの下の文字が \(self.text(text))（黒のまま）") }
        let white = shown.rgb(editor.framePixelForTesting(onWhite, frameWidth: shown.width))
        if !near(white, highlighter) { failures.append("画面: 白の上の蛍光ペン \(self.text(white))") }
        let navy = shown.rgb(editor.framePixelForTesting(onNavy, frameWidth: shown.width))
        if !near(navy, expectedOnNavy) {
            failures.append("画面: 前の描き方の赤が紺の上で \(self.text(navy))、暗いほうを残すと \(self.text(expectedOnNavy))")
        }
        print("INK COLOR old red over navy \(self.text(navy)) (pen \(self.text(red)), navy \(self.text(Self.navy)))")

        let page = try exported(NoteExport.pdf(note), scale: 4)
        let s = page.size.width / 595
        let pdfText = page.rgb(CGPoint(x: Self.textBlock.midX * s, y: CGFloat(textY) * s))
        if max(pdfText.x, max(pdfText.y, pdfText.z)) > 8 / 255 { failures.append("PDF: 蛍光ペンの下の文字が \(self.text(pdfText))") }
        let pdfNavy = page.rgb(CGPoint(x: 160 * s, y: 110 * s))
        if !near(pdfNavy, expectedOnNavy, 6 / 255) { failures.append("PDF: 前の描き方の赤が紺の上で \(self.text(pdfNavy))") }
        for f in failures { print("INK COLOR FAIL \(f)") }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// The key that tells the two apart is optional: strokes written now carry it, files without
    /// it read as before, and the Goodnotes import writes none.
    func testThePaintKeyIsOptional() throws {
        let old = #"{"formatVersion":2,"strokes":[{"p":[0,0,10,10],"w":2,"c":[1,0,0]}]}"#
        let file = try JSONDecoder().decode(PageInkFile.self, from: Data(old.utf8))
        XCTAssertFalse(file.strokes[0].paints)
        var painted = file.strokes[0]
        painted.m = PageStroke.paintMode
        let data = try NoteFormat.encoder().encode(PageInkFile(strokes: [painted]))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""m":1"#))
        XCTAssertTrue(try JSONDecoder().decode(PageInkFile.self, from: data).strokes[0].paints)
    }
}
