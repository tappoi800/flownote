import UIKit

/// The home screen's 「AIに聞く」: the conversation, as wide as the page; ☰ brings the list of all
/// of them over it (and over the bar) from the left.
final class AIHomeViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    weak var home: LibraryViewController?
    private var detail: AIChatViewController?
    private let shade = UIControl()
    private let drawer = UIView()
    private let close = GlassButton(.menu)
    private let heading = UILabel()
    private let table = UITableView(frame: .zero, style: .plain)
    private let line = UIView()
    private var isListShown = false
    private var observers: [NSObjectProtocol] = []

    private var chats: [AIChat] { AIChatStore.shared.chats }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        let new = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), primaryAction: UIAction { [weak self] _ in self?.show(nil) })
        new.accessibilityLabel = "新しい会話"
        new.accessibilityIdentifier = "ai.new"
        let settings = UIBarButtonItem(image: HomeIcon.image("home-settings"), primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(AISettingsViewController(style: .insetGrouped), animated: true)
        })
        settings.accessibilityLabel = "AIに聞くの設定"
        var items: [UIBarButtonItem] = [new, settings]
        if !CloudStorage.viewingOnly {
            items.append(.quickMemo(from: self))
            if let back = home?.backToNoteItem() { items.append(back) }
        }
        navigationItem.rightBarButtonItems = items
        navigationItem.leftBarButtonItem = listButton()

        shade.backgroundColor = UIColor(white: 0, alpha: 0.25)
        shade.addAction(UIAction { [weak self] _ in self?.showList(false) }, for: .touchUpInside)
        shade.accessibilityLabel = "一覧を閉じる"
        shade.isAccessibilityElement = true
        shade.isHidden = true
        drawer.backgroundColor = .systemBackground
        drawer.isHidden = true
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.register(UITableViewCell.self, forCellReuseIdentifier: "chat")
        table.accessibilityIdentifier = "ai.list"
        line.backgroundColor = .separator
        close.addAction(UIAction { [weak self] _ in self?.showList(false) }, for: .touchUpInside)
        close.accessibilityLabel = "一覧を閉じる"
        close.accessibilityIdentifier = "ai.menuClose"
        heading.text = "会話"
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        heading.accessibilityTraits = .header
        drawer.addSubview(table)
        drawer.addSubview(close)
        drawer.addSubview(heading)
        drawer.addSubview(line)

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AIChatStore.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        observers.append(center.addObserver(forName: AIRunner.changed, object: nil, queue: .main) { [weak self] _ in self?.runsChanged() })
    }

    /// ☰: on iPadOS 26 the bar's own Liquid Glass button; before that the app's round one.
    private func listButton() -> UIBarButtonItem {
        let item: UIBarButtonItem
        let press = UIAction { [weak self] _ in
            guard let self else { return }
            self.showList(!self.isListShown)
        }
        if #available(iOS 26.0, *) {
            item = UIBarButtonItem(image: UIImage(systemName: "line.3.horizontal"), primaryAction: press)
        } else {
            let button = GlassButton(.menu)
            button.addAction(press, for: .touchUpInside)
            button.widthAnchor.constraint(equalToConstant: GlassButton.size).isActive = true
            button.heightAnchor.constraint(equalToConstant: GlassButton.size).isActive = true
            item = UIBarButtonItem(customView: button)
        }
        item.accessibilityLabel = "会話の一覧"
        item.accessibilityIdentifier = "ai.menu"
        return item
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The conversation looked at last (over a note, perhaps), else a new one.
        if detail == nil || detail?.chat != AIChatViewController.last { put(AIChatViewController(chat: AIChatViewController.last)) }
        AIChatStore.shared.load { [weak self] in
            self?.refresh()
            // (The memos made or brought since: ready for the first question.)
            AIMemoWords.shared.update()
        }
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        detail?.view.frame = view.bounds
        placeDrawer()
        // (The bar's buttons take their places after this.)
        if isListShown { DispatchQueue.main.async { [weak self] in self?.placeDrawer() } }
    }

    /// The whole page beside the sidebar, its bar too.
    private var host: UIView { navigationController?.view ?? view }

    private func placeDrawer() {
        let all = host.bounds
        shade.frame = all
        let width = min(320, (all.width * 0.85).rounded())
        let place = CGRect(x: isListShown ? 0 : -width - 1, y: 0, width: width, height: all.height)
        // (Not while it slides: only when it is different.)
        if drawer.frame != place { drawer.frame = place }
        let button = menuPlace(width)
        close.frame = button
        heading.frame = CGRect(x: button.maxX + 12, y: button.minY, width: max(0, width - button.maxX - 24), height: button.height)
        let top = button.maxY + 8
        table.frame = CGRect(x: 0, y: top, width: width, height: max(0, all.height - top))
        line.frame = CGRect(x: width, y: 0, width: 0.5, height: all.height)
    }

    /// Where the bar has its ☰ (it keeps clear of the window's own buttons).
    private func menuPlace(_ width: CGFloat) -> CGRect {
        let size = GlassButton.size
        var middle = CGPoint(x: host.safeAreaInsets.left + 16 + size / 2, y: host.safeAreaInsets.top + size / 2)
        if let bar = navigationController?.navigationBar, bar.frame.height > 0 { middle.y = bar.frame.midY }
        let shown: CGRect? = navigationItem.leftBarButtonItem?.frame(in: host)
        if let there = shown, there.width > 0, there.midX < width {
            middle = CGPoint(x: there.midX, y: there.midY)
        }
        return CGRect(x: middle.x - size / 2, y: middle.y - size / 2, width: size, height: size)
    }

    /// The list comes over the conversation, or goes.
    private func showList(_ shows: Bool) {
        guard shows != isListShown else { return }
        view.endEditing(true)
        if shows {
            refresh()
            // (Over the bar; in a narrow window the bottom bar stays over it.)
            host.addSubview(shade)
            host.addSubview(drawer)
            placeDrawer()
            shade.alpha = 0
            shade.isHidden = false
            drawer.isHidden = false
        }
        isListShown = shows
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.shade.alpha = shows ? 1 : 0
            self.placeDrawer()
        } completion: { [weak self] _ in
            guard let self, !self.isListShown else { return }
            self.shade.isHidden = true
            self.drawer.isHidden = true
        }
    }

    private func put(_ screen: AIChatViewController) {
        if let old = detail {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        detail = screen
        screen.onMade = { [weak self] _ in self?.refresh() }
        addChild(screen)
        screen.view.frame = view.bounds
        view.insertSubview(screen.view, at: 0)
        screen.didMove(toParent: self)
    }

    /// Shows a conversation (nil: a new one).
    func show(_ chat: UUID?) {
        loadViewIfNeeded()
        if navigationController?.topViewController !== self { navigationController?.popToViewController(self, animated: false) }
        if detail == nil || detail?.chat != chat { put(AIChatViewController(chat: chat)) }
        showList(false)
        refresh()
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
        navigationItem.title = detail?.chat.flatMap(AIChatStore.shared.chat)?.title ?? HomePage.ai.title
        guard isListShown || !drawer.isHidden || table.window == nil else { return table.reloadData() }
        table.reloadData()
        if let chosen = detail?.chat, let row = chats.firstIndex(where: { $0.id == chosen }) {
            table.selectRow(at: IndexPath(row: row, section: 1), animated: false, scrollPosition: .none)
        }
    }

    // MARK: The list

    func numberOfSections(in tableView: UITableView) -> Int { 2 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : chats.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "chat", for: indexPath)
        var content = cell.defaultContentConfiguration()
        if indexPath.section == 0 {
            content.text = "新しい会話"
            content.image = UIImage(systemName: "square.and.pencil")
            content.textProperties.color = .systemBlue
        } else {
            let chat = chats[indexPath.row]
            content.text = chat.title
            content.textProperties.numberOfLines = 1
            content.secondaryText = AIRunner.shared.isRunning(chat.id) ? "調べています…" : HomeDate.text(chat.modified)
            content.secondaryTextProperties.color = .secondaryLabel
        }
        cell.contentConfiguration = content
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 0 {
            tableView.deselectRow(at: indexPath, animated: true)
            show(nil)
        } else if chats.indices.contains(indexPath.row) {
            show(chats[indexPath.row].id)
        }
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.section == 1 else { return nil }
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
            if let self, self.detail?.chat == chat.id {
                self.put(AIChatViewController(chat: nil))
                self.refresh()
            }
        }
        present(dialog, animated: true)
    }
}
