import Metal
import UIKit
import XCTest
@testable import FlowNote

/// Text boxes and pictures as the screen shows them: after each thing done with them (written,
/// written in again, moved, made wider, turned, restyled; scrolled away and back, the tab left
/// and shown again, the note closed and opened, the window resized; on the second page; a
/// picture put down, moved, opened again) the frame drawn has the text (dark pixels in the box)
/// or the picture (its red and blue) where it is, and the note's file has it. Every frame is
/// saved as a picture when `FLOWNOTE_SCREEN_DIR` is set (CI uploads them). Every page and
/// picture is made here.
final class TextBoxScreenTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!
    private var log: [String] = []
    private let logLock = NSLock()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TextBoxScreenTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
        RenderCore.elementLogForTesting = { [weak self] line in
            guard let self else { return }
            self.logLock.lock()
            self.log.append(line)
            if self.log.count > 400 { self.log.removeFirst(200) }
            self.logLock.unlock()
        }
    }

    override func tearDownWithError() throws {
        RenderCore.captureForTesting = nil
        RenderCore.elementLogForTesting = nil
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private func openEditor(_ note: NoteDocument, width: CGFloat = 1032) -> (InkNoteViewController, UIWindow) {
        let editor = InkNoteViewController(note: note)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: width, height: 1376)
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        editor.setToolForTesting(.text)
        return (editor, window)
    }

    private func canvas(_ editor: InkNoteViewController, _ note: NoteDocument, page: Int = 0, _ p: CGPoint) -> CGPoint {
        let k = 1000 / note.toc.unitWidth
        return editor.canvasRectForTesting(page: page, pageUnits: CGRect(x: p.x * k, y: p.y * k, width: 0, height: 0)).origin
    }

    private func spin(_ seconds: TimeInterval = 0.1) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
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

        func rgb(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = (y * width + x) * 4
            return SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255
        }

        /// Pixels in `rect` (frame pixels) that `match`.
        func count(in rect: CGRect, _ match: (SIMD3<Float>) -> Bool) -> Int {
            let r = rect.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !r.isNull, r.width >= 1, r.height >= 1 else { return 0 }
            var n = 0
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) where match(rgb(x, y)) { n += 1 }
            }
            return n
        }

        func png() -> Data? {
            var rgba = [UInt8](repeating: 255, count: width * height * 4)
            for i in stride(from: 0, to: bytes.count, by: 4) {
                rgba[i] = bytes[i + 2]
                rgba[i + 1] = bytes[i + 1]
                rgba[i + 2] = bytes[i]
            }
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let provider = CGDataProvider(data: Data(rgba) as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { return nil }
            return UIImage(cgImage: image).pngData()
        }
    }

    /// Frames drawn from now: the first for which `ready` holds, or the last after `timeout`.
    private func frame(_ editor: InkNoteViewController, timeout: TimeInterval = 6, until ready: (Frame) -> Bool) -> Frame? {
        let lock = NSLock()
        var latest: MTLTexture?
        RenderCore.captureForTesting = { texture in
            lock.lock()
            latest = texture
            lock.unlock()
        }
        defer { RenderCore.captureForTesting = nil }
        let end = Date().addingTimeInterval(timeout)
        var last: Frame?
        while Date() < end {
            editor.redrawForTesting()
            spin(0.05)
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
        return last
    }

    /// The box (canvas units, as turned: the rectangle around it) in frame pixels.
    private func pixels(_ editor: InkNoteViewController, _ e: PageElement, frameWidth: Int) -> CGRect {
        var r = CGRect.null
        for c in e.corners {
            r = r.union(CGRect(origin: editor.framePixelForTesting(c, frameWidth: frameWidth), size: .zero))
        }
        return r
    }

    private func isDark(_ c: SIMD3<Float>) -> Bool { max(c.x, max(c.y, c.z)) < 0.35 }

    /// The frame shows `e`'s text (or, a picture, its red and blue); the frame is saved as `name`.
    @discardableResult
    private func checkShown(_ editor: InkNoteViewController, _ e: PageElement, _ name: String, rows: Int = 1,
                            file: StaticString = #filePath, line: UInt = #line) -> Bool {
        logLock.lock()
        log.removeAll()
        logLock.unlock()
        func shown(_ f: Frame) -> (Bool, String) {
            let box = pixels(editor, e, frameWidth: f.width)
            if e.isImage {
                let red = f.count(in: box) { $0.x > 0.7 && $0.y < 0.3 && $0.z < 0.3 }
                let blue = f.count(in: box) { $0.z > 0.7 && $0.x < 0.3 && $0.y < 0.3 }
                let area = max(Int(box.width * box.height), 1)
                return (red > area / 5 && blue > area / 5, "red \(red) blue \(blue) of \(area)")
            }
            let dark = f.count(in: box, isDark)
            // Each line (an upright box split in `rows`) has its text.
            let bands = (0..<rows).map { i in
                f.count(in: CGRect(x: box.minX, y: box.minY + box.height * CGFloat(i) / CGFloat(rows),
                                   width: box.width, height: box.height / CGFloat(rows)), isDark)
            }
            return (dark > 40 && bands.allSatisfy { $0 > 20 }, "dark pixels \(dark) in \(box.integral), by line \(bands)")
        }
        let f = frame(editor) { shown($0).0 }
        guard let f else {
            XCTFail("\(name): no frame was drawn", file: file, line: line)
            return false
        }
        let (ok, detail) = shown(f)
        if let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"], let png = f.png() {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        logLock.lock()
        let lines = log.suffix(12)
        logLock.unlock()
        print("TEXTBOX SCREEN \(name): \(ok ? "shown" : "NOT SHOWN") — \(detail)")
        if !ok { for l in lines { print("TEXTBOX SCREEN \(name) render: \(l)") } }
        XCTAssertTrue(ok, "\(name): \(detail)", file: file, line: line)
        return ok
    }

    /// The only text box (or picture) on the canvas now.
    private func only(_ editor: InkNoteViewController, picture: Bool = false,
                      file: StaticString = #filePath, line: UInt = #line) throws -> PageElement {
        let all = editor.elementsForTesting.filter { picture ? $0.isImage : $0.isText }
        XCTAssertEqual(all.count, 1, file: file, line: line)
        return try XCTUnwrap(all.first, file: file, line: line)
    }

    /// What the note's files have on `page` (saved now).
    private func saved(_ editor: InkNoteViewController, _ note: NoteDocument, page: Int = 0) throws -> [PageElement] {
        editor.syncForTesting()
        try note.saveNow()
        let file = try XCTUnwrap(note.toc.pages[page].ink, "page \(page) has a file")
        let ink = try JSONDecoder().decode(PageInkFile.self, from: Data(contentsOf: note.url.appendingPathComponent(file)))
        return ink.elements ?? []
    }

    private func write(_ editor: InkNoteViewController, at p: CGPoint, _ text: String) {
        editor.tapForTesting(at: p, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting)
        editor.typeForTesting(text)
        spin()
    }

    // MARK: - Text boxes

    func testTextStaysOnTheScreenAfterWritingAndEveryChange() throws {
        let url = try library.create(title: "画面の文字", pdf: TextBoxImageTests.blankPDF(pages: 2))
        var note = try library.open(url)
        var (editor, window) = openEditor(note)

        // Written, then a tap on empty space: only ends it.
        write(editor, at: canvas(editor, note, CGPoint(x: 80, y: 120)), "Hello テキスト")
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 400, y: 600)), pencil: true)
        XCTAssertFalse(editor.isWritingTextForTesting, "a tap while writing only ends it")
        XCTAssertEqual(editor.toolForTesting, .pen, "ended: back to the pen")
        editor.setToolForTesting(.text)
        var box = try only(editor)
        checkShown(editor, box, "01-written-tap-outside")
        XCTAssertEqual(try saved(editor, note).first?.string, "Hello テキスト", "saved")

        // A second box, written, then the tool switched.
        write(editor, at: canvas(editor, note, CGPoint(x: 80, y: 300)), "Second 二つ目")
        editor.setToolForTesting(.pen)
        XCTAssertFalse(editor.isWritingTextForTesting)
        let second = try XCTUnwrap(editor.elementsForTesting.first { $0.string == "Second 二つ目" })
        checkShown(editor, second, "02-written-tool-switched")
        XCTAssertTrue(try saved(editor, note).contains { $0.string == "Second 二つ目" }, "saved")
        // Only the first one from here on.
        editor.setToolForTesting(.text)
        editor.tapForTesting(at: second.center, pencil: true)
        editor.lassoActionForTesting(.delete)
        box = try only(editor)

        // Written in again: text added.
        editor.tapForTesting(at: box.center, pencil: true)
        editor.tapForTesting(at: box.center, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting)
        if let view = editor.textViewForTesting { view.selectedRange = NSRange(location: view.attributedText.length, length: 0) }
        editor.typeForTesting(" more")
        editor.endTextEditingForTesting()
        box = try only(editor)
        XCTAssertEqual(box.string, "Hello テキスト more")
        checkShown(editor, box, "03-written-in-again")
        XCTAssertEqual(try saved(editor, note).first?.string, "Hello テキスト more", "the new text saved")

        // Moved.
        let savedBefore = try XCTUnwrap(try saved(editor, note).first)
        editor.tapForTesting(at: box.center, pencil: true)
        editor.moveSelectionForTesting(by: CGPoint(x: 120, y: 80))
        editor.endManipulationForTesting()
        editor.placeSelectionForTesting()
        let moved = try only(editor)
        XCTAssertEqual(CGFloat(moved.x), CGFloat(box.x) + 120, accuracy: 0.5)
        checkShown(editor, moved, "04-moved")
        let savedMoved = try XCTUnwrap(try saved(editor, note).first)
        XCTAssertGreaterThan(savedMoved.x, savedBefore.x + 1, "the move saved")
        XCTAssertGreaterThan(savedMoved.y, savedBefore.y + 1, "the move saved")
        box = moved

        // Made wider (its own width).
        editor.tapForTesting(at: box.center, pencil: true)
        let width = box.size.width + 100
        editor.dragTextSideForTesting(1, to: CGPoint(x: CGFloat(box.x) + width, y: box.center.y))
        editor.placeSelectionForTesting()
        box = try only(editor)
        XCTAssertEqual(CGFloat(box.w ?? 0), width, accuracy: 0.5)
        checkShown(editor, box, "05-wider")
        XCTAssertNotNil(try saved(editor, note).first?.w, "its width saved")

        // Turned.
        editor.tapForTesting(at: box.center, pencil: true)
        editor.rotateSelectionForTesting(by: .pi / 6)
        editor.placeSelectionForTesting()
        box = try only(editor)
        XCTAssertEqual(box.rotation, .pi / 6, accuracy: 0.01)
        checkShown(editor, box, "06-turned")
        XCTAssertEqual(CGFloat(try saved(editor, note).first?.r ?? 0), .pi / 6, accuracy: 0.01, "the turn saved")

        // Restyled with the sub bar (bigger, bold).
        editor.tapForTesting(at: box.center, pencil: true)
        editor.applyTextStyleForTesting(.size(6))
        editor.applyTextStyleForTesting(.bold)
        editor.placeSelectionForTesting()
        box = try only(editor)
        XCTAssertEqual(box.text?.first?.bold, true)
        checkShown(editor, box, "07-restyled")
        XCTAssertEqual(try saved(editor, note).first?.text?.first?.bold, true, "the style saved")

        // Scrolled away and back.
        editor.scrollBy(1500)
        spin(0.3)
        editor.scrollBy(-1500)
        spin(0.3)
        checkShown(editor, box, "08-scrolled-back")

        // The tab left and shown again.
        editor.beginAppearanceTransition(false, animated: false)
        editor.endAppearanceTransition()
        _ = editor.leave()
        spin(0.2)
        editor.beginAppearanceTransition(true, animated: false)
        editor.endAppearanceTransition()
        spin(0.3)
        checkShown(editor, box, "09-tab-back")

        // The window resized (the canvas laid out again at the new width).
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        spin(0.5)
        box = try only(editor)
        checkShown(editor, box, "10-window-resized")

        // Closed and opened again.
        _ = try saved(editor, note)
        window.isHidden = true
        library.close(note)
        NoteDocument.saveQueue.sync {}
        note = try library.open(url)
        (editor, window) = openEditor(note)
        spin(0.5)
        box = try only(editor)
        XCTAssertEqual(box.string, "Hello テキスト more")
        checkShown(editor, box, "11-opened-again")

        // On the second page.
        editor.showPage(1)
        editor.settleForTesting()
        spin(0.3)
        write(editor, at: canvas(editor, note, page: 1, CGPoint(x: 100, y: 200)), "Page two 二ページ目")
        editor.tapForTesting(at: canvas(editor, note, page: 1, CGPoint(x: 400, y: 600)), pencil: true)
        let onTwo = try XCTUnwrap(editor.elementsForTesting.first { $0.string == "Page two 二ページ目" })
        checkShown(editor, onTwo, "12-second-page")
        XCTAssertEqual(try saved(editor, note, page: 1).first?.string, "Page two 二ページ目", "saved on page 2")
        window.isHidden = true
        library.close(note)
    }

    // MARK: - Pictures

    func testAPictureStaysOnTheScreenWhenPutDownMovedAndOpenedAgain() throws {
        let url = try library.create(title: "画面の画像", pdf: TextBoxImageTests.blankPDF())
        var note = try library.open(url)
        var (editor, window) = openEditor(note)
        editor.addPictureForTesting(TextBoxImageTests.picturePNG())
        let held = try XCTUnwrap(editor.heldElementForTesting)
        checkShown(editor, held, "21-picture-held")
        editor.placeSelectionForTesting()
        var picture = try only(editor, picture: true)
        checkShown(editor, picture, "22-picture-put-down")
        XCTAssertEqual(try saved(editor, note).count, 1, "saved")

        let before = try XCTUnwrap(try saved(editor, note).first)
        editor.tapForTesting(at: picture.center, pencil: false)
        editor.moveSelectionForTesting(by: CGPoint(x: -100, y: 150))
        editor.endManipulationForTesting()
        editor.placeSelectionForTesting()
        picture = try only(editor, picture: true)
        checkShown(editor, picture, "23-picture-moved")
        let after = try XCTUnwrap(try saved(editor, note).first)
        XCTAssertNotEqual(before.y, after.y, "the move saved")

        window.isHidden = true
        library.close(note)
        NoteDocument.saveQueue.sync {}
        note = try library.open(url)
        (editor, window) = openEditor(note)
        spin(0.5)
        picture = try only(editor, picture: true)
        checkShown(editor, picture, "24-picture-opened-again")
        window.isHidden = true
        library.close(note)
    }

    // MARK: - The paste menu

    func testThePasteMenuComesOutAboveWhereThePageWasPressed() throws {
        let url = try library.create(title: "ペースト", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }
        editor.addPictureForTesting(TextBoxImageTests.picturePNG())
        editor.lassoActionForTesting(.copy)
        let press = canvas(editor, note, CGPoint(x: 300, y: 500))
        // Research: where each direction asked for puts it.
        if ProcessInfo.processInfo.environment["FLOWNOTE_PASTE_PROBE"] != nil {
            for (name, direction) in [("automatic", UIEditMenuArrowDirection.automatic), ("up", .up), ("down", .down)] {
                SelectionOverlay.pasteArrowForTesting = direction
                editor.longPressForTesting(at: press)
                spin(1.0)
                print("PASTE MENU probe \(name): pressed \(editor.screenPointForTesting(press)) menu \(String(describing: editor.pasteMenuFrameForTesting()))")
                editor.hidePasteForTesting()
                spin(0.6)
            }
            SelectionOverlay.pasteArrowForTesting = nil
        }
        editor.longPressForTesting(at: press)
        spin(1.0)
        XCTAssertTrue(editor.pasteMenuShownForTesting)
        let pressed = editor.screenPointForTesting(press)
        let menu = try XCTUnwrap(editor.pasteMenuFrameForTesting(), "the menu is on screen")
        print("PASTE MENU pressed at \(pressed), menu at \(menu)")
        XCTAssertLessThanOrEqual(menu.maxY, pressed.y + 1, "the menu is above where the page was pressed")
        if let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"] {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                for w in window.windowScene?.windows ?? [window] where !w.isHidden {
                    w.drawHierarchy(in: w.frame, afterScreenUpdates: true)
                }
                UIColor.systemPink.setFill()
                UIBezierPath(ovalIn: CGRect(x: pressed.x - 6, y: pressed.y - 6, width: 12, height: 12)).fill()
            }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("31-paste-menu.png"))
        }
    }
}

