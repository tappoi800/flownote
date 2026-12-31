import Foundation

/// Where chats and memos are kept: <iCloud container>/AI, beside the Documents folder the notes
/// are in — not in it, so the library and its watcher (documents only) never see them — or this
/// device's Application Support without iCloud. Never in a note.
enum AIFolder {
    /// Posted (main thread) when iCloud brought or took away something in here.
    static let changed = Notification.Name("FlowNoteAIFolderChanged")

    private static let lock = NSLock()
    private static var known: URL?
    /// Files are written and read here, one after another.
    static let queue = DispatchQueue(label: "flownote.ai-files", qos: .userInitiated)

    /// Any thread; nil until `prepare` was over once.
    static var base: URL? {
        lock.lock()
        defer { lock.unlock() }
        return known
    }

    static var chats: URL? { base?.appendingPathComponent("Chats", isDirectory: true) }
    static var memos: URL? { base?.appendingPathComponent("Memos", isDirectory: true) }

    /// Main thread; `ready` on it, once the place is known.
    static func prepare(_ ready: @escaping () -> Void) {
        CloudStorage.shared.prepare { location in
            guard base == nil else { return ready() }
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let local = support.appendingPathComponent("AI", isDirectory: true)
            let place = location.isCloud ? location.root.deletingLastPathComponent().appendingPathComponent("AI", isDirectory: true) : local
            queue.async {
                for name in ["Chats", "Memos"] {
                    let folder = place.appendingPathComponent(name, isDirectory: true)
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    if location.isCloud { bringOver(local.appendingPathComponent(name, isDirectory: true), to: folder) }
                }
                DispatchQueue.main.async {
                    lock.lock()
                    known = place
                    lock.unlock()
                    if location.isCloud { AIFolderWatcher.shared.start() }
                    ready()
                }
            }
        }
    }

    static func prepared() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { prepare { done.resume() } }
        }
    }

    /// iCloud was turned on after some were kept here: they go there (none is written over).
    private static func bringOver(_ local: URL, to folder: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: local.path)) ?? [] where name.hasSuffix(".json") {
            let target = folder.appendingPathComponent(name)
            let there = fm.fileExists(atPath: target.path) || fm.fileExists(atPath: folder.appendingPathComponent(".\(name).icloud").path)
            if !there { try? fm.moveItem(at: local.appendingPathComponent(name), to: target) }
        }
    }

    /// On `queue`: a file written whole.
    static func write(_ data: Data, to url: URL) throws {
        var failed: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &failed) { target in
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            } catch { thrown = error }
        }
        if let thrown { throw thrown }
        if let failed { throw failed }
    }

    /// On `queue`.
    static func remove(_ url: URL) {
        var failed: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &failed) { target in
            try? FileManager.default.removeItem(at: target)
        }
    }

    /// The files in a folder: name without ".json" → its date (nil: not on this device yet).
    static func files(in folder: URL) -> [String: Date?] {
        var found: [String: Date?] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            if name.hasSuffix(".json.icloud"), name.hasPrefix(".") {
                found[String(name.dropFirst().dropLast(".json.icloud".count))] = .some(nil)
            } else if name.hasSuffix(".json") {
                let url = folder.appendingPathComponent(name)
                let date = AILibrary.isHere(url)
                    ? (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date : nil
                found[String(name.dropLast(".json".count))] = .some(date)
            }
        }
        return found
    }
}

/// Follows <container>/AI in iCloud: what other devices wrote is brought down.
private final class AIFolderWatcher {
    static let shared = AIFolderWatcher()
    private var query: NSMetadataQuery?
    private var tokens: [NSObjectProtocol] = []
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()

    /// Main thread.
    func start() {
        guard query == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*.json")
        query.operationQueue = queue
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: queue) { [weak self] _ in
                self?.look(query)
            })
        }
        self.query = query
        query.start()
    }

    private func look(_ query: NSMetadataQuery) {
        query.disableUpdates()
        defer { query.enableUpdates() }
        for index in 0..<query.resultCount {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL, url.path.contains("/AI/") else { continue }
            let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
            if status != NSMetadataUbiquitousItemDownloadingStatusCurrent {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: AIFolder.changed, object: nil) }
    }
}

