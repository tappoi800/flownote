import UIKit

/// The memos as the search needs them: a small file a note on this device
/// (Library/Caches/AIMemoWords/<note id>.json), made from the memo file when that is newer. A
/// cache: it can be deleted. Any thread but the main one.
final class AIMemoWords {
    static let shared = AIMemoWords()

    struct Page: Codable {
        /// Heading, contents and search words, normalised, apart from each other (`apart`).
        var keys: String
        var snippet: String
    }

    struct Note: Codable {
        var version = AIMemoWords.version
        /// The memo file's date.
        var memos: Double
        /// By the page's id; none for a blank one.
        var pages: [String: Page] = [:]
    }

    static let apart: Character = "\u{1}"
    private static let version = 1

    private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AIMemoWords")
    private let lock = NSLock()
    /// As many as one search looks into (a question searches several times).
    private var recent = RecentCache<UUID, Note>(limit: AISearch.mostNotes)

    private init() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.recent.removeAll()
            self.lock.unlock()
        }
    }

    /// The notes with memos on this device, and their dates (nothing is read).
    func dates() -> [UUID: Date] {
        guard let memos = AIFolder.memos else { return [:] }
        var found: [UUID: Date] = [:]
        for (name, date) in AIFolder.files(in: memos) {
            if let id = UUID(uuidString: name), let date { found[id] = date }
        }
        return found
    }

    func note(_ id: UUID, date: Date) -> Note? {
        let stamp = date.timeIntervalSince1970
        lock.lock()
        let last = recent[id]
        lock.unlock()
        if let last, last.memos == stamp { return last }
        let place = folder.appendingPathComponent("\(id.uuidString).json")
        let read = (try? Data(contentsOf: place)).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }
        if let read, read.memos == stamp, read.version == Self.version {
            keep(read, id)
            return read
        }
        guard let file = AIMemoStore.shared.file(id) else { return nil }
        let made = Self.made(file, stamp)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(made) { try? data.write(to: place, options: .atomic) }
        keep(made, id)
        return made
    }

    private func keep(_ note: Note, _ id: UUID) {
        lock.lock()
        recent[id] = note
        lock.unlock()
    }

    /// A note's memos were made: ready before anyone asks.
    func prepare(_ id: UUID) {
        guard let url = AIFolder.memos?.appendingPathComponent("\(id.uuidString).json"),
              let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return }
        _ = note(id, date: date)
        // (Hundreds of notes in a night: not all kept in memory.)
        lock.lock()
        recent[id] = nil
        lock.unlock()
    }

    private static func made(_ file: AIMemoFile, _ stamp: Double) -> Note {
        var note = Note(memos: stamp)
        for (page, kept) in file.pages where !kept.memo.isBlank {
            let memo = kept.memo
            let keys = ([memo.heading, memo.content] + memo.words).map(SearchIndex.normalize)
            note.pages[page] = Page(keys: keys.joined(separator: String(apart)), snippet: "\(memo.heading)：\(memo.content)")
        }
        return note
    }
}

extension AIMemoWords.Page {
    /// Which of these words are in it (their numbers).
    func hits(_ words: [String]) -> [Int] {
        let whole = keys as NSString
        let maybe = words.indices.filter { whole.range(of: words[$0], options: .literal).location != NSNotFound }
        guard !maybe.isEmpty else { return [] }
        let parts = keys.split(separator: AIMemoWords.apart).map(String.init)
        return maybe.filter { word in parts.contains { $0.contains(words[word]) } }
    }
}
