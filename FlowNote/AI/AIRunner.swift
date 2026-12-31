import UIKit

/// One question being looked into (or just ended: its band stays until it is put away). Main thread.
final class AIRun {
    enum State: Equatable {
        case working
        /// `found`: the answer shows a page.
        case ended(found: Bool)
        case failed(String)
    }

    let chat: UUID
    /// The window it was asked in (its session's id): only there the band shows.
    let window: String
    /// Begun again by itself (once at most).
    let again: Bool
    /// もう一度答える: the last answer once more, by this model; it stays until the new one is there.
    let redo: AIModel?
    let began = Date()
    fileprivate(set) var state = State.working
    fileprivate(set) var status = "考えています…"
    /// The answer as far as it came (links already as kept).
    fileprivate(set) var text = ""
    /// The app was in the background meanwhile.
    fileprivate var wentBack = false
    /// It broke off in the background: begun again when the app is back.
    fileprivate var waitsForReturn = false
    fileprivate var task: Task<Void, Never>?

    fileprivate init(chat: UUID, window: String, again: Bool, redo: AIModel?) {
        self.redo = redo
        self.chat = chat
        self.window = window
        self.again = again
    }
}

/// Runs the questions of 「AIに聞く」: the work is off the main thread, what shows of it on it.
/// Main thread.
final class AIRunner {
    static let shared = AIRunner()
    /// Posted (main thread) when a run began, went on, ended or was put away.
    static let changed = Notification.Name("FlowNoteAIRunChanged")
    /// Posted (main thread) when answering once more failed with the chat on screen (userInfo
    /// "chat", "why"): the answer before is still there.
    static let redoFailed = Notification.Name("FlowNoteAIRedoFailed")

    private(set) var runs: [AIRun] = []
    /// The chats on screen now, by who shows them.
    private var watched: [ObjectIdentifier: UUID] = [:]
    private static let unfinishedKey = "FlowNoteAI.unfinished"

    func run(_ chat: UUID) -> AIRun? { runs.last { $0.chat == chat } }
    func isRunning(_ chat: UUID) -> Bool { runs.contains { $0.chat == chat && $0.state == .working } }
    var isWorking: Bool { runs.contains { $0.state == .working } }
    func isWatched(_ chat: UUID) -> Bool { watched.values.contains(chat) }

    private func tell() { NotificationCenter.default.post(name: Self.changed, object: nil) }

    /// A chat screen came up (`chat`) or went away (nil).
    func watch(_ chat: UUID?, by screen: AnyObject) {
        watched[ObjectIdentifier(screen)] = chat
        if let chat { runs.removeAll { $0.chat == chat && $0.state != .working } }
        tell()
    }

    // MARK: Ask

    /// Asks in a chat (nil: a new one). The chat's id. `from`: in place of this earlier question,
    /// which goes with everything after it.
    @discardableResult
    func ask(_ question: String, in chat: UUID?, from: UUID? = nil, window: String) -> UUID {
        let store = AIChatStore.shared
        var asked = chat.flatMap(store.chat) ?? AIChat(title: AIChat.title(from: question))
        if let from, let index = asked.messages.firstIndex(where: { $0.id == from }) {
            let isFirst = !asked.messages[..<index].contains { $0.role == .user }
            if isFirst, asked.titled != true, asked.title == AIChat.title(from: asked.messages[index].text) { asked.title = AIChat.title(from: question) }
            asked.messages.removeSubrange(index...)
        }
        asked.messages.append(AIMessage(role: .user, text: question))
        store.save(asked)
        if from != nil { AIKeptStore.trim(to: asked) }
        start(asked.id, window: window, again: false)
        // Its first question: its name is asked for meanwhile.
        if asked.messages.count == 1 { AITitles.shared.lookEarly(asked.id) }
        return asked.id
    }

    /// The last question once more (what came of it before goes).
    func retry(_ chat: UUID, window: String) {
        if let last = run(chat), case .failed = last.state, let model = last.redo { return redo(chat, model: model, window: window) }
        guard !isRunning(chat), var asked = AIChatStore.shared.chat(chat) else { return }
        while let last = asked.messages.last, last.role == .assistant, last.error != nil { asked.messages.removeLast() }
        guard asked.messages.last?.role == .user else { return }
        AIChatStore.shared.save(asked)
        start(chat, window: window, again: false)
    }

    /// The last answer once more, by a model chosen for it alone.
    func redo(_ chat: UUID, model: AIModel, window: String) {
        guard !isRunning(chat), let last = AIChatStore.shared.chat(chat)?.messages.last, last.role == .assistant else { return }
        start(chat, window: window, again: false, redo: model)
    }

