import Foundation

/// AIの記録: what each question (or memo making) did — the tools and what was asked of them, the
/// pages looked at, each round's time and tokens, what went wrong. The last 50 of each kind, on this device
/// only (not in iCloud, not in a backup); shared by hand from the settings. Never the key.
final class AILog {
    static let shared = AILog()
    static let limit = 50

    struct Round: Codable {
        var seconds: Double
        var tokens: AIUsage
        var stop: String?
        var error: String?
    }

    struct Tool: Codable {
        var name: String
        var input: String
        var seconds: Double
        var result: String
        var failed: Bool
    }

    struct Entry: Codable, Identifiable {
        var id = UUID()
        var date = Date()
        /// "質問" or "メモ".
        var kind: String
        var title: String
        var model: String
        var rounds: [Round] = []
        var tools: [Tool] = []
        var pages: [String] = []
        var seconds: Double = 0
        var cost: Double = 0
        var error: String?
        /// Memos: requests in all and their tokens (`rounds` has the last of them only).
        var requests: Int?
        var tokens: AIUsage?
    }

    private let queue = DispatchQueue(label: "flownote.ai-log", qos: .utility)
    private var entries: [Entry]?
    private let file: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        file = support.appendingPathComponent("AILog/log.json")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// On `queue`.
    private func loaded() -> [Entry] {
        if let entries { return entries }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let read = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([Entry].self, from: $0) } ?? []
        entries = read
        return read
    }

    /// Newest first; one written before (the same work went on) in its place.
    func add(_ entry: Entry) {
        queue.async {
            let all = [entry] + self.loaded().filter { $0.id != entry.id }
            var counts: [String: Int] = [:]
            let kept = all.filter { one in
                counts[one.kind, default: 0] += 1
                return counts[one.kind, default: 0] <= Self.limit
            }
            self.entries = kept
            self.write(kept)
        }
    }

    private func write(_ kept: [Entry]) {
        var folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        guard let data = try? Self.encoder.encode(kept) else { return }
        try? data.write(to: file, options: .atomic)
    }

    func all(_ done: @escaping ([Entry]) -> Void) {
        queue.async {
            let entries = self.loaded()
            DispatchQueue.main.async { done(entries) }
        }
    }

    func clear() {
        queue.async {
            self.entries = []
            try? FileManager.default.removeItem(at: self.file)
        }
    }

    /// A copy to share (in the temporary folder).
    func export(_ done: @escaping (URL?) -> Void) {
        queue.async {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("FlowNote-AIの記録.json")
            var made: URL?
            if let data = try? Self.encoder.encode(self.loaded()), (try? data.write(to: copy, options: .atomic)) != nil { made = copy }
            DispatchQueue.main.async { done(made) }
        }
    }

    /// One entry as text (the settings' own screen).
    static func text(of entry: Entry) -> String {
        guard let data = try? encoder.encode(entry) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
