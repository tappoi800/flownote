import PDFKit
import UIKit

/// The pages an answer names: their small pictures, their names, one PDF of them. The notes are
/// only read, off the main thread; what is not on this device (or gone) is left out.
enum AIAnswerPages {
    struct Picture {
        var note: UUID
        var page: UUID
        var title: String
        /// From 1.
        var number: Int
        var data: Data
        /// The page's, in points.
        var size: CGSize
    }

    /// The pictures' width on the screen (they are drawn at three pixels a point).
    static let width: CGFloat = 110

    private final class Kept {
        let picture: Picture
        init(_ picture: Picture) { self.picture = picture }
    }

    /// Drawn before in this run, by the page's id and contents.
    private static let cache: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.countLimit = 120
        return cache
    }()

    /// A note as it is now: where, its name, its pages (`document`: it is open).
    private struct Note {
        var url: URL
        var title: String
        var toc: NoteTOC
        var isOpen: Bool
    }

    private static func find(_ id: UUID) async -> Note? {
        let found = await MainActor.run { () -> (url: URL, title: String, toc: NoteTOC?)? in
            let library = NoteLibrary.shared
            if let open = library.openDocument(id) { return (open.url, open.title, open.toc) }
            return library.entry(id).map { ($0.url, $0.title, nil) }
        }
        guard let found else { return nil }
        if let toc = found.toc { return Note(url: found.url, title: found.title, toc: toc, isOpen: true) }
        guard AILibrary.isHere(found.url.appendingPathComponent(NoteFormat.tocFile)),
              let toc = try? NoteFileStore.readTOC(at: found.url) else { return nil }
        return Note(url: found.url, title: found.title, toc: toc, isOpen: false)
    }

    // MARK: Pictures

    /// Draws the pages one after another; `each` gets them (main thread) as they are made.
    static func draw(_ links: [AIPageLink], each: @escaping (Int, Picture) -> Void) async {
        var notes: [UUID: Note] = [:]
        var pdf: (url: URL, document: CGPDFDocument)?
        for (place, link) in links.enumerated() {
            if Task.isCancelled { return }
            if notes[link.note] == nil { notes[link.note] = await find(link.note) }
            guard let note = notes[link.note], let index = note.toc.pages.firstIndex(where: { $0.id == link.page }) else { continue }
            let page = note.toc.pages[index]
            let key = "\(link.page.uuidString)-\(AIMemoFile.hash(page, note.toc))" as NSString
            var made: Picture?
            // (An open note may have more on the page than its file: drawn as it is now.)
            if !note.isOpen, var kept = cache.object(forKey: key)?.picture {
                kept.title = note.title
                kept.number = index + 1
                made = kept
            } else {
                var ink: [PageStroke]?
                if note.isOpen { ink = await inMemory(link) }
                let drawn = AIPageDrawing.jpeg(page, toc: note.toc, package: note.url, ink: ink, pixels: width * 3, pdf: &pdf)
                if case .drawn(let data, _) = drawn {
                    let picture = Picture(note: link.note, page: link.page, title: note.title, number: index + 1, data: data,
                                          size: CGSize(width: page.width, height: page.height))
                    if !note.isOpen { cache.setObject(Kept(picture), forKey: key) }
                    made = picture
                }
            }
            guard let made else { continue }
            await MainActor.run { each(place, made) }
        }
    }

    private static func inMemory(_ link: AIPageLink) async -> [PageStroke]? {
        await MainActor.run { () -> [PageStroke]? in
            guard let open = NoteLibrary.shared.openDocument(link.note),
                  let index = open.toc.pages.firstIndex(where: { $0.id == link.page }) else { return nil }
            return open.cachedInk(index)
        }
    }

    // MARK: Words

    /// An answer to copy: formulas as they were written, links as "ノート名 p.41".
    static func words(_ text: String) async -> String {
        var names: [AIPageLink: String] = [:]
        var notes: [UUID: Note] = [:]
        for link in AILibrary.pages(in: text) {
            if notes[link.note] == nil { notes[link.note] = await find(link.note) }
            guard let note = notes[link.note], let index = note.toc.pages.firstIndex(where: { $0.id == link.page }) else { continue }
            names[link] = "\(note.title) p.\(index + 1)"
        }
        return AILibrary.plain(text) { names[$0] }
    }

    /// Where the pages are now (what is gone, or not on this device yet, is left out).
    static func places(_ links: [AIPageLink]) async -> AIPlaces {
        var order: [UUID] = []
        for link in links where !order.contains(link.note) { order.append(link.note) }
        var places = AIPlaces()
        for id in order {
            if Task.isCancelled { break }
            guard let note = await find(id) else { continue }
            let folder = await MainActor.run { NoteLibrary.shared.folderPath(of: note.url.deletingLastPathComponent()) }
            var numbers: [UUID: Int] = [:]
            for (index, page) in note.toc.pages.enumerated() { numbers[page.id] = index + 1 }
            var seen = Set<UUID>()
            var pages: [AIPlaces.Page] = []
            for link in links where link.note == id && seen.insert(link.page).inserted {
                if let number = numbers[link.page] { pages.append(AIPlaces.Page(link: link, number: number)) }
            }
            places.add(id, title: note.title, folders: (folder ?? "").split(separator: "/").map(String.init), pages: pages)
        }
        return places
    }

    /// An answer to copy, with where its pages are after it.
    static func wordsWithPlaces(_ text: String) async -> String {
        let answer = await words(text), places = await places(AILibrary.pages(in: text))
        return places.isEmpty ? answer : answer + "\n\n" + places.words
    }

    // MARK: PDF

    struct Export {
        var file: URL
        /// Pages not on this device, or gone.
        var left: Int
    }

    /// One PDF of the pages, in the answer's order, drawn as the PDF export draws them.
    static func pdf(_ links: [AIPageLink], name: String) async throws -> Export? {
        // A note's pages together (its PDFs opened once), then put in order.
        var order: [UUID] = []
        for link in links where !order.contains(link.note) { order.append(link.note) }
        var made: [AIPageLink: PDFPage] = [:]
        var parts: [PDFDocument] = []
        for id in order {
            try Task.checkCancellation()
            guard let note = await find(id) else { continue }
            var pages: [(link: AIPageLink, page: NotePage, ink: [PageStroke]?)] = []
            for link in links where link.note == id {
                guard let page = note.toc.pages.first(where: { $0.id == link.page }) else { continue }
                var ink: [PageStroke]?
                if note.isOpen { ink = await inMemory(link) }
                guard AIPageDrawing.isHere(page, note.toc, note.url, needsInk: ink == nil) else { continue }
                pages.append((link, page, ink))
            }
            guard !pages.isEmpty else { continue }
            let source = exportSource(note, pages.map { ($0.page, $0.ink) })
            let data = try NoteExport.makePDF(source, width: .widest, ink: true) { _ in try Task.checkCancellation() }
            guard let part = PDFDocument(data: data) else { continue }
            parts.append(part)
            for (index, item) in pages.enumerated() { made[item.link] = part.page(at: index) }
        }
        let whole = PDFDocument()
        for link in links {
            guard let page = made[link]?.copy() as? PDFPage else { continue }
            whole.insert(page, at: whole.pageCount)
        }
        guard whole.pageCount > 0 else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let title = NoteExporter.fileName(name)
        let file = folder.appendingPathComponent("\(title.isEmpty ? "ページ" : title).pdf")
        guard whole.write(to: file) else { throw NoteFileError.io("PDFを作れませんでした") }
        return Export(file: file, left: links.count - whole.pageCount)
    }

    /// As `NoteDocument.exportSource`, from the note's files (the note is not opened: opening and
    /// closing one could write in it).
    private static func exportSource(_ note: Note, _ pages: [(page: NotePage, ink: [PageStroke]?)]) -> NoteExport.Source {
        var documents: [String: CGPDFDocument] = [:]
        func pdfPage(_ file: String, _ number: Int) -> CGPDFPage? {
            if documents[file] == nil { documents[file] = CGPDFDocument(note.url.appendingPathComponent(file) as CFURL) }
            return documents[file]?.page(at: number + 1)
        }
        let list = pages.map { page, ink -> NoteExport.Page in
            let back = AIPageDrawing.source(page, note.toc)
            var over: CGPDFPage?
            if let overlay = page.overlay, let entry = note.toc.attachments.first(where: { $0.id == overlay.attachment }) {
                over = pdfPage(entry.file, overlay.page)
            }
            let isPDF = page.background.kind == .pdf
            let paper = isPDF ? nil : note.toc.template(page.background.template)?.paper
            var export = NoteExport.Page(size: CGSize(width: page.width, height: page.height), paper: paper,
                                         pdf: back.flatMap { pdfPage($0.file, $0.page) }, fitPDF: !isPDF, overlay: over,
                                         ink: ink, inkFile: ink == nil ? page.ink : nil)
            if isPDF, let back {
                export.original = NoteExport.Original(file: note.url.appendingPathComponent(back.file), data: nil, page: back.page)
            }
            return export
        }
        let widest = CGFloat(note.toc.pages.map(\.width).max() ?? 595), first = CGFloat(note.toc.pages.first?.width ?? 595)
        return NoteExport.Source(package: note.url, unitWidth: note.toc.unitWidth, widest: widest, first: first, pages: list)
    }
}