    private func start(_ chat: UUID, window: String, again: Bool, redo: AIModel? = nil) {
        guard var asked = AIChatStore.shared.chat(chat) else { return }
        if redo != nil { while asked.messages.last?.role == .assistant { asked.messages.removeLast() } }
        guard asked.messages.last?.role == .user else { return }
        runs.removeAll { $0.chat == chat }
        let run = AIRun(chat: chat, window: window, again: again, redo: redo)
        runs.append(run)
        note(run)
        AIBackground.shared.look()
        let model = redo ?? AISettings.answerModel, question = asked
        run.wentBack = UIApplication.shared.applicationState == .background
        run.task = Task.detached(priority: .userInitiated) { [weak run] in
            let answer = await AIRunner.answer(question, model: model) { status, text in
                DispatchQueue.main.async {
                    guard let run, run.state == .working else { return }
                    if let status { run.status = status }
                    if let text { run.text = text }
                    AIRunner.shared.tell()
                }
            }
            DispatchQueue.main.async {
                if let run { AIRunner.shared.finish(run, answer) }
            }
        }
        tell()
    }

    private func finish(_ run: AIRun, _ answer: Answer) {
        guard run.state == .working, runs.contains(where: { $0 === run }) else { return }
        // Cut off while the app was away: from the start again, once.
        if answer.isBroken, run.wentBack, !run.again {
            if UIApplication.shared.applicationState == .active { return start(run.chat, window: run.window, again: true, redo: run.redo) }
            run.waitsForReturn = true
            run.status = "アプリに戻ると、もう一度調べます"
            AIBackground.shared.look()
            return tell()
        }
        forget(run)
        guard var chat = AIChatStore.shared.chat(run.chat) else { return putAway(run) }
        let error = answer.error?.errorDescription
        if run.redo != nil {
            if let error {
                run.state = .failed(error)
                run.text = ""
                if isWatched(run.chat) {
                    runs.removeAll { $0 === run }
                    NotificationCenter.default.post(name: Self.redoFailed, object: nil, userInfo: ["chat": run.chat, "why": error])
                }
                AIBackground.shared.look()
                return tell()
            }
            while chat.messages.last?.role == .assistant { chat.messages.removeLast() }
        }
        let message = AIMessage(role: .assistant, text: answer.text, seconds: Date().timeIntervalSince(run.began), cost: answer.cost,
                                model: answer.model.rawValue, error: error)
        chat.messages.append(message)
        AIChatStore.shared.save(chat)
        // (Only a question with its answer: a tool call never stays without its result.)
        if error == nil, var kept = answer.kept {
            kept.answered(by: message.id)
            AIKeptStore.save(kept, for: chat.id)
        }
        if error == nil { AITitles.shared.look(chat.id) }
        run.state = error.map { AIRun.State.failed($0) } ?? .ended(found: Self.found(answer.text))
        run.text = ""
        if isWatched(run.chat) { runs.removeAll { $0 === run } }
        AIBackground.shared.look()
        tell()
    }

    /// Whether an answer found what was asked: it shows a page and does not begin by saying no.
    private static func found(_ text: String) -> Bool {
        let start = text.prefix(120)
        let not = ["見つからな", "見つかりません", "見つけられません"].contains { start.contains($0) }
        return AILibrary.hasLink(text) && !not
    }

    /// Stops looking (the question stays, to be asked again).
    func stop(_ run: AIRun) {
        guard run.state == .working else { return }
        run.task?.cancel()
        forget(run)
        if run.redo == nil, var chat = AIChatStore.shared.chat(run.chat) {
            chat.messages.append(AIMessage(role: .assistant, text: "", error: "調べるのをやめました"))
            AIChatStore.shared.save(chat)
        }
        run.state = .failed("調べるのをやめました")
        putAway(run)
    }

    /// Its band goes.
    func putAway(_ run: AIRun) {
        runs.removeAll { $0 === run }
        AIBackground.shared.look()
        tell()
    }

    /// The chat was deleted.
    func drop(_ chat: UUID) {
        for run in runs where run.chat == chat {
            run.task?.cancel()
            forget(run)
        }
        runs.removeAll { $0.chat == chat }
        AIBackground.shared.look()
        tell()
    }

    // MARK: Going to the background and back

    fileprivate func wentToBackground() {
        for run in runs where run.state == .working { run.wentBack = true }
    }

    fileprivate func cameBack() {
        for run in runs where run.state == .working && run.waitsForReturn { start(run.chat, window: run.window, again: true, redo: run.redo) }
    }

    /// Questions under way, remembered for when the app is ended by iPadOS meanwhile.
    private func note(_ run: AIRun) {
        var list = UserDefaults.standard.dictionary(forKey: Self.unfinishedKey) as? [String: String] ?? [:]
        // (Begun again already: not another time.)
        list[run.chat.uuidString] = run.again ? nil : run.window
        UserDefaults.standard.set(list, forKey: Self.unfinishedKey)
    }