// MARK: - Chats

struct AIMessage: Codable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    var role: Role
    /// Links to pages are kept with the note's and the page's ids (`AILibrary.linked`).
    var text: String
    var date = Date()
    var seconds: Double?
    var cost: Double?
    var model: String?
    /// Why there is no (whole) answer.
    var error: String?
}

struct AIChat: Codable, Equatable {
    var version = 1
    var id = UUID()
    var title: String
    /// It has a name of its own: by hand, or the AI's (else: its first question).
    var titled: Bool?
    var created = Date()
    var modified = Date()
    var messages: [AIMessage] = []

    /// From the first question.
    static func title(from question: String) -> String {
        let line = question.split(whereSeparator: \.isNewline).first.map(String.init) ?? question
        let words = line.trimmingCharacters(in: .whitespaces)
        return words.count > 40 ? String(words.prefix(40)) + "…" : words
    }
}

/// The conversations, newest first; a file each, <AI folder>/Chats/<id>.json. Main thread.
final class AIChatStore {
    static let shared = AIChatStore()
    /// Posted (main thread) when a chat came, went or changed.
    static let changed = Notification.Name("FlowNoteAIChatsChanged")

    private(set) var chats: [AIChat] = []
    private(set) var isLoaded = false
    /// The files as read or written last.
    private var dates: [UUID: Date] = [:]
    /// Deleted in this run: a file read just before does not bring one back.
    private var deleted = Set<UUID>()
    /// What another device wrote in a chat while a question was under way in it here.
    private var elsewhere: [UUID: AIChat] = [:]
    /// Messages taken out here (answered again, asked in other words): another device's copy of
    /// the chat does not bring them back.
    private var removed = Set<UUID>()
    private var waiters: [() -> Void] = []
    private var reading = false
    private var readAgain = false
    private var token: NSObjectProtocol?

    func chat(_ id: UUID) -> AIChat? { chats.first { $0.id == id } }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func load(_ done: @escaping () -> Void = {}) {
        if isLoaded { return done() }
        waiters.append(done)
        guard token == nil else { return }
        token = NotificationCenter.default.addObserver(forName: AIFolder.changed, object: nil, queue: .main) { [weak self] _ in
            self?.read()
        }
        AIFolder.prepare { self.read() }
    }

    /// Reads what is new in the folder.
    private func read() {
        guard let folder = AIFolder.chats else { return }
        guard !reading else {
            readAgain = true
            return
        }
        reading = true
        let dates = self.dates
        AIFolder.queue.async {
            let files = AIFolder.files(in: folder)
            var fresh: [(AIChat, Date)] = []
            let decoder = Self.decoder()
            for (name, date) in files {
                guard let id = UUID(uuidString: name), let date, dates[id] != date,
                      let data = try? Data(contentsOf: folder.appendingPathComponent("\(name).json")),
                      let chat = try? decoder.decode(AIChat.self, from: data), chat.id == id else { continue }
                fresh.append((chat, date))
            }
            let there = Set(files.keys.compactMap { UUID(uuidString: $0) })
            DispatchQueue.main.async { self.take(fresh, there: there, known: Set(dates.keys)) }
        }
    }

