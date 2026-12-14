import Foundation

/// Pages copied from the page list ("コピー"), ready to paste into any note ("ページをペースト"):
/// kept on this device in a folder of their own, so they stay after the app closes, until other
/// pages are copied or 24 hours have passed since they were copied (then they are gone, even if
/// the app was closed all that time: checked whenever the clipboard is looked at).
///
///     PageClipboard/
///       clip.json          `PageClip`: the pages (with their ink), templates and attachments
///       pdf/<sha256>.pdf   each PDF the pages use, once
///       images/<sha256>.<ext>  each picture the pages' text boxes and pictures use, once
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
    /// The pictures the pages use (`images/<sha256>.<ext>`, the same name in every note);
    /// missing in copies made before pictures existed.
    var images: [String]? = nil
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
    private var copiedKey: String { "FlowNote.pageClipCopied.\(folder.lastPathComponent)" }
    /// Copied pages are kept this long.
    static let lifetime: TimeInterval = 24 * 60 * 60
    /// The time now (tests move it on).
    var now: () -> Date = { Date() }

    init(folder: URL, defaults: UserDefaults) {
        self.folder = folder
        self.defaults = defaults
    }

    /// How many pages are ready to paste (0: nothing copied, or copied 24 hours ago or more:
    /// then they are thrown away now). Known without reading the folder.
    var count: Int {
        let count = defaults.integer(forKey: countKey)
        guard count > 0 else { return 0 }
        guard let copied = copiedDate, now().timeIntervalSince(copied) < Self.lifetime else {
            clear()
            return 0
        }
        return count
    }

    /// When the pages were copied. Copies made before this was remembered: when their folder
    /// was written.
    private var copiedDate: Date? {
        if let date = defaults.object(forKey: copiedKey) as? Date { return date }
        let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("clip.json").path)
        return attributes?[.modificationDate] as? Date
    }

    /// At launch and when the app comes back: copies 24 hours old go.
    func removeIfExpired() {
        _ = count
    }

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
        /// The note's pictures (read in the background for the pictures the pages use).
        var images: NoteImages? = nil
    }

    /// Copies the pages (reading what is needed in the background); `done` runs on the main queue.
    func copy(_ source: Source, now: Date? = nil, done: @escaping (Error?) -> Void) {
        let now = now ?? self.now()
        queue.async { [self] in
            let result = Result { try write(source, now: now) }
            DispatchQueue.main.async {
                switch result {
                case .success(let count):
                    self.defaults.set(count, forKey: self.countKey)
                    self.defaults.set(now, forKey: self.copiedKey)
                    NotificationCenter.default.post(name: Self.changed, object: self)
                    done(nil)
                case .failure(let error):
                    done(error)
                }
            }
        }
    }

    /// The copied pages in memory, and each PDF they use by its hash and each picture by its file
    /// name (`images/...`; read in the background): what is written to the clipboard, and what
    /// moving pages to another note pastes there.
    static func make(_ source: Source, now: Date) throws -> (clip: PageClip, pdfs: [String: Data]) {
        var attachments: [NoteAttachment] = []
        var pdfs: [String: Data] = [:]
        for item in source.attachments {
            let data = try item.data ?? NoteFileStore.read(item.url, policy: source.policy)
            let hash = item.entry.sha256 ?? NoteDocument.sha256(data)
            pdfs[hash] = data
            attachments.append(NoteAttachment(id: item.entry.id, file: "pdf/\(hash).pdf", sha256: hash))
        }
        let pages = try source.pages.map { item -> PageClip.Page in
            let strokes = try item.strokes ?? item.inkFile.map { try NoteFileStore.readInk(at: source.package, file: $0, policy: source.policy) } ?? []
            var page = item.page
            page.ink = nil
            page.history = nil
            return PageClip.Page(page: page, strokes: strokes)
        }
        // Pictures: the files go with the pages.
        var pictures: [String] = []
        for file in Set(pages.flatMap { $0.strokes.compactMap(\.e?.image) }).sorted() {
            guard let data = source.images?.data(file) else { continue }
            pdfs[file] = data
            pictures.append(file)
        }
        var clip = PageClip(unitWidth: source.unitWidth, pages: pages, templates: source.templates, attachments: attachments, copied: now)
        clip.images = pictures.isEmpty ? nil : pictures
        return (clip, pdfs)
    }

    private func write(_ source: Source, now: Date) throws -> Int {
        let fm = FileManager.default
        let parent = folder.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let fresh = parent.appendingPathComponent("\(folder.lastPathComponent).new-\(UUID().uuidString)")
        try fm.createDirectory(at: fresh.appendingPathComponent("pdf"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fresh) }
        let (clip, pdfs) = try Self.make(source, now: now)
        for (key, data) in pdfs {
            if key.hasPrefix(NoteImages.directory + "/") {
                try fm.createDirectory(at: fresh.appendingPathComponent(NoteImages.directory), withIntermediateDirectories: true)
                try data.write(to: fresh.appendingPathComponent(key))
            } else {
                try data.write(to: fresh.appendingPathComponent("pdf/\(key).pdf"))
            }
        }
        try NoteFormat.encoder().encode(clip).write(to: fresh.appendingPathComponent("clip.json"))
        // The new copy takes the old one's place.
        if fm.fileExists(atPath: folder.path) {
            _ = try fm.replaceItemAt(folder, withItemAt: fresh)
        } else {
            try fm.moveItem(at: fresh, to: folder)
        }
        return clip.pages.count
    }

    /// Reads the copied pages and the PDFs they use whose hash is not in `known` (the note
    /// already has those), in the background; `done` runs on the main queue.
    func read(known: Set<String>, done: @escaping (Result<(clip: PageClip, pdfs: [String: Data]), Error>) -> Void) {
        let folder = self.folder
        guard count > 0 else {
            DispatchQueue.main.async { done(.failure(CocoaError(.fileNoSuchFile))) }
            return
        }
        queue.async {
            let result = Result { () -> (clip: PageClip, pdfs: [String: Data]) in
                let clip = try JSONDecoder().decode(PageClip.self, from: Data(contentsOf: folder.appendingPathComponent("clip.json")))
                var pdfs: [String: Data] = [:]
                for entry in clip.attachments {
                    guard let hash = entry.sha256, !known.contains(hash) else { continue }
                    pdfs[hash] = try Data(contentsOf: folder.appendingPathComponent(entry.file))
                }
                for file in clip.images ?? [] {
                    pdfs[file] = try Data(contentsOf: folder.appendingPathComponent(file))
                }
                return (clip, pdfs)
            }
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Nothing copied any more (24 hours passed; CI: the add-page panel without "ページをペースト").
    func clear() {
        defaults.removeObject(forKey: countKey)
        defaults.removeObject(forKey: copiedKey)
        let folder = self.folder
        queue.async { try? FileManager.default.removeItem(at: folder) }
        // Told afterwards: `count` may be read while a screen is being built.
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
    }

    /// Tests: waits until copies and reads in progress have finished.
    func waitForWork() { queue.sync {} }
}
