import UIKit

extension UIView {
    /// The window's session id (what a question or a memo job is asked from).
    var aiWindow: String { window?.windowScene?.session.persistentIdentifier ?? "" }
}

/// One conversation: what was said, and the field to ask in. On the home screen (its list comes
/// over it); over a note as a sheet.
final class AIChatViewController: UIViewController, UITextViewDelegate {
    /// nil: a new one, made with its first question.
    private(set) var chat: UUID?
    /// The first question made it.
    var onMade: ((UUID) -> Void)?
    /// The conversation looked at last since the app was opened (nil: none yet, or a new one).
    private(set) static var last: UUID?

    static let needsKey = "設定で API キーを入れると使えます。質問に関係するページの文字と画像が Anthropic に送られます"

    private let page = AIChatWebView()
    private let bar = UIView()
    private let field = UITextView()
    private let hint = UILabel()
    private let send = UIButton(type: .system)
    private let keyNotice = UILabel()
    private let welcome = UILabel()
    private let missing = AIMemoMissingView()
    private let middle = UIStackView()
    private let down = GlassButton(.down)
    /// 編集して聞き直す: over the field while an earlier question is in it.
    private let editRow = UIView()
    private let editLabel = UILabel()
    private let editStop = UIButton(type: .system)
    private var editHeight: NSLayoutConstraint?
    /// The question being edited, and what was in the field before.
    private var edited: (message: UUID, before: String)?
    /// The answers whose pages' pictures were asked for, and those still to be drawn.
    private var drawn = Set<UUID>()
    private var toDraw: [(message: UUID, links: [AIPageLink])] = []
    private var drawing: (message: UUID, task: Task<Void, Never>)?
    /// The answers whose 「場所」 was looked for since the conversation was opened.
    private var placed = Set<UUID>()
    private var placing: Task<Void, Never>?
    /// Looked for before the library was read: once more when it is.
    private var placedEarly = false
    private var fieldHeight: NSLayoutConstraint?
    private var observers: [NSObjectProtocol] = []
    private var isShown = false
    private var toEnd = true
    private var hasKey = false

