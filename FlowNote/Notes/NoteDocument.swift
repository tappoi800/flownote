import CoreGraphics
import Foundation
import UIKit

/// Something showing a note (an editor in a tab or window).
protocol NoteObserver: AnyObject {
    /// Ink of these pages changed (by another view, or by undo / redo).
    func note(_ note: NoteDocument, didChangePages pages: Set<Int>)
    /// Undo / redo availability changed.
    func noteHistoryDidChange(_ note: NoteDocument)
}

/// One open note, shared by every tab and window that shows it (`NoteLibrary` hands out a
/// single instance per note). Holds the table of contents, the ink of the pages that are in use
/// (others are read from disk when needed and dropped again), the undo history and autosave.
///
/// - Changes come in per page (`apply`); each call is one undo step for the whole note.
///   Undo / redo is shared by all views of the note: whichever view it is pressed in, the last
///   change to the note is undone (as with one document open in two windows on a Mac).
/// - Autosave: shortly after the last change (`saveDelay`), off the main thread; only the
///   changed pages are written. See `NoteFormat` for why an interrupted save cannot corrupt
///   the note.
final class NoteDocument {
    static let saveDelay: TimeInterval = 0.8
    static let maxUndo = 200
    /// Serial: saves of all notes run one after another, in order.
    static let saveQueue = DispatchQueue(label: "flownote.save", qos: .utility)

    let id: UUID
    private(set) var url: URL
    private(set) var toc: NoteTOC

    private var cache: [UUID: [PageStroke]] = [:]
    /// In-memory revision of each page's ink (bumped on every change).
    private var revisions: [UUID: Int] = [:]
    /// Pages changed since they were last saved.
    private var dirty: Set<UUID> = []
    private var tocDirty = false
    private var saveTimer: Timer?
    private var saveInFlight = false
    private var saveAgain = false
    private(set) var lastSaveError: Error?
    /// Set when the note was deleted: nothing is written any more.
    var isDeleted = false

    private struct Change {
        var pages: [UUID: (before: [PageStroke], after: [PageStroke])]
    }
    private var undoStack: [Change] = []
    private var redoStack: [Change] = []
    private let observers = NSHashTable<AnyObject>.weakObjects()
    private var pdfs: [UUID: CGPDFDocument] = [:]

    init(url: URL) throws {
        self.url = url
        toc = try NoteFileStore.readTOC(at: url)
        id = toc.id
        for page in toc.pages {
            revisions[page.id] = Self.revision(of: page.ink) ?? 0
        }
        // Leftovers of an interrupted save.
        let snapshot = toc
        Self.saveQueue.async { NoteFileStore.removeUnreferencedFiles(in: url, toc: snapshot) }
    }

    private static func revision(of file: String?) -> Int? {
        guard let file, let dash = file.lastIndex(of: "-"), let dot = file.lastIndex(of: ".") else { return nil }
        return Int(file[file.index(after: dash)..<dot])
    }

    var title: String { toc.title }
    var pageCount: Int { toc.pages.count }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasUnsavedChanges: Bool { !dirty.isEmpty || tocDirty || saveInFlight }

    // MARK: - Observers

    func addObserver(_ observer: NoteObserver) { observers.add(observer) }
    func removeObserver(_ observer: NoteObserver) { observers.remove(observer) }

    private func notify(_ pages: Set<Int>, except origin: AnyObject?) {
        for case let observer as NoteObserver in observers.allObjects where observer !== origin {
            observer.note(self, didChangePages: pages)
        }
    }

    private func historyChanged() {
        for case let observer as NoteObserver in observers.allObjects {
            observer.noteHistoryDidChange(self)
        }
    }

    // MARK: - Pages

    /// The PDF behind an attachment (opened once and kept).
    func pdf(_ attachment: UUID) -> CGPDFDocument? {
        if let pdf = pdfs[attachment] { return pdf }
        guard let entry = toc.attachments.first(where: { $0.id == attachment }),
              let pdf = CGPDFDocument(url.appendingPathComponent(entry.file) as CFURL) else { return nil }
        pdfs[attachment] = pdf
        return pdf
    }

