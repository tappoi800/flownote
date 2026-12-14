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
        window.isHidden = false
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
    private func checkShown(_ editor: InkNoteViewController, _ e: PageElement, _ name: String,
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
            return (dark > 40, "dark pixels \(dark) in \(box.integral)")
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

        // Written, then a tap on empty space.
        write(editor, at: canvas(editor, note, CGPoint(x: 80, y: 120)), "Hello テキスト")
        editor.tapForTesting(at: canvas(editor, note, CGPoint(x: 400, y: 600)), pencil: true)
        XCTAssertFalse(editor.isWritingTextForTesting)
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
