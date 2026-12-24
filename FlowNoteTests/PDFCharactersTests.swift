import PDFKit
import UIKit
import XCTest
@testable import FlowNote

/// The text of a PDF page and the places of its characters belong together: what is selected at
/// a place is what is drawn there, on every line. Every PDF is drawn here, so the places are known.
final class PDFCharactersTests: XCTestCase {
    private static let a4 = CGSize(width: 595, height: 842)

    /// A line as drawn: its text, where, and with which font.
    private struct Drawn {
        var text: String
        var x: CGFloat = 40
        var y: CGFloat
        var font = UIFont.systemFont(ofSize: 18)

        /// Where `part` is (page points, y down).
        func place(_ part: String) -> CGRect {
            let range = (text as NSString).range(of: part)
            let attributes = [NSAttributedString.Key.font: font]
            let before = ((text as NSString).substring(to: range.location) as NSString).size(withAttributes: attributes).width
            let size = (part as NSString).size(withAttributes: attributes)
            return CGRect(x: x + before, y: y, width: size.width, height: size.height)
        }
    }

    private func pdf(_ lines: [Drawn]) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: Self.a4)).pdfData { context in
            context.beginPage()
            for line in lines { (line.text as NSString).draw(at: CGPoint(x: line.x, y: line.y), withAttributes: [.font: line.font]) }
        }
    }

    private func read(_ data: Data, size: CGSize = PDFCharactersTests.a4, asks: Bool = true) throws -> PDFText {
        let document = try XCTUnwrap(PDFDocument(data: data))
        let page = try XCTUnwrap(document.page(at: 0))
        let text = try XCTUnwrap(PDFText.make(page: page, index: 0, frame: CGRect(origin: .zero, size: size), pointSize: size, scale: 1,
                                              fitPDF: false, asks: asks))
        XCTAssertEqual(text.characters.count, text.string.length)
        return text
    }

    /// `word` (once on the page) selected by its place is `word` in the copied text, and its
    /// blue range is where it is drawn.
    private func check(_ text: PDFText, _ word: String, at place: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        let y = place.midY
        let a = text.closestIndex(CGPoint(x: place.minX + 1, y: y)), b = text.closestIndex(CGPoint(x: place.maxX - 1, y: y))
        guard a < b, b <= text.string.length else {
            return XCTFail("PDFTEXT \(word): nothing at its place (\(a), \(b)) in \(text.string)", file: file, line: line)
        }
        let copied = text.string.substring(with: text.selectable(NSRange(location: a, length: b - a)))
        XCTAssertEqual(copied, word, "PDFTEXT copied from its place", file: file, line: line)
        let blue = text.lineRects(text.string.range(of: word))
        XCTAssertEqual(blue.count, 1, "PDFTEXT \(word) on one line", file: file, line: line)
        guard let r = blue.first else { return }
        XCTAssertEqual(r.minX, place.minX, accuracy: 3, "PDFTEXT \(word) left", file: file, line: line)
        XCTAssertEqual(r.maxX, place.maxX, accuracy: 3, "PDFTEXT \(word) right", file: file, line: line)
        XCTAssertTrue(r.insetBy(dx: 0, dy: -4).contains(CGPoint(x: r.midX, y: y)), "PDFTEXT \(word) line", file: file, line: line)
    }

    func testEveryLineOfAPageIsCopiedAsSelected() throws {
        let lines = (1...14).map { n in Drawn(text: "Line\(n)a 講義の\(n)行目 word\(n)z end", y: 40 + CGFloat(n) * 40) }
        let text = try read(pdf(lines))
        XCTAssertTrue(text.whole.isEmpty)
        for (i, line) in lines.enumerated() {
            for word in ["Line\(i + 1)a", "\(i + 1)行目", "word\(i + 1)z"] {
                // (By place: "1行目" is also in "11行目".)
                let place = line.place(word), at = text.closestIndex(CGPoint(x: place.minX + 1, y: place.midY))
                XCTAssertTrue(text.string.substring(from: at).hasPrefix(word), "PDFTEXT line \(i + 1): \(word)")
            }
            check(text, "word\(i + 1)z", at: line.place("word\(i + 1)z"))
        }
        // From the first line to the last: the whole text, in order.
        let all = text.string.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(all, lines.map(\.text))
    }

    func testMathLettersAndTheLinesAfterThem() throws {
        let math = UIFont(name: "STIXTwoMath-Regular", size: 18) ?? UIFont.systemFont(ofSize: 18)
        let lines = [
            Drawn(text: "First plain line", y: 60),
            Drawn(text: "angle \u{1D703} and \u{1D434} here", y: 100, font: math),
            Drawn(text: "\u{1D434}\u{1D703} \u{1D434}\u{1D703} twice", y: 140, font: math),
            Drawn(text: "After the formulas", y: 180),
            Drawn(text: "角度は次の行", y: 220),
            Drawn(text: "Last words now", y: 260),
        ]
        let text = try read(pdf(lines))
        print("PDFTEXT math: \(text.string), whole \(text.whole)")
        XCTAssertTrue(text.string.contains("\u{1D703}"), "the page has a character of two UTF-16 units")
        check(text, "plain", at: lines[0].place("plain"))
        check(text, "here", at: lines[1].place("here"))
        check(text, "twice", at: lines[2].place("twice"))
        check(text, "formulas", at: lines[3].place("formulas"))
        check(text, "次の行", at: lines[4].place("次の行"))
        check(text, "words", at: lines[5].place("words"))
        // Never half of such a character.
        let theta = text.string.range(of: "\u{1D703}")
        XCTAssertEqual(theta.length, 2)
        XCTAssertEqual(text.selectable(NSRange(location: theta.location + 1, length: 1)), theta)
    }

    func testTwoColumnsEmptyLinesAndLigatures() throws {
        let times = UIFont(name: "TimesNewRomanPSMT", size: 18) ?? UIFont.systemFont(ofSize: 18)
        var lines: [Drawn] = [Drawn(text: "An efficient office first floor", y: 40, font: times), Drawn(text: " ", y: 70), Drawn(text: " ", y: 100)]
        for n in 1...6 {
            lines.append(Drawn(text: "left\(n)L side", y: 130 + CGFloat(n) * 40))
            lines.append(Drawn(text: "right\(n)R side", x: 340, y: 130 + CGFloat(n) * 40))
        }
        lines.append(Drawn(text: "Under both columns", y: 480))
        let text = try read(pdf(lines))
        print("PDFTEXT columns: \(text.string), whole \(text.whole)")
        check(text, "floor", at: lines[0].place("floor"))
        for n in 1...6 {
            check(text, "left\(n)L", at: lines[1 + 2 * n].place("left\(n)L"))
            check(text, "right\(n)R", at: lines[2 + 2 * n].place("right\(n)R"))
        }
        check(text, "columns", at: lines.last!.place("columns"))
    }

    func testATurnedPage() throws {
        let lines = (1...12).map { n in Drawn(text: "turned\(n)t line", y: 40 + CGFloat(n) * 40) }
        let document = try XCTUnwrap(PDFDocument(data: pdf(lines)))
        let page = try XCTUnwrap(document.page(at: 0))
        page.rotation = 90
        let text = try read(XCTUnwrap(document.dataRepresentation()), size: CGSize(width: Self.a4.height, height: Self.a4.width))
        XCTAssertTrue(text.whole.isEmpty)
        for n in [1, 6, 12] {
            let upright = lines[n - 1].place("turned\(n)t")
            // Turned clockwise: the top of the page is at the right.
            let place = CGRect(x: Self.a4.height - upright.maxY, y: upright.minX, width: upright.height, height: upright.width)
            let word = text.string.range(of: "turned\(n)t")
            XCTAssertNotEqual(word.location, NSNotFound)
            let box = (word.location..<NSMaxRange(word)).reduce(CGRect.null) { $0.union(text.characters[$1]) }
            XCTAssertEqual(box.minY, place.minY, accuracy: 3, "PDFTEXT turned \(n)")
            XCTAssertEqual(box.maxY, place.maxY, accuracy: 3, "PDFTEXT turned \(n)")
            XCTAssertTrue(box.contains(CGPoint(x: place.midX, y: place.midY)), "PDFTEXT turned \(n)")
            XCTAssertLessThan(box.width, 40, "PDFTEXT turned \(n): as high as the line")
        }
    }

    // MARK: - Lines whose characters do not agree with the line

    func testALineThatDoesNotAgreeIsSelectedWhole() {
        var read = PDFCharacters()
        func boxes(_ s: String, _ y: CGFloat) -> [PDFCharacters.Pair] {
            s.enumerated().map { (String($0.element), CGRect(x: 10 + CGFloat($0.offset) * 10, y: y, width: 10, height: 12)) }
        }
        let place = CGRect(x: 10, y: 0, width: 30, height: 12)
        read.add("abc\n", place, boxes("abc", 0))
        read.add("def", place.offsetBy(dx: 0, dy: 20), boxes("dex", 20))    // another text
        read.add("ghi", place.offsetBy(dx: 0, dy: 40), boxes("ghi", 200))   // another place
        read.add("jkl", place.offsetBy(dx: 0, dy: 60), [])                  // nothing known
        read.add("mno", place.offsetBy(dx: 0, dy: 80), boxes("mno", 80))
        XCTAssertEqual(read.string, "abc\ndef\nghi\njkl\nmno")
        XCTAssertEqual(read.places.count, read.string.utf16.count)
        XCTAssertEqual(read.whole, [4, 8, 12].map { NSRange(location: $0, length: 3) })

        let text = PDFText(index: 0, frame: CGRect(x: 0, y: 0, width: 100, height: 100), string: read.string as NSString,
                           characters: read.places, whole: read.whole, links: [])
        XCTAssertEqual(text.selectable(NSRange(location: 1, length: 1)), NSRange(location: 1, length: 1))
        XCTAssertEqual(text.selectable(NSRange(location: 5, length: 1)), NSRange(location: 4, length: 3))
        XCTAssertEqual(text.selectable(NSRange(location: 1, length: 4)), NSRange(location: 1, length: 6))
        XCTAssertEqual(text.closestIndex(CGPoint(x: 12, y: 26)), 4)
        XCTAssertEqual(text.closestIndex(CGPoint(x: 38, y: 26)), 7)
        XCTAssertEqual(text.closestIndex(CGPoint(x: 21, y: 86)), 17)
    }

    func testAPageThatEndedTheAppTwiceIsReadLineByLine() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: PageReadingMark(file: file, page: 3).url) }
        XCTAssertTrue(PageReadingMark(file: file, page: 3).asks)  // (never ended)
        XCTAssertTrue(PageReadingMark(file: file, page: 3).asks)
        let third = PageReadingMark(file: file, page: 3)
        XCTAssertFalse(third.asks)
        third.end()
        XCTAssertFalse(PageReadingMark(file: file, page: 3).asks, "still known")
        let other = PageReadingMark(file: file, page: 4)
        XCTAssertTrue(other.asks, "only that page")
        other.end()
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.url.path))

        let lines = (1...3).map { n in Drawn(text: "whole\(n) line", y: 40 + CGFloat(n) * 40) }
        let text = try read(pdf(lines), asks: false)
        XCTAssertEqual(text.whole.count, 3)
        for line in lines {
            let i = text.closestIndex(CGPoint(x: line.x + 1, y: line.place(line.text).midY))
            let copied = text.string.substring(with: text.selectable(NSRange(location: i, length: 1)))
            XCTAssertEqual(copied.trimmingCharacters(in: .whitespaces), line.text)
        }
    }

    // MARK: - Search

    func testSearchMarksAreOnTheLinesWithTheText() throws {
        let math = UIFont(name: "STIXTwoMath-Regular", size: 18) ?? UIFont.systemFont(ofSize: 18)
        var lines = (1...12).map { n in Drawn(text: "row\(n)q 検索の行", y: 40 + CGFloat(n) * 40) }
        lines[2] = Drawn(text: "row3q \u{1D703}\u{1D434}\u{1D703}", y: lines[2].y, font: math)
        let data = pdf(lines)
        defer { try? FileManager.default.removeItem(at: SearchIndex.url(for: NoteDocument.sha256(data))) }
        let found = try XCTUnwrap(SearchIndexer.indexNow(data)).pages[0].lines
        for (i, line) in lines.enumerated() {
            let hit = try XCTUnwrap(found.first { $0.text.contains("row\(i + 1)q") }, "row \(i + 1)")
            let place = line.place(line.text)
            XCTAssertTrue(hit.rect.contains(CGPoint(x: place.midX, y: place.midY)), "PDFTEXT search row \(i + 1): \(hit.rect), drawn \(place)")
            XCTAssertLessThan(hit.rect.height, 40)
        }
        // A line of a PDF with broken ranges gets its place from the ranges of its text.
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        let whole = try XCTUnwrap(page.string) as NSString
        for n in [1, 4, 12] {
            let r = PDFCharacters.place([whole.range(of: "row\(n)q")], page), place = lines[n - 1].place("row\(n)q")
            XCTAssertEqual(r.minX, place.minX, accuracy: 3)
            XCTAssertEqual(r.maxX, place.maxX, accuracy: 3)
            XCTAssertEqual(Self.a4.height - r.midY, place.midY, accuracy: 6, "PDFTEXT place of row \(n)")
        }
    }
}