// MARK: - Writing several lines

extension TextBoxScreenTests {
    /// What the window shows (UIKit's own drawing: the text view while writing), as RGBA rows.
    private struct Shot {
        let width: Int, height: Int, scale: CGFloat
        let bytes: [UInt8]
        let image: UIImage

        init(_ window: UIWindow) {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                UIColor.white.setFill()
                UIRectFill(window.bounds)
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            self.image = image
            let cg = image.cgImage!
            let w = cg.width, h = cg.height
            width = w
            height = h
            scale = 2
            var data = [UInt8](repeating: 0, count: w * h * 4)
            data.withUnsafeMutableBytes { raw in
                let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            bytes = data
        }

        /// Dark pixels in `rect` (window points).
        func dark(in rect: CGRect) -> Int {
            let r = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !r.isNull, r.width >= 1, r.height >= 1 else { return 0 }
            var n = 0
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) {
                    let i = (y * width + x) * 4
                    if max(bytes[i], max(bytes[i + 1], bytes[i + 2])) < 90 { n += 1 }
                }
            }
            return n
        }
    }

    /// The text view's numbers, and where each line of text is on screen (window points) with
    /// the dark pixels there; the caret's place and whether it is inside what the view shows.
    @discardableResult
    private func lines(_ editor: InkNoteViewController, _ window: UIWindow, _ name: String) -> (lines: [Int], caretShown: Bool, caret: CGRect) {
        // (Long enough for the note to finish scrolling the line above the keyboard.)
        spin(0.8)
        guard let tv = editor.textViewForTesting else {
            XCTFail("\(name): not writing")
            return ([], false, .zero)
        }
        let shot = Shot(window)
        if let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? shot.image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        let manager = tv.layoutManager
        manager.ensureLayout(for: tv.textContainer)
        var rects: [CGRect] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: tv.textContainer)) { _, used, _, glyphs, _ in
            rects.append(used)
        }
        let extra = manager.extraLineFragmentRect
        let inset = tv.textContainerInset
        // Text container -> text view content -> window.
        func toWindow(_ r: CGRect) -> CGRect { tv.convert(r.offsetBy(dx: inset.left, dy: inset.top), to: window) }
        var darks: [Int] = []
        for r in rects where r.width > 1 { darks.append(shot.dark(in: toWindow(r))) }
        var caret = CGRect.null
        if let end = tv.selectedTextRange?.end { caret = tv.caretRect(for: end) }
        let caretShown = !caret.isNull && caret.height > 10 && tv.bounds.insetBy(dx: -1, dy: -1).contains(CGPoint(x: caret.midX, y: caret.midY))
        let cursorViews = Self.views(in: tv) { String(describing: type(of: $0)).lowercased().contains("cursor") }
            .map { "\(type(of: $0)) \($0.convert($0.bounds, to: tv).integral) alpha \($0.alpha) hidden \($0.isHidden)" }
        print("""
        TEXTBOX LINES \(name): text \(String(reflecting: tv.text ?? "")) \
        bounds \(tv.bounds) contentOffset \(tv.contentOffset) contentSize \(tv.contentSize) \
        editingSize \(editor.textEditingSizeForTesting.map { "\($0)" } ?? "-") frame \(tv.frame.integral) \
        transform \(tv.transform) inset \(inset)
        TEXTBOX LINES \(name): line rects \(rects.map { $0.integral }) extra \(extra.integral) dark per line \(darks)
        TEXTBOX LINES \(name): caret \(caret.integral) shown \(caretShown) cursor views \(cursorViews)
        TEXTBOX LINES \(name): container \(tv.textContainer.size) heightTracks \(tv.textContainer.heightTracksTextView) \
        widthTracks \(tv.textContainer.widthTracksTextView)
        """)
        return (darks, caretShown, caret)
    }

    private static func views(in view: UIView, _ match: (UIView) -> Bool) -> [UIView] {
        var out: [UIView] = []
        for s in view.subviews {
            if match(s) { out.append(s) }
            out += views(in: s, match)
        }
        return out
    }

    private func checkLines(_ editor: InkNoteViewController, _ window: UIWindow, _ name: String, lines want: Int,
                            caretOnLine: Int? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let (darks, caretShown, caret) = lines(editor, window, name)
        XCTAssertEqual(darks.count, want, "\(name): lines with text", file: file, line: line)
        for (i, d) in darks.enumerated() { XCTAssertGreaterThan(d, 20, "\(name): line \(i + 1) shows", file: file, line: line) }
        XCTAssertTrue(caretShown, "\(name): the caret is inside what the text view shows (\(caret))", file: file, line: line)
        if let caretOnLine, let tv = editor.textViewForTesting {
            let lineHeight = (tv.font ?? UIFont.systemFont(ofSize: 17)).lineHeight
            let top = tv.textContainerInset.top + CGFloat(caretOnLine - 1) * lineHeight * 0.9
            XCTAssertGreaterThanOrEqual(caret.midY, top, "\(name): the caret is on line \(caretOnLine)", file: file, line: line)
        }
    }

    func testWritingSeveralLinesShowsEveryLineAndTheCaret() throws {
        let url = try library.create(title: "改行", pdf: TextBoxImageTests.blankPDF())
        var note = try library.open(url)
        var (editor, window) = openEditor(note)

        // One line, then a new line (the second empty): the caret at the start of line 2.
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 80, y: 120)), pencil: true)
        editor.typeForTesting("Line one")
        checkLines(editor, window, "41-one-line", lines: 1)
        editor.typeForTesting("\n")
        checkLines(editor, window, "42-after-return", lines: 1, caretOnLine: 2)
        editor.typeForTesting("Line two")
        checkLines(editor, window, "43-typing-line-two", lines: 2, caretOnLine: 2)
        editor.endTextEditingForTesting()
        var box = try only(editor)
        checkShown(editor, box, "44-two-lines-ended", rows: 2)
        XCTAssertEqual(try saved(editor, note).first?.string, "Line one\nLine two", "saved")

        // Ended right after a return.
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 80, y: 400)), pencil: true)
        editor.typeForTesting("Ends with return\n")
        checkLines(editor, window, "45-ends-with-return", lines: 1, caretOnLine: 2)
        editor.endTextEditingForTesting()
        let ending = try XCTUnwrap(editor.elementsForTesting.first { $0.string.hasPrefix("Ends") })
        checkShown(editor, ending, "46-ends-with-return-ended")
        XCTAssertTrue(try saved(editor, note).contains { $0.string == "Ends with return\n" }, "saved")

        // Three and more lines, with an empty one between.
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 80, y: 600)), pencil: true)
        editor.typeForTesting("First\n\nThird\nFourth")
        checkLines(editor, window, "47-four-lines", lines: 3, caretOnLine: 4)
        editor.endTextEditingForTesting()
        let four = try XCTUnwrap(editor.elementsForTesting.first { $0.string.hasPrefix("First") })
        checkShown(editor, four, "48-four-lines-ended")

        // Written in again: a return in the middle. (Writing under the keyboard scrolled the note
        // up and it stays there: back to the top first, where that box is on the screen.)
        editor.contentOffsetForTesting = CGPoint(x: editor.contentOffsetForTesting.x, y: 0)
        spin(0.3)
        box = try XCTUnwrap(editor.elementsForTesting.first { $0.string.hasPrefix("Line one") })
        editor.tapForTesting(at: box.center, pencil: true)
        editor.tapForTesting(at: box.center, pencil: true)
        if let tv = editor.textViewForTesting { tv.selectedRange = NSRange(location: 4, length: 0) }
        editor.typeForTesting("\n")
        checkLines(editor, window, "49-return-in-the-middle", lines: 3, caretOnLine: 2)
        editor.endTextEditingForTesting()

        // Zoomed in and out.
        for (name, zoom) in [("zoom-in", CGFloat(2)), ("zoom-out", CGFloat(0.7))] {
            editor.zoomForTesting(zoom)
            editor.settleForTesting()
            spin(0.5)
            let p = editor.canvasForScreenPointForTesting(CGPoint(x: 200, y: 500))
            editor.tapForTesting(at: p, pencil: true)
            editor.typeForTesting("Zoom")
            editor.typeForTesting("\n")
            checkLines(editor, window, "50-\(name)-after-return", lines: 1, caretOnLine: 2)
            editor.typeForTesting("next")
            checkLines(editor, window, "51-\(name)-two-lines", lines: 2, caretOnLine: 2)
            editor.endTextEditingForTesting()
        }
        editor.zoomForTesting(1)
        editor.settleForTesting()

        // Opened again: every line still there.
        _ = try saved(editor, note)
        window.isHidden = true
        library.close(note)
        NoteDocument.saveQueue.sync {}
        note = try library.open(url)
        (editor, window) = openEditor(note)
        spin(0.5)
        let again = try XCTUnwrap(editor.elementsForTesting.first { $0.string.hasPrefix("Line") })
        XCTAssertEqual(again.string, "Line\n one\nLine two")
        checkShown(editor, again, "52-opened-again", rows: 3)
        window.isHidden = true
        library.close(note)
    }
}

