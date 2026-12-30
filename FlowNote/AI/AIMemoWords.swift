import Foundation

/// Every note's memos as the search needs them, in one file on this device
/// (Library/Caches/AIMemoSearch/words.bin): read where it lies (mapped), looked through whole for
/// each search. A cache: it can be deleted, and is made again from the memo files.
///
/// - `update` looks at the memo files' dates and reads those that changed; what a note has now is
///   put at the end of the file (its last record counts). The file is written anew, without what is
///   old, when more than half of it is.
/// - All of it on a queue of its own; never waited for by the main thread.
final class AIMemoWords {
    static let shared = AIMemoWords()

    /// A page of a note with some of the words.
    struct Hit {
        var page: UUID
        var words: UInt64
        fileprivate var snippet: Range<Int>
    }

    /// A note's pages with some of the words.
    struct Found {
        fileprivate var pages: Data
        var hits: [Hit]

        func snippet(_ hit: Hit) -> String {
            pages.withUnsafeBytes { String(decoding: $0[hit.snippet], as: UTF8.self) }
        }
    }

    private struct Entry {
        /// The memo file's date.
        var stamp: Double
        /// Page after page: id (16), lengths of the words and of the snippet (4 each), both as UTF-8.
        /// The words: heading, contents and search words, normalised, a byte 1 between them.
        var pages: Data
    }

    private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AIMemoSearch")
    private var url: URL { folder.appendingPathComponent("words.bin") }
    private let queue = DispatchQueue(label: "flownote.ai-memo-words", qos: .utility)

    private let lock = NSLock()
    /// Changed on `queue` only.
    private var entries: [UUID: Entry] = [:]
    private var asked = 0
    private var done = 0
    private var hurried = 0

    // On `queue`.
    private var isLoaded = false
    /// The file's length as far as it is whole.
    private var length = 0
    /// Put at the end since the file was mapped (these are in memory).
    private var added = 0
    /// Memo files that could not be read, as they were then.
    private var unreadable: [UUID: Double] = [:]

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - Keeping up

    /// Looks for memo files that changed, in the background; returns a ticket for `isDone`.
    /// `soon`: a search waits for it.
    @discardableResult
    func update(soon: Bool = false) -> Int {
        let ticket = locked { () -> Int in
            asked += 1
            if soon { hurried += 1 }
            return asked
        }
        queue.async(qos: soon ? .userInitiated : .utility, flags: soon ? .enforceQoS : []) {
            self.look()
            self.locked {
                self.done = max(self.done, ticket)
                if soon { self.hurried -= 1 }
            }
        }
        return ticket
    }

    func isDone(_ ticket: Int) -> Bool { locked { done >= ticket } }

    /// A note's memos were made: ready before anyone asks.
    func prepare(_ id: UUID) {
        queue.async {
            guard let file = AIFolder.memos?.appendingPathComponent("\(id.uuidString).json"), let stamp = Self.stamp(file) else { return }
            self.load()
            guard self.entries[id]?.stamp != stamp, case .pages(let pages) = Self.read(file) else { return }
            self.put([(id, Entry(stamp: stamp, pages: pages))], gone: [])
        }
    }

