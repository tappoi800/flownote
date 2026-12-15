import UIKit
import XCTest
@testable import FlowNote

/// Where a text box's text is drawn into pixels (the page's own drawing, `ElementTextures.bitmap`):
/// every way of drawing it has ink, on the main thread and on another thread, as the render
/// thread draws it, into a context of its own and into one UIKit makes.
final class TextArtProbeTests: XCTestCase {
    private func box(_ text: String, size: Float = 31) -> PageElement {
        var style = TextRun.defaultStyle
        style.size = size
        var e = PageElement.textBox(at: .zero, wrap: 2000, style: style)
        e.text?[0].t = text
        return e
    }

    private func inked(_ bytes: [UInt8]) -> Int {
        var n = 0
        for i in stride(from: 3, to: bytes.count, by: 4) where bytes[i] > 0 { n += 1 }
        return n
    }

    /// Drawn as the page draws it, into `cg` set up as `flip` says.
    private func draw(_ e: PageElement, flip: Bool) -> Int {
        let size = e.size
        let w = Int(size.width.rounded(.up)) * 2, h = Int(size.height.rounded(.up)) * 2
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            let cg = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            if flip {
                cg.translateBy(x: 0, y: CGFloat(h))
                cg.scaleBy(x: 2, y: -2)
            } else {
                cg.scaleBy(x: 2, y: 2)
            }
            PageText.draw(e, in: cg)
        }
        return inked(bytes)
    }

    func testWhereTheTextIsDrawn() {
        let e = box("Hello テキスト")
        print("TEXT ART size \(e.size) runs \(e.text ?? [])")
        let bitmap = ElementTextures.bitmap(e, images: nil, scale: 2)
        print("TEXT ART bitmap (as the render thread, on main): \(bitmap.map { inked($0.bytes) } ?? -1) of \((bitmap?.width ?? 0) * (bitmap?.height ?? 0))")
        print("TEXT ART own context, y down: \(draw(e, flip: true))")
        print("TEXT ART own context, y up: \(draw(e, flip: false))")
        let image = UIGraphicsImageRenderer(size: e.size).image { ctx in PageText.draw(e, in: ctx.cgContext) }
        var count = 0
        if let cg = image.cgImage, let data = cg.dataProvider?.data as Data? {
            let bytes = [UInt8](data)
            for i in stride(from: 0, to: bytes.count, by: cg.bitsPerPixel / 8) {
                let px = bytes[i..<min(i + 4, bytes.count)]
                if px.contains(where: { $0 > 0 && $0 < 200 }) { count += 1 }
            }
        }
        print("TEXT ART UIKit image renderer: \(count)")
        var background = -1
        let done = expectation(description: "other thread")
        DispatchQueue.global().async {
            background = ElementTextures.bitmap(e, images: nil, scale: 2).map { self.inked($0.bytes) } ?? -1
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        print("TEXT ART bitmap on another thread: \(background)")
        // The layout itself: glyphs and where.
        let (manager, container, storage) = PageText.layout(e, width: PageText.layoutWidth(e))
        let glyphs = manager.glyphRange(for: container)
        print("TEXT ART layout: storage \(storage.length) glyphs \(glyphs.length) used \(manager.usedRect(for: container))")
        if storage.length > 0 {
            print("TEXT ART attributes: \(storage.attributes(at: 0, effectiveRange: nil))")
        }
        XCTAssertGreaterThan(bitmap.map { inked($0.bytes) } ?? 0, 100, "the page's drawing of the text has ink")
        XCTAssertGreaterThan(background, 100, "drawn on another thread too")
    }
}

/// A text view set up as the text box's (TextKit 1, no scrolling, laid out in a fixed width): how
/// tall its text container is once the view has a size, and how many lines it lays out.
final class TextViewContainerProbeTests: XCTestCase {
    func testHowManyLinesATextViewWithoutScrollingLaysOut() {
        let tv = UITextView(usingTextLayoutManager: false)
        tv.isScrollEnabled = false
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = false
        tv.textContainer.size = CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        print("TEXTVIEW PROBE set up: container \(tv.textContainer.size) heightTracks \(tv.textContainer.heightTracksTextView)")
        tv.bounds = CGRect(x: 0, y: 0, width: 300, height: 40)
        tv.text = "Line one\nLine two\nLine three"
        let manager = tv.layoutManager
        manager.ensureLayout(for: tv.textContainer)
        var n = 0
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: tv.textContainer)) { _, _, _, _, _ in n += 1 }
        print("TEXTVIEW PROBE sized 40 high: container \(tv.textContainer.size) heightTracks \(tv.textContainer.heightTracksTextView) lines \(n) used \(manager.usedRect(for: tv.textContainer))")
        tv.textContainer.heightTracksTextView = false
        tv.textContainer.size = CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        tv.bounds = CGRect(x: 0, y: 0, width: 300, height: 41)
        manager.ensureLayout(for: tv.textContainer)
        n = 0
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: tv.textContainer)) { _, _, _, _, _ in n += 1 }
        print("TEXTVIEW PROBE not tracking: container \(tv.textContainer.size) lines \(n) used \(manager.usedRect(for: tv.textContainer))")
        XCTAssertEqual(n, 3, "laid out in full once the container does not follow the view's height")
    }
}