// MARK: - Taps, margins, closing the keyboard

extension TextBoxScreenTests {
    /// Where character `index` of `e` (upright) is, in canvas units.
    private func characterPoint(_ e: PageElement, _ index: Int) -> CGPoint {
        let insets = PageText.insets(e)
        let (manager, container, storage) = PageText.layout(e, width: PageText.layoutWidth(e))
        return withExtendedLifetime(storage) {
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
            let r = manager.boundingRect(forGlyphRange: glyphs, in: container)
            return CGPoint(x: CGFloat(e.x) + insets.left + r.midX, y: CGFloat(e.y) + insets.top + r.midY)
        }
    }

    func testATapWhileWritingOnlyEndsItAndOtherwiseMakesANewBox() throws {
        let url = try library.create(title: "新しい箱", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        for pencil in [true, false] {
            let name = pencil ? "Pencil" : "finger"
            func texts() -> [String] { editor.elementsForTesting.filter(\.isText).map(\.string) }
            // Nothing held: a tap on empty space makes a box there, written in.
            let a = canvas(editor, note, CGPoint(x: 80, y: pencil ? 120 : 520))
            editor.tapForTesting(at: a, pencil: pencil)
            XCTAssertTrue(editor.isWritingTextForTesting, "\(name): a tap makes a box")
            XCTAssertTrue(editor.textViewForTesting?.isFirstResponder ?? false, "\(name): the keyboard is up")
            editor.typeForTesting("First \(name)")
            // Writing: a tap on empty space only ends it.
            let b = canvas(editor, note, CGPoint(x: 300, y: pencil ? 260 : 660))
            let before = texts().count
            editor.tapForTesting(at: b, pencil: pencil)
            XCTAssertFalse(editor.isWritingTextForTesting, "\(name): a tap while writing ends it, and no new box")
            XCTAssertEqual(texts().count, before + 1, "\(name): only the box written is added")
            XCTAssertTrue(texts().contains("First \(name)"), "\(name): the box written is kept")
            XCTAssertNil(editor.heldElementForTesting)
            XCTAssertEqual(editor.toolForTesting, .pen, "\(name): ended, back to the pen")
            editor.setToolForTesting(.text)
            // Not writing (the text tool again): the same tap now makes a new box there.
            editor.tapForTesting(at: b, pencil: pencil)
            XCTAssertTrue(editor.isWritingTextForTesting, "\(name): a tap, not writing, makes a new box")
            let new = try XCTUnwrap(editor.textEditingElementForTesting)
            XCTAssertEqual(CGFloat(new.x) + PageText.insets(new).left, b.x, accuracy: 1, "\(name): its text starts at the tap")
            XCTAssertEqual(new.string, "")
            // Left empty: a tap elsewhere removes it, and makes no other.
            editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 300, y: pencil ? 360 : 760)), pencil: pencil)
            XCTAssertFalse(editor.isWritingTextForTesting, "\(name): ended")
            XCTAssertFalse(editor.elementsForTesting.contains { $0.isText && $0.string.isEmpty }, "\(name): the empty box went")
            XCTAssertEqual(editor.toolForTesting, .pen, "\(name): the empty box gone, back to the pen")
            editor.setToolForTesting(.text)