    private static func stamp(_ file: URL) -> Double? {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return nil }
        return Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
    }

    private func look() {
        guard let memos = AIFolder.memos, let names = try? FileManager.default.contentsOfDirectory(atPath: memos.path) else { return }
        load()
        var there = Set<UUID>()
        var changed: [(id: UUID, file: URL, stamp: Double)] = []
        for name in names {
            // (Only in iCloud: what was read of it before stays.)
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                if let id = UUID(uuidString: String(name.dropFirst().dropLast(".json.icloud".count))) { there.insert(id) }
                continue
            }
            guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(".json".count))) else { continue }
            there.insert(id)
            let file = memos.appendingPathComponent(name)
            guard let stamp = Self.stamp(file), entries[id]?.stamp != stamp, unreadable[id] != stamp else { continue }
            changed.append((id, file, stamp))
        }
        let gone = entries.keys.filter { !there.contains($0) }
        if !gone.isEmpty { put([], gone: gone) }
        var rest = changed[...]
        while !rest.isEmpty {
            let batch = Array(rest.prefix(32))
            rest = rest.dropFirst(32)
            let read: [Read]
            if locked({ hurried > 0 }) {
                read = AINeedles.together(batch.count) { Self.read(batch[$0].file) }
            } else {
                read = batch.map { one in autoreleasepool { Self.read(one.file) } }
            }
            var new: [(UUID, Entry)] = []
            for (one, result) in zip(batch, read) {
                switch result {
                case .pages(let pages): new.append((one.id, Entry(stamp: one.stamp, pages: pages)))
                case .unreadable: unreadable[one.id] = one.stamp
                case .away: break
                }
            }
            if !new.isEmpty { put(new, gone: []) }
        }
    }

    // MARK: - A memo file

    private enum Read {
        case pages(Data)
        /// Not on this device yet.
        case away
        case unreadable
    }

    /// Of `AIMemoFile`, only what is needed.
    private struct Memos: Decodable {
        struct Page: Decodable { var memo: AIMemo }
        var pages: [String: Page]
    }

    private static func read(_ file: URL) -> Read {
        guard AILibrary.isHere(file), let data = try? Data(contentsOf: file) else { return .away }
        guard let memos = try? JSONDecoder().decode(Memos.self, from: data) else { return .unreadable }
        var pages = Data()
        for (name, page) in memos.pages where !page.memo.isBlank {
            guard let id = UUID(uuidString: name) else { continue }
            let memo = page.memo
            let parts = ([memo.heading, memo.content] + memo.words).map(SearchIndex.normalize)
            let words = Data(parts.joined(separator: "\u{1}").utf8)
            let snippet = Data("\(memo.heading)：\(memo.content)".utf8)
            append(id.uuid, to: &pages)
            append(UInt32(words.count), to: &pages)
            append(UInt32(snippet.count), to: &pages)
            pages.append(words)
            pages.append(snippet)
        }
        return .pages(pages)
    }

    private static func append<T>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
    }

    // MARK: - The file
    //
    // 8 bytes of `mark`, then records: length of the pages (4), note id (16), stamp (8; below 0:
    // the note has none any more), the pages, `end` (4). One cut short (the app ended) and what
    // follows it do not count and are written over.

    private static let mark: UInt64 = 0x3130_574D_4E46_4C46
    private static let end: UInt32 = 0x0D0A_4E46
    private static let head = 28

    private static func record(_ id: UUID, _ entry: Entry) -> Data {
        var data = Data(capacity: head + entry.pages.count + 4)
        append(UInt32(entry.pages.count), to: &data)
        append(id.uuid, to: &data)
        append(entry.stamp, to: &data)
        data.append(entry.pages)
        append(end, to: &data)
        return data
    }

    private func load() {
        guard !isLoaded else { return }
        isLoaded = true
        // (Build 124's, a file a note.)
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent().appendingPathComponent("AIMemoWords"))
        map()
    }

    /// Takes what the file has (mapped: its contents are read as they are looked through).
    private func map() {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return }
        var found: [UUID: Entry] = [:]
        var whole = 0
        data.withUnsafeBytes { raw in
            guard raw.count >= 8, raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self) == Self.mark else { return }
            whole = 8
            while whole + Self.head + 4 <= raw.count {
                let size = Int(raw.loadUnaligned(fromByteOffset: whole, as: UInt32.self))
                let from = whole + Self.head, to = from + size
                guard to + 4 <= raw.count, raw.loadUnaligned(fromByteOffset: to, as: UInt32.self) == Self.end,
                      Self.isSound(UnsafeRawBufferPointer(rebasing: raw[from..<to])) else { break }
                let id = UUID(uuid: raw.loadUnaligned(fromByteOffset: whole + 4, as: uuid_t.self))
                let stamp = raw.loadUnaligned(fromByteOffset: whole + 20, as: Double.self)
                found[id] = stamp < 0 ? nil : Entry(stamp: stamp, pages: data[from..<to])
                whole = to + 4
            }
        }
        length = whole
        added = 0
        // (Mapped again: what could not be written stays as it is in memory.)
        locked { entries.merge(found) { mine, theirs in mine.stamp == theirs.stamp ? theirs : mine } }
    }

    /// The pages' lengths fit (they are not looked at again).
    private static func isSound(_ pages: UnsafeRawBufferPointer) -> Bool {
        var at = 0
        while at < pages.count {
            guard at + 24 <= pages.count else { return false }
            let words = Int(pages.loadUnaligned(fromByteOffset: at + 16, as: UInt32.self))
            let snippet = Int(pages.loadUnaligned(fromByteOffset: at + 20, as: UInt32.self))
            at += 24 + words + snippet
        }
        return at == pages.count
    }

    private func put(_ new: [(UUID, Entry)], gone: [UUID]) {
        locked {
            for (id, entry) in new { entries[id] = entry }
            for id in gone { entries[id] = nil }
        }
        var data = Data()
        for (id, entry) in new { data.append(Self.record(id, entry)) }
        for id in gone { data.append(Self.record(id, Entry(stamp: -1, pages: Data()))) }
        let used = entries.values.reduce(8) { $0 + Self.head + $1.pages.count + 4 }
        guard length >= 8, length + data.count < used * 2 + 1_000_000, write(data) else { return writeAnew() }
        if added > 4_000_000 { map() }
    }

    /// At the end of the file. False: it is not there as it was.
    private func write(_ data: Data) -> Bool {
        guard let file = try? FileHandle(forUpdating: url) else { return false }
        defer { try? file.close() }
        do {
            guard try file.seekToEnd() >= UInt64(length) else { return false }
            try file.truncate(atOffset: UInt64(length))
            try file.seek(toOffset: UInt64(length))
            try file.write(contentsOf: data)
        } catch { return false }
        length += data.count
        added += data.count
        return true
    }

    /// The whole file, with what counts now. (When it cannot be written, all stays in memory and is
    /// tried again with the next memos.)
    private func writeAnew() {
        let fm = FileManager.default
        let new = folder.appendingPathComponent("words.new")
        length = 0
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var start = Data()
            Self.append(Self.mark, to: &start)
            try start.write(to: new)
            let file = try FileHandle(forWritingTo: new)
            defer { try? file.close() }
            try file.seekToEnd()
            for (id, entry) in entries { try file.write(contentsOf: Self.record(id, entry)) }
        } catch {
            try? fm.removeItem(at: new)
            return
        }
        // (What is mapped of the old file stays readable until it is let go.)
        guard rename(new.path, url.path) == 0 else { return }
        map()
    }

    // MARK: - Searching

    /// The pages of these notes whose memos have some of the words. Every memo is looked through,
    /// on all cores.
    func search(_ needles: AINeedles, among ids: Set<UUID>) -> [UUID: Found] {
        let all = locked { entries }.filter { !$0.value.pages.isEmpty && ids.contains($0.key) }.map { ($0.key, $0.value.pages) }
        let pieces = AINeedles.pieces(all.count)
        let found = AINeedles.together(pieces.count) { piece -> [(UUID, Found)] in
            var found: [(UUID, Found)] = []
            for (id, pages) in all[pieces[piece]] {
                let hits = Self.hits(needles, pages)
                if !hits.isEmpty { found.append((id, Found(pages: pages, hits: hits))) }
            }
            return found
        }
        return Dictionary(found.joined(), uniquingKeysWith: { first, _ in first })
    }

    private static func hits(_ needles: AINeedles, _ pages: Data) -> [Hit] {
        pages.withUnsafeBytes { raw -> [Hit] in
            var hits: [Hit] = []
            var at = 0
            while at + 24 <= raw.count {
                let from = at + 24
                let middle = from + Int(raw.loadUnaligned(fromByteOffset: at + 16, as: UInt32.self))
                let to = middle + Int(raw.loadUnaligned(fromByteOffset: at + 20, as: UInt32.self))
                let mask = needles.mask(UnsafeRawBufferPointer(rebasing: raw[from..<middle]))
                if mask != 0 {
                    let page = UUID(uuid: raw.loadUnaligned(fromByteOffset: at, as: uuid_t.self))
                    hits.append(Hit(page: page, words: mask, snippet: middle..<to))
                }
                at = to
            }
            return hits
        }
    }
}
