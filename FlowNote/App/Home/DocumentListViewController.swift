import UIKit

/// One page of the home screen (書類, or よく使う項目): the large title, the row with the filter,
/// ＋新規 and the view menu (it scrolls away with the list), then the notes as a list or a grid.
/// Selection mode (from the view menu) shows the four buttons under the navigation bar.
final class DocumentListViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    let page: HomePage
    private unowned let library: LibraryViewController
    private(set) var options: HomeViewOptions
    private var items: [NoteLibrary.Entry] = []
    private var collectionView: UICollectionView!
    private let header = HomeHeaderRow()
    private let selectionBar = HomeSelectionBar()
    private let emptyLabel = UILabel()
    private(set) var selecting = false
    private var checked: Set<String> = []
    private var observers: [NSObjectProtocol] = []

    init(page: HomePage, library: LibraryViewController) {
        self.page = page
        self.library = library
        options = HomeViewOptions.load(page)
        // CI screenshots: `-FlowNoteHomeLayout grid` (for this run only; nothing is kept).
        if let layout = UserDefaults.standard.string(forKey: "FlowNoteHomeLayout").flatMap(HomeLayout.init) {
            options.layout = layout
        }
        super.init(nibName: nil, bundle: nil)
        title = page.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private var narrow: Bool { traitCollection.horizontalSizeClass == .compact }
    private var canChange: Bool { !CloudStorage.viewingOnly }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .always
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: makeLayout())
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(HomeListCell.self, forCellWithReuseIdentifier: HomeListCell.id)
        collectionView.register(HomeGridCell.self, forCellWithReuseIdentifier: HomeGridCell.id)
        collectionView.register(UICollectionReusableView.self, forSupplementaryViewOfKind: Self.headerKind, withReuseIdentifier: Self.headerKind)
        collectionView.accessibilityIdentifier = "home.\(page.rawValue)"
        view.addSubview(collectionView)
        selectionBar.isHidden = true
        selectionBar.onAction = { [weak self] action, source in self?.run(action, from: source) }
        view.addSubview(selectionBar)
        emptyLabel.text = "よく使う項目はありません\n書類の ☆ を押すとここに出ます"
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabel
        header.showsNewButton = page == .documents && canChange
        header.onNew = { [unowned self] in self.library.newMenu() }
        header.onFilterMenu = { [unowned self] in self.filterMenu() }
        header.onViewMenu = { [unowned self] in self.viewMenu() }
        updateHeader()
        updateBarItems()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: HomeFavorites.changed, object: nil, queue: .main) { [weak self] _ in
            self?.show(NoteLibrary.shared.entries)
        })
        observers.append(center.addObserver(forName: Theme.changed, object: nil, queue: .main) { [weak self] _ in
            self?.themeChanged()
        })
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _: UITraitCollection) in
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.reloadData()
        }
        show(NoteLibrary.shared.entries)
    }

    /// CI screenshots: `-FlowNoteHomeSelect YES` opens selection mode with the first note chosen,
    /// once the notes are listed.
    private var ciSelectPending = UserDefaults.standard.bool(forKey: "FlowNoteHomeSelect")

    private func ciSelectIfAsked() {
        guard ciSelectPending, page == .documents, canChange, let first = items.first else { return }
        ciSelectPending = false
        setSelecting(true)
        checked.insert(NoteLibrary.key(first.url))
        collectionView.reloadData()
        selectionChanged()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        selectionBar.frame = CGRect(x: 0, y: view.safeAreaInsets.top, width: view.bounds.width, height: HomeSelectionBar.height)
        let top = selecting ? HomeSelectionBar.height : 0
        if collectionView.contentInset.top != top { collectionView.contentInset.top = top }
        collectionView.verticalScrollIndicatorInsets.top = top
    }

    private func themeChanged() {
        updateHeader()
        updateBarItems()
        selectionBar.setEnabled(enabledActions)
        collectionView.reloadData()
    }

    // MARK: The notes

    /// Shows the library's notes (this page's, filtered and sorted).
    func show(_ entries: [NoteLibrary.Entry]) {
        var shown = page == .favorites ? entries.filter { HomeFavorites.shared.contains($0.id) } : entries
        shown = options.arrange(shown)
        items = shown
        let keys = Set(shown.map { NoteLibrary.key($0.url) })
        checked.formIntersection(keys)
        guard isViewLoaded else { return }
        collectionView.reloadData()
        collectionView.backgroundView = page == .favorites && items.isEmpty && options.filter != .folders ? emptyLabel : nil
        if selecting { selectionChanged() }
        ciSelectIfAsked()
    }

    private func model(_ entry: NoteLibrary.Entry, gridNarrow: Bool) -> HomeCellModel {
        let date = entry.id == nil ? "iCloudから読み込み中…" : HomeDate.text(entry.modified, withTime: !gridNarrow)
        return HomeCellModel(entry: entry, starred: HomeFavorites.shared.contains(entry.id), selecting: selecting,
                             checked: checked.contains(NoteLibrary.key(entry.url)), dateText: date, canStar: entry.id != nil)
    }

    // MARK: Layout

    static let headerKind = "home.header"
    static let headerHeight: CGFloat = 62

    private func makeLayout() -> UICollectionViewLayout {
        let config = UICollectionViewCompositionalLayoutConfiguration()
        let headerItem = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(Self.headerHeight)),
            elementKind: Self.headerKind, alignment: .top)
        config.boundarySupplementaryItems = [headerItem]
        return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] _, environment in
            guard let self else { return nil }
            let width = environment.container.effectiveContentSize.width
            if self.options.layout == .list {
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(HomeListCell.height))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
                let section = NSCollectionLayoutSection(group: group)
                section.contentInsets.bottom = 24
                return section
            }
            let metrics = HomeGridMetrics.make(width: width, narrow: self.narrow)
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(metrics.pitch),
                                                                                 heightDimension: .absolute(metrics.rowHeight)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(metrics.pitch * CGFloat(metrics.columns)),
                                                   heightDimension: .absolute(metrics.rowHeight)),
                repeatingSubitem: item, count: metrics.columns)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: metrics.side, bottom: 24, trailing: metrics.side)
            return section
        }, configuration: config)
    }

    private var gridMetrics: HomeGridMetrics {
        HomeGridMetrics.make(width: collectionView.bounds.width, narrow: narrow)
    }

    // MARK: Data source

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let entry = items[indexPath.item]
        if options.layout == .list {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeListCell.id, for: indexPath) as! HomeListCell
            cell.configure(model(entry, gridNarrow: false))
            cell.onStar = { [weak self] in self?.toggleStar(entry) }
            cell.onChevron = { [weak self] source in self?.showChevronMenu(from: source) }
            return cell
        }
        let metrics = gridMetrics
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeGridCell.id, for: indexPath) as! HomeGridCell
        cell.configure(model(entry, gridNarrow: metrics.narrow), metrics: metrics)
        cell.onStar = { [weak self] in self?.toggleStar(entry) }
        cell.onChevron = { [weak self] source in self?.showChevronMenu(from: source) }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: Self.headerKind, for: indexPath)
        if header.superview !== view {
            header.removeFromSuperview()
            header.frame = view.bounds
            header.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(header)
        }
        return view
    }

    // MARK: Taps

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        let entry = items[indexPath.item]
        guard selecting else { return library.open(entry) }
        let key = NoteLibrary.key(entry.url)
        if checked.contains(key) { checked.remove(key) } else { checked.insert(key) }
        reconfigure(indexPath)
        selectionChanged()
    }

    private func reconfigure(_ indexPath: IndexPath) {
        if let cell = collectionView.cellForItem(at: indexPath) as? HomeListCell {
            cell.configure(model(items[indexPath.item], gridNarrow: false))
        } else if let cell = collectionView.cellForItem(at: indexPath) as? HomeGridCell {
            let metrics = gridMetrics
            cell.configure(model(items[indexPath.item], gridNarrow: metrics.narrow), metrics: metrics)
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard !selecting, let indexPath = indexPaths.first else { return nil }
        let entry = items[indexPath.item]
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            return self.library.contextMenu(for: entry, source: { [weak self] in self?.collectionView.cellForItem(at: indexPath) })
        })
    }

    /// The star: on at once; off after asking.
    private func toggleStar(_ entry: NoteLibrary.Entry) {
        guard let id = entry.id else { return }
        guard HomeFavorites.shared.contains(id) else { return HomeFavorites.shared.set(id, starred: true) }
        let alert = UIAlertController(title: "「\(entry.title)」をよく使う項目から外しますか？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "外す", style: .destructive) { _ in HomeFavorites.shared.set(id, starred: false) })
        present(alert, animated: true)
    }

    /// The chevron's menu (empty for now). Pointed at where the chevron is now, in this page's
    /// view: the chevron belongs to a cell that the list may give to another note while the
    /// bubble is open (the bubble then jumped to that note's chevron).
    private func showChevronMenu(from source: UIView) {
        let popover = HomeEmptyPopover()
        popover.modalPresentationStyle = .popover
        popover.popoverPresentationController?.sourceView = view
        popover.popoverPresentationController?.sourceRect = source.convert(source.bounds, to: view)
        present(popover, animated: true)
    }

    // MARK: The header row and its menus

    private func updateHeader() {
        header.filterTitle = options.filter.title
        header.viewIcon = options.layout == .list ? "home-view-list" : "home-view-grid"
        header.update()
    }

    private func changeOptions(_ change: (inout HomeViewOptions) -> Void) {
        let before = options
        change(&options)
        guard options != before else { return }
        options.save(page)
        updateHeader()
        if options.layout != before.layout {
            collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        }
        show(NoteLibrary.shared.entries)
    }

    private func filterMenu() -> UIMenu {
        UIMenu(children: HomeFilter.allCases.map { filter in
            UIAction(title: filter.title, state: options.filter == filter ? .on : .off) { [weak self] _ in
                self?.changeOptions { $0.filter = filter }
            }
        })
    }

    private func viewMenu() -> UIMenu {
        var top: [UIMenuElement] = []
        if canChange {
            top.append(UIAction(title: "項目を選択", image: HomeIcon.image("home-menu-select")) { [weak self] _ in
                self?.setSelecting(true)
            })
        }
        let layouts = UIMenu(options: .displayInline, children: [
            UIAction(title: "グリッド", image: HomeIcon.image("home-view-grid"), state: options.layout == .grid ? .on : .off) { [weak self] _ in
                self?.changeOptions { $0.layout = .grid }
            },
            UIAction(title: "リスト", image: HomeIcon.image("home-view-list"), state: options.layout == .list ? .on : .off) { [weak self] _ in
                self?.changeOptions { $0.layout = .list }
            },
        ])
        let sorts = UIMenu(options: .displayInline, children: HomeSort.allCases.map { sort in
            let chosen = options.sort == sort
            let arrow = chosen ? HomeIcon.image(options.ascending ? "home-sort-up" : "home-sort-down") : nil
            return UIAction(title: sort.title, image: arrow, state: chosen ? .on : .off) { [weak self] _ in
                self?.changeOptions { $0.choose(sort) }
                // The menu stays open (ascending / descending can be tried in turn) and shows the change.
                guard let self else { return }
                self.header.updateVisibleViewMenu(self.viewMenu())
            }.keepingMenuPresented()
        })
        return UIMenu(children: [UIMenu(options: .displayInline, children: top), layouts, sorts])
    }

    // MARK: Selection mode

    private lazy var selectAllItem = UIBarButtonItem(title: "すべてを選択", primaryAction: UIAction { [weak self] _ in
        self?.toggleAll()
    })
    private lazy var doneButton: GlassButton = {
        let button = GlassButton(.done)
        button.accessibilityIdentifier = "home.selection.done"
        // Round, as in the page list. Not a bar item: the bar squeezes a custom view into a flat
        // capsule; it floats over the bar instead (`showDoneButton`).
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: GlassButton.size),
            button.heightAnchor.constraint(equalToConstant: GlassButton.size),
        ])
        button.addAction(UIAction { [weak self] _ in self?.setSelecting(false) }, for: .touchUpInside)
        return button
    }()

    private func updateBarItems() {
        if selecting {
            navigationItem.leftBarButtonItem = selectAllItem
            navigationItem.rightBarButtonItems = nil
            showDoneButton(true)
            return
        }
        showDoneButton(false)
        navigationItem.leftBarButtonItems = nil
        let settings = UIBarButtonItem(image: HomeIcon.image("home-settings"), primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(SettingsViewController(style: .insetGrouped), animated: true)
        })
        settings.accessibilityLabel = "設定"
        settings.accessibilityIdentifier = "home.settings"
        let search = UIBarButtonItem(image: HomeIcon.image("chrome-search"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.library.openSearch()
        })
        search.accessibilityLabel = "検索"
        search.accessibilityIdentifier = "home.search"
        // The iPhone's floating tab panel sits at the top right: its buttons go on the left.
        if traitCollection.userInterfaceIdiom == .phone {
            navigationItem.rightBarButtonItems = nil
            navigationItem.leftBarButtonItems = [settings, search]
        } else {
            navigationItem.rightBarButtonItems = [settings, search]
        }
    }

    /// Selection mode's ✓ over the bar's right end, where the settings and search were: its
    /// centre 40 from the right and 30 under the status bar (as the bar's buttons).
    private func showDoneButton(_ on: Bool) {
        guard on, let host = navigationController?.view else {
            doneButton.removeFromSuperview()
            return
        }
        guard doneButton.superview !== host else { return }
        host.addSubview(doneButton)
        NSLayoutConstraint.activate([
            doneButton.centerXAnchor.constraint(equalTo: host.safeAreaLayoutGuide.trailingAnchor, constant: -40),
            doneButton.centerYAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 30),
        ])
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if selecting { setSelecting(false) }
    }

    func setSelecting(_ on: Bool) {
        guard on != selecting else { return }
        selecting = on
        checked.removeAll()
        navigationItem.largeTitleDisplayMode = on ? .never : .always
        selectionBar.isHidden = !on
        updateBarItems()
        selectionChanged()
        view.setNeedsLayout()
        navigationController?.navigationBar.setNeedsLayout()
        collectionView.reloadData()
    }

    private func toggleAll() {
        let all = Set(items.map { NoteLibrary.key($0.url) })
        checked = checked == all ? [] : all
        collectionView.reloadData()
        selectionChanged()
    }

    private var enabledActions: Set<HomeSelectionBar.Action> {
        checked.isEmpty ? [] : Set(HomeSelectionBar.Action.allCases)
    }

    private func selectionChanged() {
        selectionBar.setEnabled(enabledActions)
        let all = !items.isEmpty && checked.count == items.count
        selectAllItem.title = all ? "すべての選択を解除" : "すべてを選択"
    }

    private var checkedEntries: [NoteLibrary.Entry] {
        items.filter { checked.contains(NoteLibrary.key($0.url)) }
    }

    private func run(_ action: HomeSelectionBar.Action, from source: UIView) {
        let entries = checkedEntries
        guard !entries.isEmpty else { return }
        switch action {
        case .export:
            library.export(entries)
        case .duplicate:
            library.duplicate(entries) { [weak self] in self?.setSelecting(false) }
        case .move:
            let alert = UIAlertController(title: "移動はまだ使えません", message: "フォルダを作れるようになったら使えます。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        case .trash:
            library.trash(entries, from: self) { [weak self] in self?.setSelecting(false) }
        }
    }
}

