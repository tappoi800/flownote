import CoreGraphics
import CryptoKit
import Foundation
import UIKit

/// Something showing a note (an editor in a tab or window).
protocol NoteObserver: AnyObject {
    /// Ink of these pages changed (by another view, or by undo / redo).
    func note(_ note: NoteDocument, didChangePages pages: Set<Int>)
    /// Undo / redo availability changed.
    func noteHistoryDidChange(_ note: NoteDocument)
    /// Pages are about to be inserted, moved or removed: hand over unfinished changes now.
    func noteWillChangeStructure(_ note: NoteDocument)
    /// Pages were inserted, moved or removed (lay the pages out again).
    func noteDidChangeStructure(_ note: NoteDocument)
    /// Changes from another device may go in now (false while the Pencil is writing, erasing or
    /// holding a selection, and shortly after: they wait until the hand has stopped).
    func noteCanTakeChangesNow(_ note: NoteDocument) -> Bool
}

extension NoteObserver {
    func noteCanTakeChangesNow(_ note: NoteDocument) -> Bool { true }
}

extension Notification.Name {
    /// Posted before notes are saved right away (background, switching notes): editors hand
    /// their unfinished changes to their notes.
    static let flowNoteFlushEdits = Notification.Name("FlowNoteFlushEdits")
    /// An open note (`object`) was deleted from outside, after `onDeletedOutside`.
    static let flowNoteDeletedOutside = Notification.Name("FlowNoteDeletedOutside")
    /// How pages are laid out changed (equal widths, the gap between pages): editors lay out again.
    static let flowNotePageLayoutChanged = Notification.Name("FlowNotePageLayoutChanged")
}

/// One open note, shared by every tab and window that shows it (`NoteLibrary` hands out a
/// single instance per note). Holds the table of contents, the ink of the pages that are in use
/// (others are read from disk when needed and dropped again), the undo history and autosave.
///
/// - Ink changes come in per page (`apply`); each call is one undo step for the whole note.
///   Undo / redo is shared by all views of the note: whichever view it is pressed in, the last
///   change to the note is undone (as with one document open in two windows on a Mac).
///   Page operations (insert, move, duplicate, delete) are not undoable yet; ink undo steps
///   follow their pages (they refer to page ids, not positions).
/// - Autosave: shortly after the last change (`saveDelay`), off the main thread; only the
///   changed pages are written. `save()` saves right away (background, switching notes). See
///   `NoteFormat` for why an interrupted save cannot corrupt the note.
/// - Follows the package when it is renamed or moved in the Files app (`NSFilePresenter`).
final class NoteDocument: NSObject {
    static let saveDelay: TimeInterval = 0.8
    static let maxUndo = 200
    /// Serial: saves of all notes run one after another, in order.
    static let saveQueue = DispatchQueue(label: "flownote.save", qos: .utility)

    let id: UUID
    private(set) var url: URL
    /// The note's pictures (text boxes and pictures on its pages, `PageElement`).
    let images: NoteImages
    private(set) var toc: NoteTOC

    private var cache: [UUID: [PageStroke]] = [:]
    /// In-memory revision of each page's ink (bumped on every change).
    private var revisions: [UUID: Int] = [:]
    /// Pages changed since they were last saved.
    private var dirty: Set<UUID> = []
    private var tocDirty = false { didSet { if tocDirty { tocChanges += 1 } } }
    /// Counts the changes to the table of contents: one made while a save runs is not in it.
    private var tocChanges = 0
    private var saveTimer: Timer?
    /// The save being written in the background, until this note has taken in how it ended.
    private var running: SaveRun?
    private var saveInFlight: Bool { running != nil }
    /// How many saves of this note got through (what was read from storage before one is old).
    private var savesDone = 0
    /// The versions of the table of contents this device wrote since the note was opened
    /// (`NoteFileStore.write`), newest last.
    private var ownVersions: [String] = []
    private var saveAgain = false
    private(set) var lastSaveError: Error?
    /// Set when the note was deleted: nothing is written any more.
    var isDeleted = false
    /// Called when the package was deleted from outside (Files app).
    var onDeletedOutside: (() -> Void)?

    private struct Change {
        var pages: [UUID: (before: [PageStroke], after: [PageStroke])] = [:]
        /// A page operation: the page list before and after, and the ink of pages that one of
        /// the two lists does not have (so undo / redo can bring them back).
        var structure: Structure?
    }
    private struct Structure {
        var before: [NotePage]
        var after: [NotePage]
        var ink: [UUID: [PageStroke]]
        /// The trash before and after (putting pages in it and taking them out are undone too).
        var trashBefore: [TrashedPage] = []
        var trashAfter: [TrashedPage] = []
    }
    private var undoStack: [Change] = []
    private var redoStack: [Change] = []
    private let observers = NSHashTable<AnyObject>.weakObjects()
    private var pdfs: [UUID: CGPDFDocument] = [:]
    /// Attachments added since the last save (written by the next save, kept here until then).
    private var pendingAttachments: [UUID: Data] = [:]
    /// Which first page (and ink revision) the saved cover shows.
    private var thumbnailKey = ""
    /// The cover file is known to be on disk (no need to look on the main thread at each save).
    private var thumbnailOnDisk = false

    /// Everything opening a note reads from storage, read off the main thread (`prepare`).
    struct Opening {
        let url: URL
        let toc: NoteTOC
        /// The file is an older format version (written back in the new form by the next save).
        let needsUpgrade: Bool
        /// The note's PDFs, opened (and their page lists read) in the background.
        let pdfs: [UUID: CGPDFDocument]
        var policy: StoragePolicy = .local
        /// The version this device last saw on storage before (kept on the device): what both
        /// sides started from when two devices changed the note apart. nil: not known.
        var syncBase: NoteTOC?
        /// Changes this device made that never reached the note's folder (the app closed or
        /// crashed while saves kept stopping): put back in when the note opens.
        var unsaved: UnsavedChanges?
    }

    /// Reads what opening the note needs. Off the main thread only (it reads files and may wait
    /// for file coordination); runs on `saveQueue`, so it comes after any save in progress.
    static func prepare(_ url: URL, policy: StoragePolicy = .local) throws -> Opening {
        dispatchPrecondition(condition: .notOnQueue(.main))
        // A note imported from Goodnotes before: its text boxes and images become editable, once
        // (only notes on this iPad; see `GoodnotesUpgrade`).
        if !policy.shared, !policy.readOnly { GoodnotesUpgrade.runIfNeeded(url, device: policy.device) }
        // Coordinated: a note (or part of it) only in the cloud is brought in first; this waits
        // here, in the background, never on the main thread.
        let toc = try OpenTimings.measure("1 open: coordinated table-of-contents read") {
            try NoteFileStore.readTOCForOpening(at: url)
        }
        // PDFs this table of contents uses again come back from `unused/` before anything reads them.
        _ = NoteFileStore.restoreReferenced(in: url, toc: toc, policy: policy)
        var needsUpgrade = false
        if let data = try? NoteFileStore.read(url.appendingPathComponent(NoteFormat.tocFile), policy: policy),
           let header = try? JSONDecoder().decode(VersionHeader.self, from: data) {
            needsUpgrade = header.formatVersion < NoteFormat.plainVersion
        }
        let pdfs = openPDFs(toc.attachments, in: url)
        let syncBase = policy.shared ? SyncBase.read(toc.id) : nil
        let unsaved = policy.shared && !policy.readOnly ? UnsavedChanges.read(toc.id, device: policy.device) : nil
        return Opening(url: url, toc: toc, needsUpgrade: needsUpgrade, pdfs: pdfs, policy: policy, syncBase: syncBase,
                       unsaved: unsaved)
    }

    /// Tests only (reads files on the calling thread).
    convenience init(url: URL) throws {
        try self.init(url: url, toc: NoteFileStore.readTOC(at: url))
    }

    /// Tests only (reads files on the calling thread).
    convenience init(url: URL, toc: NoteTOC) throws {
        _ = NoteFileStore.restoreReferenced(in: url, toc: toc)
        var needsUpgrade = false
        if let data = try? Data(contentsOf: url.appendingPathComponent(NoteFormat.tocFile)),
           let header = try? JSONDecoder().decode(VersionHeader.self, from: data) {
            needsUpgrade = header.formatVersion < NoteFormat.plainVersion
        }
        self.init(opening: Opening(url: url, toc: toc, needsUpgrade: needsUpgrade, pdfs: Self.openPDFs(toc.attachments, in: url)))
    }

    /// Sets the note up from what `prepare` read. Reads no files.
    init(opening: Opening) {
        url = opening.url
        images = NoteImages(package: opening.url)
        toc = opening.toc
        id = opening.toc.id
        pdfs = opening.pdfs
        policy = opening.policy
        savedTOC = opening.toc
        // Unknown: an empty one, so that every page the two versions have differently is kept
        // twice rather than one version lost.
        syncBase = opening.syncBase ?? NoteTOC(id: opening.toc.id, title: opening.toc.title, created: opening.toc.created,
                                                modified: opening.toc.created, unitWidth: opening.toc.unitWidth, pages: [], attachments: [])
        super.init()
        let toc = opening.toc, url = opening.url, policy = opening.policy
        for page in toc.pages {
            revisions[page.id] = Self.revision(of: page)
        }
        // A version 1 note was read as version 2: write it back in the new form.
        if opening.needsUpgrade, !policy.readOnly { tocDirty = true }
        for entry in toc.trash {
            revisions[entry.page.id] = Self.revision(of: entry.page)
        }
        // Pages in the trash longer than 30 days go for good.
        purgeExpiredTrash()
        // Attachments and templates no page uses (kept for undo before the note was closed) go.
        pruneUnused()
        // Notes from version 1 have no hash on their attachments: computed in the background.
        let missing = toc.attachments.filter { $0.sha256 == nil }
        if !missing.isEmpty, !policy.readOnly {
            let base = url
            Self.saveQueue.async { [weak self] in
                var hashes: [UUID: String] = [:]
                for entry in missing {
                    if let data = try? NoteFileStore.read(base.appendingPathComponent(entry.file), policy: policy) {
                        hashes[entry.id] = Self.sha256(data)
                    }
                }
                DispatchQueue.main.async {
                    guard let self, !hashes.isEmpty else { return }
                    for index in self.toc.attachments.indices {
                        if let hash = hashes[self.toc.attachments[index].id] { self.toc.attachments[index].sha256 = hash }
                    }
                    self.tocDirty = true
                    self.scheduleSave()
                }
            }
        }
        // Leftovers of an interrupted save; PDFs set aside more than 7 days ago go for good.
        let snapshot = toc
        let hasUnsaved = opening.unsaved != nil
        if !policy.readOnly {
            Self.saveQueue.async {
                // Pictures: not while changes kept from an unfinished save come back in (they may
                // use pictures written then); the next save looks again.
                NoteFileStore.removeUnreferencedFiles(in: url, toc: snapshot, policy: policy, images: !hasUnsaved)
                NoteFileStore.purgeUnused(in: url, olderThan: 7 * 86_400, policy: policy)
            }
        }
        // Shared folder: what is on storage now (and versions iCloud kept apart) is looked at once
        // right away, then whenever another device changes it.
        // Changes kept on this device from a save that never got through: back in, saved again.
        if let unsaved = opening.unsaved { recover(unsaved) }
        if policy.shared { DispatchQueue.main.async { [weak self] in self?.storageChanged(.opened) } }
        // Registering with the file coordination service waits on it: done off the main thread so
        // opening a note does not.
        Self.presenterQueue.async {
            OpenTimings.measure("3 open: file presenter registration (background)") { NSFileCoordinator.addFilePresenter(self) }
        }
    }