            // Writing: a tap on another box only ends this one; the next tap holds that box.
            editor.tapForTesting(at: b, pencil: pencil)
            editor.typeForTesting("Second \(name)")
            let first = try XCTUnwrap(editor.elementsForTesting.first { $0.string == "First \(name)" })
            editor.tapForTesting(at: first.center, pencil: pencil)
            XCTAssertFalse(editor.isWritingTextForTesting, "\(name): writing ended")
            XCTAssertNil(editor.heldElementForTesting, "\(name): the box tapped is not held yet")
            XCTAssertTrue(texts().contains("Second \(name)"), "\(name): the box written is kept")
            editor.setToolForTesting(.text)
            editor.tapForTesting(at: first.center, pencil: pencil)
            XCTAssertEqual(editor.heldElementForTesting?.string, "First \(name)", "\(name): the next tap holds it")
            // Held: a tap on empty space puts it down and makes a new box there.
            let d = canvas(editor, note, CGPoint(x: 120, y: pencil ? 440 : 840))
            editor.tapForTesting(at: d, pencil: pencil)
            XCTAssertNil(editor.heldElementForTesting, "\(name): the box held is put down")
            XCTAssertTrue(editor.isWritingTextForTesting, "\(name): and a new box is written in there")
            let third = try XCTUnwrap(editor.textEditingElementForTesting)
            XCTAssertEqual(CGFloat(third.x) + PageText.insets(third).left, d.x, accuracy: 1)
            editor.typeForTesting("Third \(name)")
            editor.endTextEditingForTesting()
            // Held, a second tap on it: written in.
            editor.tapForTesting(at: first.center, pencil: pencil)
            editor.tapForTesting(at: first.center, pencil: pencil)
            XCTAssertTrue(editor.isWritingTextForTesting, "\(name): a second tap writes in it")
            editor.endTextEditingForTesting()
        }
        XCTAssertEqual(Set(try saved(editor, note).map(\.string)),
                       ["First Pencil", "Second Pencil", "Third Pencil", "First finger", "Second finger", "Third finger"], "saved")
    }

    func testABoxHasMarginsAndItsSideHandlesAreOutsideTheText() throws {
        let url = try library.create(title: "余白", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        let at = canvas(editor, note, CGPoint(x: 100, y: 200))
        editor.tapForTesting(at: at, pencil: true)
        editor.typeForTesting("Wide WWW")
        editor.endTextEditingForTesting()
        let box = try only(editor)
        let size = CGFloat(try XCTUnwrap(box.text?.first?.size))
        let insets = PageText.insets(box)
        XCTAssertEqual(insets.left, size * 0.5, accuracy: 0.01, "half the text's size left")
        XCTAssertEqual(insets.right, size * 0.5, accuracy: 0.01, "and right")
        XCTAssertEqual(insets.top, size * 0.25, accuracy: 0.01, "a quarter above")
        XCTAssertEqual(insets.bottom, size * 0.25, accuracy: 0.01, "and below")
        XCTAssertEqual(CGFloat(box.x) + insets.left, at.x, accuracy: 0.5, "the text starts where tapped")
        let saved = try XCTUnwrap(try saved(editor, note).first)
        XCTAssertEqual(saved.inset?.count, 4, "the margins are saved with the box")

        // Held: the side handles are outside the text, and a tap on its first or last letter
        // puts the caret there (not grabbing a handle).
        let last = box.string.count - 1
        for (name, index) in [("last", last), ("first", 0)] {
            editor.tapForTesting(at: box.center, pencil: true)
            let text = try XCTUnwrap(editor.heldTextFrameForTesting)
            let handles = editor.heldSideHandlesForTesting
            XCTAssertLessThan(handles[0].x, text.minX, "the left handle outside the text")
            XCTAssertGreaterThan(handles[1].x, text.maxX, "the right handle outside the text")
            let p = characterPoint(box, index)
            XCTAssertTrue(text.contains(p))
            editor.tapForTesting(at: p, pencil: true)
            XCTAssertTrue(editor.isWritingTextForTesting, "\(name) letter: a tap on it writes in the box")
            let caret = try XCTUnwrap(editor.textViewForTesting?.selectedRange.location)
            XCTAssertTrue(caret == index || caret == index + 1, "\(name) letter: the caret at it (\(caret))")
            XCTAssertEqual(CGFloat(try XCTUnwrap(editor.textEditingElementForTesting).w ?? -1), -1, "no handle was dragged")
            editor.endTextEditingForTesting()
            XCTAssertNil(try only(editor).w, "\(name) letter: the width was not set by a handle")
        }
        // In the margin beside the text: the handle.
        editor.tapForTesting(at: box.center, pencil: true)
        let text = try XCTUnwrap(editor.heldTextFrameForTesting)
        XCTAssertEqual(editor.selectionHitForTesting(CGPoint(x: text.maxX + insets.right * 0.6, y: text.midY)), "side(1)")
        XCTAssertEqual(editor.selectionHitForTesting(CGPoint(x: text.minX - insets.left * 0.6, y: text.midY)), "side(0)")
        XCTAssertEqual(editor.selectionHitForTesting(CGPoint(x: text.maxX - 1, y: text.midY)), "move", "on the text: not the handle")
        XCTAssertEqual(editor.selectionHitForTesting(CGPoint(x: text.minX + 1, y: text.midY)), "move")
        editor.placeSelectionForTesting()
        checkShown(editor, box, "61-box-with-margins")
    }

    /// A box saved without margins (as before) shows its text where it was, with margins around it.
    func testAnOlderBoxWithoutMarginsGetsThemAroundItsText() {
        var old = PageElement.textBox(at: CGPoint(x: 100, y: 50), wrap: 300, style: .defaultStyle)
        old.text?[0].t = "Older box"
        let padded = old.padded()
        let insets = PageText.insets(padded)
        XCTAssertGreaterThan(insets.left, 0)
        XCTAssertEqual(CGFloat(padded.x) + insets.left, 100, accuracy: 0.001, "the text stays where it was")
        XCTAssertEqual(CGFloat(padded.y) + insets.top, 50, accuracy: 0.001)
        XCTAssertEqual(PageText.layoutWidth(padded), PageText.layoutWidth(old), accuracy: 0.001, "the text wraps where it did")
        var fixed = old
        fixed.w = 200
        XCTAssertEqual(PageText.layoutWidth(fixed.padded()), PageText.layoutWidth(fixed), accuracy: 0.001, "a width set keeps the text's width")
        XCTAssertEqual(padded.padded(), padded, "once only")
    }

    func testClosingTheKeyboardOrEscapeEndsWriting() throws {
        let url = try library.create(title: "キーボード", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 100, y: 200)), pencil: true)
        editor.typeForTesting("Keyboard closed")
        let view = try XCTUnwrap(editor.textViewForTesting)
        XCTAssertTrue(view.isFirstResponder, "the keyboard is up")
        // The keyboard's own button: the text view stops being the first responder.
        view.resignFirstResponder()
        spin()
        XCTAssertFalse(editor.isWritingTextForTesting, "closing the keyboard ends writing")
        XCTAssertTrue(editor.elementsForTesting.contains { $0.string == "Keyboard closed" })
        XCTAssertEqual(editor.toolForTesting, .pen, "the keyboard closed: back to the pen")
        editor.setToolForTesting(.text)

        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 100, y: 400)), pencil: true)
        editor.typeForTesting("Escape")
        XCTAssertTrue(editor.pressEscapeForTesting(), "Escape is a key command while writing")
        XCTAssertFalse(editor.isWritingTextForTesting, "Escape ends writing")
        XCTAssertEqual(editor.toolForTesting, .pen, "Escape: back to the pen")
        XCTAssertEqual(Set(try saved(editor, note).map(\.string)), ["Keyboard closed", "Escape"], "both saved")
    }
}

// MARK: - The frame while writing, the keyboard, turning

extension TextBoxScreenTests {
    /// The window as shown (with a grey block where the keyboard is, if given), saved as `name`.
    @discardableResult
    private func shoot(_ window: UIWindow, _ name: String, keyboard: CGRect? = nil) -> Shot {
        spin(0.2)
        var cover: UIView?
        if let keyboard {
            let v = UIView(frame: keyboard)
            v.backgroundColor = UIColor(white: 0.82, alpha: 1)
            window.addSubview(v)
            cover = v
        }
        let shot = Shot(window)
        cover?.removeFromSuperview()
        if let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? shot.image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        return shot
    }

