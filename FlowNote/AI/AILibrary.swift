import UIKit

/// The library as one question sees it: every note with a number (shortcuts and the trash are not
/// in it), the tree sent with the question, and the pages behind the numbers. Made anew for each
/// question; used by that question's task alone. Nothing here writes to a note. In a conversation
/// that goes on (`known`) every note keeps its number, new ones get the next, and what is
/// different since the last question is told in words (`news`).
final class AILibrary {
    struct Note {
        var number: Int
        /// nil: only in iCloud, never read here.
        var id: UUID?
        var url: URL
        var title: String
        /// "" at the top.
        var folder: String
        var pageCount: Int
    }

    let notes: [Note]
    let folders: [String]
    /// The tree: folders indented, notes with their number and page count. The same library gives
    /// the same text, to the letter (the API's cache needs it). Empty with `known`.
    let tree: String
    /// The notes as the AI knows them from now on, by number.
    let known: [AIKept.Known]
    /// What is different from what it was told before, and the same in words ("": nothing).
    let changes: [AIKept.Change]
    private(set) var news = ""
    /// The pages looked at for this question, and those seen before that are different now.
    private(set) var seen: [AIKept.Seen] = []
    private let numbers: [UUID: Int]
    /// Where a number's note is in `notes`.
    private let places: [Int: Int]
    private var tocs: [UUID: NoteTOC]
    /// Pages with strokes not in their files yet.
    private var unsaved: Set<UUID>
    private var pdf: (url: URL, document: CGPDFDocument)?

    /// What is taken from the library on the main thread.
    private struct Taken {
        var entries: [NoteLibrary.Entry]
        var folders: [NoteLibrary.Folder]
        var open: [UUID: NoteTOC]
        var unsaved: Set<UUID>
        /// The list of the notes was read (else an empty one says nothing).
        var isRead: Bool
    }