    deinit {
        // The registration block held this object until it ran, so it has run by now.
        if presenting { Self.presenterQueue.sync { NSFileCoordinator.removeFilePresenter(self) } }
    }

    private static let presenterQueue = DispatchQueue(label: "flownote.presenters", qos: .utility)
    private var presenting = true

    /// The note is closed: stop following the file.
    func stopPresenting() {
        guard presenting else { return }
        presenting = false
        saveTimer?.invalidate()
        Self.presenterQueue.async { NSFileCoordinator.removeFilePresenter(self) }
    }

    private struct VersionHeader: Decodable { var formatVersion: Int }

    private static func revision(of file: String?) -> Int? {
        file.flatMap(NoteFormat.parsePageFile)?.revision
    }

    /// The highest number any ink file of this page had (a page emptied since has no file now;
    /// its next one must not get the name of an earlier one).
    private static func revision(of page: NotePage) -> Int {
        ([page.inkMark] + (page.history ?? [])).compactMap { revision(of: $0) }.max() ?? 0
    }

    /// How this note's folder may be read and changed (shared with other devices, viewing only).
    let policy: StoragePolicy
    /// The table of contents as last read from or written to storage.
    private(set) var savedTOC: NoteTOC
    /// What this device and the others last had in common (see `Opening.syncBase`).
    private var syncBase: NoteTOC {
        didSet {
            guard policy.shared, syncBase != oldValue else { return }
            let base = syncBase
            Self.saveQueue.async { SyncBase.write(base) }
        }
    }

    var title: String { toc.title }
    var pageCount: Int { toc.pages.count }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasUnsavedChanges: Bool { !dirty.isEmpty || tocDirty || saveInFlight }
    /// The pages whose strokes are not in their files yet.
    var unsavedPages: Set<UUID> { dirty }
    /// A save is being written.
    var isSaving: Bool { saveInFlight }
    /// A save is being written, and something was changed since that needs another one.
    var needsAnotherSave: Bool { saveInFlight && saveAgain }

    // MARK: - Observers

    func addObserver(_ observer: NoteObserver) { observers.add(observer) }
    func removeObserver(_ observer: NoteObserver) { observers.remove(observer) }

    private var allObservers: [NoteObserver] { observers.allObjects.compactMap { $0 as? NoteObserver } }

    private func notify(_ pages: Set<Int>, except origin: AnyObject?) {
        for observer in allObservers where observer !== origin {
            observer.note(self, didChangePages: pages)
        }
    }

    private func historyChanged() {
        for observer in allObservers { observer.noteHistoryDidChange(self) }
    }

    // MARK: - Backgrounds