/// The row under the large title: the filter (☰ すべて) on the left; ＋新規 and the view menu on
/// the right. Its menus are made when they open.
final class HomeHeaderRow: UIView {
    var filterTitle = "すべて"
    var viewIcon = "home-view-list"
    var showsNewButton = true { didSet { newButton.isHidden = !showsNewButton } }
    var onNew: (() -> UIMenu)?
    var onFilterMenu: (() -> UIMenu)?
    var onViewMenu: (() -> UIMenu)?
    private let filterButton = UIButton(type: .custom)
    private let filterIcon = UIImageView()
    private let filterLabel = UILabel()
    private let newButton = UIButton(type: .custom)
    private let viewButton = UIButton(type: .custom)

    override init(frame: CGRect) {
        super.init(frame: frame)
        filterIcon.contentMode = .center
        filterLabel.font = .systemFont(ofSize: 17)
        filterButton.addSubview(filterIcon)
        filterButton.addSubview(filterLabel)
        filterButton.accessibilityIdentifier = "home.filter"
        filterButton.showsMenuAsPrimaryAction = true
        filterButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.onFilterMenu?().children ?? [])
        }])
        var config = UIButton.Configuration.filled()
        config.title = "新規"
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.titleLineBreakMode = .byClipping
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 17, weight: .medium)
            return out
        }
        newButton.configuration = config
        newButton.accessibilityIdentifier = "home.new"
        newButton.showsMenuAsPrimaryAction = true
        newButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.onNew?().children ?? [])
        }])
        viewButton.accessibilityLabel = "表示と並べ替え"
        viewButton.accessibilityIdentifier = "home.view"
        viewButton.showsMenuAsPrimaryAction = true
        viewButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.onViewMenu?().children ?? [])
        }])
        [filterButton, newButton, viewButton].forEach(addSubview)
    }

    /// The view menu while it is open: shown again as `menu` (a sort chosen, the menu stays).
    func updateVisibleViewMenu(_ menu: UIMenu) {
        viewButton.contextMenuInteraction?.updateVisibleMenu { _ in menu }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update() {
        filterIcon.image = HomeIcon.image("home-filter")
        filterIcon.tintColor = HomeColors.label
        filterLabel.text = filterTitle
        filterLabel.textColor = HomeColors.label
        filterButton.accessibilityLabel = "絞り込み：\(filterTitle)"
        var config = newButton.configuration
        config?.image = HomeIcon.image("home-plus")
        config?.baseBackgroundColor = HomeColors.newButton
        config?.baseForegroundColor = HomeColors.newButtonText
        newButton.configuration = config
        viewButton.setImage(HomeIcon.image(viewIcon), for: .normal)
        viewButton.tintColor = HomeColors.label
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let mid = bounds.midY, w = bounds.width
        filterLabel.sizeToFit()
        filterButton.frame = CGRect(x: 14, y: mid - 22, width: 55 - 14 + filterLabel.bounds.width + 8, height: 44)
        filterIcon.frame = CGRect(x: 32 - 14 - 15, y: 7, width: 30, height: 30)
        filterLabel.frame.origin = CGPoint(x: 55 - 14, y: 22 - filterLabel.bounds.height / 2)
        viewButton.frame = CGRect(x: w - 36 - 22, y: mid - 22, width: 44, height: 44)
        newButton.frame = CGRect(x: w - 62 - 92, y: mid - 18, width: 92, height: 36)
    }
}

private extension UIAction {
    /// The menu stays open when this is chosen.
    func keepingMenuPresented() -> UIAction {
        attributes.insert(.keepsMenuPresented)
        return self
    }
}