    /// Pixels in `rect` (window points) that are not white or near it (a line drawn there).
    private func marked(_ shot: Shot, in rect: CGRect) -> Int {
        let r = CGRect(x: rect.minX * shot.scale, y: rect.minY * shot.scale, width: rect.width * shot.scale, height: rect.height * shot.scale)
            .intersection(CGRect(x: 0, y: 0, width: shot.width, height: shot.height))
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return 0 }
        var n = 0
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.maxX) {
                let i = (y * shot.width + x) * 4
                if min(shot.bytes[i], min(shot.bytes[i + 1], shot.bytes[i + 2])) < 200 { n += 1 }
            }
        }
        return n
    }

    /// The outline drawn while writing: there, around the box as laid out (margins included),
    /// and on the screen along its left edge (the margin there has no text).
    private func checkOutline(_ editor: InkNoteViewController, _ window: UIWindow, _ name: String,
                              file: StaticString = #filePath, line: UInt = #line) throws -> CGRect {
        spin(0.2)
        let outline = try XCTUnwrap(editor.textEditingOutlineForTesting, "\(name): an outline while writing", file: file, line: line)
        let corners = try XCTUnwrap(editor.textEditingCornersForTesting, file: file, line: line)
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let view = try XCTUnwrap(editor.textViewForTesting, file: file, line: line)
        let text = view.convert(view.bounds, to: editor.view)
        for (a, b, what) in [(outline, box, "the box"), (outline, text, "the text view")] {
            XCTAssertEqual(a.minX, b.minX, accuracy: 1, "\(name): left as \(what)", file: file, line: line)
            XCTAssertEqual(a.minY, b.minY, accuracy: 1, "\(name): top as \(what)", file: file, line: line)
            XCTAssertEqual(a.maxX, b.maxX, accuracy: 1, "\(name): right as \(what)", file: file, line: line)
            XCTAssertEqual(a.maxY, b.maxY, accuracy: 1, "\(name): bottom as \(what)", file: file, line: line)
        }
        // On the screen: along the right part of its bottom edge (no text there; turned, still
        // below the bars), a line every few points.
        let shot = shoot(window, name)
        let (left, right) = (corners[3], corners[2])
        func along(_ f: CGFloat) -> CGPoint { CGPoint(x: left.x + (right.x - left.x) * f, y: left.y + (right.y - left.y) * f) }
        // (Zoomed in, the box goes past the screen's edge: only the part on the screen.)
        let onScreen = window.bounds.insetBy(dx: 6, dy: 6)
        let end = stride(from: CGFloat(0.95), to: 0.05, by: -0.01).first { onScreen.contains(along($0)) } ?? 0.95
        let samples = (0..<9).map { i -> Int in
            let p = along(end * (0.55 + CGFloat(i) * 0.05))
            return marked(shot, in: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3))
        }
        print("TEXTBOX OUTLINE \(name): outline \(outline.integral) box \(box.integral) text view \(text.integral) bottom edge \(samples)")
        XCTAssertGreaterThanOrEqual(samples.filter { $0 > 0 }.count, 8, "\(name): the outline is drawn on the screen", file: file, line: line)
        return outline
    }

    func testTheBoxBeingWrittenInShowsItsOutline() throws {
        let url = try library.create(title: "枠", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 100, y: 200)), pencil: true)
        let empty = try checkOutline(editor, window, "71-outline-empty")
        editor.typeForTesting("Outline")
        let one = try checkOutline(editor, window, "72-outline-one-line")
        XCTAssertEqual(one.height, empty.height, accuracy: 1)
        editor.typeForTesting("\nSecond line")
        let two = try checkOutline(editor, window, "73-outline-two-lines")
        XCTAssertGreaterThan(two.height, one.height + 10, "a new line: the outline is taller")
        editor.endTextEditingForTesting()
        XCTAssertNil(editor.textEditingOutlineForTesting, "no outline once written")

        // Zoomed in and out, and turned: the outline still on the text.
        for (name, zoom) in [("74-outline-zoom-in", CGFloat(2)), ("75-outline-zoom-out", CGFloat(0.7))] {
            editor.zoomForTesting(zoom)
            editor.settleForTesting()
            spin(0.5)
            editor.tapForTesting(at: editor.canvasForScreenPointForTesting(CGPoint(x: 200, y: 700)), pencil: true)
            XCTAssertTrue(editor.isWritingTextForTesting)
            editor.typeForTesting("Zoom\nzoomed")
            _ = try checkOutline(editor, window, name)
            editor.endTextEditingForTesting()
        }
        editor.zoomForTesting(1)
        editor.settleForTesting()
        spin(0.5)
        var box = try XCTUnwrap(editor.elementsForTesting.first { $0.string.hasPrefix("Outline") })
        editor.tapForTesting(at: box.center, pencil: true)
        editor.rotateSelectionForTesting(by: .pi / 6)
        editor.placeSelectionForTesting()
        box = try XCTUnwrap(editor.elementsForTesting.first { $0.string.hasPrefix("Outline") })
        editor.tapForTesting(at: box.center, pencil: true)
        editor.tapForTesting(at: box.center, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting)
        let turned = try checkOutline(editor, window, "76-outline-turned")
        editor.typeForTesting("\nThird")
        let taller = try checkOutline(editor, window, "77-outline-turned-taller")
        XCTAssertGreaterThan(taller.height, turned.height + 5, "turned, a new line: the outline grows too")
        editor.endTextEditingForTesting()
    }

    /// The keyboard's top in the editor view as the editor reads it.
    private func keyboard(_ editor: InkNoteViewController, height: CGFloat) -> CGRect {
        let b = editor.view.bounds
        let frame = CGRect(x: 0, y: b.maxY - height, width: b.width, height: height)
        let screen = editor.view.convert(frame, to: editor.view.window!.screen.coordinateSpace)
        editor.keyboardForTesting(screen)
        spin(0.8)
        return frame
    }

    private func checkAboveKeyboard(_ editor: InkNoteViewController, _ window: UIWindow, _ name: String, _ kb: CGRect,
                                    exactly: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws {
        spin(0.8)
        // The keyboard as the editor last heard of it: the one told here, or the simulator's own
        // keyboard telling of itself after it.
        let told = kb
        let top = try XCTUnwrap(editor.keyboardTopForTesting, "\(name): a keyboard", file: file, line: line)
        let kb = CGRect(x: told.minX, y: top, width: told.width, height: editor.view.bounds.maxY - top)
        let caret = try XCTUnwrap(editor.textCaretRectForTesting, "\(name): a caret", file: file, line: line)
        print("TEXTBOX KEYBOARD \(name): caret \(caret) keyboard told \(told.minY) top \(kb.minY) gap \(kb.minY - caret.maxY) " +
              "offset \(editor.contentOffsetForTesting.y) max \(editor.maxContentOffsetForTesting) room \(editor.keyboardInsetForTesting)")
        XCTAssertLessThanOrEqual(caret.maxY, kb.minY - InkNoteViewController.keyboardGap + 1,
                                 "\(name): the caret's line is above the keyboard", file: file, line: line)
        if exactly {
            // 16 points above the keyboard it was lifted for: the one told here, or the
            // simulator's own if that came after (a lower one does not move it back down).
            let gap = kb.minY - caret.maxY, gapAbove = InkNoteViewController.keyboardGap
            XCTAssertGreaterThanOrEqual(gap, gapAbove - 1.5, "\(name): 16 points above it", file: file, line: line)
            XCTAssertLessThanOrEqual(gap, gapAbove + max(0, kb.minY - told.minY) + 1.5,
                                     "\(name): no higher than 16 points above the keyboard it was lifted for", file: file, line: line)
        }
        let shot = shoot(window, name, keyboard: kb)
        XCTAssertGreaterThan(shot.dark(in: CGRect(x: caret.minX - 60, y: caret.minY, width: 62, height: caret.height)), 0,
                             "\(name): text by the caret", file: file, line: line)
    }

    func testWritingUnderTheKeyboardBringsTheLineAboveIt() throws {
        let url = try library.create(title: "キーボードの上", pdf: TextBoxImageTests.blankPDF(pages: 2))
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        // Above the keyboard already: nothing moves.
        editor.tapForTesting(at: editor.canvasForScreenPointForTesting(CGPoint(x: 200, y: 300)), pencil: true)
        editor.typeForTesting("Above")
        let top = editor.contentOffsetForTesting
        var kb = keyboard(editor, height: 420)
        XCTAssertEqual(editor.contentOffsetForTesting.y, top.y, accuracy: 0.5, "above the keyboard: not scrolled")
        editor.endTextEditingForTesting()

        // Started under it: the note goes up until the line is 16 points above it.
        let start = editor.contentOffsetForTesting
        editor.tapForTesting(at: editor.canvasForScreenPointForTesting(CGPoint(x: 200, y: kb.minY + 150)), pencil: true)
        editor.typeForTesting("Under the keyboard")
        kb = keyboard(editor, height: 420)
        try checkAboveKeyboard(editor, window, "81-keyboard-started-under", kb)
        XCTAssertGreaterThan(editor.contentOffsetForTesting.y, start.y + 100, "scrolled up")
        // New lines, typed and wrapped: kept above it.
        editor.typeForTesting("\nTwo")
        try checkAboveKeyboard(editor, window, "82-keyboard-new-line", kb)
        editor.typeForTesting("\nThree\nFour")
        try checkAboveKeyboard(editor, window, "83-keyboard-more-lines", kb)
        editor.typeForTesting(" " + String(repeating: "wrapping onto the next line ", count: 6))
        try checkAboveKeyboard(editor, window, "84-keyboard-wrapped", kb)
        // A taller keyboard (the predictions bar, a turn): the same rule.
        kb = keyboard(editor, height: 520)
        try checkAboveKeyboard(editor, window, "85-keyboard-taller", kb)
        // A smaller one (a hardware keyboard's bar): nothing to do, nothing moves back.
        let offset = editor.contentOffsetForTesting
        kb = keyboard(editor, height: 70)
        XCTAssertEqual(editor.contentOffsetForTesting.y, offset.y, accuracy: 0.5, "a smaller keyboard: not scrolled back")
        try checkAboveKeyboard(editor, window, "86-keyboard-hardware", kb, exactly: false)
        // Done: the note stays where it is.
        editor.endTextEditingForTesting()
        spin(0.3)
        XCTAssertEqual(editor.contentOffsetForTesting.y, offset.y, accuracy: 0.5, "ended: not scrolled back")
        XCTAssertEqual(try saved(editor, note).count, 2)
    }

    func testWritingAtTheEndOfTheNoteAddsRoomUnderItForTheKeyboard() throws {
        let url = try library.create(title: "いちばん下", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        editor.contentOffsetForTesting = CGPoint(x: editor.contentOffsetForTesting.x, y: editor.maxContentOffsetForTesting)
        spin(0.3)
        let page = editor.pageFramesForTesting[0]
        let bottom = editor.screenPointForTesting(CGPoint(x: page.minX, y: page.maxY)).y
        editor.tapForTesting(at: editor.canvasForScreenPointForTesting(CGPoint(x: 200, y: bottom - 40)), pencil: true)
        editor.typeForTesting("At the bottom of the page")
        let kb = keyboard(editor, height: 420)
        try checkAboveKeyboard(editor, window, "87-keyboard-page-bottom", kb)
        XCTAssertGreaterThan(editor.keyboardInsetForTesting, 0, "room added under the page")
        XCTAssertGreaterThan(editor.contentOffsetForTesting.y, editor.maxContentOffsetForTesting, "scrolled into it")
        editor.typeForTesting("\nAnd one more line")
        try checkAboveKeyboard(editor, window, "88-keyboard-page-bottom-new-line", kb)

        // Done: back smoothly to the end of the note, the room gone with it.
        editor.watchOffsetJumpsForTesting(true)
        defer { editor.watchOffsetJumpsForTesting(false) }
        try checkScrollBack(editor, window, "89-keyboard-ended") { editor.endTextEditingForTesting() }
        XCTAssertEqual(try saved(editor, note).first?.string, "At the bottom of the page\nAnd one more line")
        // Again, ended by Escape (back to the pen), then by choosing the eraser.
        for (name, end) in [("89b-ended-escape-pen", { _ = editor.pressEscapeForTesting() }),
                            ("89c-ended-eraser-chosen", { editor.setToolForTesting(.eraser) })] as [(String, () -> Void)] {
            editor.setToolForTesting(.text)
            editor.contentOffsetForTesting = CGPoint(x: editor.contentOffsetForTesting.x, y: editor.maxContentOffsetForTesting)
            spin(0.3)
            let bottom = editor.screenPointForTesting(CGPoint(x: page.minX, y: page.maxY)).y
            let x: CGFloat = name.hasPrefix("89b") ? 560 : 800
            editor.tapForTesting(at: editor.canvasForScreenPointForTesting(CGPoint(x: x, y: bottom - 40)), pencil: true)
            editor.typeForTesting("Again\nand again")
            _ = keyboard(editor, height: 420)
            XCTAssertGreaterThan(editor.keyboardInsetForTesting, 0, "\(name): room added")
            try checkScrollBack(editor, window, name, end: end)
        }
    }

    /// Writing ended (`end`) scrolled into the room under the last page: back to the end of the
    /// note by UIKit's scroll animation (never set there at once), the room gone. The offset
    /// printed as it goes. (How many frames the animation gets depends on how busy the CI
    /// machine is: when the main thread is held up past its length, its first step is its last.)
    private func checkScrollBack(_ editor: InkNoteViewController, _ window: UIWindow, _ name: String,
                                 file: StaticString = #filePath, line: UInt = #line, end: () -> Void) throws {
        let offset = editor.contentOffsetForTesting
        XCTAssertGreaterThan(offset.y, editor.maxContentOffsetForTesting + 1, "\(name): scrolled into the room", file: file, line: line)
        editor.keyboardForTesting(nil)
        print("TEXTBOX SCROLL BACK \(name): ending at \(offset.y), end of the note \(editor.maxContentOffsetForTesting)")
        editor.offsetJumpsForTesting = []
        end()
        var path: [Int] = [Int(editor.contentOffsetForTesting.y)]
        for _ in 0..<20 {
            spin(0.03)
            path.append(Int(editor.contentOffsetForTesting.y))
        }
        print("TEXTBOX SCROLL BACK \(name): offsets every 30 ms \(path)")
        spin(0.5)
        let jumps = editor.offsetJumpsForTesting
        XCTAssertFalse(jumps.isEmpty, "\(name): it went back", file: file, line: line)
        XCTAssertTrue(jumps.allSatisfy { $0.animated }, "\(name): back by the scroll animation, not set at once: \(jumps)", file: file, line: line)
        XCTAssertEqual(editor.contentOffsetForTesting.y, editor.maxContentOffsetForTesting, accuracy: 1, "\(name): back at the end of the note",
                       file: file, line: line)
        XCTAssertEqual(editor.keyboardInsetForTesting, 0, "\(name): the room is gone", file: file, line: line)
        shoot(window, name)
    }

    func testWritingInTheMiddleOfTheNoteKeepsWhereItIsWhenEnded() throws {
        let url = try library.create(title: "まんなか", pdf: TextBoxImageTests.blankPDF(pages: 3))
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        // Writing low on the screen in the middle of the note: scrolled up for the keyboard, in
        // the note's own range (no room added).
        let kb = keyboard(editor, height: 420)
        editor.tapForTesting(at: editor.canvasForScreenPointForTesting(CGPoint(x: 200, y: window.bounds.height - 100)), pencil: true)
        editor.typeForTesting("Middle of the note")
        try checkAboveKeyboard(editor, window, "8a-keyboard-middle", kb)
        XCTAssertEqual(editor.keyboardInsetForTesting, 0, "no room added in the middle of the note")
        let offset = editor.contentOffsetForTesting
        editor.keyboardForTesting(nil)
        editor.endTextEditingForTesting()
        spin(0.6)
        XCTAssertEqual(editor.contentOffsetForTesting.y, offset.y, accuracy: 0.5, "ended: the note stays where it is")
        shoot(window, "8b-keyboard-middle-ended")
    }

    // MARK: Turning snaps level and upright

    private func degrees(_ d: CGFloat) -> CGFloat { d * .pi / 180 }

    /// `a` and `b` the same turn (degrees, any number of whole turns apart).
    private func sameTurn(_ a: CGFloat, _ b: CGFloat, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        XCTAssertEqual(d, 0, accuracy: 0.01, "\(message): \(a)° for \(b)°", file: file, line: line)
    }

    /// One drag of the rotate handle through `hand` (degrees from where it was taken): the turn
    /// to the page after each is `want`; `taps` light taps meanwhile.
    private func checkTurning(_ editor: InkNoteViewController, _ name: String, hand: [CGFloat], want: [CGFloat], taps: Int,
                              file: StaticString = #filePath, line: UInt = #line) {
        let before = editor.rotationSnapFeedbacksForTesting
        let got = editor.dragRotationForTesting(through: hand.map(degrees))
        print("TEXTBOX TURN \(name): hand \(hand) -> page \(got.map { ($0 * 100).rounded() / 100 }) taps \(editor.rotationSnapFeedbacksForTesting - before)")
        XCTAssertEqual(got.count, want.count, file: file, line: line)
        for (i, (g, w)) in zip(got, want).enumerated() { sameTurn(g, w, "\(name) step \(i + 1) (hand \(hand[i])°)", file: file, line: line) }
        XCTAssertEqual(editor.rotationSnapFeedbacksForTesting - before, taps, "\(name): light taps", file: file, line: line)
    }

    func testTurningSnapsLevelAndUprightToThePage() throws {
        let url = try library.create(title: "回転", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let k = Float(1000 / note.toc.unitWidth)
        note.apply([0: [PageStroke(p: [100 * k, 600 * k, 300 * k, 640 * k], w: 2, c: [0, 0, 0])]], origin: nil)
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }
        spin(0.3)
        // 0° (held at it from the start, no tap), free past 5°, held at 90°, 180°, 270° and 360°.
        let hand: [CGFloat] = [3, 4.9, 5.5, 10, 30, 85.5, 92, 95.5, 177, 184, 266, 274.5, 358]
        let want: [CGFloat] = [0, 0, 5.5, 10, 30, 90, 90, 95.5, 180, 180, 270, 270, 0]

        // The lasso, turned with the transform button.
        editor.setToolForTesting(.lasso)
        editor.lassoForTesting(editor.pageFramesForTesting[0].insetBy(dx: 2, dy: 2))
        editor.lassoActionForTesting(.transform)
        XCTAssertNotNil(editor.selectionForTesting)
        checkTurning(editor, "lasso", hand: hand, want: want, taps: 4)
        _ = editor.dragRotationForTesting(through: [degrees(88)])
        shoot(window, "91-turn-lasso-snapped")
        editor.placeSelectionForTesting()
        let line = try XCTUnwrap(editor.canvasStrokesForTesting.first?.points)
        let xs = line.map(\.x), ys = line.map(\.y)
        print("TEXTBOX TURN lasso placed: width \(xs.max()! - xs.min()!) height \(ys.max()! - ys.min()!)")

        editor.setToolForTesting(.text)
        // A text box turned 10° already: held at 0° and 90° to the page, not to where it was.
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 100, y: 200)), pencil: true)
        editor.typeForTesting("Turned text")
        editor.endTextEditingForTesting()
        var box = try XCTUnwrap(editor.elementsForTesting.first { $0.isText })
        editor.tapForTesting(at: box.center, pencil: true)
        editor.rotateSelectionForTesting(by: degrees(10))
        editor.placeSelectionForTesting()
        box = try XCTUnwrap(editor.elementsForTesting.first { $0.isText })
        XCTAssertEqual(box.rotation, degrees(10), accuracy: 0.001)
        editor.tapForTesting(at: box.center, pencil: true)
        checkTurning(editor, "text box from 10°", hand: [-3, -6, -12, -16, 78, 84, 86], want: [7, 0, 0, -6, 90, 90, 96], taps: 2)
        _ = editor.dragRotationForTesting(through: [degrees(-97)])
        editor.placeSelectionForTesting()
        box = try XCTUnwrap(editor.elementsForTesting.first { $0.isText })
        XCTAssertEqual(box.rotation, 0, accuracy: 0.0001, "put down level")
        checkShown(editor, box, "93-turn-text-level")
        XCTAssertEqual(CGFloat(try XCTUnwrap(try saved(editor, note).first { $0.isText }).r ?? 0), 0, accuracy: 0.0001, "saved level")

        // A picture.
        editor.addPictureForTesting(TextBoxImageTests.picturePNG())
        XCTAssertNotNil(editor.heldElementForTesting)
        checkTurning(editor, "picture", hand: hand, want: want, taps: 4)
        _ = editor.dragRotationForTesting(through: [degrees(-93)])
        editor.placeSelectionForTesting()
        let picture = try only(editor, picture: true)
        sameTurn(picture.rotation * 180 / .pi, -90, "the picture put down upright")
        shoot(window, "92-turn-picture-snapped")
    }
}