    private static func take(flushes: Bool) async -> Taken {
        await MainActor.run {
            let library = NoteLibrary.shared
            // (What was just written counts as different already.)
            if flushes, !library.openNotes.isEmpty { NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil) }
            // (The words in the notes, for the search: read on, in the background, while asked.)
            LibraryText.shared.update(library.entries)
            let open = library.openNotes.mapValues { $0.document }
            return Taken(entries: library.entries, folders: library.folders, open: open.mapValues { $0.toc },
                         unsaved: open.values.reduce(into: Set<UUID>()) { $0.formUnion($1.unsavedPages) },
                         isRead: library.isFresh || !library.entries.isEmpty)
        }
    }

    /// `known`, `seen`: the notes as the AI was told of them in this conversation, and the pages it
    /// looked at (nil: a new one, it gets the tree).
    static func now(known: [AIKept.Known]? = nil, seen: [AIKept.Seen] = []) async -> AILibrary {
        var taken = await take(flushes: !seen.isEmpty)
        // (Just after the start: every note would seem to be gone.)
        var waited = 0
        while known?.isEmpty == false, !taken.isRead, waited < 20, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            taken = await take(flushes: false)
            waited += 1
        }
        let library = AILibrary(taken, known: known)
        library.compare(seen)
        return library
    }

    /// Which of the `known` notes the entries are (by their key: the place in `known`).
    private static func match(_ entries: [NoteLibrary.Entry], _ known: [AIKept.Known]) -> [String: Int] {
        var byPlace: [String: Int] = [:]
        var byID: [UUID: [Int]] = [:]
        for (index, note) in known.enumerated() {
            if let there = byPlace[note.place], known[there].gone != true { continue }
            byPlace[note.place] = index
        }
        for (index, note) in known.enumerated() { if let id = note.id { byID[id, default: []].append(index) } }
        var found: [String: Int] = [:]
        var used = Set<Int>()
        for entry in entries {
            guard let index = byPlace[place(entry)], !used.contains(index) else { continue }
            let id = known[index].id
            guard id == entry.id || id == nil || entry.id == nil else { continue }
            found[entry.key] = index
            used.insert(index)
        }
        for entry in entries where found[entry.key] == nil {
            guard let id = entry.id, let index = byID[id]?.first(where: { !used.contains($0) }) else { continue }
            found[entry.key] = index
            used.insert(index)
        }
        return found
    }

    private static func place(_ entry: NoteLibrary.Entry) -> String {
        let name = entry.url.lastPathComponent.precomposedStringWithCanonicalMapping
        return entry.folder.isEmpty ? name : entry.folder + "/" + name
    }

    private init(_ taken: Taken, known told: [AIKept.Known]?) {
        let goesOn = told != nil, before = told ?? []
        let matched = goesOn ? AILibrary.match(taken.entries.filter { !$0.isShortcut }, before) : [:]
        var known = before
        var changes: [AIKept.Change] = []
        var words = News()
        func comes(_ a: String, _ b: String) -> Bool {
            let order = a.localizedStandardCompare(b)
            return order == .orderedSame ? a < b : order == .orderedAscending
        }
        var inFolder: [String: [NoteLibrary.Entry]] = [:]
        for entry in taken.entries where !entry.isShortcut { inFolder[entry.folder, default: []].append(entry) }
        // Folders with a note in them, or in a folder of theirs.
        var children: [String: Set<String>] = [:]
        for folder in inFolder.keys where !folder.isEmpty {
            var path = folder
            while !path.isEmpty {
                let parts = path.split(separator: "/")
                let parent = parts.dropLast().joined(separator: "/")
                children[parent, default: []].insert(path)
                path = parent
            }
        }
        var notes: [Note] = []
        var folders: [String] = []
        var lines: [String] = []
        func line(_ text: String) -> String { text.components(separatedBy: .newlines).joined(separator: " ") }
        func add(_ folder: String, _ depth: Int) {
            let space = String(repeating: "  ", count: depth)
            for child in (children[folder] ?? []).sorted(by: comes) {
                folders.append(child)
                let name = child.split(separator: "/").last.map(String.init) ?? child
                lines.append(space + line(name) + "/")
                add(child, depth + 1)
            }
            let here = (inFolder[folder] ?? []).sorted {
                $0.title == $1.title ? $0.key < $1.key : comes($0.title, $1.title)
            }
            for entry in here {
                let index = matched[entry.key], number = (index ?? known.count) + 1
                notes.append(Note(number: number, id: entry.id, url: entry.url, title: line(entry.title), folder: folder, pageCount: entry.pageCount))
                let old = index.map { known[$0] }
                let now = AIKept.Known(id: entry.id ?? old?.id, place: AILibrary.place(entry), title: line(entry.title), folder: folder,
                                       pages: entry.id == nil ? old?.pages : entry.pageCount)
                if let index { known[index] = now } else { known.append(now) }
                guard !goesOn else {
                    if now != old {
                        changes.append(AIKept.Change(number: number, note: now))
                        words.add(number, old, now)
                    }
                    continue
                }
                let pages = entry.id == nil ? "まだ端末にない" : "\(entry.pageCount)"
                lines.append("\(space)[\(number)] \(line(entry.title))（\(pages)）")
            }
        }
        add("", 0)
        if goesOn, taken.isRead {
            let there = Set(matched.values)
            for index in before.indices where !there.contains(index) && before[index].gone != true {
                known[index].gone = true
                changes.append(AIKept.Change(number: index + 1, note: known[index]))
                words.gone(index + 1, before[index])
            }
        }
        // (In the order of the numbers: a new one always comes next.)
        changes.sort { $0.number < $1.number }
        self.notes = notes
        self.folders = folders
        self.known = known
        self.changes = changes
        news = words.text
        tree = goesOn ? "" : lines.joined(separator: "\n")
        places = Dictionary(notes.enumerated().map { ($1.number, $0) }, uniquingKeysWith: { first, _ in first })
        var numbers: [UUID: Int] = [:]
        for note in notes { if let id = note.id, numbers[id] == nil { numbers[id] = note.number } }
        self.numbers = numbers
        tocs = taken.open
        unsaved = taken.unsaved
    }

    func note(_ number: Int) -> Note? { places[number].map { notes[$0] } }

    // MARK: - What is different since the last question

    /// The notes that are different, in words.
    private struct News {
        private var added: [String] = []
        private var back: [String] = []
        private var renamed: [String] = []
        private var moved: [(way: String, notes: [String])] = []
        private var arrived: [String] = []
        private var longer: [String] = []
        private var deleted: [String] = []

        private static func pages(_ note: AIKept.Known) -> String { note.pages.map { "\($0)" } ?? "まだ端末にない" }
        private static func folder(_ path: String) -> String { path.isEmpty ? "いちばん上" : path }

        /// `old`: as told before (nil: it is new).
        mutating func add(_ number: Int, _ old: AIKept.Known?, _ now: AIKept.Known) {
            let name = "[\(number)] \(now.title)"
            let whole = "\(name)（\(Self.pages(now))）フォルダ：\(Self.folder(now.folder))"
            guard let old else { return added.append(whole) }
            if old.gone == true { return back.append(whole) }
            if old.title != now.title { renamed.append("[\(number)] \(old.title) → \(now.title)") }
            if old.folder != now.folder {
                let way = "\(Self.folder(old.folder)) → \(Self.folder(now.folder))"
                if let index = moved.firstIndex(where: { $0.way == way }) {
                    moved[index].notes.append(name)
                } else {
                    moved.append((way, [name]))
                }
            }
            guard let pages = now.pages, pages != old.pages else { return }
            if let before = old.pages { longer.append("\(name)：\(before) → \(pages)ページ") } else { arrived.append("\(name)（\(pages)）") }
        }

        mutating func gone(_ number: Int, _ old: AIKept.Known) { deleted.append("[\(number)] \(old.title)") }

        var text: String {
            let parts: [(String, [String])] = [
                ("追加されたノート（[番号] ノート名（ページ数））", added), ("また使えるようになったノート", back), ("名前が変わったノート", renamed),
                ("移動したノート", moved.map { "\($0.way)：\($0.notes.joined(separator: "、"))" }), ("端末に届いたノート", arrived),
                ("ページ数が変わったノート", longer), ("削除されたノート", deleted),
            ]
            return AILibrary.told(parts)
        }
    }

    private static func told(_ parts: [(String, [String])]) -> String {
        parts.filter { !$0.1.isEmpty }.map { "\($0.0)：\n" + $0.1.joined(separator: "\n") }.joined(separator: "\n")
    }

    /// What is on a page now, in short.
    private func look(of page: NotePage, _ toc: NoteTOC) -> String {
        AIMemoFile.hash(page, toc) + (unsaved.contains(page.id) ? "*" : "")
    }

    /// The pages looked at before: those written on since, and those with another number.
    private func compare(_ before: [AIKept.Seen]) {
        let there = before.filter { numbers[$0.note] != nil }
        guard !there.isEmpty else { return }
        var asked = Set<UUID>()
        var notes: [Note?] = []
        for page in there where asked.insert(page.note).inserted {
            if let number = numbers[page.note] { notes.append(note(number)) }
        }
        _ = tocs(notes)
        var written: [String] = [], shifted: [String] = [], gone: [String] = []
        for page in there {
            guard let number = numbers[page.note], let note = self.note(number), let toc = tocs[page.note] else { continue }
            let name = "[\(number)] \(note.title)"
            var now = page
            if let index = toc.pages.firstIndex(where: { $0.id == page.page }) {
                now.number = index + 1
                now.look = look(of: toc.pages[index], toc)
                guard now.number != page.number || now.look != page.look else { continue }
                let old = page.number == now.number || page.number == 0 ? "" : "（前は p.\(page.number)）"
                if now.look != page.look { written.append("\(name) p.\(now.number)\(old)") } else { shifted.append("\(name) p.\(now.number)\(old)") }
            } else {
                guard page.number != 0 else { continue }
                now.number = 0
                now.look = ""
                gone.append("\(name) の前の p.\(page.number)")
            }
            seen.append(now)
        }
        let text = Self.told([("前に見たあとで変わったページ（中身が要るときは、もう一度見る）", written),
                              ("前に見たあとで番号がずれたページ（そのノートのほかのページもずれている）", shifted), ("前に見たあとでなくなったページ", gone)])
        news = [news, text].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: - Pages

    /// Whether a file's contents are on this device (never waits for iCloud).
    static func isHere(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        if info.st_flags & 0x4000_0000 != 0 { return false }  // SF_DATALESS: the name only
        let fresh = URL(fileURLWithPath: url.path)
        let status = try? fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        return status != .notDownloaded
    }

    /// The note's table of contents (nil: not on this device).
    func toc(_ note: Note) -> NoteTOC? {
        guard let id = note.id else { return nil }
        if let known = tocs[id] { return known }
        guard Self.isHere(note.url.appendingPathComponent(NoteFormat.tocFile)),
              let read = try? NoteFileStore.readTOC(at: note.url) else { return nil }
        tocs[id] = read
        return read
    }

    /// Several notes' at once (nil for nil).
    func tocs(_ notes: [Note?]) -> [NoteTOC?] {
        let missing = notes.compactMap { $0 }.filter { note in note.id.map { tocs[$0] == nil } ?? false }
        let read = AINeedles.together(missing.count) { index -> (UUID, NoteTOC)? in
            let note = missing[index]
            guard let id = note.id, Self.isHere(note.url.appendingPathComponent(NoteFormat.tocFile)),
                  let toc = try? NoteFileStore.readTOC(at: note.url) else { return nil }
            return (id, toc)
        }
        for case let (id, toc)? in read { tocs[id] = toc }
        return notes.map { note in note?.id.flatMap { tocs[$0] } }
    }

    enum Picture {
        case drawn(Data, title: String)
        case failed(String)
    }

    /// A page as JPEG, about 827 pixels wide, with everything on it.
    func picture(note number: Int, page: Int) async -> Picture {
        guard let note = self.note(number) else { return .failed("[\(number)] という番号のノートはありません") }
        let name = "[\(number)] \(note.title) p.\(page)"
        guard let id = note.id else { return .failed("\(name)：まだ端末にありません") }
        // Open now: as it is at this moment, what is not saved yet too.
        let open = await MainActor.run { () -> (toc: NoteTOC, ink: [PageStroke]?, unsaved: Set<UUID>)? in
            guard let document = NoteLibrary.shared.openDocument(id) else { return nil }
            let there = document.toc.pages.indices.contains(page - 1)
            return (document.toc, there ? document.cachedInk(page - 1) : nil, document.unsavedPages)
        }
        if let open {
            tocs[id] = open.toc
            for page in open.toc.pages { unsaved.remove(page.id) }
            unsaved.formUnion(open.unsaved)
        }
        guard let toc = self.toc(note) else { return .failed("\(name)：まだ端末にありません") }
        guard toc.pages.indices.contains(page - 1) else { return .failed("\(name)：このノートは\(toc.pages.count)ページまでです") }
        switch AIPageDrawing.jpeg(toc.pages[page - 1], toc: toc, package: note.url, ink: open?.ink, pdf: &pdf) {
        case .drawn(let data, _):
            let shown = toc.pages[page - 1]
            seen.append(AIKept.Seen(note: id, page: shown.id, number: page, look: look(of: shown, toc)))
            return .drawn(data, title: name)
        case .failed(let why): return .failed("\(name)：\(why)")
        }
    }

    // MARK: - Links

    private static let written = try! NSRegularExpression(
        pattern: "\\[((?:[^\\[\\]\\n]|\\[[^\\[\\]\\n]*\\])+)\\]\\(note:([^)\\n]*)\\)")
    private static let kept = try! NSRegularExpression(
        pattern: "\\[((?:[^\\[\\]\\n]|\\[[^\\[\\]\\n]*\\])+)\\]\\(page:([0-9A-Fa-f-]{36}):([0-9A-Fa-f-]{36})\\)")

    private static func replace(_ regex: NSRegularExpression, in text: String, with body: (NSString, NSTextCheckingResult) -> String) -> String {
        let whole = text as NSString
        var out = "", from = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            out += whole.substring(with: NSRange(location: from, length: match.range.location - from))
            out += body(whole, match)
            from = match.range.location + match.range.length
        }
        return out + whole.substring(from: from)
    }

    /// The AI's links, [words](note:12:41), as they are kept and shown: with the note's and the
    /// page's ids. Only pages that are there; of the others only the words stay.
    func linked(_ text: String) -> String {
        guard text.contains("](note:") else { return text }
        return Self.replace(Self.written, in: text) { whole, match in
            let label = whole.substring(with: match.range(at: 1))
            let target = whole.substring(with: match.range(at: 2))
            let parts = target.split(separator: ":").map { part in Int(part.drop { !$0.isNumber }.prefix { $0.isNumber }) }
            guard parts.count >= 2, let number = parts[0], let page = parts[1], let note = self.note(number), let id = note.id,
                  let toc = self.toc(note), toc.pages.indices.contains(page - 1) else { return label }
            return "[\(label)](page:\(id.uuidString):\(toc.pages[page - 1].id.uuidString))"
        }
    }

    /// Kept links back in the numbers of this question's tree (an earlier answer sent again).
    func numbered(_ text: String) -> String {
        guard text.contains("](page:") else { return text }
        return Self.replace(Self.kept, in: text) { whole, match in
            let label = whole.substring(with: match.range(at: 1))
            guard let id = UUID(uuidString: whole.substring(with: match.range(at: 2))),
                  let page = UUID(uuidString: whole.substring(with: match.range(at: 3))),
                  let number = numbers[id], let note = self.note(number), let toc = self.toc(note),
                  let index = toc.pages.firstIndex(where: { $0.id == page }) else { return label }
            return "[\(label)](note:\(number):\(index + 1))"
        }
    }

    static func hasLink(_ text: String) -> Bool { text.contains("](page:") }

    /// The pages a kept answer links to, in its order, each once.
    static func pages(in text: String) -> [AIPageLink] {
        guard hasLink(text) else { return [] }
        var found: [AIPageLink] = []
        _ = replace(kept, in: text) { whole, match in
            if let link = link(whole, match), !found.contains(link) { found.append(link) }
            return ""
        }
        return found
    }

    /// A kept answer as plain words: each link as `name` says (nil: its own words).
    static func plain(_ text: String, name: (AIPageLink) -> String?) -> String {
        guard hasLink(text) else { return text }
        return replace(kept, in: text) { whole, match in
            link(whole, match).flatMap(name) ?? whole.substring(with: match.range(at: 1))
        }
    }

    private static func link(_ whole: NSString, _ match: NSTextCheckingResult) -> AIPageLink? {
        guard let note = UUID(uuidString: whole.substring(with: match.range(at: 2))),
              let page = UUID(uuidString: whole.substring(with: match.range(at: 3))) else { return nil }
        return AIPageLink(note: note, page: page)
    }
}