    /// The PDF behind an attachment (opened once and kept).
    func pdf(_ attachment: UUID) -> CGPDFDocument? {
        if let pdf = pdfs[attachment] { return pdf }
        // Never read from storage here (main thread): the note's PDFs were opened in the
        // background when it was opened; a new one is still in memory until it is saved.
        guard let data = pendingAttachments[attachment], let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider) else { return nil }
        pdfs[attachment] = document
        return document
    }

    /// The page's PDF (an imported page, or a PDF template), if it has one.
    func pdfPage(_ index: Int) -> CGPDFPage? { pdfPage(of: toc.pages[index]) }

    /// The same for any page of the note (also one in the trash).
    func pdfPage(of page: NotePage) -> CGPDFPage? {
        let background = page.background
        switch background.kind {
        case .pdf:
            guard let attachment = background.attachment, let number = background.page else { return nil }
            return pdf(attachment)?.page(at: number + 1)
        case .template, .pdfTemplate:
            guard let template = toc.template(background.template), let attachment = template.attachment else { return nil }
            return pdf(attachment)?.page(at: (template.page ?? 0) + 1)
        }
    }

    /// The page's overlay (pictures pasted over the background, see `NotePage.overlay`), if any.
    func overlayPage(_ index: Int) -> CGPDFPage? { overlayPage(of: toc.pages[index]) }

    func overlayPage(of page: NotePage) -> CGPDFPage? {
        guard let overlay = page.overlay else { return nil }
        return pdf(overlay.attachment)?.page(at: overlay.page + 1)
    }

    /// Where the page's PDF comes from, for reading its text and links on another thread.
    func pdfTextSource(_ index: Int) -> (url: URL, data: Data?, page: Int)? {
        toc.pages.indices.contains(index) ? pdfSource(index) : nil
    }

    /// Where the page's PDF comes from (for drawing it on another thread).
    private func pdfSource(_ index: Int) -> (url: URL, data: Data?, page: Int)? {
        let background = toc.pages[index].background
        var attachment: UUID?
        var number = 0
        if background.kind == .pdf {
            attachment = background.attachment
            number = background.page ?? 0
        } else if let template = toc.template(background.template), template.attachment != nil {
            attachment = template.attachment
            number = template.page ?? 0
        }
        guard let attachment, let entry = toc.attachments.first(where: { $0.id == attachment }) else { return nil }
        return (url.appendingPathComponent(entry.file), pendingAttachments[attachment], number)
    }

    /// Drawn paper of the page (template pages), if any.
    func paper(_ index: Int) -> PaperStyle? { paper(of: toc.pages[index]) }

    func paper(of page: NotePage) -> PaperStyle? {
        guard page.background.kind == .template else { return nil }
        return toc.template(page.background.template)?.paper
    }

    /// True when the page's PDF is a template (scaled to fit) rather than an imported page.
    func fitsPDF(_ index: Int) -> Bool {
        toc.pages[index].background.kind == .template
    }

    // MARK: - Ink

    /// The page's ink if it is in memory (or the page has none); nil when it must be read first.
    func cachedInk(_ index: Int) -> [PageStroke]? {
        let page = toc.pages[index]
        if let cached = cache[page.id] { return cached }
        return page.ink == nil ? [] : nil
    }

    private static let inkLoadQueue = DispatchQueue(label: "flownote.ink-load", qos: .userInitiated)

    /// Tests: waits until every background ink read has finished.
    static func waitForInkLoads() { inkLoadQueue.sync {} }

    /// Tests: true while some page is being read.
    var isLoadingInk: Bool { !loading.isEmpty }
    /// Pages being read in the background, with everyone waiting for each.
    private var loading: [UUID: [() -> Void]] = [:]
    /// Pages whose file could not be read yet (shared folder), and when to try again.
    private var retryAfter: [UUID: CFTimeInterval] = [:]

    /// Reads and decodes the page's ink on a background queue; `done` runs on the main queue
    /// once it is in memory (right away when it already is).
    func loadInk(_ index: Int, done: @escaping () -> Void) {
        let page = toc.pages[index]
        guard cache[page.id] == nil, let file = page.ink else {
            if cache[page.id] == nil { cache[page.id] = [] }
            return done()
        }
        if let retry = retryAfter[page.id], CACurrentMediaTime() < retry {
            // Could not be read a moment ago: asked again once the wait is over.
            DispatchQueue.main.asyncAfter(deadline: .now() + (retry - CACurrentMediaTime())) { [weak self] in
                self?.retryAfter[page.id] = nil
                guard let self, let index = self.toc.pages.firstIndex(where: { $0.id == page.id }) else { return done() }
                self.loadInk(index, done: done)
            }
            return
        }
        if loading[page.id] != nil {
            loading[page.id]?.append(done)  // already being read: told when it is in
            return
        }
        loading[page.id] = [done]
        let base = url, policy = self.policy
        FrameLog.shared.mark("線の読み込み開始 p\(index + 1)（裏）")
        let log = LaunchLog.begin("線の読み込み（1ページ）")
        Self.inkLoadQueue.async { [weak self] in
            // Shared folder: a coordinated read, which waits here until a page file that is only
            // in the cloud has arrived. If it still cannot be read, the page is "not here yet"
            // (not cached, tried again later), never an empty page that a save would write over.
            let read = Result { try NoteFileStore.readInk(at: base, file: file, policy: policy) }
            LaunchLog.end(log)
            DispatchQueue.main.async {
                guard let self else { return }
                let waiting = self.loading.removeValue(forKey: page.id) ?? []
                let strokes: [PageStroke]?
                switch read {
                case .success(let ink): strokes = ink
                case .failure(let error):
                    NSLog("FlowNote: could not read %@: %@", file, String(describing: error))
                    strokes = policy.shared ? nil : []
                }
                if let strokes, self.cache[page.id] == nil, self.toc.pages.contains(where: { $0.id == page.id && $0.ink == file }) {
                    self.cache[page.id] = strokes
                }
                if strokes == nil {
                    // Asked again by whoever needs it, a little later (not in a tight loop).
                    self.retryAfter[page.id] = CACurrentMediaTime() + 2
                }
                FrameLog.shared.mark("線の読み込み完了（裏） \(strokes?.count ?? -1)本")
                waiting.forEach { $0() }
            }
        }
    }

    /// The ink of a page in the trash (for its picture), read in the background if it is not in
    /// memory; `done` runs on the main queue.
    func loadTrashedInk(_ id: UUID, done: @escaping ([PageStroke]) -> Void) {
        guard let entry = toc.trash.first(where: { $0.page.id == id }) else { return done([]) }
        if let cached = cache[id] { return done(cached) }
        guard let file = entry.page.ink else { return done([]) }
        let base = url, policy = self.policy
        Self.inkLoadQueue.async { [weak self] in
            let strokes = (try? NoteFileStore.readInk(at: base, file: file, policy: policy)) ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                if self.cache[id] == nil, self.toc.trash.contains(where: { $0.page.id == id && $0.page.ink == file }) {
                    self.cache[id] = strokes
                }
                done(strokes)
            }
        }
    }

    /// The ink of page `index` (read from disk the first time).
    func ink(_ index: Int) -> [PageStroke] {
        let page = toc.pages[index]
        if let cached = cache[page.id] { return cached }
        let start = CACurrentMediaTime()
        defer { OpenTimings.record("5 page ink read (last page read)", CACurrentMediaTime() - start) }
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

    /// What a PDF export needs, taken now (main thread) so the PDF can be made elsewhere: ink in
    /// memory is copied, the rest is named by its file.
    func exportSource(pages: [Int]?) -> NoteExport.Source {
        let indices = (pages ?? Array(0..<pageCount)).filter { $0 >= 0 && $0 < pageCount }
        return NoteExport.Source(
            package: url, unitWidth: toc.unitWidth,
            widest: CGFloat(toc.pages.map(\.width).max() ?? 595), first: CGFloat(toc.pages.first?.width ?? 595),
            pages: indices.map { index in
                let page = toc.pages[index]
                var export = NoteExport.Page(size: CGSize(width: page.width, height: page.height), paper: paper(index),
                                             pdf: pdfPage(index), fitPDF: fitsPDF(index), overlay: overlayPage(index),
                                             ink: cache[page.id], inkFile: cache[page.id] == nil ? page.ink : nil)
                // An imported PDF page: its links and bookmarks go into the export too.
                if page.background.kind == .pdf, let source = pdfSource(index) {
                    export.original = NoteExport.Original(file: source.url, data: source.data, page: source.page)
                }
                return export
            }, policy: policy)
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
        if let structure = change.structure {
            restoreStructure(structure, after: false)
        } else {
            notify(restore(change, after: false), except: nil)
        }
        historyChanged()
    }

    func redo() {
        guard let change = redoStack.popLast() else { return }
        undoStack.append(change)
        if let structure = change.structure {
            restoreStructure(structure, after: true)
        } else {
            notify(restore(change, after: true), except: nil)
        }
        historyChanged()
    }

    /// Puts the page list back as it was before (or after) a page operation.
    private func restoreStructure(_ structure: Structure, after: Bool) {
        let target = after ? structure.after : structure.before
        let targetTrash = after ? structure.trashAfter : structure.trashBefore
        // Pages in the list or in the trash now, wherever they are.
        let current = Dictionary(toc.allPages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let targetIDs = Set(target.map(\.id) + targetTrash.map(\.page.id))
        changeStructure(record: false) {
            // Pages that stayed keep their current entry (its ink file may be newer).
            toc.pages = target.map { current[$0.id] ?? $0 }
            toc.trash = targetTrash.map { entry in
                var entry = entry
                if let page = current[entry.page.id] { entry.page = page }
                return entry
            }
            for page in target + targetTrash.map(\.page) where current[page.id] == nil {
                cache[page.id] = structure.ink[page.id] ?? []
                revisions[page.id, default: 0] += 1
                dirty.insert(page.id)  // written again: its old file may be gone
            }
            for id in current.keys where !targetIDs.contains(id) {
                cache[id] = nil
                dirty.remove(id)
            }
        }
    }

    private func restore(_ change: Change, after: Bool) -> Set<Int> {
        var changed = Set<Int>()
        for (id, value) in change.pages {
            guard let index = toc.pages.firstIndex(where: { $0.id == id }) else { continue }  // page deleted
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
        touch()
        // Its handwriting is read again later (only marked now).
        if !policy.readOnly {
            HandwritingReader.shared.mark(note: self.id, pages: [id], written: true)
            AIMemoAuto.shared.mark(note: self.id, pages: [id])
        }
        AIMemoGate.wrote()
    }

    private func touch() {
        toc.modified = Date()
        tocDirty = true
        scheduleSave()
    }

    // MARK: - Pages

    /// Runs a change to the page list: views hand over unfinished work first and lay out again
    /// after. Recorded as one undo step (the ink of `removing` pages is kept for undo).
    private func changeStructure(removing: [UUID] = [], record: Bool = true, _ body: () -> Void) {
        for observer in allObservers { observer.noteWillChangeStructure(self) }
        let before = toc.pages, trashBefore = toc.trash
        var kept: [UUID: [PageStroke]] = [:]
        for id in removing {
            if let index = toc.pages.firstIndex(where: { $0.id == id }) { kept[id] = ink(index) }
        }
        body()
        if record {
            for id in Set(toc.pages.map(\.id)).subtracting(before.map(\.id)) { kept[id] = cache[id] ?? [] }
            undoStack.append(Change(structure: Structure(before: before, after: toc.pages, ink: kept,
                                                         trashBefore: trashBefore, trashAfter: toc.trash)))
            if undoStack.count > Self.maxUndo { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        touch()
        for observer in allObservers { observer.noteDidChangeStructure(self) }
        historyChanged()
    }

    /// Inserts new pages at `index` (their ink, if any, is given with them).
    func insertPages(_ pages: [NotePage], ink: [UUID: [PageStroke]] = [:], at index: Int) {
        let at = min(max(index, 0), toc.pages.count)
        changeStructure {
            toc.pages.insert(contentsOf: pages.map { page -> NotePage in
                var page = page
                page.ink = nil
                return page
            }, at: at)
            for page in pages {
                cache[page.id] = ink[page.id] ?? []
                revisions[page.id] = 1
                if !(ink[page.id] ?? []).isEmpty { dirty.insert(page.id) }
            }
        }
        if !policy.readOnly { AIMemoAuto.shared.mark(note: id, pages: pages.map(\.id)) }
    }

    /// A new page with the template `template` and the given size.
    func insertPage(template: NoteTemplate, size: CGSize, at index: Int) {
        let id = adopt(template)
        insertPages([NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                              background: .template(id), ink: nil)], at: index)
    }

    func movePage(from: Int, to: Int) {
        guard toc.pages.indices.contains(from), toc.pages.indices.contains(to), from != to else { return }
        changeStructure {
            let page = toc.pages.remove(at: from)
            toc.pages.insert(page, at: to)
        }
    }

    /// A copy of the page (background and ink) right after it.
    func duplicatePage(_ index: Int) {
        guard toc.pages.indices.contains(index) else { return }
        var copy = toc.pages[index]
        copy.id = UUID()
        let strokes = ink(index)
        insertPages([copy], ink: [copy.id: strokes], at: index + 1)
    }

    func deletePage(_ index: Int) {
        guard toc.pages.indices.contains(index), toc.pages.count > 1 else { return }
        changeStructure(removing: [toc.pages[index].id]) {
            let page = toc.pages.remove(at: index)
            cache[page.id] = nil
            dirty.remove(page.id)
        }
    }

    // MARK: - Trash

    /// Pages in the trash go for good this long after they went there (as notes do).
    static let trashDays: Double = 30

    var trash: [TrashedPage] { toc.trash }

    /// Puts pages in the trash (one undo step). At least one page always stays: false (nothing
    /// done) when `indices` are all the pages. Their ink stays in memory and is saved as usual
    /// if it was changed and not saved yet, so nothing written is lost.
    @discardableResult
    func trashPages(_ indices: [Int], now: Date = Date()) -> Bool {
        let chosen = Set(indices.filter { toc.pages.indices.contains($0) })
        guard !chosen.isEmpty, chosen.count < toc.pages.count else { return false }
        changeStructure(removing: chosen.map { toc.pages[$0].id }) {
            var entries: [TrashedPage] = []
            for index in chosen.sorted() {
                entries.append(TrashedPage(page: toc.pages[index], trashed: now, after: index > 0 ? toc.pages[index - 1].id : nil))
            }
            toc.pages = toc.pages.enumerated().filter { !chosen.contains($0.offset) }.map(\.element)
            toc.trash.append(contentsOf: entries)
        }
        return true
    }

    /// Where a page from the trash goes back: right after the page it followed (or, if that one
    /// is in the trash too, after the one that one followed, and so on); first if it was the
    /// first; at the end if the page it followed is gone for good.
    private func restoreIndex(_ entry: TrashedPage) -> Int {
        var after = entry.after
        var seen = Set<UUID>()
        while let id = after, seen.insert(id).inserted {
            if let index = toc.pages.firstIndex(where: { $0.id == id }) { return index + 1 }
            guard let previous = toc.trash.first(where: { $0.page.id == id }) else { return toc.pages.count }
            after = previous.after
        }
        return after == nil ? 0 : toc.pages.count
    }

    /// Takes pages out of the trash, each back where it was (one undo step). Returns the
    /// indices they went to.
    @discardableResult
    func restoreTrashed(_ ids: [UUID]) -> [Int] {
        let wanted = Set(ids)
        let entries = toc.trash.filter { wanted.contains($0.page.id) }
        guard !entries.isEmpty else { return [] }
        changeStructure {
            // In the order they went in (a page goes back after the one it followed).
            for entry in entries {
                let at = restoreIndex(entry)
                toc.trash.removeAll { $0.page.id == entry.page.id }
                toc.pages.insert(entry.page, at: min(at, toc.pages.count))
                if revisions[entry.page.id] == nil { revisions[entry.page.id] = Self.revision(of: entry.page) }
            }
        }
        return entries.compactMap { entry in toc.pages.firstIndex { $0.id == entry.page.id } }
    }

    /// Deletes pages in the trash for good (all when `ids` is nil). Not undoable: their files go
    /// with the next save, and undo steps that would bring them back are dropped.
    func emptyTrash(_ ids: [UUID]? = nil) {
        let gone = Set(ids ?? toc.trash.map(\.page.id))
        guard toc.trash.contains(where: { gone.contains($0.page.id) }) else { return }
        for observer in allObservers { observer.noteWillChangeStructure(self) }
        toc.trash.removeAll { gone.contains($0.page.id) }
        for id in gone {
            cache[id] = nil
            dirty.remove(id)
        }
        // Undo steps that mention these pages would bring back what was just deleted for good.
        let mentions: (Change) -> Bool = { change in
            guard let s = change.structure else { return change.pages.keys.contains(where: gone.contains) }
            return (s.before + s.after + s.trashBefore.map(\.page) + s.trashAfter.map(\.page)).contains { gone.contains($0.id) }
        }
        undoStack.removeAll(where: mentions)
        redoStack.removeAll(where: mentions)
        touch()
        for observer in allObservers { observer.noteDidChangeStructure(self) }
        historyChanged()
    }

    // MARK: - Copy and paste

    /// What copying pages `indices` needs (`PageClipboard.copy`), taken now on the main thread:
    /// ink in memory is copied, the rest is named by its file; the templates and PDFs they use.
    func clipSource(_ indices: [Int]) -> PageClipboard.Source {
        let chosen = indices.filter { toc.pages.indices.contains($0) }.sorted()
        let pages = chosen.map { toc.pages[$0] }
        let templateIDs = Set(pages.compactMap { $0.background.kind == .template ? $0.background.template : nil })
        let templates = toc.templates.filter { templateIDs.contains($0.id) }
        let attachmentIDs = Set(pages.compactMap { $0.background.kind == .pdf ? $0.background.attachment : nil })
            .union(pages.compactMap { $0.overlay?.attachment })
            .union(templates.compactMap(\.attachment))
        return PageClipboard.Source(
            package: url, policy: policy, unitWidth: toc.unitWidth,
            pages: pages.map { page in
                PageClipboard.Source.Page(page: page, strokes: cache[page.id], inkFile: cache[page.id] == nil ? page.ink : nil)
            },
            templates: templates,
            attachments: toc.attachments.filter { attachmentIDs.contains($0.id) }.map { entry in
                PageClipboard.Source.Attachment(entry: entry, url: url.appendingPathComponent(entry.file), data: pendingAttachments[entry.id])
            },
            images: images)
    }

    /// The hashes of the PDFs the note has (a paste reads only the others).
    var attachmentHashes: Set<String> { Set(toc.attachments.compactMap(\.sha256)) }

    /// Puts copied pages in at `index` (one undo step): new page ids, the PDFs and templates they
    /// use added once (the same PDF the note has already is used as it is), the ink scaled to this
    /// note's unit. A page whose PDF is not there is left out. Returns how many went in.
    @discardableResult
    func paste(_ clip: PageClip, pdfs: [String: Data], at index: Int) -> Int {
        // The pictures the pages use (kept once: the same name if the note has it already).
        for (key, data) in pdfs where key.hasPrefix(NoteImages.directory + "/") {
            _ = images.add(data)
        }
        var attachmentMap: [UUID: UUID] = [:]
        for entry in clip.attachments {
            guard let hash = entry.sha256 else { continue }
            if let existing = toc.attachments.first(where: { $0.sha256 == hash }) {
                attachmentMap[entry.id] = existing.id
            } else if let data = pdfs[hash] {
                let id = UUID()
                toc.attachments.append(NoteAttachment(id: id, file: NoteFormat.attachmentFile(id), sha256: hash))
                pendingAttachments[id] = data
                attachmentMap[entry.id] = id
                SearchIndexer.shared.extractAtImport(sha256: hash, data: data)
            }
        }
        for template in clip.templates where !toc.templates.contains(where: { $0.id == template.id }) {
            var copy = template
            if let attachment = template.attachment {
                guard let mapped = attachmentMap[attachment] else { continue }
                copy.attachment = mapped
            }
            copy.pdfData = nil
            toc.templates.append(copy)
        }
        let scale = Float(clip.unitWidth / toc.unitWidth)
        var pages: [NotePage] = []
        var ink: [UUID: [PageStroke]] = [:]
        for item in clip.pages {
            var page = item.page
            page.id = UUID()
            page.ink = nil
            page.history = nil
            switch page.background.kind {
            case .pdf:
                guard let attachment = page.background.attachment, let mapped = attachmentMap[attachment] else { continue }
                page.background.attachment = mapped
            case .template, .pdfTemplate:
                guard toc.template(page.background.template) != nil else { continue }
            }
            if let overlay = page.overlay {
                if let mapped = attachmentMap[overlay.attachment] {
                    page.overlay?.attachment = mapped
                } else {
                    page.overlay = nil
                }
            }
            pages.append(page)
            ink[page.id] = scale == 1 ? item.strokes : item.strokes.map { stroke in
                var stroke = stroke
                stroke.p = stroke.p.map { $0 * scale }
                stroke.w *= scale
                stroke.ph = stroke.ph.map { $0 * scale }
                // Text boxes and pictures: lengths in ink units (text sizes are in points).
                stroke.e = stroke.e?.scaled(by: CGFloat(scale), textBy: 1)
                return stroke
            }
        }
        guard !pages.isEmpty else { return 0 }
        insertPages(pages, ink: ink, at: index)
        return pages.count
    }

    /// Pages that have been in the trash longer than `trashDays` go for good (on opening).
    func purgeExpiredTrash(now: Date = Date()) {
        guard !policy.readOnly else { return }
        let old = toc.trash.filter { now.timeIntervalSince($0.trashed) > Self.trashDays * 86_400 }.map(\.page.id)
        guard !old.isEmpty else { return }
        toc.trash.removeAll { old.contains($0.page.id) }
        tocDirty = true
        scheduleSave()
    }

    // MARK: - Templates and attachments

    /// The note's own definition of a template from the collection: reused when the note
    /// already has the same one, otherwise copied in (a PDF template is attached once).
    @discardableResult
    func adopt(_ template: NoteTemplate) -> UUID {
        if let existing = toc.templates.first(where: { $0.id == template.id }) { return existing.id }
        if let paper = template.paper,
           let same = toc.templates.first(where: { $0.paper == paper && $0.source == template.source }) {
            return same.id
        }
        var def = template
        def.id = UUID()
        if let data = template.pdfData {
            // Not looked for among the PDFs set aside (that would wait for the save queue): a
            // second copy at worst, and the set-aside one goes after 7 days.
            def.attachment = attach(pdf: data, lookInUnused: false)
            if let same = toc.templates.first(where: { $0.attachment == def.attachment && $0.page == def.page }) {
                return same.id
            }
        }
        def.pdfData = nil
        toc.templates.append(def)
        touch()
        return def.id
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Stores a PDF in the note once (the same PDF again gives the same attachment; one that was
    /// set aside as unused within the last 7 days is taken back). Tests only: it waits for the
    /// save queue (the app uses `insertPDF(_:pages:at:done:)`).
    func attach(pdf data: Data, lookInUnused: Bool = true) -> UUID {
        let hash = Self.sha256(data)
        if let existing = toc.attachments.first(where: { $0.sha256 == hash }) { return existing.id }
        let base = url
        if lookInUnused, let restored = Self.saveQueue.sync(execute: { NoteFileStore.restoreUnused(sha256: hash, in: base, policy: policy) }) {
            toc.attachments.append(restored)
            touch()
            return restored.id
        }
        let id = UUID()
        toc.attachments.append(NoteAttachment(id: id, file: NoteFormat.attachmentFile(id), sha256: hash))
        pendingAttachments[id] = data
        touch()
        SearchIndexer.shared.extractAtImport(sha256: hash, data: data)
        return id
    }

    /// Inserts pages of a PDF (all, or the given 0-based page numbers) at `index`, without the
    /// main thread waiting: the PDF is read and hashed, and looked for among the PDFs set aside
    /// as unused, in the background; the pages go in on the main thread, then `done` runs.
    func insertPDF(_ data: Data, pages numbers: [Int]? = nil, at index: Int, done: @escaping (Error?) -> Void) {
        let known = Dictionary(toc.attachments.compactMap { entry in entry.sha256.map { ($0, entry.id) } }, uniquingKeysWith: { a, _ in a })
        let base = url, policy = self.policy
        Self.saveQueue.async(qos: .userInitiated) {
            guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
                return DispatchQueue.main.async { done(NoteFileError.io("PDFを読めません")) }
            }
            let wanted = (numbers ?? Array(0..<pdf.numberOfPages)).filter { $0 >= 0 && $0 < pdf.numberOfPages }
            let sizes = wanted.compactMap { number in pdf.page(at: number + 1).map { (number, PageArt.pdfSize($0)) } }
            let hash = Self.sha256(data)
            let restored = known[hash] == nil ? NoteFileStore.restoreUnused(sha256: hash, in: base, policy: policy) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard !sizes.isEmpty else { return done(nil) }
                let attachment: UUID
                if let existing = self.toc.attachments.first(where: { $0.sha256 == hash }) {
                    attachment = existing.id
                } else if let restored, self.url == base {
                    self.toc.attachments.append(restored)
                    self.pdfs[restored.id] = pdf
                    self.touch()
                    attachment = restored.id
                } else {
                    attachment = UUID()
                    self.toc.attachments.append(NoteAttachment(id: attachment, file: NoteFormat.attachmentFile(attachment), sha256: hash))
                    self.pendingAttachments[attachment] = data
                    self.touch()
                    SearchIndexer.shared.extractAtImport(sha256: hash, data: data)
                }
                let pages = sizes.map { number, size in
                    NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                             background: .pdf(attachment, page: number), ink: nil)
                }
                self.insertPages(pages, at: index)
                done(nil)
            }
        }
    }

    /// Tests only: the same on the calling thread (it waits for the save queue).
    func insertPDF(_ data: Data, pages numbers: [Int]? = nil, at index: Int) throws {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
            throw NoteFileError.io("PDFを読めません")
        }
        let wanted = (numbers ?? Array(0..<pdf.numberOfPages)).filter { $0 >= 0 && $0 < pdf.numberOfPages }
        guard !wanted.isEmpty else { return }
        let attachment = attach(pdf: data)
        let pages = wanted.compactMap { number -> NotePage? in
            guard let ref = pdf.page(at: number + 1) else { return nil }
            let size = PageArt.pdfSize(ref)
            return NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                            background: .pdf(attachment, page: number), ink: nil)
        }
        insertPages(pages, at: index)
    }

    // MARK: - Title

    func setTitle(_ title: String) {
        guard toc.title != title else { return }
        toc.title = title
        touch()
    }

    /// The package moved (renamed); later saves go to the new place. The PDFs are opened again
    /// from there in the background (the ones open now are used until then).
    func moved(to newURL: URL) {
        url = newURL
        images.moved(to: newURL)
        let attachments = toc.attachments
        Self.saveQueue.async {
            let pdfs = Self.openPDFs(attachments, in: newURL)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.url == newURL else { return }
                self.pdfs.merge(pdfs) { _, new in new }
            }
        }
    }

    /// Opens the attachments' PDFs and reads their page lists. Off the main thread only.
    static func openPDFs(_ attachments: [NoteAttachment], in package: URL) -> [UUID: CGPDFDocument] {
        var pdfs: [UUID: CGPDFDocument] = [:]
        for entry in attachments {
            guard let pdf = CGPDFDocument(package.appendingPathComponent(entry.file) as CFURL) else { continue }
            for number in stride(from: 1, through: pdf.numberOfPages, by: 1) { _ = pdf.page(at: number) }
            pdfs[entry.id] = pdf
        }
        return pdfs
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTimer?.invalidate()
        guard !policy.readOnly else { return }
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            self?.save()
        }
    }

    /// What to write now: the table of contents with new file names for changed pages, new
    /// attachments, and attachments / templates no page uses any more left out.
    private func makeSnapshot() -> (NoteFileStore.Snapshot, [UUID: Int]) {
        var toc = self.toc
        var pages: [(file: String, strokes: [PageStroke])] = []
        var written: [UUID: Int] = [:]
        // A changed page gets a new file (pages in the trash too: what was written before it went
        // there is kept).
        func write(_ page: inout NotePage) {
            let old = page
            let revision = revisions[page.id] ?? 0
            let strokes = cache[page.id] ?? []
            if strokes.isEmpty {
                page.ink = nil  // empty pages have no file
            } else {
                let file = NoteFormat.pageInkFile(page: page.id, revision: revision, device: policy.device)
                page.ink = file
                pages.append((file, strokes))
            }
            if page.ink != old.ink {
                page.history = Array(([old.inkMark] + (old.history ?? [])).prefix(30))
            }
            // Its text boxes and pictures: how many, and the picture files it uses.
            let count = strokes.filter { $0.e != nil }.count
            let pictures = Set(strokes.compactMap(\.e?.image)).sorted()
            page.elements = count == 0 ? nil : count
            page.images = pictures.isEmpty ? nil : pictures
            written[page.id] = revision
        }
        for index in toc.pages.indices where dirty.contains(toc.pages[index].id) { write(&toc.pages[index]) }
        for index in toc.trash.indices where dirty.contains(toc.trash[index].page.id) { write(&toc.trash[index].page) }
        let usedTemplates = Set(toc.allPages.compactMap { $0.background.kind == .template ? $0.background.template : nil })
        toc.templates = toc.templates.filter { usedTemplates.contains($0.id) }
        // Attachments of pages that undo / redo can bring back stay too (their files must not go).
        let historyPages = (undoStack + redoStack).compactMap(\.structure).flatMap { $0.before + $0.after }
        let historyTemplates = Set(historyPages.compactMap { $0.background.kind == .template ? $0.background.template : nil })
        let usedAttachments = Set((toc.allPages + historyPages).compactMap { $0.background.kind == .pdf ? $0.background.attachment : nil })
            .union((toc.allPages + historyPages).compactMap { $0.overlay?.attachment })
            .union(toc.templates.compactMap(\.attachment))
            .union(self.toc.templates.filter { historyTemplates.contains($0.id) }.compactMap(\.attachment))
        toc.attachments = toc.attachments.filter { usedAttachments.contains($0.id) }
        // New pictures go with the attachments (written before the table of contents).
        let attachments = toc.attachments.compactMap { entry in pendingAttachments[entry.id].map { (entry.file, $0) } }
            + images.unsaved()
        // The cover is drawn again only when the first page (or its ink) changed, and off the
        // main thread: with the save, from its own copy of the PDF.
        var makeThumbnail: (() -> Data?)?
        if let first = toc.pages.first {
            let key = "\(first.id.uuidString)-\(revisions[first.id] ?? 0)-\(first.background.template?.uuidString ?? "")"
            // Not looked for on storage (main thread): drawn again once per opening at most.
            let exists = key == thumbnailKey && thumbnailOnDisk
            thumbnailOnDisk = exists
            if !exists {
                thumbnailKey = key
                // The first page's ink: from memory, or read with the save (not on the main thread).
                let cachedInk = cache[first.id], inkFile = first.ink, base = url, images = self.images
                let paper = self.paper(0), fit = fitsPDF(0), unitWidth = toc.unitWidth
                let pdfSource = pdfSource(0)
                let overlaySource: (url: URL, data: Data?, page: Int)? = first.overlay.flatMap { overlay in
                    toc.attachments.first(where: { $0.id == overlay.attachment }).map { entry in
                        (url: base.appendingPathComponent(entry.file), data: pendingAttachments[overlay.attachment], page: overlay.page)
                    }
                }
                makeThumbnail = {
                    let ink = cachedInk ?? inkFile.flatMap { try? NoteFileStore.readInk(at: base, file: $0) } ?? []
                    let pdf = pdfSource.flatMap { source -> CGPDFPage? in
                        let document: CGPDFDocument?
                        switch source.data {
                        case .some(let data): document = CGDataProvider(data: data as CFData).flatMap { CGPDFDocument($0) }
                        case .none: document = CGPDFDocument(source.url as CFURL)
                        }
                        return document?.page(at: source.page + 1)
                    }
                    let overlay = overlaySource.flatMap { source -> CGPDFPage? in
                        let document: CGPDFDocument?
                        switch source.data {
                        case .some(let data): document = CGDataProvider(data: data as CFData).flatMap { CGPDFDocument($0) }
                        case .none: document = CGPDFDocument(source.url as CFURL)
                        }
                        return document?.page(at: source.page + 1)
                    }
                    return NoteThumbnail.render(page: first, paper: paper, pdf: pdf, fitPDF: fit, overlay: overlay, ink: ink,
                                                unitWidth: unitWidth, images: images)
                }
            }
        }
        // With a text box or picture: the version older apps do not open (none: as before).
        toc.formatVersion = toc.versionToWrite
        var snapshot = NoteFileStore.Snapshot(toc: toc, pages: pages, attachments: attachments, thumbnail: nil)
        snapshot.makeThumbnail = makeThumbnail
        // Pictures undo / redo can bring back, held by a selection, or not written before.
        var kept = Set(images.unsaved().map(\.file)).union(images.held)
        for change in undoStack + redoStack {
            for (_, ink) in change.pages { kept.formUnion((ink.before + ink.after).compactMap(\.e?.image)) }
            for ink in (change.structure?.ink ?? [:]).values { kept.formUnion(ink.compactMap(\.e?.image)) }
            for page in (change.structure.map { $0.before + $0.after + $0.trashBefore.map(\.page) + $0.trashAfter.map(\.page) } ?? []) {
                kept.formUnion(page.images ?? [])
            }
        }
        snapshot.keepImages = kept
        return (snapshot, written)
    }

    /// One save: what it writes, and how it ended (set on the save queue; nil: the note is gone).
    private final class SaveRun {
        let snapshot: NoteFileStore.Snapshot
        let written: [UUID: Int]
        let tocChanges: Int
        var outcome: Result<String, Error>?
        init(_ snapshot: NoteFileStore.Snapshot, written: [UUID: Int], tocChanges: Int) {
            self.snapshot = snapshot
            self.written = written
            self.tocChanges = tocChanges
        }
    }

    private func startRun() -> SaveRun {
        let changes = tocChanges
        let (snapshot, written) = makeSnapshot()
        return SaveRun(snapshot, written: written, tocChanges: changes)
    }

    private func finishSave(_ run: SaveRun) {
        guard let outcome = run.outcome else { return }
        lastSaveError = outcome.error
        guard case .success(let digest) = outcome else { return }  // stays dirty: the next save writes it again
        let snapshot = run.snapshot
        savesDone += 1
        ownVersions.append(digest)
        if ownVersions.count > 200 { ownVersions.removeFirst() }
        if snapshot.makeThumbnail != nil || snapshot.thumbnail != nil { thumbnailOnDisk = true }
        savedTOC = snapshot.toc
        syncBase = snapshot.toc
        toc.formatVersion = snapshot.toc.formatVersion
        // What was saved is what the pages have in the note now, also those written on while it
        // was being saved (these stay to be saved): their next version is written over this one,
        // and its history must say so, or this one looks like another device's.
        for (id, revision) in run.written {
            if revisions[id] == revision { dirty.remove(id) }
            let saved = snapshot.toc.allPages.first(where: { $0.id == id })
            if let index = toc.pages.firstIndex(where: { $0.id == id }) {
                toc.pages[index].ink = saved?.ink
                toc.pages[index].history = saved?.history
                toc.pages[index].elements = saved?.elements
                toc.pages[index].images = saved?.images
            } else if let index = toc.trash.firstIndex(where: { $0.page.id == id }) {
                toc.trash[index].page.ink = saved?.ink
                toc.trash[index].page.history = saved?.history
                toc.trash[index].page.elements = saved?.elements
                toc.trash[index].page.images = saved?.images
            }
        }
        images.saved(snapshot.attachments.map(\.file).filter { $0.hasPrefix(NoteImages.directory + "/") })
        for (file, _) in snapshot.attachments {
            if let entry = toc.attachments.first(where: { $0.file == file }) {
                _ = pdf(entry.id)  // kept open from memory: never read again on the main thread
                pendingAttachments[entry.id] = nil
            }
        }
        if dirty.isEmpty, tocChanges == run.tocChanges { tocDirty = false }
        // Everything is in the note's folder now: the copy kept on this device goes.
        if policy.shared, dirty.isEmpty, !tocDirty {
            let id = self.id, device = policy.device
            Self.saveQueue.async { UnsavedChanges.remove(id, device: device) }
        }
    }

    /// Saves in the background now (if anything changed).
    func save() {
        saveTimer?.invalidate()
        guard !policy.readOnly, !isDeleted, !dirty.isEmpty || tocDirty else { return }
        guard !saveInFlight else {
            saveAgain = true
            return
        }
        let start = CACurrentMediaTime()
        let keep = unsavedChanges()
        let run = startRun()
        FrameLog.shared.mark(String(format: "自動保存（メインスレッドの部分 %.1fms、書き込みは裏）", (CACurrentMediaTime() - start) * 1000))
        let target = url, base = savedTOC, policy = self.policy
        running = run
        // Finish writing even if the app goes to the background right now.
        let task = UIApplication.shared.beginBackgroundTask(withName: "FlowNote save")
        // The note stays until it has taken in how the save ended (it may be closed meanwhile).
        Self.saveQueue.async {
            defer { DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) } }
            // First kept on this device (outside the note): if this save does not get through
            // (another device's version arrived first, the app closes or crashes), nothing is lost.
            if let keep { UnsavedChanges.write(keep) }
            // Deleted meanwhile: do not bring the package back. (A table of contents that is only
            // in the cloud is still there.)
            guard NoteFileStore.exists(target.appendingPathComponent(NoteFormat.tocFile)) else {
                DispatchQueue.main.async { self.complete(run) }
                return
            }
            run.outcome = Result { try NoteFileStore.write(run.snapshot, to: target, presenter: self, base: base, policy: policy) }
            DispatchQueue.main.async { self.complete(run) }
        }
    }

    /// Takes in how a save ended, once: when the main thread gets to it, or before (`saveNow`,
    /// which goes on by itself: `goOn` false).
    private func complete(_ run: SaveRun, goOn: Bool = true) {
        guard running === run else { return }
        running = nil
        if case .failure(let error) = run.outcome {
            if !error.isChangedOnStorage {
                NSLog("FlowNote: save failed: %@", String(describing: error))
            } else if goOn, presenting {
                // Another device's version arrived first: it is put together with this one,
                // which is then saved (nothing was written meanwhile). A note closed since: its
                // changes are kept on this device and come back when it opens next.
                FrameLog.shared.mark("保存の前にほかの端末の変更が届いた: 先に反映")
                saveAfterMerge = true
                storageChanged(.saveStopped)
            }
        }
        finishSave(run)
        let again = saveAgain
        saveAgain = false
        guard goOn else { return }
        if again, run.outcome != nil { save() }
        if !saveInFlight { savedSoFar() }
    }

    /// Main thread: waits for a save being written and takes in how it ended.
    private func settleRunningSave() {
        Self.saveQueue.sync {}
        if let running { complete(running, goOn: false) }
    }

    // MARK: - Changes kept on this device until saved

    /// What a save in a shared folder keeps on this device first: the changed pages' strokes and
    /// the table of contents they belong to (nil when nothing would be lost).
    private func unsavedChanges() -> UnsavedChanges? {
        guard policy.shared, !policy.readOnly else { return nil }
        var pages: [UUID: [PageStroke]] = [:]
        var files: [UUID: String] = [:]
        for id in dirty {
            pages[id] = cache[id] ?? []
            files[id] = NoteFormat.pageInkFile(page: id, revision: revisions[id] ?? 0, device: policy.device)
        }
        guard !pages.isEmpty || tocDirty else { return nil }
        return UnsavedChanges(id: id, device: policy.device, base: savedTOC, toc: toc, pages: pages, files: files, kept: Date())
    }

    /// Puts changes kept on this device back (opening the note): together with what is on
    /// storage now, page by page (`NoteMerge`, the kept pages counting as changed here), then
    /// saved again.
    ///
    /// The save they were kept for may have got through all the same (the app ended before the
    /// copy went, or the note was closed and opened at once): those pages are in the note already.
    private func recover(_ unsaved: UnsavedChanges) {
        let onDisk = Dictionary(toc.allPages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ours = unsaved.toc, kept = unsaved.pages
        /// The page's kept strokes are what the note has, or were written over since.
        func gotThrough(_ id: UUID) -> Bool {
            guard let strokes = kept[id], let there = onDisk[id] else { return false }
            if strokes.isEmpty { return there.ink == nil }
            guard let file = unsaved.files?[id] else { return false }
            if there.ink == file || (there.history ?? []).contains(file) { return true }
            // A later save of this device got through (its copy could not be kept).
            guard let saved = NoteFormat.parsePageFile(there.inkMark), let mine = NoteFormat.parsePageFile(file) else { return false }
            return saved.page == mine.page && saved.device == mine.device && saved.revision > mine.revision
        }
        for id in Array(kept.keys) where gotThrough(id) {
            kept[id] = nil
            for index in ours.pages.indices where ours.pages[index].id == id { ours.pages[index] = onDisk[id]! }
            for index in ours.trash.indices where ours.trash[index].page.id == id { ours.trash[index].page = onDisk[id]! }
        }
        /// The page as the kept strokes were written over it: an earlier save of this device may
        /// have got through after the page was last looked at. Kept strokes always come after it.
        func writtenOver(_ page: NotePage) -> NotePage {
            guard let there = onDisk[page.id], there.ink != page.ink, !(page.history ?? []).contains(there.inkMark),
                  let last = NoteFormat.parsePageFile(there.inkMark), last.page == page.id, last.device == unsaved.device else { return page }
            if let before = page.ink.flatMap(NoteFormat.parsePageFile), before.device == last.device, before.revision > last.revision { return page }
            var page = page
            page.ink = there.ink
            page.history = there.history
            return page
        }
        var written: [UUID: NotePage] = [:]
        for index in ours.pages.indices where kept[ours.pages[index].id] != nil {
            let page = writtenOver(ours.pages[index])
            written[page.id] = page
            ours.pages[index].ink = NoteMerge.unsaved + page.inkMark
            ours.pages[index].history = [page.inkMark] + (page.history ?? [])
        }
        for index in ours.trash.indices where kept[ours.trash[index].page.id] != nil {
            ours.trash[index].page = writtenOver(ours.trash[index].page)
        }
        let result = NoteMerge.merge(base: unsaved.base, ours: ours, theirs: toc)
        var merged = result.toc
        for index in merged.pages.indices where merged.pages[index].inkMark.hasPrefix(NoteMerge.unsaved) {
            guard let page = written[merged.pages[index].id] else { continue }
            merged.pages[index].ink = page.ink
            merged.pages[index].history = page.history
        }
        if kept.isEmpty, merged == toc {
            // Everything is in the note: only the copy was left.
            let id = self.id, device = policy.device
            Self.saveQueue.async { UnsavedChanges.remove(id, device: device) }
            return
        }
        logDecisions(result.decisions, .recovered, pages: merged)
        toc = merged
        func putBack(_ page: NotePage) {
            let highest = max(revisions[page.id] ?? 0, Self.revision(of: page))
            if let strokes = kept[page.id] {
                cache[page.id] = strokes
                dirty.insert(page.id)
                revisions[page.id] = max(highest, Self.revision(of: unsaved.files?[page.id]) ?? 0) + 1
            } else {
                revisions[page.id] = highest
            }
        }
        merged.pages.forEach(putBack)
        // Pages put in the trash with changes not saved yet keep them too.
        merged.trash.map(\.page).forEach(putBack)
        tocDirty = true
        FrameLog.shared.mark("前回保存できなかった変更を戻した（\(kept.count)ページ）")
        DispatchQueue.main.async { [weak self] in self?.save() }
    }

    // MARK: - The log (settings: ログを書き出す)

    /// What made the note look at storage.
    enum StorageTrigger: String {
        case notice = "保存先からの知らせ"
        case opened = "ノートを開いた"
        case saveStopped = "保存の前に別の版が届いた"
        case recovered = "前回の控えを戻した"
    }

    /// Pages kept twice and pages that took another version: when, why, which versions and who
    /// wrote them. Never a note's name or what is in it.
    private func logDecisions(_ decisions: [NoteMerge.Decision], _ trigger: StorageTrigger, pages: NoteTOC) {
        guard !decisions.isEmpty else { return }
        func version(_ mark: String) -> String {
            let waiting = mark.hasPrefix(NoteMerge.unsaved)
            let file = waiting ? String(mark.dropFirst(NoteMerge.unsaved.count)) : mark
            var text = "空"
            if !file.isEmpty {
                let parsed = NoteFormat.parsePageFile(file)
                text = "版\(parsed.map { String($0.revision) } ?? "不明")（\(parsed?.device == policy.device ? "この端末が書いた" : "ほかの端末が書いた")）"
            }
            return waiting ? text + "＋未保存の線" : text
        }
        var lines = "=== ページの版 \(Date())  きっかけ: \(trigger.rawValue) ===\n"
        for decision in decisions.prefix(20) {
            let place = pages.pages.firstIndex { $0.id == decision.page }.map { "\($0 + 1)ページ目" } ?? "ページ"
            lines += decision.kind == .keptBoth
                ? "\(place): 両方残した  手元 \(version(decision.ours)) / 届いた \(version(decision.theirs))\n"
                : "\(place): 差し替えた  前 \(version(decision.ours)) → 後 \(version(decision.theirs))\n"
        }
        if decisions.count > 20 { lines += "ほか \(decisions.count - 20)ページ\n" }
        FrameLog.shared.append(lines + "\n")
    }

    // MARK: - Changes from other devices

    /// The note on storage changed (another device wrote it): its table of contents, and any
    /// versions iCloud kept because two devices wrote it at the same time, are read in the
    /// background (coordinated: waits there until they have arrived), then put together with
    /// this one page by page (`NoteMerge`), on the main thread, once no one is writing.
    func storageChanged(_ trigger: StorageTrigger = .notice) {
        guard policy.shared || policy.readOnly, !isDeleted else { return }
        if readingStorage {
            storageChangedAgain = true
            return
        }
        readingStorage = true
        let target = url, policy = self.policy, known = Set(pdfs.keys), saves = savesDone
        Self.saveQueue.async(qos: .utility) {
            var read = Self.readFromStorage(target, policy: policy, knownPDFs: known)
            read.trigger = trigger
            read.saves = saves
            DispatchQueue.main.async { self.takeFromStorage(read) }
        }
    }

    private var readingStorage = false
    /// A save stopped because another device's version arrived first: once it is put together
    /// with this one, the note is saved at once.
    private var saveAfterMerge = false
    private var storageChangedAgain = false
    /// Read from storage and waiting until no one is writing.
    private var waitingFromStorage: StorageRead?

    struct StorageRead {
        var toc: NoteTOC?
        /// The mark of its bytes (`NoteFileStore.readTOCAndDigest`), and the conflicting versions'.
        var digest = ""
        var conflictDigests: [String] = []
        var trigger = StorageTrigger.notice
        /// How many saves of this note had got through when it was asked for.
        var saves = 0
        /// Versions of the table of contents iCloud kept when two devices wrote it at once.
        var conflicts: [NoteTOC] = []
        var conflictVersions: [NSFileVersion] = []
        var pdfs: [UUID: CGPDFDocument] = [:]
    }

    /// Background (save queue). Also resolves conflicting versions of the cover (the newest wins:
    /// it can always be drawn again).
    private static func readFromStorage(_ package: URL, policy: StoragePolicy, knownPDFs: Set<UUID>) -> StorageRead {
        var read = StorageRead()
        let tocURL = package.appendingPathComponent(NoteFormat.tocFile)
        if let current = try? NoteFileStore.readTOCAndDigest(at: package) {
            read.toc = current.toc
            read.digest = current.digest
        }
        let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: tocURL) ?? []
        for version in versions {
            if let data = try? Data(contentsOf: version.url), let toc = try? NoteTOC.decode(data) {
                read.conflicts.append(toc)
                read.conflictDigests.append(NoteDocument.sha256(data))
                read.conflictVersions.append(version)
            }
        }
        if let toc = read.toc {
            if !policy.readOnly {
                for other in [toc] + read.conflicts { NoteFileStore.restoreReferenced(in: package, toc: other, policy: policy) }
                NoteFileStore.keepNewestVersion(of: package.appendingPathComponent(NoteFormat.thumbnailFile))
            }
            let attachments = ([toc] + read.conflicts).flatMap(\.attachments).filter { !knownPDFs.contains($0.id) }
            read.pdfs = openPDFs(attachments, in: package)
        }
        return read
    }

    private func takeFromStorage(_ read: StorageRead) {
        readingStorage = false
        defer {
            if storageChangedAgain {
                storageChangedAgain = false
                storageChanged()
            }
        }
        guard !isDeleted, presenting, read.toc != nil else { return }
        // Not while someone is writing or a save is: tried again shortly (the newest read is kept).
        guard canTakeChangesNow else {
            let first = waitingFromStorage == nil
            waitingFromStorage = read
            if first { retryFromStorage() }
            return
        }
        waitingFromStorage = nil
        takeNow(read)
    }

    private var canTakeChangesNow: Bool { !saveInFlight && allObservers.allSatisfy { $0.noteCanTakeChangesNow(self) } }

    /// What was read before a save of this note got through is no longer what is on storage: it
    /// would look like another device's change. Read again (with any versions iCloud kept).
    private func takeNow(_ read: StorageRead) {
        guard read.saves == savesDone else { return storageChanged(read.trigger) }
        apply(fromStorage: read)
    }

    private func retryFromStorage() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, let read = self.waitingFromStorage else { return }
            guard !self.isDeleted, self.presenting else { return self.waitingFromStorage = nil }
            guard self.canTakeChangesNow else { return self.retryFromStorage() }
            self.waitingFromStorage = nil
            self.takeNow(read)
        }
    }

    /// Puts the versions from storage together with this one (main thread, no file read).
    func apply(fromStorage read: StorageRead) {
        guard let disk = read.toc else { return }
        pdfs.merge(read.pdfs) { mine, _ in mine }
        let diverged = !read.conflicts.isEmpty
        let theirs = zip([disk] + read.conflicts, [read.digest] + read.conflictDigests + read.conflicts.map { _ in "" })
            .filter { $0.0 != savedTOC }
            .map { (toc: $0.0, own: ownVersions.contains($0.1)) }
        guard !theirs.isEmpty || !read.conflictVersions.isEmpty else {
            // Nothing new; a save stopped meanwhile is tried again.
            if saveAfterMerge, tocDirty || !dirty.isEmpty { scheduleSave() }
            saveAfterMerge = false
            return
        }
        if !diverged, theirs.count == 1, theirs[0].own {
            // An earlier version this device wrote: no one's change. What is here is newer, and is
            // written again.
            FrameLog.shared.append("=== ページの版 \(Date())  きっかけ: \(read.trigger.rawValue) ===\nこの端末が前に書いた版だったので、取り込まずに今の版を書き直す\n\n")
            savedTOC = disk
            tocDirty = true
            saveAfterMerge = false
            scheduleSave()
            return
        }
        // Editors hand over what they have first (it is part of "ours").
        for observer in allObservers { observer.noteWillChangeStructure(self) }
        // Pages changed here and not saved yet count as changed by us (their file name in the
        // table of contents is still the old one): marked for the merge, put back after.
        let unsaved = NoteMerge.unsaved
        var merged = toc
        for index in merged.pages.indices where dirty.contains(merged.pages[index].id) {
            let page = merged.pages[index]
            merged.pages[index].ink = unsaved + (page.ink ?? "")
            merged.pages[index].history = [page.inkMark] + (page.history ?? [])
        }
        var base = syncBase
        var keptBoth: [UUID] = []
        var decisions: [NoteMerge.Decision] = []
        for (other, own) in theirs {
            if policy.readOnly {
                merged = other  // viewing only: show what is on storage (newest)
                continue
            }
            let result = NoteMerge.merge(base: base, ours: merged, theirs: other, diverged: diverged, own: own)
            merged = result.toc
            keptBoth += result.keptBoth
            decisions += result.decisions
            if !own { base = other }
        }
        for index in merged.pages.indices {
            if let ink = merged.pages[index].ink, ink.hasPrefix(unsaved) {
                let original = String(ink.dropFirst(unsaved.count))
                merged.pages[index].ink = original.isEmpty ? nil : original
                merged.pages[index].history = Array((merged.pages[index].history ?? []).dropFirst())
            }
        }
        logDecisions(decisions, read.trigger, pages: merged)
        // A page put in the trash here with ink not saved yet, that another device wrote on: theirs
        // is a page again, and what was written here stays in the trash, as a page of its own.
        let listed = Set(merged.pages.map(\.id))
        for entry in toc.trash where dirty.contains(entry.page.id) && listed.contains(entry.page.id) {
            var entry = entry
            let id = entry.page.id
            entry.page.id = UUID()
            cache[entry.page.id] = cache.removeValue(forKey: id)
            revisions[entry.page.id] = revisions[id]
            dirty.remove(id)
            dirty.insert(entry.page.id)
            merged.trash.append(entry)
        }
        let old = toc
        let changedPages = Set(merged.pages.filter { page in old.pages.first(where: { $0.id == page.id }).map { $0 != page } ?? false }.map(\.id))
        toc = merged
        savedTOC = disk
        if merged == disk, read.conflictVersions.isEmpty { syncBase = disk }
        let trashedBefore = Set(old.trash.map(\.page.id))
        for page in merged.pages where changedPages.contains(page.id) || keptBoth.contains(page.id) || trashedBefore.contains(page.id)
            || revisions[page.id] == nil {
            guard !dirty.contains(page.id) else { continue }
            cache[page.id] = nil
            revisions[page.id] = max(revisions[page.id] ?? 0, Self.revision(of: page))
        }
        for entry in merged.trash where revisions[entry.page.id] == nil {
            revisions[entry.page.id] = Self.revision(of: entry.page)
        }
        // Undo would act on pages as they were before: the history starts again here.
        undoStack.removeAll()
        redoStack.removeAll()
        if !policy.readOnly {
            // What came out differs from what is on storage (we had changes too, or two versions
            // were put together): written back so the other devices get it.
            if merged != disk || !read.conflictVersions.isEmpty { tocDirty = true }
            if !read.conflictVersions.isEmpty {
                let versions = read.conflictVersions, tocURL = url.appendingPathComponent(NoteFormat.tocFile)
                saveAfterMerge = false
                save {
                    // Not saved: they stay, and are looked at again.
                    guard self.lastSaveError == nil, !self.hasUnsavedChanges || self.savedTOC != disk else { return }
                    Self.saveQueue.async { NoteFileStore.markResolved(versions, of: tocURL) }
                }
            } else if saveAfterMerge {
                // A save stopped for this: written right away (before the next change arrives).
                saveAfterMerge = false
                save()
            } else if tocDirty || !dirty.isEmpty {
                scheduleSave()
            }
        }
        FrameLog.shared.mark("ほかの端末の変更を反映（\(theirs.count)版、ページを残した \(keptBoth.count)）")
        for observer in allObservers { observer.noteDidChangeStructure(self) }
        let indices = Set(merged.pages.indices.filter { changedPages.contains(merged.pages[$0].id) })
        if !indices.isEmpty { notify(indices, except: nil) }
        historyChanged()
    }

    /// Saves now; `done` runs on the main thread once every change made so far has been written
    /// (or the write failed: `lastSaveError`). The main thread never waits for it.
    func save(then done: @escaping () -> Void) {
        save()
        if saveInFlight {
            savedWaiters.append(done)
        } else {
            done()
        }
    }

    private var savedWaiters: [() -> Void] = []

    private func savedSoFar() {
        let waiters = savedWaiters
        savedWaiters.removeAll()
        waiters.forEach { $0() }
    }

    /// Drops attachments and templates that no page uses (and no undo step can bring back).
    private func pruneUnused() {
        let historyPages = (undoStack + redoStack).compactMap(\.structure).flatMap { $0.before + $0.after }
        let pages = toc.allPages + historyPages
        let templates = Set(pages.compactMap { $0.background.kind == .template ? $0.background.template : nil })
        let keptTemplates = toc.templates.filter { templates.contains($0.id) }
        let attachments = Set(pages.compactMap { $0.background.kind == .pdf ? $0.background.attachment : nil })
            .union(pages.compactMap { $0.overlay?.attachment })
            .union(keptTemplates.compactMap(\.attachment))
        let keptAttachments = toc.attachments.filter { attachments.contains($0.id) }
        if keptTemplates.count != toc.templates.count || keptAttachments.count != toc.attachments.count {
            toc.templates = keptTemplates
            toc.attachments = keptAttachments
            tocDirty = true
        }
    }

    /// The note is closing: the undo history goes, and with it what was kept only for undo.
    func closeHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        pruneUnused()
        if tocDirty { scheduleSave() }
    }

    /// Saves on the calling (main) thread and waits; for tests, export and before a note is closed.
    func saveNow() throws {
        saveTimer?.invalidate()
        guard !policy.readOnly else { return }
        // A background save first finishes, and this note takes in how it ended: the version it
        // wrote is this device's own, not another's that arrived.
        settleRunningSave()
        defer { savedSoFar() }
        var tries = 0
        while !isDeleted, !dirty.isEmpty || tocDirty {
            tries += 1
            let keep = unsavedChanges()
            let run = startRun()
            let target = url, base = savedTOC, policy = self.policy
            // Written on the save queue (waited for here): like every other save, never on the main
            // queue; kept on this device first, as every save in a shared folder is.
            Self.saveQueue.sync {
                if let keep { UnsavedChanges.write(keep) }
                run.outcome = Result { try NoteFileStore.write(run.snapshot, to: target, presenter: self, base: base, policy: policy) }
            }
            finishSave(run)
            guard case .failure(let error) = run.outcome else { return }
            guard error.isChangedOnStorage, tries < 3 else { throw error }
            // Another device's version arrived first (closing the app: no time to wait): it is
            // read and put together here, then this is written.
            var read = Self.saveQueue.sync { Self.readFromStorage(target, policy: policy, knownPDFs: Set(pdfs.keys)) }
            read.trigger = .saveStopped
            apply(fromStorage: read)
            settleRunningSave()  // (one it started itself)
            saveTimer?.invalidate()
        }
    }
}

