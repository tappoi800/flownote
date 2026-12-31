import Foundation

/// A conversation as it was sent to the API, to the letter: the system text (with the tree of the
/// notes), the tools, and of every question the tool calls, their results, the pages' pictures and
/// the thinking. The next question is only added at its end (the API's cache, and its check of the
/// thinking, need all before it unchanged). On this device only; the key is never in it.
struct AIKept {
    /// A note as the AI was told of it last; its number is its place in the list (from 1).
    struct Known: Codable, Equatable {
        /// nil: only in iCloud then.
        var id: UUID?
        /// Its folder and file name.
        var place: String
        var title: String
        var folder: String
        var pages: Int?
        /// It was not there any more.
        var gone: Bool?
    }

    struct Change: Codable {
        var number: Int
        var note: Known
    }

    /// A page the AI looked at.
    struct Seen: Codable {
        var note: UUID
        var page: UUID
        /// Its number then (from 1; 0: it was gone).
        var number: Int
        /// What was on it (`AILibrary.look(of:)`).
        var look: String
    }

    /// What is known of a question beside its messages.
    struct Facts: Codable {
        var question: UUID
        /// The answer's message (nil: none came).
        var answer: UUID?
        /// Everything of it is here; else only its words.
        var isWhole: Bool
        /// The notes that were different when it was asked, and the pages looked at until then
        /// that were, and those looked at for it.
        var changes: [Change] = []
        var seen: [Seen] = []
        /// What was searched for, and the pages looked at, in words.
        var searched: [String] = []
        var viewed: [String] = []
    }

    struct Turn {
        var facts: Facts
        var messages: [[String: Any]]

        /// Only the words from now on, and in short what was looked up.
        mutating func shorten() {
            guard facts.isWhole else { return }
            facts.isWhole = false
            var asked = (messages.first?["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }
            var looked: [String] = []
            if !facts.searched.isEmpty { looked.append("調べた言葉：" + facts.searched.prefix(40).joined(separator: "、")) }
            if !facts.viewed.isEmpty { looked.append("見たページ：" + facts.viewed.prefix(40).joined(separator: "、")) }
            if !looked.isEmpty {
                let text = "（アプリの記録。この質問で調べた中身は省いた。要るときは調べ直す。" + looked.joined(separator: "。") + "）"
                asked.append(["type": "text", "text": text])
            }
            let answer = messages.last?["content"] as? [[String: Any]] ?? []
            let words = answer.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            messages = [["role": "user", "content": asked]]
            if !words.isEmpty { messages.append(["role": "assistant", "content": [["type": "text", "text": words]]]) }
        }
    }

    private struct Head: Codable {
        var version = 1
        var notes: [Known]
        var ratio: Double
        var turns: [Facts]
    }

    let system: [[String: Any]]
    let tools: [[String: Any]]
    /// The notes in the system text's tree.
    private let notes: [Known]
    private(set) var turns: [Turn] = []
    /// The API's count of tokens to `Size`'s guess, as the last answer showed it.
    private var ratio = 1.0

    init(system: [[String: Any]], tools: [[String: Any]], notes: [Known]) {
        self.system = system
        self.tools = tools
        self.notes = notes
    }

    // MARK: What the AI knows

    /// The notes as the AI was told of them, up to the last question.
    var known: [Known] {
        var all = notes
        for change in turns.flatMap(\.facts.changes) {
            if all.indices.contains(change.number - 1) {
                all[change.number - 1] = change.note
            } else if change.number == all.count + 1 {
                all.append(change.note)
            }
        }
        return all
    }

    /// The pages looked at, each as it was last.
    var seen: [Seen] {
        var last: [[UUID]: Seen] = [:]
        var order: [[UUID]] = []
        for page in turns.flatMap(\.facts.seen) {
            // (A copy of a note has the same pages' ids.)
            let key = [page.note, page.page]
            if last[key] == nil { order.append(key) }
            last[key] = page
        }
        return order.compactMap { last[$0] }
    }

    var hasWhole: Bool { turns.contains { $0.facts.isWhole } }

    // MARK: Questions

    /// A conversation's questions, each with what came of it.
    static func questions(of chat: AIChat) -> [(question: AIMessage, answers: [AIMessage])] {
        var all: [(question: AIMessage, answers: [AIMessage])] = []
        for message in chat.messages {
            if message.role == .user {
                all.append((message, []))
            } else if !all.isEmpty {
                all[all.count - 1].answers.append(message)
            }
        }
        return all
    }

    /// Only the questions that are still in the conversation as they were, before its last one
    /// (which is being asked); from the first that is not, all go. nil: none is left.
    func matching(_ chat: AIChat) -> AIKept? {
        let before = Self.questions(of: chat).dropLast()
        var same = 0
        for (turn, now) in zip(turns, before) {
            guard turn.facts.question == now.question.id, turn.facts.answer == now.answers.last?.id else { break }
            same += 1
        }
        guard same > 0 else { return nil }
        var kept = self
        kept.turns = Array(turns.prefix(same))
        return kept
    }

    /// The questions before the last that are not in here (of another device, from before, or
    /// without an answer): their words. `text`: an answer's words as the AI writes them.
    mutating func addWords(of chat: AIChat, text: (String) -> String) {
        for (question, answers) in Self.questions(of: chat).dropLast().dropFirst(turns.count) {
            var messages: [[String: Any]] = [["role": "user", "content": [["type": "text", "text": question.text]]]]
            for answer in answers where !answer.text.isEmpty {
                messages.append(["role": "assistant", "content": [["type": "text", "text": text(answer.text)]]])
            }
            turns.append(Turn(facts: Facts(question: question.id, answer: answers.last?.id, isWhole: false), messages: messages))
        }
    }

    mutating func add(_ facts: Facts, _ messages: [[String: Any]]) { turns.append(Turn(facts: facts, messages: messages)) }

    /// The last question's answer got its place in the conversation.
    mutating func answered(by message: UUID) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].facts.answer = message
    }