/// "…しています" with やめる, shown only when something takes longer than a moment.
@MainActor
final class AIWaiting {
    private weak var host: UIViewController?
    private var alert: UIAlertController?
    private var isOver = false
    private var show: DispatchWorkItem?
    /// The alert has come all the way (one still coming cannot be sent away).
    private var isUp = false
    private var after: (() -> Void)?

    init(_ text: String, on host: UIViewController, stop: @escaping () -> Void) {
        self.host = host
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isOver, let host = self.host, host.presentedViewController == nil, host.view.window != nil else { return }
            let alert = UIAlertController(title: text, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "やめる", style: .cancel) { [weak self] _ in
                self?.isOver = true
                self?.alert = nil
                stop()
            })
            self.alert = alert
            // (Held until then, whoever began it may be over.)
            host.present(alert, animated: true) {
                self.isUp = true
                self.leave()
            }
        }
        show = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Over: `then` once nothing of it is on screen any more (not when it was stopped).
    func end(_ then: @escaping () -> Void) {
        guard !isOver else { return }
        isOver = true
        show?.cancel()
        guard alert != nil else { return then() }
        after = then
        leave()
    }

    private func leave() {
        guard isUp, let alert, let then = after else { return }
        self.alert = nil
        after = nil
        alert.dismiss(animated: true, completion: then)
    }
}