// MARK: - Files app (renamed, moved or deleted outside the app)

extension NoteDocument: NSFilePresenter {
    var presentedItemURL: URL? { url }
    /// Not the main queue: a coordinated read on the main thread must never wait for the main
    /// thread to answer this presenter.
    private static let presenterOperations: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "flownote.presenter-callbacks"
        return queue
    }()

    var presentedItemOperationQueue: OperationQueue { Self.presenterOperations }

    /// Another device's change arrived (iCloud wrote a file in the package).
    func presentedSubitemDidChange(at url: URL) {
        let name = NoteFormat.realName(url.lastPathComponent)
        guard name == NoteFormat.tocFile || name == NoteFormat.thumbnailFile else { return }
        DispatchQueue.main.async { self.storageChanged() }
    }

    func presentedItemDidChange() {
        DispatchQueue.main.async { self.storageChanged() }
    }

    func presentedItemDidMove(to newURL: URL) {
        DispatchQueue.main.async {
            self.moved(to: newURL)
            // The file name is the note's name.
            self.setTitle(newURL.deletingPathExtension().lastPathComponent)
        }
    }

    /// Deleted elsewhere (another device, the Files app). Changes not saved yet are never lost:
    /// the note is first copied next to it (with them) and goes on as that copy.
    func accommodatePresentedItemDeletion(completionHandler: @escaping (Error?) -> Void) {
        DispatchQueue.main.async {
            guard self.hasUnsavedChanges, !self.policy.readOnly, !self.isDeleted else {
                self.isDeleted = true
                self.onDeletedOutside?()
                NotificationCenter.default.post(name: .flowNoteDeletedOutside, object: self)
                return completionHandler(nil)
            }
            let source = self.url
            let title = "\(self.title)（この端末の変更）"
            Self.saveQueue.async {
                var target = source.deletingLastPathComponent().appendingPathComponent("\(title).\(NoteFormat.fileExtension)")
                var n = 2
                while NoteFileStore.exists(target) {
                    target = source.deletingLastPathComponent().appendingPathComponent("\(title) \(n).\(NoteFormat.fileExtension)")
                    n += 1
                }
                let copied = (try? FileManager.default.copyItem(at: source, to: target)) != nil
                DispatchQueue.main.async {
                    if copied {
                        self.moved(to: target)
                        self.setTitle(target.deletingPathExtension().lastPathComponent)
                        self.save()
                    } else {
                        self.isDeleted = true
                        self.onDeletedOutside?()
                        NotificationCenter.default.post(name: .flowNoteDeletedOutside, object: self)
                    }
                    completionHandler(nil)
                }
            }
        }
    }
}