    /// Everything before the question being asked. The place up to which the last whole question
    /// was in the API's cache is marked (it looks back only so many blocks by itself).
    var messages: [[String: Any]] {
        var all: [[String: Any]] = []
        let last = turns.lastIndex { $0.facts.isWhole }
        for (index, turn) in turns.enumerated() {
            var messages = turn.messages
            if index == last, let place = messages.lastIndex(where: { $0["role"] as? String == "user" }),
               var content = messages[place]["content"] as? [[String: Any]], !content.isEmpty {
                content[content.count - 1]["cache_control"] = ["type": "ephemeral"]
                messages[place]["content"] = content
            }
            all += messages
        }
        return all
    }

    // MARK: How much it is

    /// About how much a request is.
    private struct Size {
        var tokens = 0.0
        var bytes = 0
        var pictures = 0

        init(tokens: Double = 0, bytes: Int = 0, pictures: Int = 0) {
            self.tokens = tokens
            self.bytes = bytes
            self.pictures = pictures
        }

        mutating func add(_ value: Any) {
            if let text = value as? String {
                let count = text.utf8.count
                bytes += count
                tokens += Double(count) / 3
            } else if let item = value as? [String: Any] {
                switch item["type"] as? String {
                case "image":
                    let source = item["source"] as? [String: Any]
                    bytes += (source?["data"] as? String)?.utf8.count ?? 0
                    tokens += 1300
                    pictures += 1
                case "thinking", "redacted_thinking":
                    let count = item.values.reduce(0) { $0 + (($1 as? String)?.utf8.count ?? 0) }
                    bytes += count
                    tokens += Double(count) / 5
                default:
                    for (key, part) in item {
                        bytes += key.utf8.count + 6
                        tokens += 1
                        add(part)
                    }
                }
            } else if let list = value as? [Any] {
                for part in list { add(part) }
            } else {
                bytes += 6
                tokens += 1
            }
        }

        func isOver(_ most: Size) -> Bool { tokens > most.tokens || bytes > most.bytes || pictures > most.pictures }
        var half: Size { Size(tokens: tokens / 2, bytes: bytes / 2, pictures: pictures / 2) }
    }

    private func guess(with asked: [[String: Any]]) -> Size {
        var size = Size()
        size.add(system)
        size.add(tools)
        for turn in turns { size.add(turn.messages) }
        size.add(asked)
        return size
    }

    /// The API counted this many tokens for all this with `asked`.
    mutating func counted(_ tokens: Int, with asked: [[String: Any]]) {
        let guessed = guess(with: asked).tokens
        guard tokens > 0, guessed > 0 else { return }
        ratio = min(max(Double(tokens) / guessed, 0.3), 3)
    }

    /// Too much for the model with `asked`: the oldest questions keep only their words, down to
    /// about half of what may be sent (seldom and much at once: each time the cache is lost); the
    /// last question before this one only when it does not fit otherwise. The thinking after them
    /// goes too, all of it: the API takes it only behind the very words it came after.
    /// (`more`: tokens it will probably grow by before the answer is there.)
    mutating func fit(_ model: AIModel, asked: inout [[String: Any]], more: Double) {
        // (The API takes 128 MB and 600 pictures.)
        let most = Size(tokens: Double(model.mostSent), bytes: 60_000_000, pictures: 500)
        func size() -> Size {
            var size = guess(with: asked)
            size.tokens = size.tokens * ratio + more
            return size
        }
        var now = size()
        guard hasWhole, now.isOver(most) else { return }
        for index in turns.indices where turns[index].facts.isWhole {
            guard now.isOver(index == turns.count - 1 ? most : most.half) else { break }
            turns[index].shorten()
            now = size()
        }
        for index in turns.indices { turns[index].messages = Self.withoutThinking(turns[index].messages) }
        asked = Self.withoutThinking(asked)
    }

