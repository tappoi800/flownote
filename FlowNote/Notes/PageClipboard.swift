import Foundation

/// Pages copied from the page list ("コピー"), ready to paste into any note ("ページをペースト"):
/// kept on this device in a folder of their own, so they stay after the app closes, until other
/// pages are copied.
///
///     PageClipboard/
///       clip.json          `PageClip`: the pages (with their ink), templates and attachments
///       pdf/<sha256>.pdf   each PDF the pages use, once
///
/// A new copy is written next to the old one and then put in its place, so a copy that stops
/// half way never leaves a broken clipboard.
struct PageClip: Codable, Equatable {
    struct Page: Codable, Equatable {
        var page: NotePage
        var strokes: [PageStroke]
    }
    /// The ink unit of the note they came from (see `NoteFormat`): strokes are scaled to the
    /// note they are pasted into.
    var unitWidth: Double
    var pages: [Page]
    var templates: [NoteTemplate]
    /// Attachments the pages use; `file` is relative to the clipboard folder.
    var attachments: [NoteAttachment]
    var copied: Date
}

final class PageClipboard {
    static let shared = PageClipboard(folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PageClipboard"), defaults: .standard)
    /// Posted on the main queue when other pages were copied.
    static let changed = Notification.Name("FlowNotePageClipboardChanged")

    let folder: URL
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "flownote.page-clipboard", qos: .userInitiated)
    private var countKey: String { "FlowNote.pageClipCount.\(folder.lastPathComponent)" }

    init(folder: URL, defaults: UserDefaults) {
        self.folder = folder
        self.defaults = defaults
    }

    /// How many pages are ready to paste (0: nothing copied). Known without reading the folder.
    var count: Int { defaults.integer(forKey: countKey) }

    /// What copying needs from the note, taken on the main thread (`NoteDocument.clipSource`).
    struct Source {
        struct Page {
            var page: NotePage
            /// The ink if it is in memory; otherwise read from `inkFile` in the note's folder.
            var strokes: [PageStroke]?
            var inkFile: String?
        }
        struct Attachment {
            var entry: NoteAttachment
            var url: URL
            /// Not saved yet: its contents are still in memory.
            var data: Data?
        }
        var package: URL
        var policy: StoragePolicy
        var unitWidth: Double
        var pages: [Page]
        var templates: [NoteTemplate]
        var attachments: [Attachment]
    }

    /// Copies the pages (reading what is needed in the background); `done` runs on the main queue.
    func copy(_ source: Source, now: Date = Date(), done: @escaping (Error?) -> Void) {
        queue.async { [self] in
            let result = Result { try write(source, now: now) }
            DispatchQueue.main.async {
                switch result {
                case .success(let count):
                    self.defaults.set(count, forKey: self.countKey)
                    NotificationCenter.default.post(name: Self.changed, object: self)
                    done(nil)
                case .failure(let error):
                    done(error)
                }
            }
        }
    }

    private func write(_ source: Source, now: Date) throws -> Int {
        let fm = FileManager.default
        let parent = folder.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let fresh = parent.appendingPathComponent("\(folder.lastPathComponent).new-\(UUID().uuidString)")
        try fm.createDirectory(at: fresh.appendingPathComponent("pdf"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fresh) }
        var attachments: [NoteAttachment] = []
        for item in source.attachments {
            let data = try item.data ?? NoteFileStore.read(item.url, policy: source.policy)
            let hash = item.entry.sha256 ?? NoteDocument.sha256(data)
            let file = "pdf/\(hash).pdf"
            if !fm.fileExists(atPath: fresh.appendingPathComponent(file).path) {
                try data.write(to: fresh.appendingPathComponent(file))
            }
            attachments.append(NoteAttachment(id: item.entry.id, file: file, sha256: hash))
        }
        let pages = try source.pages.map { item -> PageClip.Page in
            let strokes = try item.strokes ?? item.inkFile.map { try NoteFileStore.readInk(at: source.package, file: $0, policy: source.policy) } ?? []
            var page = item.page
            page.ink = nil
            page.history = nil
            return PageClip.Page(page: page, strokes: strokes)
        }
        let clip = PageClip(unitWidth: source.unitWidth, pages: pages, templates: source.templates, attachments: attachments, copied: now)
        try NoteFormat.encoder().encode(clip).write(to: fresh.appendingPathComponent("clip.json"))
        // The new copy takes the old one's place.
        if fm.fileExists(atPath: folder.path) {
            _ = try fm.replaceItemAt(folder, withItemAt: fresh)
        } else {
            try fm.moveItem(at: fresh, to: folder)
        }
        return pages.count
    }

    /// Reads the copied pages and the PDFs they use whose hash is not in `known` (the note
    /// already has those), in the background; `done` runs on the main queue.
    func read(known: Set<String>, done: @escaping (Result<(clip: PageClip, pdfs: [String: Data]), Error>) -> Void) {
        let folder = self.folder
        queue.async {
            let result = Result { () -> (clip: PageClip, pdfs: [String: Data]) in
                let clip = try JSONDecoder().decode(PageClip.self, from: Data(contentsOf: folder.appendingPathComponent("clip.json")))
                var pdfs: [String: Data] = [:]
                for entry in clip.attachments {
                    guard let hash = entry.sha256, !known.contains(hash) else { continue }
                    pdfs[hash] = try Data(contentsOf: folder.appendingPathComponent(entry.file))
                }
                return (clip, pdfs)
            }
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Nothing copied any more (CI: the add-page panel without "ページをペースト").
    func clear() {
        defaults.removeObject(forKey: countKey)
        let folder = self.folder
        queue.async { try? FileManager.default.removeItem(at: folder) }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// Tests: waits until copies and reads in progress have finished.
    func waitForWork() { queue.sync {} }
}