private extension Result {
    var error: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

extension NoteTemplate {
    private static var pdfDataStore: [UUID: Data] = [:]
    /// The PDF of a template from the collection (not stored in the note's table of contents).
    var pdfData: Data? {
        get { NoteTemplate.pdfDataStore[id] }
        set { NoteTemplate.pdfDataStore[id] = newValue }
    }
}

/// The cover image: the first page with its background and ink.
enum NoteThumbnail {
    static let width: CGFloat = 240

    /// Draws the cover of a closed note that has none (imported, never opened) from its files and
    /// writes it into the package. Any thread but the main one. False when nothing could be drawn,
    /// or `mayGoOn` said no before it was done (nothing is written then).
    @discardableResult
    static func writeMissing(for package: URL, mayGoOn: () -> Bool = { true }) -> Bool {
        guard let data = drawMissing(for: package, mayGoOn: mayGoOn) else { return false }
        return write(data, for: package)
    }

    static func write(_ data: Data, for package: URL) -> Bool {
        (try? data.write(to: package.appendingPathComponent(NoteFormat.thumbnailFile), options: .atomic)) != nil
    }

    static func isMissing(for package: URL) -> Bool {
        !FileManager.default.fileExists(atPath: package.appendingPathComponent(NoteFormat.thumbnailFile).path)
    }