// MARK: - Writing with a held box's handles, boxes as wide as their text, sizes to the page

extension TextBoxScreenTests {
    /// Where the dark pixels in `rect` (window points) are (nil: none).
    private func darkBounds(_ shot: Shot, in rect: CGRect) -> CGRect? {
        let r = CGRect(x: rect.minX * shot.scale, y: rect.minY * shot.scale, width: rect.width * shot.scale, height: rect.height * shot.scale)
            .intersection(CGRect(x: 0, y: 0, width: shot.width, height: shot.height))
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        var box = CGRect.null
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.maxX) {
                let i = (y * shot.width + x) * 4
                if max(shot.bytes[i], max(shot.bytes[i + 1], shot.bytes[i + 2])) < 90 {
                    box = box.union(CGRect(x: CGFloat(x) / shot.scale, y: CGFloat(y) / shot.scale, width: 1 / shot.scale, height: 1 / shot.scale))
                }
            }
        }
        return box.isNull ? nil : box
    }

    /// The box being written in on the screen (window points), its margins included.
    private func editingScreenBox(_ editor: InkNoteViewController) throws -> CGRect {
        let corners = try XCTUnwrap(editor.textEditingCornersForTesting)
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    func testWritingShowsTheHeldBoxsHandlesAndBarAndItsWidthCanBeSet() throws {
        let url = try library.create(title: "入力中のつまみ", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }
        func texts() -> [String] { editor.elementsForTesting.filter(\.isText).map(\.string) }

        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 100, y: 200)), pencil: true)
        editor.typeForTesting("Writing with the handles out")
        spin(0.3)
        // Written in: the frame, the side and turn handles and the bar, as when held.
        XCTAssertTrue(editor.isWritingTextForTesting)
        XCTAssertTrue(editor.textEditingHeldForTesting, "the box written in is shown as held")
        XCTAssertTrue(editor.lassoBarShownForTesting, "the bar is out")
        XCTAssertEqual(editor.heldSideHandlesForTesting.count, 2, "the side handles are out")
        XCTAssertTrue(editor.textViewForTesting?.isFirstResponder ?? false, "the keyboard stays up")
        _ = try checkOutline(editor, window, "90-writing-held-ui")

        // The right handle dragged in: the box has that width and wraps there, writing going on.
        let before = try XCTUnwrap(editor.textEditingElementForTesting)
        XCTAssertNil(before.w)
        let oneLine = before.size.height
        let width = before.size.width * 0.45
        let handle = editor.heldSideHandlesForTesting[1]
        XCTAssertEqual(editor.selectionHitForTesting(handle), "side(1)")
        editor.dragTextSideForTesting(1, to: CGPoint(x: CGFloat(before.x) + width, y: handle.y))
        spin(0.3)
        XCTAssertTrue(editor.isWritingTextForTesting, "still writing after the width is set")
        XCTAssertTrue(editor.textViewForTesting?.isFirstResponder ?? false, "the keyboard is still up")
        let narrow = try XCTUnwrap(editor.textEditingElementForTesting)
        XCTAssertEqual(CGFloat(narrow.w ?? 0), width, accuracy: 0.5, "the box's own width")
        XCTAssertEqual(narrow.x, before.x, accuracy: 0.01, "the left edge stays")
        XCTAssertEqual(try XCTUnwrap(editor.textEditingSizeForTesting).width, width, accuracy: 0.5, "written in at that width")
        XCTAssertGreaterThan(narrow.size.height, oneLine * 1.5, "the text wraps there")
        let shown = lines(editor, window, "91-writing-narrowed")
        XCTAssertGreaterThanOrEqual(shown.lines.count, 2, "wrapped onto more lines on the screen")
        _ = try checkOutline(editor, window, "91-writing-narrowed-outline")
        editor.typeForTesting(" and on")
        XCTAssertEqual(try XCTUnwrap(editor.textEditingElementForTesting).string, "Writing with the handles out and on")

        // Turned while writing.
        editor.rotateSelectionForTesting(by: degrees(30))
        spin(0.3)
        XCTAssertTrue(editor.isWritingTextForTesting, "still writing after turning")
        sameTurn(try XCTUnwrap(editor.textEditingElementForTesting).rotation * 180 / .pi, 30, "turned while writing")
        _ = try checkOutline(editor, window, "92-writing-turned")

        // The bar: colour (all the text) and copy go on writing.
        editor.selectionActionForTesting(.color(SIMD3<Float>(1, 0, 0)))
        XCTAssertTrue(editor.isWritingTextForTesting, "still writing after the colour")
        XCTAssertTrue(try XCTUnwrap(editor.textEditingElementForTesting?.text).allSatisfy { $0.c == [1, 0, 0] }, "all of it red")
        editor.selectionActionForTesting(.copy)
        XCTAssertTrue(editor.isWritingTextForTesting, "still writing after copying")
        shoot(window, "93-writing-red")
        editor.endTextEditingForTesting()
        let put = try XCTUnwrap(try saved(editor, note).first)
        XCTAssertNotNil(put.w, "the width set while writing is kept")
        XCTAssertEqual(put.text?.allSatisfy { $0.c == [1, 0, 0] }, true)

        // Duplicate while writing: the box is put down and a copy is held.
        let box = try only(editor)
        editor.tapForTesting(at: box.center, pencil: true)
        editor.tapForTesting(at: box.center, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting)
        editor.selectionActionForTesting(.duplicate)
        XCTAssertFalse(editor.isWritingTextForTesting, "duplicate: writing ends")
        XCTAssertNotNil(editor.heldElementForTesting, "the copy is held")
        editor.placeSelectionForTesting()
        XCTAssertEqual(texts().count, 2, "the box and its copy")
        editor.setToolForTesting(.text)

        // Delete while writing: the box goes.
        editor.tapForTesting(at: box.center, pencil: true)
        editor.tapForTesting(at: box.center, pencil: true)
        XCTAssertTrue(editor.isWritingTextForTesting)
        editor.selectionActionForTesting(.delete)
        XCTAssertFalse(editor.isWritingTextForTesting, "delete: writing ends")
        XCTAssertEqual(texts().count, 1, "the box written in went")
    }

    func testABoxWithoutAWidthGrowsWithItsTextAndLooksTheSameWhenEnded() throws {
        let url = try library.create(title: "のびる箱", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }
        let page = editor.pageFramesForTesting[0]

        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 300, y: 200)), pencil: true)
        // Empty: one character wide.
        let empty = try XCTUnwrap(editor.textEditingElementForTesting)
        let size = CGFloat(try XCTUnwrap(empty.text?.first?.size))
        let insets = PageText.insets(empty)
        let emptyInner = try XCTUnwrap(editor.textEditingSizeForTesting).width - insets.left - insets.right
        XCTAssertEqual(emptyInner, size, accuracy: 0.6, "empty: one character wide")
        XCTAssertEqual(empty.size.width, try XCTUnwrap(editor.textEditingSizeForTesting).width, accuracy: 0.01, "as the page would draw it")
        _ = try checkOutline(editor, window, "94-autowidth-empty")

        // A few letters: as wide as they are.
        editor.typeForTesting("Hi")
        let short = try XCTUnwrap(editor.textEditingSizeForTesting)
        editor.typeForTesting(" there")
        let longer = try XCTUnwrap(editor.textEditingSizeForTesting)
        XCTAssertGreaterThan(longer.width, short.width + size, "wider as it is written")
        XCTAssertLessThan(CGFloat(empty.x) + longer.width, page.maxX - size * 4, "not out to the page's edge")
        XCTAssertEqual(longer.height, short.height, accuracy: 0.5, "one line")
        let outline = try checkOutline(editor, window, "95-autowidth-short")
        XCTAssertEqual(outline.width, try editingScreenBox(editor).width, accuracy: 1)

        // Long: out to the page's right edge, then onto more lines.
        editor.typeForTesting(", this line goes on and on until it reaches the right edge of the page and wraps there, then it goes on and on again on the next line and the one after")
        let long = try XCTUnwrap(editor.textEditingElementForTesting)
        let longSize = try XCTUnwrap(editor.textEditingSizeForTesting)
        // (As wide as its widest line: a word that did not fit went onto the next.)
        // (Its text up to the page's right edge; the margin right of it may go past.)
        let textRight = CGFloat(long.x) + longSize.width - PageText.insets(long).right
        XCTAssertLessThanOrEqual(textRight, page.maxX + 0.5, "the text not past the page's right edge")
        XCTAssertGreaterThan(textRight, page.maxX - size * 6, "wraps at the page's right edge")
        XCTAssertGreaterThan(longSize.height, short.height * 1.5, "then taller")
        // A new line: taller.
        editor.typeForTesting("\nNew")
        let lined = try XCTUnwrap(editor.textEditingSizeForTesting)
        XCTAssertGreaterThan(lined.height, longSize.height + size * 0.8, "a new line: taller")
        XCTAssertEqual(lined.width, longSize.width, accuracy: 0.5)
        _ = try checkOutline(editor, window, "96-autowidth-wrapped")

        // Ended: the same size and place, and the text where it was on the screen.
        let current = try XCTUnwrap(editor.textEditingElementForTesting)
        XCTAssertEqual(current.size.width, lined.width, accuracy: 0.01, "the page's size is the size written in")
        XCTAssertEqual(current.size.height, lined.height, accuracy: 0.6)
        let area = try editingScreenBox(editor).insetBy(dx: -4, dy: -4)
        let writing = shoot(window, "97a-autowidth-before-end")
        let textBefore = darkBounds(writing, in: area)
        editor.endTextEditingForTesting()
        let placed = try only(editor)
        XCTAssertEqual(placed.x, current.x, accuracy: 0.01)
        XCTAssertEqual(placed.y, current.y, accuracy: 0.01)
        XCTAssertEqual(placed.size.width, current.size.width, accuracy: 0.01, "no change of width when ended")
        XCTAssertEqual(placed.size.height, current.size.height, accuracy: 0.01, "no change of height when ended")
        checkShown(editor, placed, "97b-autowidth-ended", rows: 2)
        // The text as drawn on the page (the renderer's frame) where the text view showed it.
        let a = try XCTUnwrap(textBefore, "text on the screen while writing")
        var want = CGRect.null, got = CGRect.null
        let drawn = try XCTUnwrap(frame(editor) { f in
            let r = pixels(editor, placed, frameWidth: f.width).insetBy(dx: -8, dy: -8)
            return f.count(in: r, isDark) > 50
        }, "a frame drawn")
        for corner in [CGPoint(x: a.minX, y: a.minY), CGPoint(x: a.maxX, y: a.maxY)] {
            let p = editor.framePixelForTesting(editor.canvasForScreenPointForTesting(corner), frameWidth: drawn.width)
            want = want.union(CGRect(origin: p, size: .zero))
        }
        let search = pixels(editor, placed, frameWidth: drawn.width).insetBy(dx: -8, dy: -8)
            .intersection(CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height))
        for y in Int(search.minY)..<Int(search.maxY) {
            for x in Int(search.minX)..<Int(search.maxX) where isDark(drawn.rgb(x, y)) {
                got = got.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let k = CGFloat(drawn.width) / window.bounds.width
        print("TEXTBOX AUTOWIDTH: writing \(a.integral) (frame \(want.integral)) ended \(got.integral) frame pixels per point \(k)")
        XCTAssertFalse(got.isNull, "the text drawn once ended")
        XCTAssertEqual(got.minX, want.minX, accuracy: 2 * k, "the text does not move when ended (left)")
        XCTAssertEqual(got.minY, want.minY, accuracy: 2 * k, "(top)")
        XCTAssertEqual(got.maxX, want.maxX, accuracy: 2 * k, "(right)")
        XCTAssertEqual(got.maxY, want.maxY, accuracy: 2 * k, "(bottom)")
    }

    private static func pagePDF(width: CGFloat, height: CGFloat) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: height)).pdfData { $0.beginPage() }
    }

    func testTextSizesAreToThePageAsPenWidthsAreAndEighteenToStart() throws {
        XCTAssertEqual(TextRun.defaultSize, 18, "a new box's size to start")
        var screen: [String: CGFloat] = [:]
        for (name, w, h) in [("A4", CGFloat(595), CGFloat(842)), ("large-landscape", CGFloat(1684), CGFloat(1191))] {
            let url = try library.create(title: "大きさ \(name)", pdf: Self.pagePDF(width: w, height: h))
            let note = try library.open(url)
            defer { library.close(note) }
            let (editor, window) = openEditor(note)
            defer { window.isHidden = true }
            editor.zoomForTesting(1)
            editor.settleForTesting()
            let perText = editor.canvasPerTextPointForTesting(page: 0)
            let perInk = editor.canvasPerPointForTesting(page: 0) * CGFloat(note.toc.unitWidth) / 1000

            editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 60, y: 100)), pencil: true)
            editor.applyTextStyleForTesting(.size(12 - Int(TextSettings.shared.style.size.rounded())))
            XCTAssertEqual(editor.textBarSizeForTesting, 12, "\(name): the sub bar shows 12")
            editor.typeForTesting("Size twelve Ag")
            let e = try XCTUnwrap(editor.textEditingElementForTesting)
            let canvasSize = CGFloat(try XCTUnwrap(e.text?.first?.size))
            XCTAssertEqual(canvasSize, 12 * perText, accuracy: 0.01, "\(name): 12 screen points with the page not zoomed")
            // On the screen at this zoom (points), and next to a pen's width there.
            let zoom = try editingScreenBox(editor).width / max(try XCTUnwrap(editor.textEditingSizeForTesting).width, 0.001)
            screen[name] = canvasSize * zoom
            screen[name + "-pen"] = 2 * perInk * zoom
            shoot(window, "98-size-\(name)")
            editor.endTextEditingForTesting()
            // Saved in PDF points of its page, as before (older apps read it the same).
            let saved = try XCTUnwrap(try saved(editor, note).first?.text?.first?.size)
            XCTAssertEqual(CGFloat(saved), canvasSize / editor.canvasPerPointForTesting(page: 0), accuracy: 0.01)
            print("TEXTBOX SIZE \(name): canvas \(canvasSize) per text point \(perText) saved \(saved) pt on a \(w)-wide page, screen \(screen[name]!)")
        }
        let a4 = try XCTUnwrap(screen["A4"]), large = try XCTUnwrap(screen["large-landscape"])
        XCTAssertEqual(a4, large, accuracy: 0.05, "the same number, the same size on the screen on either page")
        let penA4 = try XCTUnwrap(screen["A4-pen"]), penLarge = try XCTUnwrap(screen["large-landscape-pen"])
        XCTAssertEqual(a4 / penA4, large / penLarge, accuracy: 0.01, "text to a pen's width the same on either page")
    }

    func testABoxSavedBeforeKeepsItsLookAndSize() throws {
        let url = try library.create(title: "前からの箱", pdf: TextBoxImageTests.blankPDF())
        var note = try library.open(url)
        // As earlier builds saved it: the size in the page's PDF points.
        var old = PageElement.textBox(at: CGPoint(x: 100, y: 200), wrap: 500, style: .defaultStyle)
        old.text = [TextRun(t: "An older box", font: nil, size: 18, b: nil, i: nil, align: nil, c: [0, 0, 0])]
        note.apply([0: [.element(old)]], origin: nil)
        try note.saveNow()
        library.close(note)
        NoteDocument.saveQueue.sync {}
        note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        let box = try only(editor)
        let perPoint = editor.canvasPerPointForTesting(page: 0)
        XCTAssertEqual(CGFloat(try XCTUnwrap(box.text?.first?.size)), 18 * perPoint, accuracy: 0.01, "shown as before")
        checkShown(editor, box, "99-older-box")
        // Held: the sub bar shows it in screen points.
        editor.tapForTesting(at: box.center, pencil: true)
        let shown = 18 * perPoint / editor.canvasPerTextPointForTesting(page: 0)
        XCTAssertEqual(editor.textBarSizeForTesting, Int(shown.rounded()), "the sub bar: its size in screen points")
        editor.placeSelectionForTesting()
        let saved = try XCTUnwrap(try saved(editor, note).first)
        XCTAssertEqual(saved.text?.first?.size ?? 0, 18, accuracy: 0.001, "still 18 points in the file")
    }
}