    /// The page's PDF background, if it has one.
    func pdfPage(_ index: Int) -> CGPDFPage? {
        let background = toc.pages[index].background
        guard background.kind == .pdf, let attachment = background.attachment, let number = background.page else { return nil }
        return pdf(attachment)?.page(at: number + 1)
    }

    /// The ink of page `index` (read from disk the first time).
    func ink(_ index: Int) -> [PageStroke] {
        let page = toc.pages[index]
        if let cached = cache[page.id] { return cached }
        var strokes: [PageStroke] = []
        if let file = page.ink {
            do {
                strokes = try NoteFileStore.readInk(at: url, file: file)
            } catch {
                NSLog("FlowNote: could not read %@: %@", file, String(describing: error))
            }
        }
        cache[page.id] = strokes
        return strokes
    }

    /// Drops cached ink of pages nobody shows (unsaved pages are kept until saved).
    func releaseInk(keeping pages: Set<Int>) {
        let keep = Set(pages.compactMap { $0 < toc.pages.count ? toc.pages[$0].id : nil }).union(dirty)
        cache = cache.filter { keep.contains($0.key) }
    }

    var cachedPageCount: Int { cache.count }

    /// Replaces the ink of some pages (one undo step). `origin` (the view that made the change)
    /// is not notified.
    func apply(_ changes: [Int: [PageStroke]], origin: AnyObject?) {
        var change = Change(pages: [:])
        var changed = Set<Int>()
        for (index, strokes) in changes where index >= 0 && index < toc.pages.count {
            let before = ink(index)
            guard before != strokes else { continue }
            change.pages[toc.pages[index].id] = (before, strokes)
            setInk(strokes, page: index)
            changed.insert(index)
        }
        guard !changed.isEmpty else { return }
        undoStack.append(change)
        if undoStack.count > Self.maxUndo { undoStack.removeFirst() }
        redoStack.removeAll()
        notify(changed, except: origin)
        historyChanged()
    }

    func undo() {
        guard let change = undoStack.popLast() else { return }
        redoStack.append(change)
        notify(restore(change, after: false), except: nil)
        historyChanged()
    }

    func redo() {
        guard let change = redoStack.popLast() else { return }
        undoStack.append(change)
        notify(restore(change, after: true), except: nil)
        historyChanged()
    }

    private func restore(_ change: Change, after: Bool) -> Set<Int> {
        var changed = Set<Int>()
        for (id, value) in change.pages {
            guard let index = toc.pages.firstIndex(where: { $0.id == id }) else { continue }
            setInk(after ? value.after : value.before, page: index)
            changed.insert(index)
        }
        return changed
    }

    private func setInk(_ strokes: [PageStroke], page index: Int) {
        let id = toc.pages[index].id
        cache[id] = strokes
        revisions[id, default: 0] += 1
        dirty.insert(id)
        toc.modified = Date()
        tocDirty = true
        scheduleSave()
    }

    // MARK: - Title

    func setTitle(_ title: String) {
        toc.title = title
        toc.modified = Date()
        tocDirty = true
        scheduleSave()
    }

