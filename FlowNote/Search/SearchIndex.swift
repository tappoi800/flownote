import CoreGraphics
import Foundation

/// The search index: a cache, kept outside the notes (Library/Caches/SearchIndex), that can be
/// deleted and rebuilt at any time; it is not part of a note and not in `.flownotez`.
///
/// - One file per PDF *content* (`<sha256>.json`): the same PDF used in several notes (or
///   twice in one) is indexed once.
/// - Per PDF page: its text as lines, each with where it sits on the page (for highlighting)
///   and where it came from (`pdf` text; later `ink` for handwriting — stored the same way,
///   keyed by note page instead of PDF). Pictures of text are not indexed.
/// - `version`: when the way the index is built changes, bump it; older files are rebuilt.
enum SearchIndex {
    /// 1: PDF text lines + Vision OCR for pages without text.
    /// 2: PDF text lines only (no text recognition); made at import or at the first search.
    /// 3: as 2, but lines of a PDF with broken text ranges at their right places. Only build 114
    /// could read such a PDF (before, the app ended) and put them wrong: a file of version 2 is
    /// good if it is older than that build; a newer one is made again when a search needs it.
    static let version = 3
    static let version2IsGoodBefore = Date(timeIntervalSince1970: 1_798_090_800)  // 2026-12-24 05:40 UTC

    struct Line: Codable, Equatable {
        /// The text as found.
        var text: String
        /// The same text normalised for matching (see `normalize`).
        var key: String
        /// Where it is: page points, top-left origin, the page as displayed.
        var x: Double, y: Double, w: Double, h: Double
        /// "pdf" (later also "ink").
        var source: String

        var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
    }

    struct Page: Codable, Equatable {
        /// 0-based page of the PDF.
        var page: Int
        var lines: [Line]
    }

    struct File: Codable {
        var version: Int
        var sha256: String
        var pageCount: Int
        /// Every page of the PDF, in order.
        var pages: [Page]
    }

    // MARK: - Matching

    /// Full-width / half-width, upper / lower case and spaces do not matter:
    /// ＡＢＣ = ABC = abc, １２３ = 123, ｶﾀｶﾅ = カタカナ (NFKC, then lowercase, without white space).
    static func normalize(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
        return String(folded.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }

    // MARK: - Storage

    static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("SearchIndex")
    }

    private static let lock = NSLock()
    /// The PDFs looked at last (a library has thousands; each file is read again when needed).
    private static var memory = RecentCache<String, File>(limit: 64)

    static func url(for sha256: String) -> URL { root.appendingPathComponent("\(sha256).json") }

    /// The index of a PDF if it exists and is of the current version (complete or not).
    static func load(_ sha256: String) -> File? {
        lock.lock()
        if let file = memory[sha256] {
            lock.unlock()
            return file
        }
        lock.unlock()
        let url = url(for: sha256)
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        if file.version != version {
            let made = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard file.version == 2, let made, made < version2IsGoodBefore else { return nil }
        }
        lock.lock()
        memory[sha256] = file
        lock.unlock()
        return file
    }

    static func store(_ file: File) {
        lock.lock()
        memory[file.sha256] = file
        lock.unlock()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(file) {
            try? NoteFileStore.atomicWrite(data, to: url(for: file.sha256))
        }
    }

    /// Tests / cache trouble: forget everything (it is rebuilt when needed).
    static func removeAll() {
        lock.lock()
        memory.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: root)
    }

    static func forgetMemory() {
        lock.lock()
        memory.removeAll()
        lock.unlock()
    }
}
