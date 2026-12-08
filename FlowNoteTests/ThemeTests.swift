import UIKit
import XCTest
@testable import FlowNote

/// Icon themes (MODs): the sample theme (SF Symbols only, samples/theme-sample) and small
/// themes made here. The three ways of drawing draw as theme.json says; a broken theme never
/// crashes and leaves the SF Symbols.
final class ThemeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ThemeTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private struct Pixel {
        let r: Int, g: Int, b: Int, a: Int
    }

    /// The image's pixels (sRGB, 8 bits, not premultiplied for opaque pixels), drawn as UIKit
    /// would draw it (a template in `tint`).
    private func pixels(_ image: UIImage, tint: UIColor? = nil) -> [Pixel] {
        let w = Int((image.size.width * image.scale).rounded()), h = Int((image.size.height * image.scale).rounded())
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: image.scale, y: -image.scale)
            UIGraphicsPushContext(ctx)
            let drawn = tint.map { image.withTintColor($0) } ?? image
            drawn.draw(in: CGRect(origin: .zero, size: image.size))
            UIGraphicsPopContext()
        }
        return stride(from: 0, to: bytes.count, by: 4).map {
            Pixel(r: Int(bytes[$0]), g: Int(bytes[$0 + 1]), b: Int(bytes[$0 + 2]), a: Int(bytes[$0 + 3]))
        }
    }

    /// The fully covered pixels are all `rgb` (within a step or two), and there are some.
    private func assertSolid(_ image: UIImage, tint: UIColor? = nil, is rgb: (Int, Int, Int), _ what: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let solid = pixels(image, tint: tint).filter { $0.a == 255 }
        XCTAssertGreaterThan(solid.count, 4, "\(what): nothing drawn", file: file, line: line)
        let off = solid.filter { abs($0.r - rgb.0) > 2 || abs($0.g - rgb.1) > 2 || abs($0.b - rgb.2) > 2 }
        XCTAssertTrue(off.isEmpty, "\(what): \(off.count) of \(solid.count) pixels are not \(rgb), e.g. \(off.first.map { "\($0.r),\($0.g),\($0.b)" } ?? "")",
                      file: file, line: line)
    }

    private func sampleZip() throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "theme.json", withExtension: nil, subdirectory: "theme-sample"),
                                "the sample theme is in the test bundle")
        return Zip.write([(path: "theme-sample/theme.json", data: try Data(contentsOf: url))])
    }

    private func zip(_ json: String, files: [String: String] = [:]) -> Data {
        Zip.write([(path: "theme.json", data: Data(json.utf8))] + files.sorted { $0.key < $1.key }.map { (path: $0.key, data: Data($0.value.utf8)) })
    }

    private let redSquare = """
    <svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 20 20"><rect x="2" y="2" width="16" height="16" fill="#FF0000"/></svg>
    """

    // MARK: The sample theme (SF Symbols only)

    func testTheSampleThemeReadsInWithEveryIcon() throws {
        let theme = Theme(folder: folder)
        let report = try theme.install(zip: sampleZip())
        XCTAssertEqual(report.name, "見本（SF Symbols）")
        XCTAssertEqual(report.icons, 9)
        XCTAssertEqual(report.skipped, [])
        XCTAssertTrue(theme.isLoaded)
        // It is still there for the app's next start (kept in its folder).
        XCTAssertTrue(Theme(folder: folder).isLoaded)
    }

    func testOneColourIconsAreDrawnInTheColourTheAppGives() throws {
        let theme = Theme(folder: folder)
        try theme.install(zip: sampleZip())
        for id in ["chrome-home", "chrome-search", "page-trash"] {
            let icon = try XCTUnwrap(theme.themed(id), id)
            XCTAssertEqual(icon.renderingMode, .alwaysTemplate, id)
            assertSolid(icon, tint: UIColor(red: 0, green: 0, blue: 1, alpha: 1), is: (0, 0, 255), "\(id) in blue")
            assertSolid(icon, tint: .white, is: (255, 255, 255), "\(id) in white")
        }
        // "size" and "scale": a 28 × 28 point picture.
        XCTAssertEqual(theme.themed("chrome-more")?.size, CGSize(width: 28, height: 28))
    }

    func testOriginalColourIconsKeepTheirColour() throws {
        let theme = Theme(folder: folder)
        try theme.install(zip: sampleZip())
        let cases: [(String, (Int, Int, Int))] = [("chrome-eraser-selected", (0x45, 0xBF, 0xDA)),
                                                  ("add-paste", (0x29, 0x4C, 0x7F)), ("export-pdf", (0xC9, 0x30, 0x2C))]
        for (id, rgb) in cases {
            let icon = try XCTUnwrap(theme.themed(id), id)
            XCTAssertEqual(icon.renderingMode, .alwaysOriginal, id)
            // Shown in an image view whose tint is something else: still its own colour.
            let view = UIImageView(image: icon)
            view.tintColor = .green
            XCTAssertEqual(view.image?.renderingMode, .alwaysOriginal)
            assertSolid(icon, is: rgb, id)
        }
    }

    func testLayeredIconsTakeTheChosenColourAndKeepTheirOwn() throws {
        let theme = Theme(folder: folder)
        try theme.install(zip: sampleZip())
        let layers = theme.layers("pen-type", size: CGSize(width: 24, height: 24))
        XCTAssertEqual(layers.map(\.render), [.accent, .original])
        XCTAssertEqual(layers.map { $0.image.size }, [CGSize(width: 24, height: 24), CGSize(width: 24, height: 24)])
        XCTAssertEqual(layers[0].image.renderingMode, .alwaysTemplate)
        XCTAssertEqual(layers[1].image.renderingMode, .alwaysOriginal)
        // The chosen colour (here orange, then purple): the accent layer follows it.
        assertSolid(layers[0].image, tint: UIColor(red: 1, green: 0.5, blue: 0, alpha: 1), is: (255, 128, 0), "accent layer, orange")
        assertSolid(layers[0].image, tint: UIColor(red: 0.5, green: 0, blue: 1, alpha: 1), is: (128, 0, 255), "accent layer, purple")
        assertSolid(layers[1].image, is: (0x33, 0x33, 0x33), "original layer")
        // A single icon id asked for as layers: one layer; a layered one asked for alone: none.
        XCTAssertEqual(theme.layers("page-trash").count, 1)
        XCTAssertNil(theme.themed("pen-type"))
    }

    func testPlacesTheThemeLeavesOutAreSFSymbols() throws {
        let theme = Theme(folder: folder)
        try theme.install(zip: sampleZip())
        XCTAssertNil(theme.themed("chrome-lasso"))
        let lasso = try XCTUnwrap(theme.icon("chrome-lasso"))
        XCTAssertTrue(lasso.isSymbolImage)
        XCTAssertEqual(lasso.renderingMode, .alwaysTemplate)
        XCTAssertEqual(theme.layers("chevron-bar").map(\.render), [.accent])
    }

    func testResetGoesBackToSFSymbols() throws {
        let theme = Theme(folder: folder)
        try theme.install(zip: sampleZip())
        let changed = expectation(forNotification: Theme.changed, object: theme)
        theme.reset()
        wait(for: [changed], timeout: 1)
        XCTAssertFalse(theme.isLoaded)
        XCTAssertNil(theme.themed("chrome-home"))
        XCTAssertTrue(try XCTUnwrap(theme.icon("chrome-home")).isSymbolImage)
        XCTAssertFalse(Theme(folder: folder).isLoaded)
    }

    func testWithoutAThemeEveryPlaceHasAnSFSymbol() {
        let theme = Theme(folder: folder)
        XCTAssertFalse(theme.isLoaded)
        for (id, place) in ThemeIcons.places {
            if place.symbol == nil {
                XCTAssertNil(theme.icon(id), id)
            } else {
                let icon = theme.icon(id)
                XCTAssertNotNil(icon, "\(id): \(place.symbol ?? "")")
                XCTAssertEqual(icon?.renderingMode, .alwaysTemplate, id)
            }
        }
    }

    // MARK: SVG files

    func testSVGFilesDrawInTheThreeWays() throws {
        let theme = Theme(folder: folder)
        let json = """
        { "format": 1, "name": "files", "icons": {
            "page-trash": { "file": "red.svg", "render": "fill" },
            "add-paste": { "file": "red.svg", "render": "original" },
            "pen-type": { "layers": [ { "file": "red.svg", "render": "accent" }, { "file": "icons/red.svg", "render": "original" } ] }
        } }
        """
        let report = try theme.install(zip: zip(json, files: ["red.svg": redSquare, "icons/red.svg": redSquare]))
        XCTAssertEqual(report.icons, 3)
        assertSolid(try XCTUnwrap(theme.themed("page-trash")), tint: UIColor(red: 0, green: 0, blue: 1, alpha: 1), is: (0, 0, 255), "fill")
        assertSolid(try XCTUnwrap(theme.themed("add-paste")), is: (255, 0, 0), "original")
        let layers = theme.layers("pen-type")
        XCTAssertEqual(layers.map(\.render), [.accent, .original])
        assertSolid(layers[0].image, tint: UIColor(red: 0, green: 1, blue: 0, alpha: 1), is: (0, 255, 0), "accent layer")
        assertSolid(layers[1].image, is: (255, 0, 0), "original layer")
        // Its own size (20 × 20), the square 2 points in from each side.
        let image = try XCTUnwrap(theme.themed("add-paste"))
        XCTAssertEqual(image.size, CGSize(width: 20, height: 20))
        let px = pixels(image), w = Int(20 * image.scale)
        XCTAssertEqual(px[0].a, 0, "corner is empty")
        XCTAssertEqual(px[(w / 2) * w + w / 2].a, 255, "middle is filled")
    }

    func testAGroupsClipCutsWhatIsInIt() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="10" height="10" viewBox="0 0 10 10">
          <defs><clipPath id="left"><rect x="0" y="0" width="5" height="10"/></clipPath></defs>
          <g clip-path="url(#left)" fill="#00FF00"><rect x="0" y="0" width="10" height="10"/></g>
        </svg>
        """
        let drawing = try XCTUnwrap(SVGImage(data: Data(svg.utf8)))
        let image = drawing.image(screenScale: 1)
        let px = pixels(image)
        XCTAssertEqual(px[5 * 10 + 2].a, 255, "left half drawn")
        XCTAssertEqual(px[5 * 10 + 7].a, 0, "right half cut away")
    }

    // MARK: Broken themes

    func testBrokenThemesAreRefusedAndChangeNothing() throws {
        let theme = Theme(folder: folder)
        try theme.install(zip: sampleZip())
        let broken: [(String, Data)] = [
            ("not a zip", Data("hello".utf8)),
            ("no theme.json", Zip.write([(path: "red.svg", data: Data(redSquare.utf8))])),
            ("bad JSON", zip("{ format: 1, ")),
            ("no format", zip(#"{ "icons": { "page-trash": { "symbol": "trash" } } }"#)),
            ("newer format", zip(#"{ "format": 99, "icons": { "page-trash": { "symbol": "trash" } } }"#)),
            ("JSON is a list", zip("[1, 2]")),
            ("nothing drawable", zip("""
                { "format": 1, "icons": {
                  "page-trash": { "file": "missing.svg" },
                  "add-paste": { "file": "../outside.svg" },
                  "add-image": { "file": "/etc/hosts.svg" },
                  "add-import": { "file": "bad.svg" },
                  "page-copy": { "file": "notes.txt" },
                  "page-move": { "symbol": "no.such.symbol.anywhere" },
                  "page-export": { "symbol": "trash; rm" },
                  "page-select": { "symbol": "trash", "render": "sparkle" },
                  "page-duplicate": { "symbol": "trash", "scale": -1 },
                  "export-pdf": { "layers": [] },
                  "export-all": "trash"
                } }
                """, files: ["bad.svg": "<svg><text>hi</text></svg>", "notes.txt": "x"]))
        ]
        for (what, data) in broken {
            XCTAssertThrowsError(try theme.install(zip: data), what)
            // The theme in use is still there.
            XCTAssertEqual(theme.name, "見本（SF Symbols）", what)
            XCTAssertNotNil(theme.themed("chrome-home"), what)
        }
    }

    func testBadIconsInAGoodThemeAreSkippedAndStaySFSymbols() throws {
        let theme = Theme(folder: folder)
        let json = """
        { "format": 1, "name": "half", "future": { "anything": true }, "icons": {
            "page-trash": { "file": "red.svg", "render": "fill" },
            "add-paste": { "file": "missing.svg", "render": "original" },
            "add-image": { "file": "bad.svg" },
            "page-move": { "symbol": "no.such.symbol.anywhere" },
            "pen-type": { "layers": [ { "file": "red.svg", "render": "accent" }, { "file": "missing.svg", "render": "original" } ] },
            "export-pdf": { "file": "../red.svg" }
        } }
        """
        let report = try theme.install(zip: zip(json, files: ["red.svg": redSquare, "bad.svg": "not xml at all <<<"]))
        XCTAssertEqual(report.icons, 1)
        XCTAssertEqual(report.skipped, ["add-image", "add-paste", "export-pdf", "page-move", "pen-type"])
        XCTAssertNotNil(theme.themed("page-trash"))
        for id in report.skipped {
            XCTAssertNil(theme.themed(id), id)
            XCTAssertTrue(try XCTUnwrap(theme.icon(id), id).isSymbolImage, id)
        }
        // pen-type: one layer is missing, so the SF Symbol (one accent layer).
        let layers = theme.layers("pen-type")
        XCTAssertEqual(layers.count, 1)
        XCTAssertTrue(layers[0].image.isSymbolImage)
    }

    func testFilesSpoiledAfterReadingInFallBackToSFSymbols() throws {
        let theme = Theme(folder: folder)
        let json = #"{ "format": 1, "icons": { "page-trash": { "file": "red.svg" }, "add-paste": { "file": "red2.svg", "render": "original" } } }"#
        try theme.install(zip: zip(json, files: ["red.svg": redSquare, "red2.svg": redSquare]))
        try FileManager.default.removeItem(at: theme.current.appendingPathComponent("red.svg"))
        try Data("garbage".utf8).write(to: theme.current.appendingPathComponent("red2.svg"))
        let later = Theme(folder: folder)
        XCTAssertTrue(later.isLoaded)
        XCTAssertTrue(try XCTUnwrap(later.icon("page-trash")).isSymbolImage)
        XCTAssertTrue(try XCTUnwrap(later.icon("add-paste")).isSymbolImage)
        // theme.json itself spoiled: no theme.
        try Data("{".utf8).write(to: theme.current.appendingPathComponent("theme.json"))
        XCTAssertFalse(Theme(folder: folder).isLoaded)
        XCTAssertNotNil(Theme(folder: folder).icon("page-trash"))
    }

    func testSVGReaderNeverCrashesOnOddInput() {
        let odd = ["", "<", "<svg/>", "<svg viewBox='0 0 0 0'><rect width='5' height='5'/></svg>",
                   "<svg viewBox='0 0 10 10'><path d='M 1 1 L'/></svg>",
                   "<svg viewBox='0 0 10 10'><path d='M1e400 1 L 2 2 A 0 0 0 1 1 3 3 Z Q'/></svg>",
                   "<svg viewBox='0 0 10 10'><g><g><use href='#x'/></g></g><image href='x.png'/></svg>",
                   "<!DOCTYPE svg [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><svg viewBox='0 0 10 10'><rect width='1' height='1'/></svg>"]
        for text in odd {
            if let drawing = SVGImage(data: Data(text.utf8)) {
                _ = drawing.image(size: CGSize(width: 10, height: 10), screenScale: 1)
            }
        }
    }
}
