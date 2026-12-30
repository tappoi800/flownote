import UIKit

/// The home screen's 「AIに聞く」: the conversations, and beside them (wide enough) the one chosen;
/// in a narrow window the list leads to it.
final class AIHomeViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let table = UITableView(frame: .zero, style: .plain)
    private let line = UIView()
    private let empty = UILabel()
    /// Beside the list.
    private var detail: AIChatViewController?
    private var isWide: Bool?
    private var observers: [NSObjectProtocol] = []

    private var chats: [AIChat] { AIChatStore.shared.chats }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = HomePage.ai.title
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        let new = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), primaryAction: UIAction { [weak self] _ in self?.show(nil) })
        new.accessibilityLabel = "新しい会話"
        new.accessibilityIdentifier = "ai.new"
        let settings = UIBarButtonItem(image: HomeIcon.image("home-settings"), primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(AISettingsViewController(style: .insetGrouped), animated: true)
        })
        settings.accessibilityLabel = "AIに聞くの設定"
        navigationItem.rightBarButtonItems = [new, settings]
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "chat")
        line.backgroundColor = .separator
        empty.numberOfLines = 0
        empty.textAlignment = .center
        empty.textColor = .secondaryLabel
        empty.font = .systemFont(ofSize: 16)
        for part in [table, line, empty] as [UIView] { view.addSubview(part) }
        let center = NotificationCenter.default
        for name in [AIChatStore.changed, AIKey.changed] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        observers.append(center.addObserver(forName: AIRunner.changed, object: nil, queue: .main) { [weak self] _ in self?.runsChanged() })
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        AIChatStore.shared.load { [weak self] in self?.refresh() }
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds, wide = bounds.width >= Self.wideFrom
        if wide != isWide {
            isWide = wide
            arrange(wide)
        }
        let top = view.safeAreaInsets.top
        let list = wide ? min(300, (bounds.width * 0.36).rounded()) : bounds.width
        table.frame = CGRect(x: 0, y: 0, width: list, height: bounds.height)
        line.isHidden = !wide
        line.frame = CGRect(x: list, y: top, width: 0.5, height: bounds.height - top)
        detail?.view.frame = CGRect(x: list + 0.5, y: 0, width: bounds.width - list - 0.5, height: bounds.height)
        empty.frame = CGRect(x: 24, y: top + 40, width: list - 48, height: 160)
    }

    /// The page's width changed (a conversation gone on to may cover this screen): wide enough,
    /// it comes beside the list.
    func widthChanged(to width: CGFloat) {
        guard width >= Self.wideFrom, let stack = navigationController, stack.topViewController is AIChatViewController else { return }
        DispatchQueue.main.async { [weak self, weak stack] in
            guard let self, let stack, stack.view.bounds.width >= Self.wideFrom, stack.transitionCoordinator == nil,
                  let shown = stack.topViewController as? AIChatViewController else { return }
            stack.popToViewController(self, animated: false)
            self.put(shown)
            self.refresh()
        }
    }

    /// From this width on the conversation is beside the list.
    private static let wideFrom: CGFloat = 560

    private func arrange(_ wide: Bool) {
        if wide {
            if detail == nil { put(AIChatViewController(chat: nil)) }
        } else if let shown = detail {
            take(shown)
            // The one looked at stays on screen.
            if shown.chat != nil, view.window != nil {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.navigationController?.topViewController === self else { return }
                    self.navigationController?.pushViewController(shown, animated: false)
                }
            }
        }
        refresh()
    }

    private func put(_ screen: AIChatViewController) {
        if let old = detail { take(old) }
        detail = screen
        screen.onMade = { [weak self] _ in self?.refresh() }
        addChild(screen)
        view.addSubview(screen.view)
        screen.didMove(toParent: self)
        view.setNeedsLayout()
    }

    private func take(_ screen: AIChatViewController) {
        screen.willMove(toParent: nil)
        screen.view.removeFromSuperview()
        screen.removeFromParent()
        detail = nil
    }

    /// Shows a conversation (nil: a new one).
    func show(_ chat: UUID?) {
        loadViewIfNeeded()
        view.layoutIfNeeded()
        if isWide == true {
            navigationController?.popToViewController(self, animated: false)
            if let detail, detail.chat == chat { return refresh() }
            put(AIChatViewController(chat: chat))
            refresh()
        } else {
            if let shown = navigationController?.topViewController as? AIChatViewController, shown.chat == chat { return }
            navigationController?.popToViewController(self, animated: false)
            navigationController?.pushViewController(AIChatViewController(chat: chat), animated: true)
        }
    }

    /// The chats said to be looked into. (While an answer comes in, runs change many times a
    /// second: the list is made again only when one began or ended.)
    private var working = Set<UUID>()

    private func runsChanged() {
        if Set(AIRunner.shared.runs.filter { $0.state == .working }.map(\.chat)) != working { refresh() }
    }

    private func refresh() {
        working = Set(AIRunner.shared.runs.filter { $0.state == .working }.map(\.chat))
        guard isViewLoaded else { return }
        table.reloadData()
        if let chosen = detail?.chat, let row = chats.firstIndex(where: { $0.id == chosen }) {
            table.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
        }
        let hasKey = AIKey.isSet
        // (Beside the list the conversation says it.)
        if !hasKey, isWide != true {
            empty.text = AIChatViewController.needsKey
        } else {
            empty.text = AIChatStore.shared.isLoaded ? "会話はまだありません" : ""
        }
        empty.isHidden = !chats.isEmpty
    }

    // MARK: The list

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { chats.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "chat", for: indexPath)
        let chat = chats[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = chat.title
        content.textProperties.numberOfLines = 1
        content.secondaryText = AIRunner.shared.isRunning(chat.id) ? "調べています…" : HomeDate.text(chat.modified)
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = isWide == true ? .none : .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if isWide != true { tableView.deselectRow(at: indexPath, animated: true) }
        show(chats[indexPath.row].id)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let chat = chats[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let rename = UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { _ in self?.rename(chat) }
            let delete = UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self?.delete(chat) }
            return UIMenu(children: [rename, delete])
        }
    }

    private func rename(_ chat: AIChat) {
        let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = chat.title }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak alert] _ in
            let title = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            AIChatStore.shared.rename(chat.id, to: title)
        })
        present(alert, animated: true)
    }

    private func delete(_ chat: AIChat) {
        let dialog = ConfirmDialog(title: "この会話を削除しますか？", message: "ほかの端末からも消えます。元に戻せません。", action: "削除") { [weak self] in
            AIRunner.shared.drop(chat.id)
            AIChatStore.shared.delete(chat.id)
            if let self, self.detail?.chat == chat.id { self.put(AIChatViewController(chat: nil)) }
        }
        present(dialog, animated: true)
    }
}
