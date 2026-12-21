import CoreGraphics
import Foundation

/// Searching notes with the index. Runs only when a search is made, off the main thread.
/// A PDF that has no index yet (imported before indexes existed) has its text taken out the
/// first time a search needs it, then the stored index is used.
///
/// A hit names the note page by its id, not its number, so page operations (insert, move,
/// delete) never make a result point at the wrong page: the number is looked up when shown.
enum NoteSearch {
    struct Hit: Equatable {
        var noteID: UUID
        var pageID: UUID
        /// The page's number when the search ran (look it up again by `pageID` before use).
        var pageIndex: Int
        /// The matching text with a little around it.
        var snippet: String
        /// Where to highlight: page points, top-left origin.
        var rects: [CGRect]
        var source: String
        /// Only the matching characters (part of each line in `rects`), page points: what is
        /// coloured on the page and in the result's picture. Placed by where the characters fall
        /// along the line (the index keeps lines, not each character's place).
        var marks: [CGRect] = []
    }

    struct NoteResult {
        var url: URL
        var noteID: UUID
        var title: String
        var titleMatches: Bool
        var hits: [Hit]
    }

    /// Hits in one note, in page order (several per page possible). With the note's `url`, PDFs
    /// without an index get one now (call off the main thread); without it, only stored indexes.
    static func search(_ query: String, toc: NoteTOC, note url: URL? = nil) -> [Hit] {
        let key = SearchIndex.normalize(query)
        guard !key.isEmpty else { return [] }
        let used = Set(toc.pages.compactMap { $0.background.kind == .pdf ? $0.background.attachment : nil })
        var indexes: [UUID: SearchIndex.File] = [:]
        for attachment in toc.attachments where used.contains(attachment.id) {
            guard let sha = attachment.sha256 else { continue }
            if let url {
                let file = url.appendingPathComponent(attachment.file)
                indexes[attachment.id] = SearchIndexer.shared.index(sha256: sha) { try? Data(contentsOf: file) }
            } else {
                indexes[attachment.id] = SearchIndex.load(sha)
            }
        }
        var hits: [Hit] = []
        let handwriting = HandwritingIndex.shared.file(toc.id)
        for (index, page) in toc.pages.enumerated() {
            if page.background.kind == .pdf, let attachment = page.background.attachment, let number = page.background.page,
               let file = indexes[attachment], number < file.pages.count {
                hits += matches(key, in: file.pages[number].lines, noteID: toc.id, pageID: page.id, pageIndex: index)
            }
            // The handwriting read on the page (its own lines: a match never runs into the PDF's).
            if let lines = handwriting.pages[page.id.uuidString]?.lines, !lines.isEmpty {
                hits += matches(key, in: lines, noteID: toc.id, pageID: page.id, pageIndex: index)
            }
        }
        return hits
    }

    /// Matches within lines and across line breaks (the lines of a page joined without breaks).
    private static func matches(_ key: String, in lines: [SearchIndex.Line], noteID: UUID, pageID: UUID, pageIndex: Int) -> [Hit] {
        var joined = ""
        var bounds: [(start: String.Index, end: String.Index)] = []
        for line in lines {
            let start = joined.endIndex
            joined += line.key
            bounds.append((start, joined.endIndex))
        }
        var hits: [Hit] = []
        var from = joined.startIndex
        while from < joined.endIndex, let range = joined.range(of: key, options: [], range: from..<joined.endIndex) {
            let touched = bounds.indices.filter { bounds[$0].start < range.upperBound && range.lowerBound < bounds[$0].end }
            let text = touched.map { lines[$0].text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
            let marks = touched.map { i -> CGRect in
                let line = lines[i], count = max(line.key.count, 1)
                let a = joined.distance(from: bounds[i].start, to: max(range.lowerBound, bounds[i].start))
                let b = joined.distance(from: bounds[i].start, to: min(range.upperBound, bounds[i].end))
                return CGRect(x: line.x + line.w * Double(a) / Double(count), y: line.y,
                              width: line.w * Double(b - a) / Double(count), height: line.h)
            }
            hits.append(Hit(noteID: noteID, pageID: pageID, pageIndex: pageIndex, snippet: String(text.prefix(80)),
                            rects: touched.map { lines[$0].rect }, source: touched.first.map { lines[$0].source } ?? "pdf",
                            marks: marks))
            from = range.upperBound
        }
        return hits
    }

    /// Every note in the library: by name and by content.
    static func searchLibrary(_ query: String, library: NoteLibrary) -> [NoteResult] {
        let key = SearchIndex.normalize(query)
        guard !key.isEmpty else { return [] }
        return library.list().compactMap { entry -> NoteResult? in
            let toc = entry.id.flatMap { library.openDocument($0)?.toc } ?? (try? NoteFileStore.readTOC(at: entry.url))
            guard let toc else { return nil }
            let titleMatches = SearchIndex.normalize(entry.title).contains(key)
            let hits = search(query, toc: toc, note: entry.url)
            guard titleMatches || !hits.isEmpty else { return nil }
            return NoteResult(url: entry.url, noteID: toc.id, title: entry.title, titleMatches: titleMatches, hits: hits)
        }
    }
}