    init(chat: UUID?) {
        self.chat = chat
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        page.onPage = { [weak self] note, page in
            (self?.view.window?.rootViewController as? RootViewController)?.openAIPage(note: note, page: page)
        }
        page.onRetry = { [weak self] in
            guard let self, let chat = self.chat else { return }
            self.toEnd = true
            AIRunner.shared.retry(chat, window: self.view.aiWindow)
        }
        page.onTool = { [weak self] tool, message, rect in self?.pressed(tool, message, rect) }
        page.onEnd = { [weak self] isAtEnd in self?.showDown(!isAtEnd) }
        page.onReady = { [weak self] in
            guard let self else { return }
            self.drawing?.task.cancel()
            self.drawing = nil
            self.toDraw = []
            self.drawn = []
            self.forgetPlaces()
            self.refresh()
        }
        down.addAction(UIAction { [weak self] _ in self?.page.scrollToEnd() }, for: .touchUpInside)
        down.accessibilityIdentifier = "ai.down"
        down.alpha = 0
        down.isHidden = true
        editLabel.text = "質問を編集しています"
        editLabel.font = .systemFont(ofSize: 14)
        editLabel.textColor = .secondaryLabel
        editStop.setTitle("やめる", for: .normal)
        editStop.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        editStop.addAction(UIAction { [weak self] _ in self?.stopEditing() }, for: .touchUpInside)
        editStop.accessibilityIdentifier = "ai.editStop"
        editRow.clipsToBounds = true
        missing.host = self
        middle.axis = .vertical
        middle.alignment = .center
        middle.spacing = 20

        bar.backgroundColor = .secondarySystemBackground
        bar.layer.cornerRadius = 22
        bar.layer.cornerCurve = .continuous
        field.font = .systemFont(ofSize: 17)
        field.backgroundColor = .clear
        field.textContainerInset = UIEdgeInsets(top: 11, left: 10, bottom: 11, right: 4)
        field.delegate = self
        field.accessibilityIdentifier = "ai.field"
        hint.text = "ノートのことを聞く"
        hint.font = .systemFont(ofSize: 17)
        hint.textColor = .placeholderText
        send.addAction(UIAction { [weak self] _ in self?.pressedSend() }, for: .touchUpInside)
        send.accessibilityIdentifier = "ai.send"
        for label in [keyNotice, welcome] {
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = .secondaryLabel
            label.font = .systemFont(ofSize: 16)
        }
        keyNotice.text = Self.needsKey
        welcome.text = "ノートを調べて答えます"

        middle.addArrangedSubview(welcome)
        middle.addArrangedSubview(missing)
        for part in [editLabel, editStop] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            editRow.addSubview(part)
        }
        for part in [page, middle, editRow, bar, keyNotice, down] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        for part in [field, hint, send] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(part)
        }
        let safe = view.safeAreaLayoutGuide
        let height = field.heightAnchor.constraint(equalToConstant: 44)
        fieldHeight = height
        // The bar: always inside the chat, 12 from its sides, 760 wide at most. (Nothing in it or
        // on it may push it wider: the notice has its own width.)
        let wide = bar.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -24)
        wide.priority = UILayoutPriority(999)
        keyNotice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let edited = editRow.heightAnchor.constraint(equalToConstant: 0)
        editHeight = edited
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: safe.topAnchor),
            page.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: editRow.topAnchor, constant: -8),
            middle.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            middle.centerYAnchor.constraint(equalTo: page.centerYAnchor),
            middle.widthAnchor.constraint(lessThanOrEqualTo: page.widthAnchor, constant: -48),
            editRow.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            editRow.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            editRow.bottomAnchor.constraint(equalTo: bar.topAnchor),
            edited,
            editLabel.leadingAnchor.constraint(equalTo: editRow.leadingAnchor),
            editLabel.centerYAnchor.constraint(equalTo: editRow.centerYAnchor),
            editStop.trailingAnchor.constraint(equalTo: editRow.trailingAnchor),
            editStop.centerYAnchor.constraint(equalTo: editRow.centerYAnchor),
            editStop.widthAnchor.constraint(greaterThanOrEqualToConstant: 60),
            editStop.heightAnchor.constraint(equalToConstant: 44),
            down.centerXAnchor.constraint(equalTo: bar.centerXAnchor),
            down.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -6),
            down.widthAnchor.constraint(equalToConstant: GlassButton.size),
            down.heightAnchor.constraint(equalToConstant: GlassButton.size),
            bar.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            wide,
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -12),
            bar.widthAnchor.constraint(lessThanOrEqualToConstant: 760),
            bar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -10),
            keyNotice.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            keyNotice.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -40),
            keyNotice.widthAnchor.constraint(lessThanOrEqualToConstant: 700),
            keyNotice.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
            field.topAnchor.constraint(equalTo: bar.topAnchor),
            field.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            field.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 4),
            field.trailingAnchor.constraint(equalTo: send.leadingAnchor),
            height,
            hint.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 15),
            hint.topAnchor.constraint(equalTo: field.topAnchor, constant: 11),
            send.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -2),
            send.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            send.widthAnchor.constraint(equalToConstant: 44),
            send.heightAnchor.constraint(equalToConstant: 44),
        ])

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AIKey.changed, object: nil, queue: .main) { [weak self] _ in
            self?.hasKey = AIKey.isSet
            self?.refresh()
        })
        for name in [AIRunner.changed, AIChatStore.changed] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        observers.append(center.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.placedEarly, NoteLibrary.shared.isFresh else { return }
            self.forgetPlaces()
            self.refresh()
        })
        observers.append(center.addObserver(forName: AIRunner.redoFailed, object: nil, queue: .main) { [weak self] told in
            guard let self, self.isShown, let chat = told.userInfo?["chat"] as? UUID, chat == self.chat else { return }
            let why = told.userInfo?["why"] as? String ?? ""
            self.tell("もう一度答えられませんでした", why + "\n前の答えを残しています。")
        })
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isShown = true
        hasKey = AIKey.isSet
        toEnd = true
        forgetPlaces()
        Self.last = chat
        AIRunner.shared.watch(chat, by: self)
        AIChatStore.shared.load { [weak self] in self?.refresh() }
        AITitles.shared.lookAll()
        refresh()
        if !middle.isHidden { missing.count() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isShown = false
        forgetPlaces()
        AIRunner.shared.watch(nil, by: self)
        // (The pictures not drawn yet: when it is back.)
        if let now = drawing {
            now.task.cancel()
            drawing = nil
            drawn.remove(now.message)
        }
        toDraw.forEach { drawn.remove($0.message) }
        toDraw = []
    }

    /// Everything on the screen as it is now.
    private func refresh() {
        guard isShown else { return }
        bar.isHidden = !hasKey
        keyNotice.isHidden = hasKey
        let kept = chat.flatMap(AIChatStore.shared.chat)
        let run = chat.flatMap(AIRunner.shared.run)
        let working = run?.state == .working
        title = kept?.title ?? "新しい会話"
        middle.isHidden = !(kept?.messages.isEmpty ?? true) || !hasKey
        if let edited, kept?.messages.contains(where: { $0.id == edited.message }) != true || working { stopEditing() }
        var shown: [[String: Any]] = []
        var messages = kept?.messages ?? []
        // Answered once more: the new answer in the last one's place (it comes back if that fails).
        if working, run?.redo != nil { while messages.last?.role == .assistant { messages.removeLast() } }
        for (index, message) in messages.enumerated() {
            var item: [String: Any] = ["role": message.role == .user ? "user" : "assistant", "text": message.text, "id": message.id.uuidString]
            if message.role == .assistant, message.error == nil, !message.text.isEmpty {
                var tools = ["copy"]
                if AILibrary.hasLink(message.text) { tools.append("export") }
                if index == messages.count - 1, !working { tools.append("redo") }
                item["tools"] = tools
            }
            if let error = message.error { item["error"] = error }
            if let foot = Self.foot(message) { item["foot"] = foot }
            if message.error != nil, index == messages.count - 1, !working { item["retry"] = true }
            shown.append(item)
        }
        if let run, working {
            shown.append(["role": "assistant", "text": run.text, "arriving": true, "status": run.status])
        } else if messages.last?.role == .user {
            shown.append(["role": "assistant", "text": "", "error": "まだ答えていません", "retry": true])
        }
        page.show(shown, end: toEnd)
        toEnd = false
        showSend(working)
        askForPictures(messages)
        askForPlaces(messages)
    }

    private func showDown(_ shows: Bool) {
        let shows = shows && !(chat.flatMap(AIChatStore.shared.chat)?.messages.isEmpty ?? true)
        guard down.isHidden == shows || (down.alpha == 1) != shows else { return }
        if shows { down.isHidden = false }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.down.alpha = shows ? 1 : 0
        } completion: { [weak self] _ in
            guard let self else { return }
            self.down.isHidden = self.down.alpha == 0
        }
    }

    // MARK: 「場所」

    /// Where the answers' pages are, the last answers first, off the main thread: put under each
    /// when it is known.
    private func askForPlaces(_ messages: [AIMessage]) {
        var asked: [(message: UUID, links: [AIPageLink])] = []
        for message in messages.reversed() where message.role == .assistant && message.error == nil && placed.insert(message.id).inserted {
            let links = AILibrary.pages(in: message.text)
            if !links.isEmpty { asked.append((message.id, links)) }
        }
        guard !asked.isEmpty else { return }
        if !NoteLibrary.shared.isFresh { placedEarly = true }
        let list = asked, before = placing
        placing = Task.detached(priority: .utility) { [weak self] in
            await before?.value
            for item in list {
                if Task.isCancelled { return }
                let places = await AIAnswerPages.places(item.links)
                if Task.isCancelled { return }
                await MainActor.run { self?.page.show(places, of: item.message) }
            }
        }
    }

    private func forgetPlaces() {
        placing?.cancel()
        placing = nil
        placed = []
        placedEarly = false
    }

    // MARK: The pages' small pictures

    /// The last answers first, one after another, off the main thread.
    private func askForPictures(_ messages: [AIMessage]) {
        for message in messages.reversed() where message.role == .assistant && message.error == nil && !drawn.contains(message.id) {
            drawn.insert(message.id)
            let links = AILibrary.pages(in: message.text)
            if !links.isEmpty { toDraw.append((message.id, links)) }
        }
        drawNext()
    }

    private func drawNext() {
        guard isShown, drawing == nil, !toDraw.isEmpty else { return }
        let next = toDraw.removeFirst()
        let put: (Int, AIAnswerPages.Picture) -> Void = { [weak self] index, picture in
            guard let self, self.drawing?.message == next.message else { return }
            self.page.show(picture, at: index, of: next.message)
        }
        let over: () -> Void = { [weak self] in
            guard let self, self.drawing?.message == next.message else { return }
            self.drawing = nil
            self.drawNext()
        }
        let links = next.links
        let task = Task.detached(priority: .utility) {
            await AIAnswerPages.draw(links, each: put)
            guard !Task.isCancelled else { return }
            DispatchQueue.main.async(execute: over)
        }
        drawing = (next.message, task)
    }

    // MARK: What an answer or a question offers

    private func pressed(_ tool: AIChatWebView.Tool, _ id: UUID, _ rect: CGRect) {
        guard let kept = chat.flatMap(AIChatStore.shared.chat), let message = kept.messages.first(where: { $0.id == id }) else { return }
        switch tool {
        case .copy:
            let text = message.text
            Task { UIPasteboard.general.string = await AIAnswerPages.wordsWithPlaces(text) }
        case .export:
            let links = AILibrary.pages(in: message.text)
            choose([("載っているページだけ", { [weak self] in self?.exportPages(links, name: kept.title) }),
                    ("ノートまるごと", { [weak self] in self?.exportNotes(links) })], at: rect)
        case .redo:
            choose(AIModel.allCases.map { model in
                ("\(model.title) で", { [weak self] in
                    guard let self, let chat = self.chat else { return }
                    self.toEnd = true
                    AIRunner.shared.redo(chat, model: model, window: self.view.aiWindow)
                })
            }, at: rect)
        case .question:
            var offers: [(String, () -> Void)] = [("コピー", { UIPasteboard.general.string = message.text })]
            if !AIRunner.shared.isRunning(kept.id) {
                offers.append(("編集して聞き直す", { [weak self] in self?.edit(message) }))
            }
            choose(offers, at: rect)
        }
    }

    private func choose(_ offers: [(String, () -> Void)], at rect: CGRect) {
        guard presentedViewController == nil else { return }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        for (title, run) in offers { sheet.addAction(UIAlertAction(title: title, style: .default) { _ in run() }) }
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        sheet.popoverPresentationController?.sourceView = page
        sheet.popoverPresentationController?.sourceRect = rect
        present(sheet, animated: true)
    }

    private func tell(_ title: String, _ message: String?) {
        guard presentedViewController == nil else { return }
        present(ConfirmDialog(title: title, message: message, action: nil), animated: true)
    }

    private func exportPages(_ links: [AIPageLink], name: String) {
        var work: Task<Void, Never>?
        let waiting = AIWaiting("PDFを作っています…", on: self) { work?.cancel() }
        work = Task { [weak self] in
            var made: AIAnswerPages.Export?
            var problem: String?
            do {
                made = try await AIAnswerPages.pdf(links, name: name)
                if made == nil { problem = "載っているページは、まだこの端末にないか、もうありません。" }
            } catch {
                problem = error.localizedDescription
            }
            let result = made, why = problem
            waiting.end { [weak self] in
                guard let self else { return }
                guard let result else { return self.tell("書き出せませんでした", why) }
                let share = UIActivityViewController(activityItems: [result.file], applicationActivities: nil)
                share.completionWithItemsHandler = { [weak self] _, _, _, _ in
                    try? FileManager.default.removeItem(at: result.file.deletingLastPathComponent())
                    if result.left > 0 { self?.tell("入っていないページがあります", "\(result.left)ページは、まだこの端末にないか、もうありません。") }
                }
                share.present(inMiddleBy: self)
            }
        }
    }

    private func exportNotes(_ links: [AIPageLink]) {
        var ids: [UUID] = []
        for link in links where !ids.contains(link.note) { ids.append(link.note) }
        let items = ids.compactMap { NoteLibrary.shared.entry($0) }.map { HomeItem.note($0) }
        guard !items.isEmpty else { return tell("書き出せませんでした", "ノートが見つかりません。") }
        present(ExportViewController(items: items), animated: true)
    }

    // MARK: A question once more, in other words

    private func edit(_ message: AIMessage) {
        edited = (message.id, edited?.before ?? field.text)
        field.text = message.text
        editHeight?.constant = 36
        textViewDidChange(field)
        field.becomeFirstResponder()
    }

    /// What was in the field before is back; nothing in the conversation changed.
    private func stopEditing() {
        guard let edited else { return }
        self.edited = nil
        field.text = edited.before
        editHeight?.constant = 0
        textViewDidChange(field)
    }

    private static func foot(_ message: AIMessage) -> String? {
        guard message.role == .assistant, let seconds = message.seconds else { return nil }
        var parts = ["\(Int(seconds.rounded()))秒"]
        if let cost = message.cost { parts.append("約\(AISettings.dollars(cost))") }
        if let model = message.model.flatMap(AIModel.init) { parts.append(model.title) }
        return parts.joined(separator: "・")
    }

    private func showSend(_ working: Bool) {
        let symbol = working ? "stop.circle.fill" : "arrow.up.circle.fill"
        send.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 26)), for: .normal)
        send.accessibilityLabel = working ? "やめる" : "送る"
        send.isEnabled = working || !field.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func pressedSend() {
        if let chat, let run = AIRunner.shared.run(chat), run.state == .working {
            return AIStopAlert.ask(self) { AIRunner.shared.stop(run) }
        }
        field.unmarkText()
        let question = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        guard let edited else { return ask(question) }
        let messages = chat.flatMap(AIChatStore.shared.chat)?.messages ?? []
        let after = messages.drop { $0.id != edited.message }.dropFirst().filter { $0.role == .user }.count
        guard after > 0 else { return ask(question, from: edited.message) }
        let what = "この質問より後ろの質問\(after)個と、その答えが消えます。元に戻せません。"
        present(ConfirmDialog(title: "聞き直しますか？", message: what, action: "聞き直す") { [weak self] in
            guard let self, self.edited?.message == edited.message else { return }
            self.ask(question, from: edited.message)
        }, animated: true)
    }

    private func ask(_ question: String, from: UUID? = nil) {
        let draft = edited?.before ?? ""
        edited = nil
        editHeight?.constant = 0
        field.text = draft
        textViewDidChange(field)
        toEnd = true
        let isNew = chat == nil
        let asked = AIRunner.shared.ask(question, in: chat, from: from, window: view.aiWindow)
        chat = asked
        Self.last = asked
        AIRunner.shared.watch(asked, by: self)
        if isNew { onMade?(asked) }
        toEnd = true
        refresh()
    }

    func textViewDidChange(_ textView: UITextView) {
        hint.isHidden = !field.text.isEmpty
        let fits = field.sizeThatFits(CGSize(width: max(field.bounds.width, 100), height: .greatestFiniteMagnitude)).height
        fieldHeight?.constant = min(max(fits, 44), 150)
        showSend(chat.map(AIRunner.shared.isRunning) ?? false)
    }

    /// ⌘ and return sends.
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(commandReturn))]
    }

    @objc private func commandReturn() {
        if chat.map(AIRunner.shared.isRunning) != true { pressedSend() }
    }
}

/// 「調べるのをやめますか？」: looking goes on meanwhile.
@MainActor
enum AIStopAlert {
    static func ask(_ host: UIViewController, title: String = "調べるのをやめますか？", message: String? = nil, stop: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "やめる", style: .destructive) { _ in stop() })
        alert.addAction(UIAlertAction(title: "続ける", style: .cancel))
        host.present(alert, animated: true)
    }
}