/// A page an answer links to.
struct AIPageLink: Hashable {
    var note: UUID
    var page: UUID
}

/// A page drawn for the AI, as the covers are (`NoteThumbnail.image`): paper, PDF, pictures, text
/// boxes and ink. Off the main thread.
enum AIPageDrawing {
    static let pixels: CGFloat = 827
    /// (With more than 20 pictures in a request, the API takes none over 2000 pixels.)
    static let longest: CGFloat = 1990

    /// The picture's width in pixels for a page.
    static func width(_ page: NotePage, pixels: CGFloat = AIPageDrawing.pixels) -> CGFloat {
        guard page.width > 0, page.height > 0 else { return pixels }
        let height = pixels * CGFloat(page.height / page.width)
        return height > longest ? pixels * longest / height : pixels
    }

    /// The page's PDF file and page in it, if any (the page's own, or its paper's).
    static func source(_ page: NotePage, _ toc: NoteTOC) -> (file: String, page: Int)? {
        var attachment = page.background.attachment
        var number = page.background.page ?? 0
        if page.background.kind != .pdf {
            let template = toc.template(page.background.template)
            attachment = template?.attachment
            number = template?.page ?? 0
        }
        guard let attachment, let entry = toc.attachments.first(where: { $0.id == attachment }) else { return nil }
        return (entry.file, number)
    }

