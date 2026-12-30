import CryptoKit
import UIKit

/// What the AI wrote down of one page, to find it again.
struct AIMemo: Codable, Equatable {
    var heading: String
    var content: String
    var kind: String
    var state: String
    var words: [String]

    static let kinds = ["定義", "定理", "証明", "例", "演習", "計算", "講義資料", "その他"]
    static let states = ["完成", "途中", "見出しだけ", "白紙"]
    static let blank = AIMemo(heading: "", content: "", kind: "その他", state: "白紙", words: [])
    var isBlank: Bool { state == "白紙" && heading.isEmpty && content.isEmpty }
}

/// A note's memos: <AI folder>/Memos/<note id>.json.
struct AIMemoFile: Codable {
    struct Page: Codable {
        /// The page's contents when it was looked at (`AIMemoFile.hash`).
        var hash: String
        var memo: AIMemo
        var model: String
        var date: Date
    }

    var version = 1
    var note: UUID
    /// By the page's id.
    var pages: [String: Page] = [:]

    /// What a page shows, as a hash: its ink file (a new one each time it is written on), what is
    /// behind it and over it, its size.
    static func hash(_ page: NotePage, _ toc: NoteTOC) -> String {
        func sha(_ id: UUID?) -> String {
            guard let id, let entry = toc.attachments.first(where: { $0.id == id }) else { return "" }
            return entry.sha256 ?? entry.file
        }
        var parts: [String] = [page.ink ?? "", page.background.kind.rawValue, "\(page.width)x\(page.height)"]
        if page.background.kind == .pdf {
            parts += [sha(page.background.attachment), "\(page.background.page ?? 0)"]
        } else {
            let template = toc.template(page.background.template)
            parts += [sha(template?.attachment), "\(template?.page ?? 0)"]
        }
        if let overlay = page.overlay { parts += [sha(overlay.attachment), "\(overlay.page)"] }
        parts += page.images ?? []
        let digest = SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Nothing on it but paper.
    static func isBlank(_ page: NotePage, _ toc: NoteTOC) -> Bool {
        guard page.ink == nil, page.overlay == nil, page.background.kind != .pdf else { return false }
        return toc.template(page.background.template)?.attachment == nil
    }
}

/// The memos on this device, read when asked for. Any thread but the main one (it reads files).
final class AIMemoStore {
    static let shared = AIMemoStore()
    private let lock = NSLock()
    private var kept: [UUID: (date: Date, file: AIMemoFile)] = [:]

    private static func coders() -> (JSONEncoder, JSONDecoder) {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        decoder.dateDecodingStrategy = .iso8601
        return (encoder, decoder)
    }

    private func url(_ note: UUID) -> URL? { AIFolder.memos?.appendingPathComponent("\(note.uuidString).json") }

    func file(_ note: UUID) -> AIMemoFile? {
        guard let url = self.url(note), AILibrary.isHere(url),
              let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return nil }
        lock.lock()
        let last = kept[note]
        lock.unlock()
        if let last, last.date == date { return last.file }
        guard let data = try? Data(contentsOf: url), let file = try? Self.coders().1.decode(AIMemoFile.self, from: data) else { return nil }
        lock.lock()
        kept[note] = (date, file)
        lock.unlock()
        return file
    }

    /// The memo file of a note is somewhere but not on this device yet (asked for).
    func isAway(_ note: UUID) -> Bool {
        guard let url = self.url(note) else { return true }
        let standIn = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        var info = stat()
        guard lstat(url.path, &info) == 0 || lstat(standIn.path, &info) == 0, !AILibrary.isHere(url) else { return false }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return true
    }

    struct NotHere: LocalizedError {
        var errorDescription: String? { "前のメモがまだこの端末に届いていません。少し待ってからもう一度試してください" }
    }

    /// A note's memos before they are added to; nil only when it has none anywhere. Those still
    /// in iCloud are waited for (not the main thread); throws when they do not come or cannot be
    /// read: nothing may be written over them.
    func whole(_ note: UUID) throws -> AIMemoFile? {
        guard let url = self.url(note) else { throw NotHere() }
        let standIn = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        for turn in 0..<40 {
            var info = stat()
            if lstat(url.path, &info) != 0, lstat(standIn.path, &info) != 0 { return nil }
            if let file = self.file(note) { return file }
            if AILibrary.isHere(url) { throw NotHere() }
            if turn == 0 { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw NotHere()
    }

    /// Every note that has memos here.
    func all() -> [UUID: AIMemoFile] {
        guard let folder = AIFolder.memos else { return [:] }
        var found: [UUID: AIMemoFile] = [:]
        for name in AIFolder.files(in: folder).keys {
            if let id = UUID(uuidString: name), let file = self.file(id) { found[id] = file }
        }
        return found
    }

    func write(_ file: AIMemoFile) throws {
        guard let url = self.url(file.note) else { return }
        let data = try Self.coders().0.encode(file)
        try AIFolder.queue.sync { try AIFolder.write(data, to: url) }
    }
}