    /// The same, only drawn (nil: there is one, or nothing could be drawn).
    static func drawMissing(for package: URL, mayGoOn: () -> Bool = { true }) -> Data? {
        guard isMissing(for: package),
              let toc = try? NoteFileStore.readTOC(at: package), let first = toc.pages.first, mayGoOn() else { return nil }
        let background = first.background
        var attachment: UUID?
        var number = 0
        var paper: PaperStyle?
        if background.kind == .pdf {
            attachment = background.attachment
            number = background.page ?? 0
        } else if background.kind == .template, let template = toc.template(background.template) {
            paper = template.paper
            attachment = template.attachment
            number = template.page ?? 0
        }
        func pdfPage(_ id: UUID?, _ index: Int) -> CGPDFPage? {
            guard let id, let entry = toc.attachments.first(where: { $0.id == id }),
                  let document = CGPDFDocument(package.appendingPathComponent(entry.file) as CFURL) else { return nil }
            return document.page(at: index + 1)
        }
        let pdf = pdfPage(attachment, number)
        let overlay = first.overlay.flatMap { pdfPage($0.attachment, $0.page) }
        let ink = first.ink.flatMap { try? NoteFileStore.readInk(at: package, file: $0) } ?? []
        guard mayGoOn(), let image = image(page: first, paper: paper, pdf: pdf, fitPDF: background.kind == .template, overlay: overlay,
                                           ink: ink, unitWidth: toc.unitWidth, images: NoteImages(package: package), width: width, mayGoOn: mayGoOn),
              mayGoOn(), let data = image.pngData(), mayGoOn() else { return nil }
        return data
    }

