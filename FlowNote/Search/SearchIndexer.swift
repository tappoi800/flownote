import CoreGraphics
import Foundation
import PDFKit

/// Takes the text that is already in a PDF and stores it as the search index (once per PDF
/// content, keyed by sha256). Nothing runs on its own:
///
/// - When a PDF is imported, its text is taken out once (`extractAtImport`), on a background queue.
/// - A PDF imported before that (no index yet) is done the first time a search needs it
///   (`index(sha256:load:)`, called by the search on its own queue).
/// - There is no work at launch, when a note opens, while writing or while scrolling.
/// - Pictures of text (scans, photos) are not searched: there is no text recognition.
/// - Handwriting may later be stored in the same index (`Line.source` "ink"); not done now.
final class SearchIndexer {
    static let shared = SearchIndexer()

    /// One PDF at a time; also makes a search wait for an import extraction of the same PDF
    /// instead of doing it twice.
    private let queue = DispatchQueue(label: "flownote.search-extract", qos: .utility)
    private let lock = NSLock()
    private var running = 0
    /// Seconds spent extracting each PDF (CI measurement).
    private(set) var timings: [String: Double] = [:]

    /// Import: take the PDF's text out once, in the background.
    func extractAtImport(sha256: String, data: Data) {
        begin()
        queue.async {
            // Already taken out (looked up here, not on the caller's thread).
            if SearchIndex.load(sha256) == nil {
                autoreleasepool { _ = self.extract(sha256, data) }
            }
            self.end()
        }
    }

    /// The index of a PDF, taking its text out now if it was never done (search queue only).
    func index(sha256: String, load: () -> Data?) -> SearchIndex.File? {
        if let file = SearchIndex.load(sha256) { return file }
        begin()
        defer { end() }
        return queue.sync {
            if let file = SearchIndex.load(sha256) { return file }
            guard let data = load() else { return nil }
            return autoreleasepool { extract(sha256, data) }
        }
    }

    /// Nothing is being extracted (tests check that opening, writing and scrolling start nothing).
    var isIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running == 0
    }

    private func begin() {
        lock.lock()
        running += 1
        lock.unlock()
    }

    private func end() {
        lock.lock()
        running -= 1
        lock.unlock()
    }

    private func extract(_ sha256: String, _ data: Data) -> SearchIndex.File? {
        let start = CACurrentMediaTime()
        guard let file = Self.makeIndex(data, sha256: sha256) else { return nil }
        SearchIndex.store(file)
        lock.lock()
        timings[sha256, default: 0] += CACurrentMediaTime() - start
        lock.unlock()
        return file
    }

    /// Tests: extracts a PDF right now on the calling thread.
    static func indexNow(_ data: Data) -> SearchIndex.File? {
        guard let file = makeIndex(data, sha256: NoteDocument.sha256(data)) else { return nil }
        SearchIndex.store(file)
        return file
    }

    private static func makeIndex(_ data: Data, sha256: String) -> SearchIndex.File? {
        guard let document = PDFDocument(data: data) else { return nil }
        let mark = ReadingMark.begin(sha256)
        let pages = (0..<document.pageCount).map { number in
            autoreleasepool {
                guard mark.mayRead(number) else { return SearchIndex.Page(page: number, lines: []) }
                return SearchIndex.Page(page: number, lines: document.page(at: number).map(textLines) ?? [])
            }
        }
        mark.end()
        return SearchIndex.File(version: SearchIndex.version, sha256: sha256, pageCount: document.pageCount, pages: pages)
    }

    /// The PDF's own text, line by line, with each line's place on the displayed page.
    private static func textLines(_ page: PDFPage) -> [SearchIndex.Line] {
        let box = page.bounds(for: .cropBox)
        guard let all = page.selection(for: box) else { return [] }
        let toDisplay = page.transform(for: .cropBox)
        let displayed = box.applying(toDisplay)
        guard let whole = page.string.map({ $0 as NSString }), whole.length > 0 else { return [] }
        return all.selectionsByLine().compactMap { line -> SearchIndex.Line? in
            // Not `line.string`: some PDFs have lines with a range outside the page's text, and
            // PDFKit ends the app there (build 113). The ranges are looked at first.
            let ranges = (0..<max(line.numberOfTextRanges(on: page), 0)).map { line.range(at: $0, on: page) }
            let inside = inside(ranges, length: whole.length)
            let text = inside.map { whole.substring(with: $0) }.joined()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            // The place of the same ranges as the text (not `characterBounds(at:)`, whose numbers
            // are not those of the page's text: see `PDFCharacters`).
            let place = inside.count == ranges.count ? line.bounds(for: page) : PDFCharacters.place(inside, page)
            guard !place.isNull else { return nil }
            let r = place.applying(toDisplay)
            // Display space has its origin at the bottom left; ours at the top left.
            let rect = CGRect(x: r.minX - displayed.minX, y: displayed.maxY - r.maxY, width: r.width, height: r.height)
            return SearchIndex.Line(text: text, key: SearchIndex.normalize(text), x: Double(rect.minX), y: Double(rect.minY),
                                    w: Double(rect.width), h: Double(rect.height), source: "pdf")
        }
    }

    /// The ranges that lie in a text of `length` characters.
    static func inside(_ ranges: [NSRange], length: Int) -> [NSRange] {
        ranges.filter { $0.location >= 0 && $0.length > 0 && $0.location < length && $0.length <= length - $0.location }
    }
}

/// Which PDF is being read, kept in a file while it is: should the reading end the app (a fault in
/// PDFKit cannot be caught), the next one goes page by page, and a page that ended the app is left
/// out from then on (its text is not found by search; everything else is). Without this the same
/// PDF would end the app again at every start.
struct ReadingMark: Codable {
    /// The page being read (only while going page by page).
    var page: Int?
    var skipped: [Int] = []
    /// Being read now (still so at the next start: it did not end well).
    var reading = true

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SearchReading")
    }
    static func url(_ sha256: String) -> URL { root.appendingPathComponent("\(sha256).json") }

    final class Reading {
        private let sha256: String
        private var mark: ReadingMark
        private let careful: Bool

        fileprivate init(_ sha256: String) {
            self.sha256 = sha256
            let last = (try? Data(contentsOf: ReadingMark.url(sha256))).flatMap { try? JSONDecoder().decode(ReadingMark.self, from: $0) }
            careful = last?.reading == true
            mark = ReadingMark(page: nil, skipped: last?.skipped ?? [])
            if let last, last.reading, let page = last.page, !mark.skipped.contains(page) { mark.skipped.append(page) }
            save()
        }

        func mayRead(_ page: Int) -> Bool {
            guard !mark.skipped.contains(page) else { return false }
            if careful {
                mark.page = page
                save()
            }
            return true
        }

        func end() {
            mark.page = nil
            mark.reading = false
            // (Pages left out stay known: the index is a cache, and may be made again.)
            if mark.skipped.isEmpty { try? FileManager.default.removeItem(at: ReadingMark.url(sha256)) } else { save() }
        }

        private func save() {
            try? FileManager.default.createDirectory(at: ReadingMark.root, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(mark) { try? data.write(to: ReadingMark.url(sha256), options: .atomic) }
        }
    }

    static func begin(_ sha256: String) -> Reading { Reading(sha256) }
}