    private func forget(_ run: AIRun) {
        guard var list = UserDefaults.standard.dictionary(forKey: Self.unfinishedKey) as? [String: String] else { return }
        list[run.chat.uuidString] = nil
        UserDefaults.standard.set(list, forKey: Self.unfinishedKey)
    }

    /// A window is there again: what was under way in it when the app ended is asked again, once.
    func resume(window: String) {
        guard let list = UserDefaults.standard.dictionary(forKey: Self.unfinishedKey) as? [String: String] else { return }
        let mine = list.filter { $0.value == window }.keys.compactMap { UUID(uuidString: $0) }.filter { !isRunning($0) }
        guard !mine.isEmpty else { return }
        UserDefaults.standard.set(list.filter { $0.value != window }, forKey: Self.unfinishedKey)
        AIChatStore.shared.load {
            for chat in mine where !self.isRunning(chat) {
                if AIChatStore.shared.chat(chat)?.messages.last?.role == .user { self.start(chat, window: window, again: true) }
            }
        }
    }

    // MARK: - The work (off the main thread)

    fileprivate struct Answer {
        var text = ""
        var error: AIError?
        var cost: Double = 0
        var model: AIModel
        /// The conversation as it was sent, with this answer.
        var kept: AIKept?
        /// The line broke (not the API's word).
        var isBroken: Bool {
            switch error {
            case .offline, .network: return true
            default: return false
            }
        }
    }

    /// `told`: what is being done, the answer so far (nil: as before).
    private static func answer(_ chat: AIChat, model: AIModel, told: @escaping (String?, String?) -> Void) async -> Answer {
        let began = Date()
        var answer = Answer(model: model)
        var entry = AILog.Entry(kind: "質問", title: chat.messages.last?.text ?? chat.title, model: model.rawValue)
        LibraryText.shared.asked(true)
        defer { LibraryText.shared.asked(false) }
        do {
            let found = try await look(chat, model: model, entry: &entry, partial: &answer.text, told: told)
            answer.text = found.text
            answer.kept = found.kept
        } catch let error as AIError {
            answer.error = error
        } catch is CancellationError {
            answer.error = .stopped("やめました")
        } catch {
            answer.error = .network(error.localizedDescription)
        }
        answer.cost = entry.cost
        entry.seconds = Date().timeIntervalSince(began)
        entry.error = answer.error?.errorDescription
        AILog.shared.add(entry)
        return answer
    }

    /// Words and rounds of one question, filled in by the client's callbacks (one after another).
    private final class Notebook {
        var rounds: [AILog.Round] = []
        var shown = Date.distantPast
    }

    private static func look(_ chat: AIChat, model: AIModel, entry: inout AILog.Entry, partial: inout String,
                             told: @escaping (String?, String?) -> Void) async throws -> (text: String, kept: AIKept) {
        guard let key = AIKey.load() else { throw AIError.noKey }
        await AIFolder.prepared()
        AIMemoWords.shared.update()
        let saved = await AIKeptStore.load(chat.id)?.matching(chat)
        do {
            return try await look(chat, saved, key: key, model: model, entry: &entry, partial: &partial, told: told)
        } catch let error as AIError where saved?.hasWhole == true && error.isRefusedRequest {
            // The API did not take what was kept: once more, with the words alone.
            try Task.checkCancellation()
            partial = ""
            told("考えています…", "")
            return try await look(chat, nil, key: key, model: model, entry: &entry, partial: &partial, told: told)
        }
    }

