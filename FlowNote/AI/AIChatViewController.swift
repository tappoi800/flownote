import UIKit

extension UIView {
    /// The window's session id (what a question or a memo job is asked from).
    var aiWindow: String { window?.windowScene?.session.persistentIdentifier ?? "" }
}

/// One conversation: what was said, and the field to ask in. On the home screen beside (or after)
/// the list; over a note as a sheet.
final class AIChatViewController: UIViewController, UITextViewDelegate {
    /// nil: a new one, made with its first question.
    private(set) var chat: UUID?
    /// The first question made it.
    var onMade: ((UUID) -> Void)?

    static let needsKey = "設定で API キーを入れると使えます。質問に関係するページの文字と画像が Anthropic に送られます"

    private let page = AIChatWebView()
    private let bar = UIView()
    private let field = UITextView()
    private let hint = UILabel()
    private let send = UIButton(type: .system)
    private let keyNotice = UILabel()
    private let welcome = UILabel()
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

        for part in [page, welcome, bar, keyNotice] as [UIView] {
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
        let wide = bar.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -24)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: safe.topAnchor),
            page.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -8),
            welcome.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            welcome.centerYAnchor.constraint(equalTo: page.centerYAnchor),
            welcome.widthAnchor.constraint(lessThanOrEqualTo: page.widthAnchor, constant: -48),
            bar.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            wide,
            bar.widthAnchor.constraint(lessThanOrEqualToConstant: 760),
            bar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -10),
            keyNotice.centerXAnchor.constraint(equalTo: bar.centerXAnchor),
            keyNotice.widthAnchor.constraint(equalTo: bar.widthAnchor, constant: -16),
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
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isShown = true
        hasKey = AIKey.isSet
        toEnd = true
        AIRunner.shared.watch(chat, by: self)
        AIChatStore.shared.load { [weak self] in self?.refresh() }
        refresh()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isShown = false
        AIRunner.shared.watch(nil, by: self)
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
        welcome.isHidden = !(kept?.messages.isEmpty ?? true) || !hasKey
        var shown: [[String: Any]] = []
        let messages = kept?.messages ?? []
        for (index, message) in messages.enumerated() {
            var item: [String: Any] = ["role": message.role == .user ? "user" : "assistant", "text": message.text]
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
        field.text = ""
        textViewDidChange(field)
        toEnd = true
        let isNew = chat == nil
        let asked = AIRunner.shared.ask(question, in: chat, window: view.aiWindow)
        chat = asked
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
