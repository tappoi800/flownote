import Metal
import UIKit
import XCTest
@testable import FlowNote

/// Text selected with a finger (a PDF page's text, a text box's), web links in text boxes and in
/// the PDF. The note's PDF and every text are made here (`TextSelectProbe.demoPDF`). Frames saved
/// as pictures when `FLOWNOTE_SCREEN_DIR` is set ("TEXTSELECT ..." printed).
final class TextSelectionTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TextSelectionTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        InkNoteViewController.notesLinksOnly = true
        InkClipboard.shared.clear()
        TextSettings.shared.resetForTesting()
    }

    override func tearDownWithError() throws {
        RenderCore.captureForTesting = nil
        InkClipboard.shared.clear()
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private func spin(_ seconds: TimeInterval = 0.1) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func open(_ title: String) throws -> (InkNoteViewController, UIWindow, NoteDocument) {
        let url = try library.create(title: title, pdf: TextSelectProbe.demoPDF())
        let note = try library.open(url)
        let editor = InkNoteViewController(note: note)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        editor.setToolForTesting(.pen)
        let end = Date().addingTimeInterval(8)
        while editor.pdfTextForTesting(0) == nil, Date() < end { spin(0.05) }
        XCTAssertNotNil(editor.pdfTextForTesting(0), "the page's text was read")
        return (editor, window, note)
    }

    /// The canvas point in the middle of `word` (first line) in `text`.
    private func middle(_ text: SelectableText, _ word: String, file: StaticString = #filePath, line: UInt = #line) throws -> CGPoint {
        let range = text.string.range(of: word)
        XCTAssertNotEqual(range.location, NSNotFound, "\(word) is in the text", file: file, line: line)
        let r = try XCTUnwrap(text.lineRects(range).first, file: file, line: line)
        return CGPoint(x: r.midX, y: r.midY).applying(text.toCanvas)
    }

    /// The selection as the text interaction draws it is where the text's characters are, corner
    /// by corner (on screen, turned with a box).
    private func checkSelectionOnText(_ editor: InkNoteViewController, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let drawn = editor.textSelectionQuadsForTesting
        let text = editor.textCharacterQuadsForTesting(editor.textSelectionRangeForTesting)
        XCTAssertEqual(drawn.count, text.count, "\(name): one rectangle a line", file: file, line: line)
        var worst: CGFloat = 0
        for (a, b) in zip(drawn, text) {
            for (p, q) in zip(a, b) { worst = max(worst, hypot(p.x - q.x, p.y - q.y)) }
        }
        print("TEXTSELECT \(name): '\(editor.selectedTextForTesting ?? "")' \(drawn.count) line(s), corners off by at most \(String(format: "%.2f", worst)) pt; first \(drawn.first ?? [])")
        XCTAssertLessThan(worst, 0.5, "\(name): the selection lies on the text", file: file, line: line)
    }

    struct Frame {
        let width: Int, height: Int
        let bytes: [UInt8]  // BGRA

        func rgb(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = (y * width + x) * 4
            return SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255
        }

        func count(in rect: CGRect, _ match: (SIMD3<Float>) -> Bool) -> Int {
            let r = rect.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !r.isNull, r.width >= 1, r.height >= 1 else { return 0 }
            var n = 0
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) where match(rgb(x, y)) { n += 1 }
            }
            return n
        }

        /// The frame with `outlines` (frame pixels) drawn over it in red.
        func png(outlines: [CGRect] = []) -> Data? {
            var rgba = [UInt8](repeating: 255, count: width * height * 4)
            for i in stride(from: 0, to: bytes.count, by: 4) {
                rgba[i] = bytes[i + 2]
                rgba[i + 1] = bytes[i + 1]
                rgba[i + 2] = bytes[i]
            }
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let cg = CGContext(data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            cg.translateBy(x: 0, y: CGFloat(height))
            cg.scaleBy(x: 1, y: -1)
            cg.setStrokeColor(red: 1, green: 0, blue: 0, alpha: 1)
            cg.setLineWidth(2)
            for r in outlines { cg.stroke(r) }
            guard let image = cg.makeImage() else { return nil }
            return UIImage(cgImage: image).pngData()
        }
    }

    private func frame(_ editor: InkNoteViewController, until ready: (Frame) -> Bool) -> Frame? {
        let lock = NSLock()
        var latest: MTLTexture?
        RenderCore.captureForTesting = { texture in
            lock.lock()
            latest = texture
            lock.unlock()
        }
        defer { RenderCore.captureForTesting = nil }
        let end = Date().addingTimeInterval(6)
        var last: Frame?
        while Date() < end {
            editor.redrawForTesting()
            spin(0.05)
            lock.lock()
            let texture = latest
            latest = nil
            lock.unlock()
            if let texture {
                var data = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
                texture.getBytes(&data, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
                let f = Frame(width: texture.width, height: texture.height, bytes: data)
                last = f
                if ready(f) { return f }
            }
        }
        return last
    }

    /// A rectangle in this view's points, in frame pixels.
    private func pixels(_ editor: InkNoteViewController, _ r: CGRect, frameWidth: Int) -> CGRect {
        let a = editor.framePixelForTesting(editor.canvasForScreenPointForTesting(CGPoint(x: r.minX, y: r.minY)), frameWidth: frameWidth)
        let b = editor.framePixelForTesting(editor.canvasForScreenPointForTesting(CGPoint(x: r.maxX, y: r.maxY)), frameWidth: frameWidth)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func save(_ f: Frame, _ name: String, outlines: [CGRect] = []) {
        guard let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"], let png = f.png(outlines: outlines) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func isDark(_ c: SIMD3<Float>) -> Bool { max(c.x, max(c.y, c.z)) < 0.35 }
    private func isBlue(_ c: SIMD3<Float>) -> Bool { c.z > 0.6 && c.x < 0.35 && c.y < 0.7 && c.z - c.x > 0.4 }

    /// A text box written with `text` at a point of page 0 (fractions of the page), the pen again.
    private func writeBox(_ editor: InkNoteViewController, _ text: String, at fx: CGFloat, _ fy: CGFloat) throws -> BoxText {
        let page = editor.pageFrameForTesting(0)
        editor.setToolForTesting(.text)
        editor.tapForTesting(at: CGPoint(x: page.minX + page.width * fx, y: page.minY + page.height * fy), pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting)
        editor.typeForTesting(text)
        editor.endTextEditingForTesting()
        editor.setToolForTesting(.pen)
        return try XCTUnwrap(editor.lastBoxTextForTesting)
    }

    // MARK: - Selecting

    func testThePDFsTextIsSelectedOnItsCharactersAtAnyZoomAndCopied() throws {
        let (editor, window, _) = try open("PDFの文字")
        defer { window.isHidden = true }
        let pdf = try XCTUnwrap(editor.pdfTextForTesting(0))
        XCTAssertTrue(pdf.string.contains(TextSelectProbe.pdfWord), "PDFKit reads the page's text: \(pdf.string)")

        let word = try middle(pdf, TextSelectProbe.pdfWord)
        XCTAssertTrue(editor.selectTextForTesting(at: word), "text under the finger")
        XCTAssertEqual(editor.selectedTextForTesting, TextSelectProbe.pdfWord, "the word")
        checkSelectionOnText(editor, "pdf word")
        // The text drawn on the page is inside the selection, nothing of it above or below.
        let rect = try XCTUnwrap(editor.textSelectionQuadsForTesting.first).reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        let f = try XCTUnwrap(frame(editor) { self.count($0, editor, rect, isDark) > 40 })
        let inside = count(f, editor, rect, isDark)
        let above = count(f, editor, rect.offsetBy(dx: 0, dy: -rect.height), isDark)
        let below = count(f, editor, rect.offsetBy(dx: 0, dy: rect.height), isDark)
        print("TEXTSELECT pdf word pixels: inside \(inside), above \(above), below \(below)")
        save(f, "s1-pdf-word", outlines: [pixels(editor, rect, frameWidth: f.width)])
        XCTAssertGreaterThan(inside, 40, "the word's letters are in the selection")
        XCTAssertLessThan(above + below, inside / 10, "and not above or below it")

        // Widened to the whole line (as a handle dragged), then a Japanese word.
        let line = pdf.string.range(of: "The \(TextSelectProbe.pdfWord) brown fox jumps over the lazy dog.")
        XCTAssertTrue(editor.selectTextForTesting(at: word, range: line))
        checkSelectionOnText(editor, "pdf line")
        let ja = try middle(pdf, TextSelectProbe.pdfJapanese)
        XCTAssertTrue(editor.selectTextForTesting(at: ja, range: pdf.string.range(of: TextSelectProbe.pdfJapanese)))
        XCTAssertEqual(editor.selectedTextForTesting, TextSelectProbe.pdfJapanese)
        checkSelectionOnText(editor, "pdf japanese")

        // Copied: on the clipboard.
        editor.copySelectedTextForTesting()
        XCTAssertEqual(UIPasteboard.general.string, TextSelectProbe.pdfJapanese, "copied")

        // Zoomed in: still on the text (the handles keep their size: the view is not scaled).
        XCTAssertTrue(editor.selectTextForTesting(at: word))
        editor.setZoomForTesting(2.5)
        editor.contentOffsetForTesting = CGPoint(x: max(word.x * 2.5 - 300, 0), y: max(word.y * 2.5 - 400, 0))
        spin(0.3)
        XCTAssertEqual(editor.selectedTextForTesting, TextSelectProbe.pdfWord, "kept while zooming and scrolling")
        checkSelectionOnText(editor, "pdf word zoomed")
        let zoomed = try XCTUnwrap(editor.textSelectionQuadsForTesting.first).reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        XCTAssertGreaterThan(zoomed.width, rect.width * 2, "as big as the zoomed text")
        let g = try XCTUnwrap(frame(editor) { self.count($0, editor, zoomed, isDark) > 200 })
        save(g, "s2-pdf-word-zoomed", outlines: [pixels(editor, zoomed, frameWidth: g.width)])
        let zin = count(g, editor, zoomed, isDark), zabove = count(g, editor, zoomed.offsetBy(dx: 0, dy: -zoomed.height), isDark)
        print("TEXTSELECT pdf word zoomed pixels: inside \(zin), above \(zabove)")
        XCTAssertGreaterThan(zin, 200)
        XCTAssertLessThan(zabove, zin / 10)
    }

    private final class Held: UITouch {
        let kind: UITouch.TouchType
        init(_ kind: UITouch.TouchType) {
            self.kind = kind
            super.init()
        }
        override var type: UITouch.TouchType { kind }
    }

    private final class Event: UIEvent {
        let kind: UIEvent.EventType, touches: Set<UITouch>
        init(_ kind: UIEvent.EventType, _ touch: UITouch.TouchType) {
            self.kind = kind
            touches = [Held(touch)]
            super.init()
        }
        override var type: UIEvent.EventType { kind }
        override var allTouches: Set<UITouch>? { touches }
    }

    private func hit(_ editor: InkNoteViewController, _ c: CGPoint, _ event: UIEvent?) -> UIView? {
        let text = editor.textSelection
        return text.hitTest(text.convert(editor.screenPointForTesting(c), from: editor.view), with: event)
    }

    /// Nothing on the view that could show a cursor (its own watch for fingers only), and no text.
    private func checkBare(_ editor: InkNoteViewController, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = editor.textSelection
        XCTAssertEqual(text.interactions.map { String(describing: type(of: $0)) }, [], when, file: file, line: line)
        XCTAssertEqual(text.gestureRecognizers?.count, 1, when, file: file, line: line)
        XCTAssertFalse(text.isReady, when, file: file, line: line)
        XCTAssertFalse(text.canBecomeFirstResponder, when, file: file, line: line)
        XCTAssertNil(text.closestPosition(to: .zero), when, file: file, line: line)
    }

    /// Anything but a touch: not found, whatever is held (the Pencil, a pointer, nothing known).
    private func checkOnlyTouchesFind(_ editor: InkNoteViewController, _ c: CGPoint, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(hit(editor, c, nil), when, file: file, line: line)
        for kind in [UITouch.TouchType.pencil, .indirectPointer, .direct] {
            XCTAssertNil(hit(editor, c, Event(.hover, kind)), when, file: file, line: line)
        }
        XCTAssertNil(hit(editor, c, Event(.scroll, .indirectPointer)), when, file: file, line: line)
    }

    /// The text interaction is there for a finger and for selected text only (PDF and box).
    func testNothingIsOnTheTextUntilAFingerTouchesIt() throws {
        let (editor, window, _) = try open("かざし")
        defer { window.isHidden = true }
        let text = editor.textSelection
        checkBare(editor, "at first")
        let box = try writeBox(editor, "Hello selection world", at: 0.1, 0.5)
        let pdf = try XCTUnwrap(editor.pdfTextForTesting(0))
        for (name, source, word) in [("pdf", pdf as SelectableText, TextSelectProbe.pdfWord), ("box", box, "selection")] {
            let c = try middle(source, word)
            checkOnlyTouchesFind(editor, c, name)
            checkBare(editor, "\(name): held over")

            // A finger: found, the interaction there with its gestures, for fingers only.
            XCTAssertTrue(hit(editor, c, Event(.touches, .direct)) === text, name)
            XCTAssertTrue(text.isReady, name)
            XCTAssertTrue(text.interactions.contains { $0 is UITextInteraction }, name)
            XCTAssertGreaterThan(text.gestureRecognizers?.count ?? 0, 1, "\(name): the long press's gestures")
            for g in text.gestureRecognizers ?? [] {
                XCTAssertEqual(g.allowedTouchTypes, [NSNumber(value: UITouch.TouchType.direct.rawValue)], "\(name) \(g)")
            }
            for case let pointer as UIPointerInteraction in text.interactions { XCTAssertFalse(pointer.isEnabled, name) }
            text.fingerForTesting(down: true)
            XCTAssertEqual(text.caretRect(for: text.beginningOfDocument).width, 2, "\(name): a finger's caret (the magnifier's)")
            spin(TextSelectionView.lingers + 0.2)
            XCTAssertTrue(text.isReady, "\(name): as long as the finger is down")

            // Selected, the finger lifted: it stays; the Pencil held over it finds nothing.
            XCTAssertTrue(editor.selectTextForTesting(at: c))
            text.fingerForTesting(down: false)
            spin(TextSelectionView.lingers + 0.2)
            XCTAssertTrue(text.isReady, "\(name): text is selected")
            XCTAssertEqual(editor.selectedTextForTesting, word)
            checkOnlyTouchesFind(editor, c, "\(name) selected")
            let caret = text.caretRect(for: text.beginningOfDocument)
            XCTAssertEqual(caret.width, 0, "\(name): no caret to see")
            XCTAssertGreaterThan(caret.height, 0, name)
            let at = text.convert(editor.screenPointForTesting(c), from: editor.view)
            XCTAssertNotNil(text.closestPosition(to: at), name)
            text.penMoved(to: text.convert(at, to: text.superview))
            XCTAssertNil(text.closestPosition(to: at), "\(name): none for the Pencil held over it")
            text.penLeft()
            XCTAssertEqual(text.selectionRects(for: try XCTUnwrap(text.selectedTextRange)).count, 1, "\(name): the handles' rectangles")

            // The selection ended: all gone.
            text.clear()
            checkBare(editor, "\(name): the selection ended")
            checkOnlyTouchesFind(editor, c, "\(name) ended")
        }

        // A finger that selected nothing: gone a moment after it lifts (a second tap may come).
        spin(0.2)  // (the Pencil was here a moment ago)
        let c = try middle(pdf, TextSelectProbe.pdfWord)
        XCTAssertNotNil(hit(editor, c, Event(.touches, .direct)))
        text.fingerForTesting(down: true)
        text.fingerForTesting(down: false)
        XCTAssertTrue(text.isReady)
        spin(TextSelectionView.lingers + 0.2)
        checkBare(editor, "after a tap")
        // At once when the Pencil comes; and also when the touch never came.
        XCTAssertNotNil(hit(editor, c, Event(.touches, .direct)))
        text.fingerForTesting(down: true)
        text.fingerForTesting(down: false)
        text.penMoved(to: .zero)
        checkBare(editor, "the Pencil came")
        text.penLeft()
        XCTAssertNotNil(hit(editor, c, Event(.touches, .direct)))
        spin(TextSelectionView.lingers + 0.2)
        checkBare(editor, "no touch came")
    }

    /// A finger put down at `c` (as iOS: the hit test, the page's tap, the touch), `during` while
    /// it is down, lifted: the page's tap recognized too.
    private func touch(_ editor: InkNoteViewController, _ c: CGPoint, during: () -> Void = {}) {
        let text = editor.textSelection
        _ = hit(editor, c, Event(.touches, .direct))
        editor.tapLandedForTesting(at: c)
        text.fingerForTesting(down: true)
        during()
        text.fingerForTesting(down: false)
        editor.tapEndedForTesting(at: c)
    }

    /// A finger put down on the selection or a handle never ends it, whatever it or iOS does;
    /// one put down elsewhere does.
    func testOnlyAFingerPutDownOffTheSelectionEndsIt() throws {
        let (editor, window, _) = try open("つまみ")
        defer { window.isHidden = true }
        let text = editor.textSelection
        let box = try writeBox(editor, "I select a word here", at: 0.02, 0.5)
        let pdf = try XCTUnwrap(editor.pdfTextForTesting(0))
        let page = editor.pageFrameForTesting(0)
        let away = CGPoint(x: page.midX, y: page.minY + page.height * 0.85)
        // A word; the text's first (left edge); one letter (the handles lie on each other).
        for (name, source, range) in [("pdf", pdf as SelectableText, pdf.string.range(of: TextSelectProbe.pdfWord)),
                                      ("line start", pdf, pdf.string.range(of: "The")),
                                      ("box", box, box.string.range(of: "select")),
                                      ("one letter", box, NSRange(location: 0, length: 1))] {
            func pick() throws {
                let r = try XCTUnwrap(source.lineRects(range).first)
                XCTAssertTrue(editor.selectTextForTesting(at: CGPoint(x: r.midX, y: r.midY).applying(source.toCanvas), range: range), name)
            }
            func canvas(_ p: CGPoint) -> CGPoint { editor.canvasForScreenPointForTesting(text.convert(p, to: editor.view)) }
            try pick()
            let line = try XCTUnwrap(text.selectionRectsNow.first)
            let left = CGPoint(x: line.minX - 6, y: line.minY - 8), right = CGPoint(x: line.maxX + 6, y: line.maxY + 8)
            XCTAssertEqual(text.place(at: left), .handle, name)
            XCTAssertEqual(text.place(at: right), .handle, name)
            XCTAssertTrue(text.place(at: CGPoint(x: line.midX, y: line.midY)).keeps, name)
            XCTAssertEqual(text.place(at: CGPoint(x: line.midX, y: line.maxY + 60)), .outside, name)

            for (where_, p) in [("left", left), ("right", right), ("middle", CGPoint(x: line.midX, y: line.midY))] {
                let c = canvas(p)
                // Nothing changed while it was down.
                touch(editor, c)
                XCTAssertEqual(text.selectedRangeNow, range, "\(name) \(where_): touched only")
                // iOS ends it while the finger is down, and after it lifted.
                touch(editor, c) {
                    text.selectedTextRange = nil
                    text.selectedTextRange = TextSelectionView.Span(range.location, range.location)
                }
                text.selectedTextRange = nil
                XCTAssertEqual(text.selectedRangeNow, range, "\(name) \(where_): kept")
                spin(0.1)
                text.selectedTextRange = nil
                XCTAssertEqual(text.selectedRangeNow, range, "\(name) \(where_): kept a moment later")
                XCTAssertTrue(text.isFirstResponder, "\(name) \(where_): the handles are active")
                XCTAssertTrue(try XCTUnwrap(text.lastNoteForTesting).contains("残した"))
            }

            // Moved, empty on the way (one handle passes the other), ended by iOS: the last range.
            let last = NSRange(location: range.location, length: range.length + 2)
            touch(editor, canvas(right)) {
                text.selectedTextRange = TextSelectionView.Span(range.location, range.location)
                XCTAssertEqual(text.selectedRangeNow, range, name)
                text.selectedTextRange = TextSelectionView.Span(last.location, NSMaxRange(last))
                text.selectedTextRange = nil
            }
            XCTAssertEqual(text.selectedRangeNow, source.selectable(last), "\(name): the last range")
            spin(0.7)
            XCTAssertEqual(text.selectedRangeNow, source.selectable(last), "\(name): and stays")
            XCTAssertTrue(text.isReady, name)

            // Elsewhere: ended, right after the touch before too; all gone.
            touch(editor, canvas(right))
            touch(editor, away)
            XCTAssertFalse(text.hasSelectedText, "\(name): a tap elsewhere")
            let line2 = try XCTUnwrap(text.lastNoteForTesting)
            XCTAssertTrue(line2.contains("ページのタップ") && line2.contains("指を置いた場所 外"), line2)
            checkBare(editor, "\(name): ended")
            spin(TextSelectionView.lingers + 0.1)
            checkBare(editor, "\(name): still")

            // Long after a touch, iOS may end it (noted); so does the Pencil.
            try pick()
            text.selectedTextRange = nil
            XCTAssertFalse(text.hasSelectedText, name)
            XCTAssertTrue(try XCTUnwrap(text.lastNoteForTesting).contains("iOSからの変更"))
            try pick()
            touch(editor, canvas(right))
            editor.handle(.down, [.init(location: away, time: 1)])
            editor.handle(.cancel, [])
            XCTAssertFalse(text.hasSelectedText, "\(name): the Pencil")
            let line3 = try XCTUnwrap(text.lastNoteForTesting)
            XCTAssertTrue(line3.contains("理由 ペン"), line3)
            if range.length > 1 { XCTAssertFalse(line3.contains(source.string.substring(with: range)), line3) }
        }
    }

    /// The Pencil's own touch on text: nothing is put on for it (it writes, as fast as ever).
    func testNothingIsPutOnForThePencilsTouch() throws {
        let (editor, window, _) = try open("ペンのタッチ")
        defer { window.isHidden = true }
        let text = editor.textSelection
        let c = try middle(try XCTUnwrap(editor.pdfTextForTesting(0)), TextSelectProbe.pdfWord)
        XCTAssertNotNil(hit(editor, c, Event(.touches, .pencil)))
        checkBare(editor, "the event tells")
        // The event does not tell: it was held over this place just now.
        let p = text.convert(text.convert(editor.screenPointForTesting(c), from: editor.view), to: text.superview)
        text.penMoved(to: p)
        XCTAssertNotNil(hit(editor, c, Event(.touches, .direct)))
        checkBare(editor, "held over it")
        // Held over another place: this one is a finger's.
        text.penMoved(to: CGPoint(x: p.x + 200, y: p.y))
        XCTAssertNotNil(hit(editor, c, Event(.touches, .direct)))
        XCTAssertTrue(text.isReady)
    }

    /// What iOS asked while the Pencil was held over: once each, kinds only.
    func testWhatIsAskedOfTheTextIsNotedOnceWithoutTheText() throws {
        let (editor, window, _) = try open("かざしの記録")
        defer { window.isHidden = true }
        HoverLog.forget()
        defer { HoverLog.forget() }
        let text = editor.textSelection
        let c = try middle(try XCTUnwrap(editor.pdfTextForTesting(0)), TextSelectProbe.pdfWord)
        text.penMoved(to: .zero)
        for _ in 0..<50 {
            _ = hit(editor, c, Event(.hover, .pencil))
            _ = text.closestPosition(to: .zero)
            _ = text.caretRect(for: text.beginningOfDocument)
        }
        let lines = HoverLog.linesForTesting
        print("TEXTSELECT hover log: \(lines.sorted())")
        XCTAssertEqual(lines.filter { $0.hasPrefix("hitTest event hover touch pencil / かざし中") && $0.hasSuffix("interaction なし") }.count, 1)
        XCTAssertEqual(lines.filter { $0.hasPrefix("closestPosition / かざし中") }.count, 1)
        XCTAssertEqual(lines.filter { $0.hasPrefix("caretRect / かざし中") }.count, 1)
        XCTAssertFalse(lines.contains { $0.contains(TextSelectProbe.pdfWord) || $0.contains("かざしの記録") })
    }

    private func count(_ f: Frame, _ editor: InkNoteViewController, _ rect: CGRect, _ match: (SIMD3<Float>) -> Bool) -> Int {
        f.count(in: pixels(editor, rect, frameWidth: f.width), match)
    }

    func testABoxsTextIsSelectedOnItsCharactersTurnedAndZoomed() throws {
        let (editor, window, _) = try open("箱の文字")
        defer { window.isHidden = true }
        let box = try writeBox(editor, "Hello selection world", at: 0.1, 0.5)
        var p = try middle(box, "selection")
        XCTAssertTrue(editor.selectTextForTesting(at: p))
        XCTAssertEqual(editor.selectedTextForTesting, "selection")
        checkSelectionOnText(editor, "box word")

        // Turned (its rotate handle), put down: selected on the turned text.
        editor.setToolForTesting(.text)
        editor.tapForTesting(at: p, pencil: true)
        XCTAssertNotNil(editor.selectionForTesting, "the box held")
        editor.rotateSelectionForTesting(by: 0.6)
        editor.placeSelectionForTesting()
        editor.setToolForTesting(.pen)
        let turned = try XCTUnwrap(editor.lastBoxTextForTesting)
        XCTAssertGreaterThan(abs(atan2(turned.toCanvas.b, turned.toCanvas.a)), 0.3, "turned")
        p = try middle(turned, "selection")
        XCTAssertTrue(editor.selectTextForTesting(at: p))
        XCTAssertEqual(editor.selectedTextForTesting, "selection")
        checkSelectionOnText(editor, "box word turned")
        editor.setZoomForTesting(2)
        editor.contentOffsetForTesting = CGPoint(x: max(p.x * 2 - 400, 0), y: max(p.y * 2 - 500, 0))
        spin(0.3)
        checkSelectionOnText(editor, "box word turned zoomed")
        editor.copySelectedTextForTesting()
        XCTAssertEqual(UIPasteboard.general.string, "selection")
        XCTAssertEqual(editor.copiedTextsForTesting.last, "selection")
        if let f = frame(editor, until: { _ in true }) {
            let quads = editor.textSelectionQuadsForTesting.map { q in q.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) } }
            save(f, "s3-box-turned-zoomed", outlines: quads.map { pixels(editor, $0, frameWidth: f.width) })
        }
    }

    func testThePencilWritesOnTextAndEndsASelectionAndAFingerOffTextPastes() throws {
        let (editor, window, _) = try open("ペンと指")
        defer { window.isHidden = true }
        let pdf = try XCTUnwrap(editor.pdfTextForTesting(0))
        let word = try middle(pdf, TextSelectProbe.pdfWord)

        // The Pencil held on text (a long press), then moved: it writes; nothing is selected.
        let before = editor.inkStrokeCountForTesting
        editor.handle(.down, [.init(location: word, time: 1)])
        editor.handle(.move, [.init(location: word, time: 1.8)])
        editor.handle(.move, [.init(location: CGPoint(x: word.x + 40, y: word.y + 4), time: 1.9)])
        editor.handle(.up, [.init(location: CGPoint(x: word.x + 40, y: word.y + 4), time: 2.0)])
        XCTAssertEqual(editor.inkStrokeCountForTesting, before + 1, "the Pencil wrote on the text")
        XCTAssertNil(editor.selectedTextForTesting, "nothing selected")

        // Text selected; the Pencil starts writing: the selection goes.
        XCTAssertTrue(editor.selectTextForTesting(at: word))
        XCTAssertNotNil(editor.selectedTextForTesting)
        editor.handle(.down, [.init(location: CGPoint(x: word.x, y: word.y + 300), time: 3)])
        XCTAssertNil(editor.selectedTextForTesting, "the Pencil ended the selection")
        editor.handle(.up, [.init(location: CGPoint(x: word.x + 30, y: word.y + 300), time: 3.1)])

        // Selected again; a finger's tap elsewhere ends it (and does nothing else).
        XCTAssertTrue(editor.selectTextForTesting(at: word))
        let page = editor.pageFrameForTesting(0)
        editor.tapForTesting(at: CGPoint(x: page.midX, y: page.minY + page.height * 0.8), pencil: false)
        XCTAssertNil(editor.selectedTextForTesting, "a finger's tap ended it")

        // A finger's long press: on text no paste menu (the text is selected), off text the menu.
        _ = try writeBox(editor, "Something to paste", at: 0.1, 0.6)
        editor.fillClipboardForTesting()
        XCTAssertFalse(editor.fingerLongPressForTesting(at: word), "on text: selecting, not pasting")
        XCTAssertFalse(editor.pasteMenuShownForTesting)
        XCTAssertTrue(editor.fingerLongPressForTesting(at: CGPoint(x: page.midX, y: page.minY + page.height * 0.85)))
        spin(0.5)
        XCTAssertTrue(editor.pasteMenuShownForTesting, "off text: the paste menu")
        print("TEXTSELECT pencil and finger: strokes \(editor.inkStrokeCountForTesting), paste shown \(editor.pasteMenuShownForTesting)")
        editor.hidePasteForTesting()
    }

    /// iOS's word finder (the tokenizer a long press uses) on a box's text and the PDF's: the
    /// word around a place in it, also the first word of the text. Printed ("TEXTSELECT WORDS").
    func testTheWordFinderFindsWordsInBoxesAndThePDF() throws {
        let (editor, window, _) = try open("単語")
        defer { window.isHidden = true }
        let box = try writeBox(editor, TextSelectProbe.boxText, at: 0.1, 0.5)
        let pdf = try XCTUnwrap(editor.pdfTextForTesting(0))
        var lines: [String] = []
        editor.textSelection.log = { lines.append($0) }
        defer { editor.textSelection.log = nil }
        for (name, text, word) in [("box", box as SelectableText, TextSelectProbe.boxWord), ("box link", box, "example"),
                                   ("pdf", pdf, TextSelectProbe.pdfWord), ("pdf ja", pdf, TextSelectProbe.pdfJapanese)] {
            XCTAssertTrue(editor.selectTextForTesting(at: try middle(text, word)), name)
            let range = text.string.range(of: word)
            let t = editor.textSelection
            let inside = try XCTUnwrap(t.position(from: t.beginningOfDocument, offset: range.location + 1))
            lines.removeAll()
            let found = t.tokenizer.rangeEnclosingPosition(inside, with: .word, inDirection: .storage(.forward))
            let text = found.flatMap { t.text(in: $0) } ?? "nil"
            print("TEXTSELECT WORDS \(name): around \(range.location + 1) -> '\(text)' (\(lines.joined(separator: " | ")))")
            XCTAssertTrue(word.hasPrefix(text) || text.hasPrefix(word) || word.contains(text) && !text.isEmpty, "\(name): \(text)")
        }
    }

    // MARK: - Links

    func testWebAddressesInABoxAreBlueUnderlinedWhileWrittenOnThePageAndExported() throws {
        let (editor, window, note) = try open("リンク")
        defer { window.isHidden = true }
        let page = editor.pageFrameForTesting(0)
        let text = "See https://example.com/a and www.example.org/b日本語 plain"
        editor.setToolForTesting(.text)
        editor.tapForTesting(at: CGPoint(x: page.minX + page.width * 0.08, y: page.minY + page.height * 0.5), pencil: true)
        editor.typeForTesting(text)
        let ns = text as NSString
        let expected = [ns.range(of: "https://example.com/a"), ns.range(of: "www.example.org/b")]
        XCTAssertEqual(editor.textLinkRangesForTesting, expected, "while written: the addresses (ending at a space, at Japanese)")
        XCTAssertEqual(TextLinks.find(in: text).map(\.url.absoluteString), ["https://example.com/a", "http://www.example.org/b"])
        // While written: the text view shows them blue.
        let shot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        if let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"] {
            try? shot.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("s4-links-while-writing.png"))
        }
        editor.endTextEditingForTesting()
        editor.setToolForTesting(.pen)
        let box = try XCTUnwrap(editor.lastBoxTextForTesting)
        // Kept: the text and its own colour only (black), no link in the file.
        XCTAssertEqual(box.element.string, text)
        XCTAssertTrue((box.element.text ?? []).allSatisfy { $0.c == [0, 0, 0] }, "the box's colour kept: \(box.element.text ?? [])")

        // On the page: the links blue, the rest dark (not blue).
        func screenRect(_ word: String) throws -> CGRect {
            let r = try XCTUnwrap(box.lineRects(box.string.range(of: word)).first)
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY)].map {
                editor.screenPointForTesting($0.applying(box.toCanvas))
            }
            return CGRect(x: corners[0].x, y: corners[0].y, width: corners[1].x - corners[0].x, height: corners[1].y - corners[0].y)
                .insetBy(dx: 0, dy: -3)
        }
        let link = try screenRect("https://example.com/a"), plain = try screenRect("plain"), see = try screenRect("See")
        let f = try XCTUnwrap(frame(editor) { self.count($0, editor, link, self.isBlue) > 30 })
        save(f, "s5-links-on-page", outlines: [pixels(editor, link, frameWidth: f.width)])
        let blueLink = count(f, editor, link, isBlue), bluePlain = count(f, editor, plain, isBlue) + count(f, editor, see, isBlue)
        let darkPlain = count(f, editor, plain, isDark)
        print("TEXTSELECT links on page: link blue \(blueLink), plain blue \(bluePlain), plain dark \(darkPlain)")
        XCTAssertGreaterThan(blueLink, 30, "the link is blue")
        XCTAssertEqual(bluePlain, 0, "the plain words are not")
        XCTAssertGreaterThan(darkPlain, 20, "the plain words are drawn")
        // The underline: blue in the row just under the letters.
        let under = CGRect(x: link.minX, y: link.maxY - 10, width: link.width, height: 9)
        XCTAssertGreaterThan(count(f, editor, under, isBlue), Int(link.width * 0.5), "underlined")

        // Exported (a page drawn as for a PDF): the same.
        let size = CGSize(width: 595, height: 842)
        let unit = size.width / page.width
        let exported = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 2; return f }()).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            // As the note keeps it: lengths in canvas units here, text sizes in points.
            let kept = box.element.offset(-page.minX, -page.minY).scaled(by: 1, textBy: unit)
            ElementArt.draw([kept], unit: unit, images: nil, in: ctx.cgContext)
        }
        if let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"] {
            try? exported.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("s6-links-exported.png"))
        }
        var blue = 0, dark = 0
        if let cg = exported.cgImage, let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            let bpr = cg.bytesPerRow, bpp = cg.bitsPerPixel / 8
            let bgr = cg.bitmapInfo.contains(.byteOrder32Little)
            for y in 0..<cg.height {
                for x in 0..<cg.width {
                    let i = y * bpr + x * bpp
                    let c = bgr ? SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255
                        : SIMD3(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2])) / 255
                    if isBlue(c) { blue += 1 } else if isDark(c) { dark += 1 }
                }
            }
        }
        print("TEXTSELECT links exported: blue \(blue), dark \(dark)")
        XCTAssertGreaterThan(blue, 200, "exported: the links blue")
        XCTAssertGreaterThan(dark, 100, "exported: the rest dark")
        _ = note
    }

    func testAFingerOpensLinksWhateverTheToolAndThePencilDoesNot() throws {
        let (editor, window, _) = try open("リンクを開く")
        defer { window.isHidden = true }
        let box = try writeBox(editor, TextSelectProbe.boxText, at: 0.1, 0.5)
        let link = try middle(box, TextSelectProbe.boxLink)
        let word = try middle(box, TextSelectProbe.boxWord)
        let pdf = try XCTUnwrap(editor.pdfTextForTesting(0))
        let pdfLink = try XCTUnwrap(pdf.links.first, "the PDF's link annotation was read")
        XCTAssertEqual(pdfLink.url.absoluteString, TextSelectProbe.pdfLinkURL)
        let pdfPoint = CGPoint(x: pdfLink.rect.midX, y: pdfLink.rect.midY).applying(pdf.toCanvas)

        // A finger: opened, with every tool.
        for tool in [InkNoteViewController.Tool.pen, .eraser, .lasso, .text] {
            editor.setToolForTesting(tool)
            let n = editor.openedLinksForTesting.count
            editor.tapForTesting(at: link, pencil: false)
            editor.tapForTesting(at: pdfPoint, pencil: false)
            let opened = editor.openedLinksForTesting.dropFirst(n).map(\.absoluteString)
            print("TEXTSELECT finger, \(tool): opened \(opened)")
            XCTAssertEqual(opened, ["http://www.example.org/docs", TextSelectProbe.pdfLinkURL], "\(tool): both links")
            XCTAssertNil(editor.selectionForTesting, "\(tool): nothing held")
        }

        // The Pencil: nothing opened; the pen writes on the link, the text tool holds the box.
        let n = editor.openedLinksForTesting.count
        editor.setToolForTesting(.pen)
        let strokes = editor.inkStrokeCountForTesting
        editor.handle(.down, [.init(location: pdfPoint, time: 1)])
        editor.handle(.move, [.init(location: CGPoint(x: pdfPoint.x + 30, y: pdfPoint.y), time: 1.1)])
        editor.handle(.up, [.init(location: CGPoint(x: pdfPoint.x + 30, y: pdfPoint.y), time: 1.2)])
        editor.handle(.down, [.init(location: link, time: 2)])
        editor.handle(.move, [.init(location: CGPoint(x: link.x + 30, y: link.y), time: 2.1)])
        editor.handle(.up, [.init(location: CGPoint(x: link.x + 30, y: link.y), time: 2.2)])
        XCTAssertEqual(editor.inkStrokeCountForTesting, strokes + 2, "the Pencil wrote on both links")
        editor.setToolForTesting(.text)
        editor.tapForTesting(at: link, pencil: true)
        XCTAssertNotNil(editor.selectionForTesting, "the text tool's Pencil held the box")
        editor.placeSelectionForTesting()
        XCTAssertEqual(editor.openedLinksForTesting.count, n, "the Pencil opened nothing")

        // A finger on the box's other words with the text tool: the box held, nothing opened.
        editor.tapForTesting(at: word, pencil: false)
        XCTAssertNotNil(editor.selectionForTesting, "a word, not the link: the box held as before")
        XCTAssertEqual(editor.openedLinksForTesting.count, n)
        editor.placeSelectionForTesting()

        // A finger's long press on the link selects it (not opened).
        editor.setToolForTesting(.pen)
        XCTAssertTrue(editor.selectTextForTesting(at: link))
        XCTAssertEqual(editor.selectedTextForTesting, "www.example.org/docs")
        XCTAssertEqual(editor.openedLinksForTesting.count, n, "selected, not opened")
    }
}
