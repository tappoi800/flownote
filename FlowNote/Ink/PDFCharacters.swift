import PDFKit
import UIKit

/// The text of a PDF page and where each character is, as pairs that belong together: a
/// character's text and place come from one and the same `PDFSelection`.
///
/// Not from `page.characterBounds(at:)`: its numbers are not those of `page.string` (iOS 18 to 26:
/// it leaves out line breaks and counts a character of two UTF-16 units, as 𝜃, once), so every
/// line break or such character before a place moved it by one more.
///
/// Each line is checked after: its characters must make up the line's own text (`PDFSelection` of
/// the line), inside its own place. A line that does not agree is kept whole: its text at its
/// place, selected all or nothing, rather than wrong characters.
struct PDFCharacters {
    /// The lines' texts, a line break after each but the last.
    private(set) var string = ""
    /// For each UTF-16 unit of `string`: its character's place, PDF points (.null: a line break).
    private(set) var places: [CGRect] = []
    /// The lines only selected whole (in `string`).
    private(set) var whole: [NSRange] = []

    typealias Pair = (text: String, place: CGRect)

    /// Reads `page` (off the main thread). `asks`: PDFKit may be asked for the text of a selection
    /// (not on a page where that ended the app: then every line is kept whole).
    init(page: PDFPage, asks: Bool = true) {
        // A turned page's selections are given too tall: read as not turned (places are in the
        // page's own points either way).
        let turned = page.rotation
        if turned != 0 { page.rotation = 0 }
        defer { if turned != 0 { page.rotation = turned } }
        guard let all = page.selection(for: page.bounds(for: .cropBox)),
              let text = page.string.map({ $0 as NSString }), text.length > 0 else { return }
        for line in all.selectionsByLine() {
            let ranges = Self.ranges(line, page)
            let inside = SearchIndexer.inside(ranges, length: text.length)
            // A range outside the page's text: such a selection's own text must not be asked for
            // (it ends the app); what is inside is kept whole, at its own place.
            guard inside.count == ranges.count, asks else {
                add(inside.map { text.substring(with: $0) }.joined(), Self.place(inside, page), [])
                continue
            }
            add(line.string ?? "", line.bounds(for: page), inside.flatMap { Self.pairs($0, text, page) })
        }
    }

    init() {}

    static func ranges(_ selection: PDFSelection, _ page: PDFPage) -> [NSRange] {
        (0..<max(selection.numberOfTextRanges(on: page), 0)).map { selection.range(at: $0, on: page) }
    }

    /// Where `ranges` of the page's text are: their selections' places.
    static func place(_ ranges: [NSRange], _ page: PDFPage) -> CGRect {
        ranges.reduce(.null) { box, range in
            guard let r = page.selection(for: range)?.bounds(for: page), !r.isEmpty else { return box }
            return box.union(r)
        }
    }

    /// The characters of `range`, each with the text and place of its own selection.
    private static func pairs(_ range: NSRange, _ text: NSString, _ page: PDFPage) -> [Pair] {
        var out: [Pair] = []
        var i = range.location
        while i < NSMaxRange(range) {
            let character = text.rangeOfComposedCharacterSequence(at: i)
            i = max(NSMaxRange(character), i + 1)
            if isBreak(text.substring(with: character)) { continue }
            guard let one = page.selection(for: character) else { continue }
            let ranges = Self.ranges(one, page)
            guard !ranges.isEmpty, SearchIndexer.inside(ranges, length: text.length).count == ranges.count else { continue }
            // (The last one of a line comes with the line's break.)
            let own = (one.string ?? "").filter { !isBreak(String($0)) }
            out.append((own, one.bounds(for: page)))
        }
        return out
    }

    private static func isBreak(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { CharacterSet.newlines.contains($0) }
    }

    private static func dense(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }))
    }

    /// The characters make up the line's text, each inside the line.
    static func agree(_ line: String, _ place: CGRect, _ characters: [Pair]) -> Bool {
        guard !characters.isEmpty, !place.isEmpty, dense(characters.map(\.text).joined()) == dense(line) else { return false }
        let room = place.insetBy(dx: -2, dy: -2)
        return characters.allSatisfy { !$0.place.isNull && room.contains(CGPoint(x: $0.place.midX, y: $0.place.midY)) }
    }

    /// The next line: its own text and place, and its characters.
    mutating func add(_ line: String, _ place: CGRect, _ characters: [Pair]) {
        let one = line.components(separatedBy: .newlines).joined()
        guard !Self.dense(one).isEmpty, !place.isNull else { return }
        if !places.isEmpty {
            string += "\n"
            places.append(.null)
        }
        if Self.agree(one, place, characters) {
            for c in characters {
                string += c.text
                places += Array(repeating: c.place, count: c.text.utf16.count)
            }
        } else {
            let count = one.utf16.count
            whole.append(NSRange(location: places.count, length: count))
            string += one
            places += Array(repeating: place, count: count)
        }
    }
}

/// Notes that a page's text is being read, in a file while it is: a fault in PDFKit cannot be
/// caught. Ended there twice: from then on that page is read without asking PDFKit for a
/// selection's text (`PDFCharacters`, `asks`).
struct PageReadingMark {
    static var root: URL { ReadingMark.root.appendingPathComponent("Pages") }
    let url: URL
    let times: Int
    var asks: Bool { times < 2 }

    init(file: URL, page: Int) {
        let name = NoteDocument.sha256(Data("\(file.lastPathComponent)#\(page)".utf8))
        url = Self.root.appendingPathComponent(name)
        times = (try? String(contentsOf: url, encoding: .utf8)).flatMap { Int($0) } ?? 0
        guard times < 2 else { return }
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        try? Data("\(times + 1)".utf8).write(to: url)
    }

    /// Read to the end. (A page that ended the app twice stays known.)
    func end() {
        if asks { try? FileManager.default.removeItem(at: url) }
    }
}
