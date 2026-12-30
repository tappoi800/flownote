import Foundation

/// search_notes: many words at once over names, memos, the PDFs' text and the handwriting as read.
/// Off the main thread.
enum AISearch {
    static let limit = 30
    /// Of one note, so that one long lecture does not fill the list.
    static let perNote = 6
    /// Notes whose PDFs and handwriting are looked into, page by page. (Memos: all of them.)
    static let mostNotes = 200

    private struct Word {
        var text: String
        var key: String
    }

    private struct Row {
        var note: AILibrary.Note
        /// 0-based; nil: only the note's or its folder's name matched.
        var page: Int?
        var words: [String]
        var places: [String]
        var snippet: String
        var score: Int
    }

    struct Result {
        var text: String
        var count: Int
        var failed = false
    }

    static func run(_ queries: [String], folder: String?, in library: AILibrary, memosReady: Bool) -> Result {
        var words: [Word] = []
        for query in queries.prefix(40) {
            let key = SearchIndex.normalize(query)
            if !key.isEmpty, !words.contains(where: { $0.key == key }) { words.append(Word(text: query, key: key)) }
        }
        guard !words.isEmpty else { return Result(text: "queries に、探す言葉を1つ以上入れてください。", count: 0, failed: true) }
        var notes = library.notes
        if let folder, !SearchIndex.normalize(folder).isEmpty {
            guard let wanted = folders(folder, in: library) else {
                return Result(text: "「\(folder)」というフォルダはありません。木にあるフォルダの名前（または「上/下」の形）で指定するか、folder を省いてください。",
                              count: 0, failed: true)
            }
            notes = notes.filter { note in wanted.contains { note.folder == $0 || note.folder.hasPrefix($0 + "/") } }
        }

        // What has the words, over all the notes at once: memos, texts, names.
        let needles = AINeedles(words.map(\.key))
        let ids = notes.compactMap(\.id)
        let memos = AIMemoWords.shared.search(needles, among: Set(ids))
        let texts = LibraryText.shared.masks(needles, among: ids)
        var places: [String: UInt64] = [:]
        var candidates: [Candidate] = []
        for note in notes {
            let byTitle = needles.mask(SearchIndex.normalize(note.title))
            let byFolder = places[note.folder] ?? needles.mask(SearchIndex.normalize(note.folder))
            places[note.folder] = byFolder
            let memo = note.id.flatMap { memos[$0] }, text = note.id.flatMap { texts[$0] }
            guard byTitle | byFolder != 0 || memo != nil || text != nil else { continue }
            candidates.append(Candidate(note: note, byTitle: byTitle, byFolder: byFolder, memo: memo, text: text))
        }
        // Looked into page by page: those with the most of the words.
        let inText = candidates.indices.filter { candidates[$0].text != nil }.sorted { a, b in
            let one = candidates[a], other = candidates[b]
            if one.count != other.count { return one.count > other.count }
            return one.note.number < other.note.number
        }
        for index in inText.dropFirst(mostNotes) { candidates[index].text = nil }

        // The best first, a few at a time, until none of those left can come into the list.
        var order = candidates.map { (candidate: $0, best: $0.best) }
        order.sort { $0.best == $1.best ? $0.candidate.note.number < $1.candidate.note.number : $0.best > $1.best }
        var rows: [Row] = []
        var more: [Int: Int] = [:]
        var rest = order[...]
        while let next = rest.first, !Task.isCancelled {
            if rows.count >= limit {
                let last = rows[limit - 1]
                if last.score > next.best || (last.score == next.best && last.note.number < next.candidate.note.number) { break }
            }
            let batch = rest.prefix(8).map(\.candidate)
            rest = rest.dropFirst(8)
            let tocs = library.tocs(batch.map { $0.memo != nil || $0.text != nil ? $0.note : nil })
            let made = AINeedles.together(batch.count) { Self.rows(of: batch[$0], tocs[$0], words) }
            for (candidate, found) in zip(batch, made) {
                if found.count > perNote { more[candidate.note.number] = found.count - perNote }
                rows += found.prefix(perNote)
            }
            rows.sort { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.note.number == b.note.number ? (a.page ?? 0) < (b.page ?? 0) : a.note.number < b.note.number
            }
            rows = Array(rows.prefix(limit))
        }
        return Result(text: text(rows, more, library, memosReady: memosReady), count: rows.count)
    }