// MARK: - The first size, and the pen again once writing ends

extension TextBoxScreenTests {
    func testANewBoxStartsAtEighteen() throws {
        TextSettings.shared.resetForTesting()
        let url = try library.create(title: "18", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 80, y: 150)), pencil: true)
        XCTAssertEqual(editor.textBarSizeForTesting, 18, "the sub bar shows 18")
        editor.typeForTesting("Eighteen Ag")
        let e = try XCTUnwrap(editor.textEditingElementForTesting)
        XCTAssertEqual(CGFloat(try XCTUnwrap(e.text?.first?.size)), 18 * editor.canvasPerTextPointForTesting(page: 0), accuracy: 0.01,
                       "18 screen points with the page not zoomed")
        shoot(window, "a0-size-18")
        editor.endTextEditingForTesting()
    }

    private func pencilDrag(_ editor: InkNoteViewController, from a: CGPoint, to b: CGPoint) {
        editor.handle(.down, [.init(location: a, time: 1)])
        for i in 1...8 {
            let f = CGFloat(i) / 8
            editor.handle(.move, [.init(location: CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f), time: 1 + Double(i) * 0.01)])
        }
        editor.handle(.up, [.init(location: b, time: 1.1)])
        spin(0.1)
    }

    func testEndingWritingGoesBackToTheLastPenAndTheEndingTouchDrawsNothing() throws {
        let url = try library.create(title: "ペンに戻る", pdf: TextBoxImageTests.blankPDF())
        let note = try library.open(url)
        defer { library.close(note) }
        let (editor, window) = openEditor(note)
        defer { window.isHidden = true }

        // The pen as last used: the second slot, another colour.
        let pen = PenSettings.shared
        let slot = pen.selectedSlot, colour = pen.selectedColor
        defer {
            pen.selectSlot(slot)
            pen.selectColor(colour)
        }
        pen.selectSlot(1)
        pen.selectColor(2)
        editor.setToolForTesting(.pen)
        let used = (slot: pen.selectedSlot, colour: pen.selectedColor, width: pen.width, style: pen.style)
        func checkPen(_ how: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertFalse(editor.isWritingTextForTesting, "\(how): ended", file: file, line: line)
            XCTAssertEqual(editor.toolForTesting, .pen, "\(how): the pen", file: file, line: line)
            XCTAssertEqual(pen.selectedSlot, used.slot, "\(how): the pen last used", file: file, line: line)
            XCTAssertEqual(pen.selectedColor, used.colour, "\(how): its colour", file: file, line: line)
            XCTAssertEqual(pen.width, used.width, "\(how): its width", file: file, line: line)
            XCTAssertEqual(pen.style, used.style, "\(how): its kind", file: file, line: line)
        }
        func startWriting(_ y: CGFloat, _ text: String) {
            editor.setToolForTesting(.text)
            editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 80, y: y)), pencil: true)
            XCTAssertTrue(editor.isWritingTextForTesting)
            if !text.isEmpty { editor.typeForTesting(text) }
        }

        // A Pencil drag outside: ends it, back to the pen; that touch draws nothing, makes no box.
        startWriting(100, "Pencil outside")
        let ink = editor.inkStrokeCountForTesting
        let boxes = editor.elementsForTesting.count
        pencilDrag(editor, from: canvas(editor, note, CGPoint(x: 300, y: 500)), to: canvas(editor, note, CGPoint(x: 420, y: 560)))
        checkPen("Pencil outside")
        XCTAssertEqual(editor.inkStrokeCountForTesting, ink, "the touch that ended it drew nothing")
        XCTAssertEqual(editor.elementsForTesting.count, boxes + 1, "only the box written, no new one")
        shoot(window, "a1-ended-pencil-outside")
        // The next touch writes with the pen.
        pencilDrag(editor, from: canvas(editor, note, CGPoint(x: 300, y: 500)), to: canvas(editor, note, CGPoint(x: 420, y: 560)))
        XCTAssertEqual(editor.inkStrokeCountForTesting, ink + 1, "the next touch writes")
        XCTAssertEqual(editor.toolForTesting, .pen)

        // A Pencil tap outside, a finger tap outside.
        for (pencil, y) in [(true, CGFloat(160)), (false, CGFloat(220))] {
            startWriting(y, pencil ? "Pencil tap" : "Finger tap")
            let before = editor.inkStrokeCountForTesting
            editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 400, y: 700)), pencil: pencil)
            checkPen(pencil ? "Pencil tap outside" : "finger tap outside")
            XCTAssertEqual(editor.inkStrokeCountForTesting, before, "the tap drew nothing")
        }
        // The keyboard closed.
        startWriting(280, "Keyboard")
        editor.textViewForTesting?.resignFirstResponder()
        spin()
        checkPen("keyboard closed")
        // Escape.
        startWriting(340, "Escape")
        XCTAssertTrue(editor.pressEscapeForTesting())
        checkPen("Escape")
        // Nothing written: the empty box goes, and the pen too.
        startWriting(400, "")
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 400, y: 700)), pencil: true)
        checkPen("empty box")
        XCTAssertFalse(editor.elementsForTesting.contains { $0.isText && $0.string.isEmpty }, "the empty box went")
        shoot(window, "a2-ended-all-ways")

        // Another tool chosen while writing: that tool.
        for (other, y) in [(InkNoteViewController.Tool.eraser, CGFloat(460)), (.lasso, CGFloat(520))] {
            startWriting(y, "Other tool")
            editor.setToolForTesting(other)
            XCTAssertFalse(editor.isWritingTextForTesting)
            XCTAssertEqual(editor.toolForTesting, other, "\(other) chosen while writing: it stays")
        }

        // A box held (not written in) and put down: the text tool stays.
        editor.setToolForTesting(.text)
        let box = try XCTUnwrap(editor.elementsForTesting.first { $0.string == "Keyboard" })
        editor.tapForTesting(at: box.center, pencil: true)
        XCTAssertNotNil(editor.heldElementForTesting)
        editor.placeSelectionForTesting()
        XCTAssertEqual(editor.toolForTesting, .text, "a box only held: the tool is not changed")
        XCTAssertEqual(Set(try saved(editor, note).map(\.string)),
                       ["Pencil outside", "Pencil tap", "Finger tap", "Keyboard", "Escape", "Other tool"])
    }
}