    private func take(_ fresh: [(AIChat, Date)], there: Set<UUID>, known: Set<UUID>) {
        var different = !isLoaded
        for (chat, date) in fresh where !deleted.contains(chat.id) {
            dates[chat.id] = date
            if let index = chats.firstIndex(where: { $0.id == chat.id }) {
                let mine = chats[index]
                // (A name the AI gave it on another device: its date stays.)
                let isNamed = chat.titled == true && mine.titled != true && abs(chat.modified.timeIntervalSince(mine.modified)) < 1
                guard chat.modified > mine.modified || isNamed else { continue }
                // (Being asked in here: put together when it is saved.)
                if AIRunner.shared.isRunning(chat.id) {
                    elsewhere[chat.id] = chat
                    continue
                }
                chats[index] = chat
            } else {
                chats.append(chat)
            }
            different = true
        }
        // Deleted on another device.
        let gone = known.subtracting(there).filter { !AIRunner.shared.isRunning($0) }
        if !gone.isEmpty {
            chats.removeAll { gone.contains($0.id) }
            gone.forEach {
                dates[$0] = nil
                AIKeptStore.remove($0)
            }
            different = true
        }
        if !isLoaded, !there.isEmpty { AIKeptStore.keep(only: there.union(chats.map(\.id))) }
        isLoaded = true
        reading = false
        let waiting = waiters
        waiters = []
        waiting.forEach { $0() }
        if different { tell() }
        if readAgain {
            readAgain = false
            read()
        }
    }

    private func tell() {
        chats.sort { $0.modified > $1.modified }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Puts a chat in (or its new state) and writes it.
    func save(_ chat: AIChat) {
        var chat = chat
        chat.modified = Date()
        if let before = self.chat(chat.id) { removed.formUnion(Set(before.messages.map(\.id)).subtracting(chat.messages.map(\.id))) }
        if let other = elsewhere.removeValue(forKey: chat.id) {
            let mine = Set(chat.messages.map(\.id))
            chat.messages += other.messages.filter { !mine.contains($0.id) && !removed.contains($0.id) && $0.error == nil }
            chat.messages.sort { $0.date < $1.date }
        }
        if let index = chats.firstIndex(where: { $0.id == chat.id }) { chats[index] = chat } else { chats.append(chat) }
        tell()
        let saved = chat
        // (Just after the start the place may not be known yet.)
        AIFolder.prepare { self.write(saved) }
    }

    private func write(_ chat: AIChat) {
        guard let folder = AIFolder.chats, !deleted.contains(chat.id) else { return }
        AIFolder.queue.async {
            guard let data = try? Self.encoder().encode(chat) else { return }
            let url = folder.appendingPathComponent("\(chat.id.uuidString).json")
            guard (try? AIFolder.write(data, to: url)) != nil else { return }
            let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            DispatchQueue.main.async { if self.chat(chat.id) != nil { self.dates[chat.id] = date } }
        }
    }

    func rename(_ id: UUID, to title: String) {
        guard var chat = self.chat(id), !title.isEmpty else { return }
        chat.title = title
        chat.titled = true
        save(chat)
    }

    /// The AI's name for a chat still called `before`: its date and place in the list stay. In
    /// the file only the name is changed (another device may have written more in it).
    @discardableResult
    func give(_ id: UUID, title: String, inPlaceOf before: String) -> Bool {
        guard let index = chats.firstIndex(where: { $0.id == id }), chats[index].titled != true, chats[index].title == before,
              let folder = AIFolder.chats else { return false }
        chats[index].title = title
        chats[index].titled = true
        tell()
        AIFolder.queue.async {
            let url = folder.appendingPathComponent("\(id.uuidString).json")
            guard AILibrary.isHere(url), let data = try? Data(contentsOf: url),
                  var chat = try? Self.decoder().decode(AIChat.self, from: data), chat.titled != true, chat.title == before else { return }
            chat.title = title
            chat.titled = true
            guard let new = try? Self.encoder().encode(chat), (try? AIFolder.write(new, to: url)) != nil else { return }
        }
        return true
    }

    func delete(_ id: UUID) {
        deleted.insert(id)
        elsewhere[id] = nil
        chats.removeAll { $0.id == id }
        dates[id] = nil
        tell()
        AIKeptStore.remove(id)
        guard let folder = AIFolder.chats else { return }
        AIFolder.queue.async { AIFolder.remove(folder.appendingPathComponent("\(id.uuidString).json")) }
    }
}