    /// A note with some of the words (each set of words a mask, as `AINeedles`).
    private struct Candidate {
        var note: AILibrary.Note
        var byTitle: UInt64
        var byFolder: UInt64
        var memo: AIMemoWords.Found?
        var text: LibraryText.Masks?

        /// How many of the words it has, anywhere.
        var count: Int { all.nonzeroBitCount }
        private var all: UInt64 {
            (memo?.hits ?? []).reduce(byTitle | byFolder | (text?.all ?? 0)) { $0 | $1.words }
        }

        /// No page of it can have a higher score than this (`AISearch.pages`).
        var best: Int {
            let named = byTitle | byFolder
            let inMemo = (memo?.hits ?? []).map { ($0.words & ~named).nonzeroBitCount }.max() ?? 0
            let inText = (text?.pairs ?? []).map { ($0 & ~named).nonzeroBitCount }.max() ?? 0
            let words = min(all.nonzeroBitCount, named.nonzeroBitCount + inMemo + inText)
            return words * 10 + (memo == nil ? 0 : 6) + (byTitle == 0 ? 0 : 6)
        }
    }

    private static func numbers(_ mask: UInt64) -> [Int] { (0..<64).filter { mask & (1 << UInt64($0)) != 0 } }

    /// A note's rows, the best first.
    private static func rows(of candidate: Candidate, _ toc: NoteTOC?, _ words: [Word]) -> [Row] {
        let named = Set(numbers(candidate.byTitle)), placed = Set(numbers(candidate.byFolder))
        var found: [Row] = []
        if let toc {
            found = pages(of: candidate.note, toc, words, inText: numbers(candidate.text?.all ?? 0), memo: candidate.memo,
                          named: named, placed: placed)
        }
        if found.isEmpty {
            guard !named.isEmpty || !placed.isEmpty else { return [] }
            let hits = named.union(placed).sorted().map { words[$0].text }
            let place = named.isEmpty ? "題（フォルダ名）" : "題"
            let score = hits.count * 10 + (named.isEmpty ? 0 : 6)
            return [Row(note: candidate.note, page: nil, words: hits, places: [place], snippet: "", score: score)]
        }
        return found.sorted { $0.score == $1.score ? ($0.page ?? 0) < ($1.page ?? 0) : $0.score > $1.score }
    }

    /// The folders a name (or "上/下") means.
    private static func folders(_ asked: String, in library: AILibrary) -> [String]? {
        let parts = asked.split(separator: "/").map { SearchIndex.normalize(String($0)) }.filter { !$0.isEmpty }
        let found = library.folders.filter { path in
            let own = path.split(separator: "/").map { SearchIndex.normalize(String($0)) }
            return own.count >= parts.count && Array(own.suffix(parts.count)) == parts
        }
        return found.isEmpty ? nil : found
    }