    /// The files a page is drawn from are all on this device.
    static func isHere(_ page: NotePage, _ toc: NoteTOC, _ package: URL, needsInk: Bool) -> Bool {
        files(page, toc, package, needsInk: needsInk).allSatisfy(AILibrary.isHere)
    }

    static func files(_ page: NotePage, _ toc: NoteTOC, _ package: URL, needsInk: Bool = true) -> [URL] {
        var files = page.images ?? []
        if needsInk, let ink = page.ink { files.append(ink) }
        if let pdf = source(page, toc) { files.append(pdf.file) }
        if let overlay = page.overlay, let entry = toc.attachments.first(where: { $0.id == overlay.attachment }) { files.append(entry.file) }
        return files.map { package.appendingPathComponent($0) }
    }

    /// `ink`: as in memory (nil: from its file). `pdf`: the document opened last, kept for the next.
    static func jpeg(_ page: NotePage, toc: NoteTOC, package: URL, ink: [PageStroke]?, pixels: CGFloat = AIPageDrawing.pixels,
                     pdf kept: inout (url: URL, document: CGPDFDocument)?) -> AILibrary.Picture {
        guard isHere(page, toc, package, needsInk: ink == nil) else { return .failed("まだ端末にありません") }
        return autoreleasepool { () -> AILibrary.Picture in
            func document(_ file: String) -> CGPDFDocument? {
                let url = package.appendingPathComponent(file)
                if let last = kept, last.url == url { return last.document }
                guard let opened = CGPDFDocument(url as CFURL) else { return nil }
                kept = (url, opened)
                return opened
            }
            var strokes = ink ?? []
            if ink == nil, let file = page.ink {
                guard let read = try? NoteFileStore.readInk(at: package, file: file) else { return .failed("手書きを読めませんでした") }
                strokes = read
            }
            let back = source(page, toc).flatMap { document($0.file)?.page(at: $0.page + 1) }
            var over: CGPDFPage?
            if let overlay = page.overlay, let entry = toc.attachments.first(where: { $0.id == overlay.attachment }) {
                over = document(entry.file)?.page(at: overlay.page + 1)
            }
            let fits = page.background.kind != .pdf
            let paper = fits ? toc.template(page.background.template)?.paper : nil
            // (Drawn at two pixels a point.)
            let image = NoteThumbnail.image(page: page, paper: paper, pdf: back, fitPDF: fits, overlay: over, ink: strokes,
                                            unitWidth: toc.unitWidth, images: NoteImages(package: package), width: width(page, pixels: pixels) / 2)
            guard let data = image?.jpegData(compressionQuality: 0.8) else { return .failed("画像にできませんでした") }
            return .drawn(data, title: "")
        }
    }
}