    private static func withoutThinking(_ messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { message in
            guard message["role"] as? String == "assistant", let content = message["content"] as? [[String: Any]] else { return message }
            var message = message
            message["content"] = content.filter { !["thinking", "redacted_thinking"].contains($0["type"] as? String ?? "") }
            return message
        }
    }

    // MARK: As a file

    func data() throws -> Data {
        let head = Head(notes: notes, ratio: ratio, turns: turns.map(\.facts))
        let whole: [String: Any] = [
            "head": try JSONSerialization.jsonObject(with: JSONEncoder().encode(head)), "system": system, "tools": tools,
            "messages": turns.map(\.messages),
        ]
        return try AIClient.json(whole)
    }

    /// nil: not in this form.
    init?(_ data: Data) {
        guard let whole = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let told = whole["head"],
              let head = (try? JSONSerialization.data(withJSONObject: told)).flatMap({ try? JSONDecoder().decode(Head.self, from: $0) }),
              head.version == 1, let system = whole["system"] as? [[String: Any]], let tools = whole["tools"] as? [[String: Any]],
              let messages = whole["messages"] as? [[[String: Any]]], messages.count == head.turns.count else { return nil }
        self.init(system: system, tools: tools, notes: head.notes)
        ratio = head.ratio
        turns = zip(head.turns, messages).map { Turn(facts: $0, messages: $1) }
    }
}

extension AIModel {
    /// Tokens sent at most before earlier questions are made short. (Haiku: over 100,000 all of
    /// it costs five times as much.)
    var mostSent: Int {
        switch self {
        case .haiku: return 90_000
        case .sonnet: return 150_000
        }
    }
}

/// `AIKept` of each conversation, a file each: this device only (not in iCloud, not in a backup),
/// 500 MB at most in all; without its file a conversation goes on with its words.
enum AIKeptStore {
    static let most = 500_000_000
    /// All reading and writing, one after another.
    private static let queue = DispatchQueue(label: "flownote.ai-kept", qos: .userInitiated)
    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIKept", isDirectory: true)

    private static func file(_ chat: UUID) -> URL { folder.appendingPathComponent("\(chat.uuidString).json") }

    private static func read(_ chat: UUID) -> AIKept? {
        autoreleasepool { (try? Data(contentsOf: file(chat))).flatMap { AIKept($0) } }
    }

    private static func write(_ kept: AIKept, _ chat: UUID) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var place = folder
            try? place.setResourceValues(values)
        }
        let isWritten = autoreleasepool { () -> Bool in
            guard let data = try? kept.data(), data.count <= most else { return false }
            return (try? data.write(to: file(chat), options: .atomic)) != nil
        }
        // (An older one would not fit the conversation any more.)
        if !isWritten { try? fm.removeItem(at: file(chat)) }
        makeRoom(for: chat)
    }

    /// Over 500 MB in all: the conversations asked in longest ago go first.
    private static func makeRoom(for chat: UUID) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        var all = files.map { url -> (url: URL, size: Int, date: Date) in
            let values = try? url.resourceValues(forKeys: keys)
            return (url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
        }
        var sum = all.reduce(0) { $0 + $1.size }
        guard sum > most else { return }
        all.sort { $0.date < $1.date }
        for one in all where sum > most && one.url.lastPathComponent != file(chat).lastPathComponent {
            try? FileManager.default.removeItem(at: one.url)
            sum -= one.size
        }
    }

    static func load(_ chat: UUID) async -> AIKept? {
        await withCheckedContinuation { (done: CheckedContinuation<AIKept?, Never>) in
            queue.async { done.resume(returning: read(chat)) }
        }
    }

    static func save(_ kept: AIKept, for chat: UUID) {
        queue.async { write(kept, chat) }
    }

    /// Questions were taken out of a conversation: what was looked up for them goes too.
    static func trim(to chat: AIChat) {
        queue.async {
            guard let kept = read(chat.id) else { return }
            guard let left = kept.matching(chat) else { return remove(file(chat.id)) }
            if left.turns.count < kept.turns.count { write(left, chat.id) }
        }
    }

    private static func remove(_ file: URL) { try? FileManager.default.removeItem(at: file) }

    /// The conversation was deleted.
    static func remove(_ chat: UUID) {
        queue.async { remove(file(chat)) }
    }

    /// Conversations deleted while the app was not running (on another device).
    static func keep(only chats: Set<UUID>) {
        guard !chats.isEmpty else { return }
        queue.async {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                guard let id = UUID(uuidString: String(name.prefix(36))), !chats.contains(id) else { continue }
                remove(folder.appendingPathComponent(name))
            }
        }
    }
}