    /// The pages of a note with any of the words.
    private static func pages(of note: AILibrary.Note, _ toc: NoteTOC, _ words: [Word], inText: [Int], memo: AIMemoWords.Found?,
                              named: Set<Int>, placed: Set<Int>) -> [Row] {
        var indexes: [UUID: SearchIndex.File] = [:]
        if !inText.isEmpty {
            let used = Set(toc.pages.compactMap { $0.background.kind == .pdf ? $0.background.attachment : nil })
            for attachment in toc.attachments where used.contains(attachment.id) {
                if let sha = attachment.sha256 { indexes[attachment.id] = SearchIndex.load(sha) }
            }
        }
        let handwriting = inText.isEmpty ? HandwritingIndex.NoteFile() : HandwritingIndex.shared.file(toc.id)
        let memos = Dictionary((memo?.hits ?? []).map { ($0.page, $0) }, uniquingKeysWith: { first, _ in first })
        var rows: [Row] = []
        for (index, page) in toc.pages.enumerated() {
            var hits = Set<Int>()
            var places: [String] = []
            var snippet = ""
            if let hit = memos[page.id] {
                hits.formUnion(numbers(hit.words))
                places.append("メモ")
                snippet = memo?.snippet(hit) ?? ""
            }
            func look(_ lines: [SearchIndex.Line], _ place: String) {
                let found = matches(words, inText, lines)
                guard !found.words.isEmpty else { return }
                hits.formUnion(found.words)
                places.append(place)
                if snippet.isEmpty { snippet = found.snippet }
            }
            if page.background.kind == .pdf, let attachment = page.background.attachment, let number = page.background.page,
               let file = indexes[attachment], number < file.pages.count {
                look(file.pages[number].lines, "PDF")
            }
            if let lines = handwriting.pages[page.id.uuidString]?.lines { look(lines, "手書き") }
            guard !hits.isEmpty else { continue }
            var score = hits.union(named).union(placed).count * 10
            if places.contains("メモ") { score += 6 }
            if !named.isEmpty {
                score += 6
                places.insert("題", at: 0)
            }
            let all = hits.union(named).union(placed).sorted().map { words[$0].text }
            rows.append(Row(note: note, page: index, words: all, places: places, snippet: snippet, score: score))
        }
        return rows
    }

    /// Which words are in a page's lines (joined, as the note's own search does), and the lines
    /// around the first.
    private static func matches(_ words: [Word], _ asked: [Int], _ lines: [SearchIndex.Line]) -> (words: [Int], snippet: String) {
        guard !lines.isEmpty, !asked.isEmpty else { return ([], "") }
        let joined = lines.map(\.key).joined() as NSString
        var found: [Int] = []
        var first: NSRange?
        for index in asked {
            let range = joined.range(of: words[index].key, options: .literal)
            guard range.location != NSNotFound else { continue }
            found.append(index)
            if first == nil { first = range }
        }
        guard let first else { return ([], "") }
        var start = 0
        var from = 0, to = lines.count - 1
        for (number, line) in lines.enumerated() {
            let end = start + (line.key as NSString).length
            if start <= first.location, first.location < end { from = number }
            if start < first.location + first.length, first.location + first.length <= end {
                to = number
                break
            }
            start = end
        }
        let around = lines[max(from - 1, 0)...min(max(to, from) + 1, lines.count - 1)]
        let text = around.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
        return (found, String(text.prefix(140)))
    }

    private static func text(_ rows: [Row], _ more: [Int: Int], _ library: AILibrary, memosReady: Bool) -> String {
        var lines: [String] = []
        for row in rows.prefix(limit) {
            let page = row.page.map { "p.\($0 + 1)" } ?? "（ノート全体）"
            var line = "[\(row.note.number)] \(row.note.title) \(page)｜言葉：\(row.words.joined(separator: "、"))｜\(row.places.joined(separator: "・"))"
            if !row.snippet.isEmpty { line += "｜" + row.snippet.components(separatedBy: .newlines).joined(separator: " ") }
            lines.append(line)
        }
        let shown = Set(rows.prefix(limit).map(\.note.number))
        let others = more.filter { shown.contains($0.key) }.sorted { $0.key < $1.key }.prefix(10)
        if !others.isEmpty {
            lines.append("（同じノートのほかのページにも当たりあり：" + others.map { "[\($0.key)] ほか\($0.value)ページ" }.joined(separator: "、") + "）")
        }
        if rows.isEmpty { lines.append("当たりはありませんでした。") }
        if !LibraryText.shared.isAllRead { lines.append("（まだ文字を準備中のノートがあり、その中身は探せていません）") }
        if !memosReady { lines.append("（まだ準備中のメモがあり、その中身は探せていません）") }
        lines.append("（手書きは認識が崩れていることがあるので、当たらないことは「ない」という意味ではありません）")
        return lines.joined(separator: "\n")
    }
}