    static func render(page: NotePage, paper: PaperStyle?, pdf: CGPDFPage?, fitPDF: Bool, overlay: CGPDFPage? = nil,
                       ink: [PageStroke], unitWidth: Double, images: NoteImages? = nil, width: CGFloat = NoteThumbnail.width) -> Data? {
        image(page: page, paper: paper, pdf: pdf, fitPDF: fitPDF, overlay: overlay, ink: ink, unitWidth: unitWidth, images: images,
              width: width)?.pngData()
    }

    static func image(page: NotePage, paper: PaperStyle?, pdf: CGPDFPage?, fitPDF: Bool, overlay: CGPDFPage? = nil,
                      ink: [PageStroke], unitWidth: Double, images: NoteImages? = nil, width: CGFloat,
                      mayGoOn: () -> Bool = { true }) -> UIImage? {
        guard page.width > 0, page.height > 0 else { return nil }
        let scale = width / CGFloat(page.width)
        let size = CGSize(width: width, height: (CGFloat(page.height) * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            cg.saveGState()
            cg.scaleBy(x: scale, y: scale)
            let pageSize = CGSize(width: page.width, height: page.height)
            PageArt.draw(paper: paper, pdf: pdf, fitPDF: fitPDF, size: pageSize, overlay: overlay, in: cg)
            InkDrawing.draw(ink, unit: CGFloat(unitWidth) / 1000, images: images, in: cg, mayGoOn: mayGoOn)
            cg.restoreGState()
        }
    }
}

/// Draws strokes as vector paths (round caps and joins, like the editor's capsules), in a
/// context whose units are page points; `unit` is points per ink unit.
enum InkDrawing {
    /// As on screen: a stroke written since build 97 paints its colour over the page (one
    /// path per stroke, so where it crosses itself it is no darker); older strokes and lines
    /// from Goodnotes keep the darker of themselves and what is under it (a highlighter's light
    /// colour never hides the page's text). See `PageStroke.m`.
    /// The page's text boxes and pictures (carried in the list, `PageStroke.e`) are drawn first,
    /// under the ink (`images`: the note's pictures).
    /// `mayGoOn`: asked every few strokes; a no leaves the picture unfinished.
    static func draw(_ strokes: [PageStroke], unit: CGFloat, images: NoteImages? = nil, in cg: CGContext, mayGoOn: () -> Bool = { true }) {
        ElementArt.draw(strokes.compactMap(\.e), unit: unit, images: images, in: cg)
        cg.saveGState()
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        for (number, stroke) in strokes.enumerated() where stroke.p.count >= 2 {
            if number % 32 == 0, !mayGoOn() { break }
            cg.setBlendMode(stroke.paints ? .normal : .darken)
            let c = stroke.c.count == 3 ? stroke.c : [0, 0, 0]
            cg.setStrokeColor(CGColor(srgbRed: CGFloat(c[0]), green: CGFloat(c[1]), blue: CGFloat(c[2]), alpha: 1))
            cg.setLineWidth(max(CGFloat(stroke.w) * unit, 0.01))
            if stroke.style != .solid {
                // Dashed or dotted: each dash (a dot: one point) its own path.
                let points = stride(from: 0, to: stroke.p.count - 1, by: 2).map {
                    CGPoint(x: CGFloat(stroke.p[$0]), y: CGFloat(stroke.p[$0 + 1]))
                }
                if let pieces = InkGeometry.patternPieces(points, style: stroke.style, width: CGFloat(stroke.w),
                                                          phase: CGFloat(stroke.ph ?? 0)) {
                    cg.beginPath()
                    for piece in pieces {
                        cg.move(to: CGPoint(x: piece[0].x * unit, y: piece[0].y * unit))
                        for p in piece.count == 1 ? piece : Array(piece.dropFirst()) {
                            cg.addLine(to: CGPoint(x: p.x * unit, y: p.y * unit))
                        }
                    }
                    cg.strokePath()
                    continue
                }
            }
            cg.beginPath()
            cg.move(to: CGPoint(x: CGFloat(stroke.p[0]) * unit, y: CGFloat(stroke.p[1]) * unit))
            if stroke.p.count == 2 {
                cg.addLine(to: CGPoint(x: CGFloat(stroke.p[0]) * unit, y: CGFloat(stroke.p[1]) * unit))
            }
            var i = 2
            while i + 1 < stroke.p.count {
                cg.addLine(to: CGPoint(x: CGFloat(stroke.p[i]) * unit, y: CGFloat(stroke.p[i + 1]) * unit))
                i += 2
            }
            cg.strokePath()
        }
        cg.restoreGState()
    }
}