    /// `saved`: the conversation as it was sent before (nil: from its words).
    private static func look(_ chat: AIChat, _ saved: AIKept?, key: String, model: AIModel, entry: inout AILog.Entry, partial: inout String,
                             told: @escaping (String?, String?) -> Void) async throws -> (text: String, kept: AIKept) {
        guard let question = chat.messages.last, question.role == .user else { throw AIError.noAnswer }
        let library = await AILibrary.now(known: saved?.known, seen: saved?.seen ?? [])
        var kept = saved ?? AIKept(system: AITools.system(library), tools: AITools.definitions, notes: library.known)
        kept.addWords(of: chat, text: library.numbered)
        var facts = AIKept.Facts(question: question.id, isWhole: true)
        facts.changes = library.changes
        var words: [[String: Any]] = [["type": "text", "text": question.text]]
        if !library.news.isEmpty {
            words.insert(["type": "text", "text": "（アプリからの知らせ。前の質問のあとで、ノートが次のように変わりました）\n" + library.news], at: 0)
        }
        // This question's messages; those before are in `kept`.
        var messages: [[String: Any]] = [["role": "user", "content": words]]
        var round = 0
        while true {
            try Task.checkCancellation()
            // (Room for a few pages at the start: better then than in the middle of the question.)
            kept.fit(model, asked: &messages, more: round == 0 ? 12_000 : 0)
            // (cache_control here: what was sent in the rounds before is read from the cache too.)
            let body: [String: Any] = [
                "model": model.rawValue, "max_tokens": 32000, "system": kept.system, "tools": kept.tools,
                "messages": kept.messages + messages, "output_config": ["effort": "medium"], "cache_control": ["type": "ephemeral"],
            ]
            let book = Notebook()
            var sent: Result<AIReply, Error> = .failure(AIError.noAnswer)
            do {
                let reply = try await AIClient.shared.send(body, key: key, text: { words in
                    // (Ten times a second is enough.)
                    guard words.isEmpty || Date().timeIntervalSince(book.shown) > 0.1 else { return }
                    book.shown = Date()
                    told(words.isEmpty ? nil : "答えを書いています…", library.linked(words))
                }, used: { book.rounds.append($0) })
                sent = .success(reply)
            } catch {
                sent = .failure(error)
            }
            for used in book.rounds {
                let cost = model.cost(used.tokens)
                entry.cost += cost
                AISpend.add(cost)
            }
            entry.rounds += book.rounds
            let reply = try sent.get()
            kept.counted(reply.usage.allInput, with: messages)

            switch reply.stopReason {
            case "tool_use":
                break
            case "end_turn", "stop_sequence":
                let text = library.linked(reply.text).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw AIError.noAnswer }
                messages.append(["role": "assistant", "content": reply.content])
                facts.seen = library.seen
                kept.add(facts, messages)
                return (text, kept)
            case "max_tokens":
                partial = library.linked(reply.text)
                throw AIError.tooLong
            case "refusal":
                throw AIError.refused
            case "model_context_window_exceeded":
                partial = library.linked(reply.text)
                throw AIError.contextFull
            default:
                throw AIError.stopped(reply.stopReason)
            }

            // The blocks go back exactly as they came (thinking too).
            messages.append(["role": "assistant", "content": reply.content])
            told("考えています…", "")
            round += 1
            guard round <= AITools.mostRounds + 1 else { throw AIError.noAnswer }
            var results: [[String: Any]] = []
            for block in reply.content where block["type"] as? String == "tool_use" {
                try Task.checkCancellation()
                let name = block["name"] as? String ?? "", input = block["input"] as? [String: Any] ?? [:]
                let start = Date()
                let outcome: AITools.Outcome
                if round > AITools.mostRounds {
                    outcome = AITools.Outcome(content: [["type": "text", "text": AITools.lastRound]], failed: true, summary: "回数の上限")
                } else {
                    outcome = await AITools.run(name, input, in: library) { told($0, nil) }
                }
                var result: [String: Any] = ["type": "tool_result", "tool_use_id": block["id"] as? String ?? "", "content": outcome.content]
                if outcome.failed { result["is_error"] = true }
                results.append(result)
                let written = (try? AIClient.json(input)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                entry.tools.append(AILog.Tool(name: name, input: written, seconds: Date().timeIntervalSince(start),
                                              result: outcome.summary, failed: outcome.failed))
                entry.pages += outcome.pages
                for page in outcome.pages where !facts.viewed.contains(page) { facts.viewed.append(page) }
                if name == "search_notes" {
                    let asked = input["queries"] as? [String] ?? (input["queries"] as? String).map { [$0] } ?? []
                    for word in asked where !facts.searched.contains(word) { facts.searched.append(word) }
                }
            }
            if round >= AITools.mostRounds { results.append(["type": "text", "text": AITools.lastRound]) }
            messages.append(["role": "user", "content": results])
            told("考えています…", nil)
        }
    }
}

/// Going on for as long as iPadOS allows when the app goes to the background with a question or
/// memos under way. Main thread.
final class AIBackground {
    static let shared = AIBackground()
    private var task = UIBackgroundTaskIdentifier.invalid

    private init() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            AIRunner.shared.wentToBackground()
            AIMemoMaker.shared.wentToBackground()
            AIBackground.shared.look()
        }
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            AIRunner.shared.cameBack()
            AIMemoMaker.shared.cameBack()
            AIBackground.shared.look()
        }
    }

    /// Something began or ended.
    func look() {
        AIMemoGate.isAsking = AIRunner.shared.runsNow
        let working = AIRunner.shared.runsNow || AIMemoMaker.shared.isWorking || AIMemoAuto.shared.isRunning
        if working, task == .invalid {
            task = UIApplication.shared.beginBackgroundTask(withName: "AI") { [weak self] in self?.end() }
        } else if !working {
            end()
        }
    }

    private func end() {
        guard task != .invalid else { return }
        let ended = task
        task = .invalid
        UIApplication.shared.endBackgroundTask(ended)
    }
}

extension AIRunner {
    /// Something is really going on (not only waiting for the app to be back).
    fileprivate var runsNow: Bool { runs.contains { $0.state == .working && !$0.waitsForReturn } }
}
