import UIKit

/// The library as one question sees it: every note with a number (shortcuts and the trash are not
/// in it), the tree sent with the question, and the pages behind the numbers. Made anew for each
/// question; used by that question's task alone. Nothing here writes to a note.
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
    /// the same text, to the letter (the API's cache needs it).
    let tree: String
    private let numbers: [UUID: Int]
    private var tocs: [UUID: NoteTOC]
    private var pdf: (url: URL, document: CGPDFDocument)?

    /// What is taken from the library on the main thread.
    private struct Taken {
        var entries: [NoteLibrary.Entry]
        var folders: [NoteLibrary.Folder]
        var open: [UUID: NoteTOC]
    }

    static func now() async -> AILibrary {
        let taken: Taken = await MainActor.run {
            let library = NoteLibrary.shared
            // (The words in the notes, for the search: read on, in the background, while asked.)
            LibraryText.shared.update(library.entries)
            return Taken(entries: library.entries, folders: library.folders, open: library.openNotes.mapValues { $0.document.toc })
        }
        return AILibrary(taken)
    }

    private init(_ taken: Taken) {
        func before(_ a: String, _ b: String) -> Bool {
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
            for child in (children[folder] ?? []).sorted(by: before) {
                folders.append(child)
                let name = child.split(separator: "/").last.map(String.init) ?? child
                lines.append(space + line(name) + "/")
                add(child, depth + 1)
            }
            let here = (inFolder[folder] ?? []).sorted {
                $0.title == $1.title ? $0.key < $1.key : before($0.title, $1.title)
            }
            for entry in here {
                let number = notes.count + 1
                notes.append(Note(number: number, id: entry.id, url: entry.url, title: line(entry.title), folder: folder, pageCount: entry.pageCount))
                let pages = entry.id == nil ? "まだ端末にない" : "\(entry.pageCount)"
                lines.append("\(space)[\(number)] \(line(entry.title))（\(pages)）")
            }
        }
        add("", 0)
        self.notes = notes
        self.folders = folders
        tree = lines.joined(separator: "\n")
        var numbers: [UUID: Int] = [:]
        for note in notes { if let id = note.id, numbers[id] == nil { numbers[id] = note.number } }
        self.numbers = numbers
        tocs = taken.open
    }

    func note(_ number: Int) -> Note? {
        number >= 1 && number <= notes.count ? notes[number - 1] : nil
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
        let open = await MainActor.run { () -> (toc: NoteTOC, ink: [PageStroke]?)? in
            guard let document = NoteLibrary.shared.openDocument(id) else { return nil }
            let there = document.toc.pages.indices.contains(page - 1)
            return (document.toc, there ? document.cachedInk(page - 1) : nil)
        }
        if let open { tocs[id] = open.toc }
        guard let toc = self.toc(note) else { return .failed("\(name)：まだ端末にありません") }
        guard toc.pages.indices.contains(page - 1) else { return .failed("\(name)：このノートは\(toc.pages.count)ページまでです") }
        switch AIPageDrawing.jpeg(toc.pages[page - 1], toc: toc, package: note.url, ink: open?.ink, pdf: &pdf) {
        case .drawn(let data, _): return .drawn(data, title: name)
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