    /// The package moved (renamed); later saves go to the new place.
    func moved(to newURL: URL) {
        url = newURL
        pdfs.removeAll()
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            self?.save()
        }
    }

    /// What to write now: the table of contents with new file names for changed pages.
    private func makeSnapshot() -> (NoteFileStore.Snapshot, [UUID: Int]) {
        var toc = self.toc
        var pages: [(file: String, strokes: [PageStroke])] = []
        var written: [UUID: Int] = [:]
        for (index, page) in toc.pages.enumerated() where dirty.contains(page.id) {
            let revision = revisions[page.id] ?? 0
            let strokes = cache[page.id] ?? []
            if strokes.isEmpty {
                toc.pages[index].ink = nil  // empty pages have no file
            } else {
                let file = NoteFormat.pageInkFile(page: page.id, revision: revision)
                toc.pages[index].ink = file
                pages.append((file, strokes))
            }
            written[page.id] = revision
        }
        var thumbnail: Data?
        if let first = toc.pages.first, dirty.contains(first.id) || !FileManager.default.fileExists(
            atPath: url.appendingPathComponent(NoteFormat.thumbnailFile).path) {
            thumbnail = NoteThumbnail.render(page: first, background: pdfPage(0), ink: ink(0), unitWidth: toc.unitWidth)
        }
        return (NoteFileStore.Snapshot(toc: toc, pages: pages, thumbnail: thumbnail), written)
    }

    private func finishSave(_ snapshot: NoteFileStore.Snapshot, written: [UUID: Int], error: Error?) {
        lastSaveError = error
        guard error == nil else { return }  // stays dirty: the next save writes it again
        for (id, revision) in written where revisions[id] == revision {
            dirty.remove(id)
            if let index = toc.pages.firstIndex(where: { $0.id == id }) {
                toc.pages[index].ink = snapshot.toc.pages.first(where: { $0.id == id })?.ink
            }
        }
        if dirty.isEmpty { tocDirty = false }
    }

    /// Saves in the background now (if anything changed).
    func save() {
        saveTimer?.invalidate()
        guard !isDeleted, !dirty.isEmpty || tocDirty else { return }
        guard !saveInFlight else {
            saveAgain = true
            return
        }
        let (snapshot, written) = makeSnapshot()
        let target = url
        saveInFlight = true
        // Finish writing even if the app goes to the background right now.
        let task = UIApplication.shared.beginBackgroundTask(withName: "FlowNote save")
        Self.saveQueue.async { [weak self] in
            defer { DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) } }
            // Deleted meanwhile: do not bring the package back.
            guard FileManager.default.fileExists(atPath: target.appendingPathComponent(NoteFormat.tocFile).path) else {
                DispatchQueue.main.async { self?.saveInFlight = false }
                return
            }
            let result = Result { try NoteFileStore.write(snapshot, to: target) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.saveInFlight = false
                if case .failure(let error) = result { NSLog("FlowNote: save failed: %@", String(describing: error)) }
                self.finishSave(snapshot, written: written, error: result.error)
                if self.saveAgain {
                    self.saveAgain = false
                    self.save()
                }
            }
        }
    }

    /// Saves on the calling (main) thread and waits; for tests and before a note is closed.
    func saveNow() throws {
        saveTimer?.invalidate()
        Self.saveQueue.sync {}  // let a background save finish first
        guard !isDeleted, !dirty.isEmpty || tocDirty else { return }
        let (snapshot, written) = makeSnapshot()
        do {
            try NoteFileStore.write(snapshot, to: url)
            finishSave(snapshot, written: written, error: nil)
        } catch {
            finishSave(snapshot, written: written, error: error)
            throw error
        }
    }
}

private extension Result {
    var error: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

/// The cover image: the first page with its background and ink.
enum NoteThumbnail {
    static let width: CGFloat = 240

    static func render(page: NotePage, background: CGPDFPage?, ink: [PageStroke], unitWidth: Double) -> Data? {
        guard page.width > 0, page.height > 0 else { return nil }
        let scale = width / CGFloat(page.width)
        let size = CGSize(width: width, height: (CGFloat(page.height) * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            if let background {
                cg.saveGState()
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: scale, y: -scale)
                let target = CGRect(x: 0, y: 0, width: page.width, height: page.height)
                cg.concatenate(background.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
                cg.drawPDFPage(background)
                cg.restoreGState()
            }
            let unit = CGFloat(unitWidth) / 1000 * scale  // thumbnail points per ink unit
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for stroke in ink where stroke.p.count >= 2 {
                let color = stroke.c.count == 3 ? stroke.c : [0, 0, 0]
                cg.setStrokeColor(red: CGFloat(color[0]), green: CGFloat(color[1]), blue: CGFloat(color[2]), alpha: 1)
                cg.setLineWidth(max(CGFloat(stroke.w) * unit, 0.5))
                cg.move(to: CGPoint(x: CGFloat(stroke.p[0]) * unit, y: CGFloat(stroke.p[1]) * unit))
                var i = 2
                while i + 1 < stroke.p.count {
                    cg.addLine(to: CGPoint(x: CGFloat(stroke.p[i]) * unit, y: CGFloat(stroke.p[i + 1]) * unit))
                    i += 2
                }
                if stroke.p.count == 2 {
                    cg.addLine(to: CGPoint(x: CGFloat(stroke.p[0]) * unit + 0.01, y: CGFloat(stroke.p[1]) * unit))
                }
                cg.strokePath()
            }
        }
        return image.pngData()
    }
}
