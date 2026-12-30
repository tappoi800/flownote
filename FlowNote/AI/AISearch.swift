import Foundation

/// search_notes: many words at once over names, memos, the PDFs' text and the handwriting as read.
/// Off the main thread.
enum AISearch {
    static let limit = 30
    /// Of one note, so that one long lecture does not fill the list.
    static let perNote = 6
    /// Notes looked into, page by page.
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

    static func run(_ queries: [String], folder: String?, in library: AILibrary) -> Result {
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

        // The notes with something in them.
        let ids = notes.compactMap(\.id)
        var inText: [UUID: [Int]] = [:]
        for (index, word) in words.enumerated() {
            for id in LibraryText.shared.notes(containing: word.key, among: ids) { inText[id, default: []].append(index) }
        }
        let memos = AIMemoStore.shared.all()
        struct Candidate {
            var note: AILibrary.Note
            var byTitle: [Int]
            var byFolder: [Int]
            var byText: [Int]
            var score: Int
        }
        var candidates: [Candidate] = []
        for note in notes {
            let title = SearchIndex.normalize(note.title), path = SearchIndex.normalize(note.folder)
            let byTitle = words.indices.filter { title.contains(words[$0].key) }
            let byFolder = words.indices.filter { path.contains(words[$0].key) }
            let byText = note.id.flatMap { inText[$0] } ?? []
            let hasMemo = note.id.map { memos[$0] != nil } ?? false
            guard hasMemo || !byTitle.isEmpty || !byFolder.isEmpty || !byText.isEmpty else { continue }
            let all = Set(byTitle + byFolder + byText).count
            let score = all * 10 + (byTitle.isEmpty ? 0 : 6) + (hasMemo ? 3 : 0)
            candidates.append(Candidate(note: note, byTitle: byTitle, byFolder: byFolder, byText: byText, score: score))
        }
        candidates.sort { $0.score == $1.score ? $0.note.number < $1.note.number : $0.score > $1.score }

        var rows: [Row] = []
        var more: [Int: Int] = [:]
        for candidate in candidates.prefix(mostNotes) {
            if Task.isCancelled { break }
            var found: [Row] = []
            let named = Set(candidate.byTitle), placed = Set(candidate.byFolder)
            if let id = candidate.note.id, !candidate.byText.isEmpty || memos[id] != nil, let toc = library.toc(candidate.note) {
                autoreleasepool {
                    found = pages(of: candidate.note, toc, words, inText: candidate.byText, memos: memos[id], named: named, placed: placed)
                }
            }
            if found.isEmpty {
                guard !named.isEmpty || !placed.isEmpty else { continue }
                let hits = named.union(placed).sorted().map { words[$0].text }
                let place = named.isEmpty ? "題（フォルダ名）" : "題"
                let score = hits.count * 10 + (named.isEmpty ? 0 : 6)
                found = [Row(note: candidate.note, page: nil, words: hits, places: [place], snippet: "", score: score)]
            }
            found.sort { $0.score == $1.score ? ($0.page ?? 0) < ($1.page ?? 0) : $0.score > $1.score }
            if found.count > perNote { more[candidate.note.number] = found.count - perNote }
            rows += found.prefix(perNote)
        }
        rows.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.note.number == b.note.number ? (a.page ?? 0) < (b.page ?? 0) : a.note.number < b.note.number
        }
        return Result(text: text(rows, more, words, library), count: min(rows.count, limit))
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
    private static func pages(of note: AILibrary.Note, _ toc: NoteTOC, _ words: [Word], inText: [Int], memos: AIMemoFile?,
                              named: Set<Int>, placed: Set<Int>) -> [Row] {
        var indexes: [UUID: SearchIndex.File] = [:]
        if !inText.isEmpty {
            let used = Set(toc.pages.compactMap { $0.background.kind == .pdf ? $0.background.attachment : nil })
            for attachment in toc.attachments where used.contains(attachment.id) {
                if let sha = attachment.sha256 { indexes[attachment.id] = SearchIndex.load(sha) }
            }
        }
        let handwriting = inText.isEmpty ? HandwritingIndex.NoteFile() : HandwritingIndex.shared.file(toc.id)
        var rows: [Row] = []
        for (index, page) in toc.pages.enumerated() {
            var hits = Set<Int>()
            var places: [String] = []
            var snippet = ""
            if let memo = memos?.pages[page.id.uuidString]?.memo, !memo.isBlank {
                let keys = ([memo.heading, memo.content] + memo.words).map(SearchIndex.normalize)
                let here = words.indices.filter { word in keys.contains { $0.contains(words[word].key) } }
                if !here.isEmpty {
                    hits.formUnion(here)
                    places.append("メモ")
                    snippet = "\(memo.heading)：\(memo.content)"
                }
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

    private static func text(_ rows: [Row], _ more: [Int: Int], _ words: [Word], _ library: AILibrary) -> String {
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
        lines.append("（手書きは認識が崩れていることがあるので、当たらないことは「ない」という意味ではありません）")
        return lines.joined(separator: "\n")
    }
}
