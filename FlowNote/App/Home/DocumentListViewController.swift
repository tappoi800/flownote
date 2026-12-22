import UIKit

/// One place of the home screen: a page (書類, or よく使う項目) or a folder opened from either.
/// A page has the large title; a folder has its name small and bold at the top from the start,
/// and the round back button. Then the row with the filter, ＋新規 and the view menu (it scrolls
/// away with the list), then the folders and notes as a list or a grid. Selection mode (from
/// the view menu) shows the four buttons under the navigation bar. Notes and folders are
/// dragged onto a folder to move them into it.
final class DocumentListViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    let page: HomePage
    /// The folder shown (its path; "" the top), or nil for the favourites page itself.
    private(set) var folder: String?
    private unowned let library: LibraryViewController
    private(set) var options: HomeViewOptions
    private var items: [HomeItem] = []
    /// `HomeItem.key` of `items`.
    private var keys: [String] = []
    /// On screen (or coming): a list that is not is brought up to date when it is shown.
    private var onScreen = false
    private var shownOnce = false
    private var shownMarks = (stars: 0, day: Date.distantPast)
    /// Times the whole list was made anew, and rows were changed one by one (tests, CI).
    private(set) var changesForTesting = (whole: 0, single: 0)
    private var collectionView: UICollectionView!
    /// The rows or tiles not shown (`LibraryViewController.hidesItems`).
    var hidesItems = false {
        didSet {
            guard isViewLoaded, hidesItems != oldValue else { return }
            collectionView.visibleCells.forEach { $0.isHidden = hidesItems }
            emptyLabel.alpha = hidesItems ? 0 : 1
        }
    }
    private let header = HomeHeaderRow()
    /// ＋新規 (CI opens its bubble from it).
    var newButton: UIView { header.newButton }
    private let selectionBar = HomeSelectionBar()
    private let emptyLabel = UILabel()
    private(set) var selecting = false
    private var checked: Set<String> = []
    private var observers: [NSObjectProtocol] = []

    init(page: HomePage, library: LibraryViewController, folder: String? = nil) {
        self.page = page
        self.library = library
        self.folder = folder ?? (page == .documents ? "" : nil)
        options = HomeViewOptions.load(page, folder: folder ?? "")
        // CI screenshots: `-FlowNoteHomeLayout grid` (for this run only; nothing is kept).
        if let layout = UserDefaults.standard.string(forKey: "FlowNoteHomeLayout").flatMap(HomeLayout.init) {
            options.layout = layout
        }
        super.init(nibName: nil, bundle: nil)
        title = isFolder ? Self.name(of: folder ?? "") : page.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// A folder (not one of the pages).
    var isFolder: Bool { !(folder ?? "").isEmpty }
    private static func name(of path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
    private var optionsFolder: String { folder ?? "" }
    private var narrow: Bool { traitCollection.horizontalSizeClass == .compact }
    private var canChange: Bool { !CloudStorage.viewingOnly }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = isFolder ? .never : .always
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: makeLayout())
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = canChange
        collectionView.register(HomeListCell.self, forCellWithReuseIdentifier: HomeListCell.id)
        collectionView.register(HomeGridCell.self, forCellWithReuseIdentifier: HomeGridCell.id)
        collectionView.register(UICollectionReusableView.self, forSupplementaryViewOfKind: Self.headerKind, withReuseIdentifier: Self.headerKind)
        collectionView.accessibilityIdentifier = isFolder ? "home.folder" : "home.\(page.rawValue)"
        view.addSubview(collectionView)
        selectionBar.isHidden = true
        selectionBar.onAction = { [weak self] action, source in self?.run(action, from: source) }
        view.addSubview(selectionBar)
        emptyLabel.text = "よく使う項目はありません\n書類の ☆ を押すとここに出ます"
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabel
        header.showsNewButton = folder != nil && canChange
        header.onNew = { [unowned self] button in self.library.showNewMenu(in: self.folder ?? "", from: button) }
        header.onFilterMenu = { [unowned self] in self.filterMenu() }
        header.onViewMenu = { [unowned self] in self.viewMenu() }
        updateHeader()
        updateBarItems()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: HomeFavorites.changed, object: nil, queue: .main) { [weak self] _ in
            self?.showLibrary()
        })
        observers.append(center.addObserver(forName: .flowNoteCoversChanged, object: nil, queue: .main) { [weak self] note in
            guard let self, self.shownOnce, let keys = note.userInfo?["notes"] as? Set<String> else { return }
            self.coversChanged(keys)
        })
        observers.append(center.addObserver(forName: Theme.changed, object: nil, queue: .main) { [weak self] _ in
            self?.themeChanged()
        })
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _: UITraitCollection) in
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.reloadData()
        }
        showLibrary()
    }

    /// CI screenshots: `-FlowNoteHomeSelect YES` opens selection mode with the first note chosen,
    /// once the notes are listed.
    private var ciSelectPending = UserDefaults.standard.bool(forKey: "FlowNoteHomeSelect")

    private func ciSelectIfAsked() {
        guard ciSelectPending, page == .documents, !isFolder, canChange,
              let first = items.first(where: { !$0.isFolder }) ?? items.first else { return }
        ciSelectPending = false
        setSelecting(true)
        checked.insert(first.key)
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

    /// The folder was renamed or moved (the list now shows it at `path`).
    func folderMoved(to path: String) {
        folder = path
        title = Self.name(of: path)
    }

    // MARK: The notes and folders

    /// Shows what the library holds here (filtered and sorted): the folder's own folders and
    /// notes; on the favourites page, the starred ones wherever they are.
    /// Only what is different is changed on screen; a list not on screen waits until it is shown.
    /// `anew`: the whole list is made again (another order or filter).
    func showLibrary(anew: Bool = false) {
        guard isViewLoaded, onScreen || !shownOnce else { return }
        WorkMeter.measure("showLibrary, one list") { showNow(anew: anew) }
    }

    private func showNow(anew: Bool) {
        let listing = NoteLibrary.shared.listing
        var shown: [HomeItem]
        if let folder {
            shown = listing.folders(in: folder).map(HomeItem.folder) + listing.notes(in: folder).map(HomeItem.note)
                + listing.shortcuts(in: folder).map(HomeItem.note)
        } else {
            let favorites = HomeFavorites.shared
            shown = favorites.folders.compactMap { listing.folder($0) }.map(HomeItem.folder)
                + favorites.ids.compactMap { listing.entry($0) }.map(HomeItem.note)
        }
        shown = options.arrange(shown)
        put(in: shown, anew: anew || !shownOnce)
        // The stars, and the days in words (今日, 昨日), changed since the rows were made.
        let marks = (stars: HomeFavorites.shared.changes, day: Calendar.current.startOfDay(for: Date()))
        if shownOnce, marks != shownMarks { collectionView.reconfigureItems(at: collectionView.indexPathsForVisibleItems) }
        shownMarks = marks
        shownOnce = true
        if !checked.isEmpty { checked.formIntersection(Set(keys)) }
        let background = folder == nil && items.isEmpty && options.filter != .folders ? emptyLabel : nil
        if collectionView.backgroundView !== background { collectionView.backgroundView = background }
        if selecting { selectionChanged() }
        ciSelectIfAsked()
    }

    private func put(in shown: [HomeItem], anew: Bool) {
        let old = items, oldKeys = keys, newKeys = shown.map(\.key)
        if anew || oldKeys.isEmpty {
            guard anew || !shown.isEmpty else { return }
            (items, keys) = (shown, newKeys)
            changesForTesting.whole += 1
            if !shown.isEmpty { LaunchLog.mark("最初の画面（ホームの一覧）") }
            return collectionView.reloadData()
        }
        var changed: [Int]
        if oldKeys == newKeys {
            (items, keys) = (shown, newKeys)
            changed = shown.indices.filter { shown[$0] != old[$0] }
        } else if let changes = ListChanges.between(oldKeys, newKeys) {
            UIView.performWithoutAnimation {
                collectionView.performBatchUpdates {
                    self.items = shown
                    self.keys = newKeys
                    self.collectionView.deleteItems(at: changes.out.map { IndexPath(item: $0, section: 0) })
                    self.collectionView.insertItems(at: changes.into.map { IndexPath(item: $0, section: 0) })
                }
            }
            changesForTesting.single += changes.out.count + changes.into.count
            let before = Dictionary(uniqueKeysWithValues: zip(oldKeys, old))
            let into = Set(changes.into)
            changed = shown.indices.filter { !into.contains($0) && before[newKeys[$0]] != shown[$0] }
        } else {
            (items, keys) = (shown, newKeys)
            changesForTesting.whole += 1
            return collectionView.reloadData()
        }
        guard !changed.isEmpty else { return }
        changesForTesting.single += changed.count
        collectionView.reconfigureItems(at: changed.map { IndexPath(item: $0, section: 0) })
    }

    /// Covers came: only those notes' rows.
    private func coversChanged(_ keys: Set<String>) {
        guard onScreen else { return }  // (seen as different when it is shown again)
        var rows: [IndexPath] = []
        for (i, item) in items.enumerated() {
            guard case .note(var entry) = item, keys.contains(entry.key), let now = NoteLibrary.shared.listing.entry(at: entry.key) else { continue }
            entry.cover = now.cover
            items[i] = .note(entry)
            rows.append(IndexPath(item: i, section: 0))
        }
        guard !rows.isEmpty else { return }
        changesForTesting.single += rows.count
        collectionView.reconfigureItems(at: rows)
    }

    /// What the list shows (tests, CI).
    var titlesForTesting: [String] { items.map(\.title) }

    // MARK: Ahead of the scrolling

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        CoverStore.shared.prepare(entries(indexPaths))
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        CoverStore.shared.stopPreparing(entries(indexPaths))
    }

    private func entries(_ paths: [IndexPath]) -> [NoteLibrary.Entry] {
        paths.compactMap { items.indices.contains($0.item) ? items[$0.item].entry : nil }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // (Nothing that can wait runs while the list moves.)
        if onScreen, scrollView.contentOffset != lastOffset { UserActivity.shared.moved() }
        lastOffset = scrollView.contentOffset
    }
    private var lastOffset = CGPoint.zero

    private func starred(_ item: HomeItem) -> Bool {
        switch item {
        case .note(let entry): return HomeFavorites.shared.contains(entry.id)
        case .folder(let folder): return HomeFavorites.shared.contains(folder: folder.path)
        }
    }

    private func model(_ item: HomeItem, gridNarrow: Bool) -> HomeCellModel {
        let date: String
        if let entry = item.entry, entry.id == nil {
            date = "iCloudから読み込み中…"
        } else {
            date = HomeDate.text(item.modified, withTime: !gridNarrow)
        }
        return HomeCellModel(item: item, starred: starred(item), selecting: selecting, checked: checked.contains(item.key),
                             dateText: date, canStar: item.isFolder || item.entry?.id != nil)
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
        let item = items[indexPath.item]
        if options.layout == .list {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeListCell.id, for: indexPath) as! HomeListCell
            cell.configure(model(item, gridNarrow: false))
            cell.onStar = { [weak self] in self?.toggleStar(item) }
            cell.onChevron = { [weak self] source in self?.showItemMenu(item, from: source) }
            cell.isHidden = hidesItems
            return cell
        }
        let metrics = gridMetrics
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeGridCell.id, for: indexPath) as! HomeGridCell
        cell.configure(model(item, gridNarrow: metrics.narrow), metrics: metrics)
        cell.onStar = { [weak self] in self?.toggleStar(item) }
        cell.onChevron = { [weak self] source in self?.showItemMenu(item, from: source) }
        cell.isHidden = hidesItems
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
        let item = items[indexPath.item]
        guard selecting else {
            switch item {
            case .note(let entry): return library.open(entry)
            case .folder(let folder): return open(folder)
            }
        }
        if checked.contains(item.key) { checked.remove(item.key) } else { checked.insert(item.key) }
        reconfigure(indexPath)
        selectionChanged()
    }

    /// The folder's own list, pushed on this page's stack (from the favourites page too).
    func open(_ folder: NoteLibrary.Folder) {
        let list = DocumentListViewController(page: page, library: library, folder: folder.path)
        navigationController?.pushViewController(list, animated: true)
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
        guard !selecting, let indexPath = indexPaths.first, case .note(let entry) = items[indexPath.item] else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            return self.library.contextMenu(for: entry, source: { [weak self] in self?.collectionView.cellForItem(at: indexPath) })
        })
    }

    /// The star: on at once; off after asking.
    private func toggleStar(_ item: HomeItem) {
        let set: (Bool) -> Void
        switch item {
        case .note(let entry):
            guard let id = entry.id else { return }
            set = { HomeFavorites.shared.set(id, starred: $0) }
        case .folder(let folder):
            set = { HomeFavorites.shared.set(folder: folder.path, starred: $0) }
        }
        guard starred(item) else { return set(true) }
        let alert = UIAlertController(title: "「\(item.title)」をよく使う項目から外しますか？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "外す", style: .destructive) { _ in set(false) })
        present(alert, animated: true)
    }

    private func showItemMenu(_ item: HomeItem, from source: UIView) {
        guard canChange else { return }
        library.showItemMenu(item, from: source, in: view, by: self)
    }

    // MARK: Dragging onto a folder

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard canChange, !selecting else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = items[indexPath.item]
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, itemsForAddingTo session: UIDragSession,
                        at indexPath: IndexPath, point: CGPoint) -> [UIDragItem] {
        self.collectionView(collectionView, itemsForBeginning: session, at: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
        true
    }

    /// The folder under the finger, if everything dragged may go into it (a folder never into
    /// itself or a folder inside it).
    private func dropTarget(_ session: UIDropSession, at indexPath: IndexPath?) -> NoteLibrary.Folder? {
        guard let indexPath, indexPath.item < items.count, case .folder(let target) = items[indexPath.item],
              session.localDragSession != nil else { return nil }
        let dragged = session.items.compactMap { $0.localObject as? HomeItem }
        guard !dragged.isEmpty else { return nil }
        for item in dragged {
            if case .folder(let folder) = item,
               target.path == folder.path || target.path.hasPrefix(folder.path + "/") { return nil }
            if item.key == HomeItem.folder(target).key { return nil }
        }
        return target
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        guard dropTarget(session, at: destinationIndexPath) != nil else {
            return UICollectionViewDropProposal(operation: session.localDragSession == nil ? .cancel : .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let target = dropTarget(coordinator.session, at: coordinator.destinationIndexPath) else { return }
        let dragged = coordinator.items.compactMap { $0.dragItem.localObject as? HomeItem }
        library.move(dragged, into: target.path)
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
        options.save(page, folder: optionsFolder)
        updateHeader()
        if options.layout != before.layout {
            collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        }
        showLibrary(anew: true)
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
            navigationItem.hidesBackButton = true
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
        var left: [UIBarButtonItem] = []
        if isFolder {
            // A folder: the round back button (one level up).
            navigationItem.hidesBackButton = true
            let back = UIBarButtonItem(image: HomeIcon.image("folder-back"), primaryAction: UIAction { [weak self] _ in
                self?.navigationController?.popViewController(animated: true)
            })
            back.accessibilityLabel = "戻る"
            back.accessibilityIdentifier = "home.folder.back"
            left.append(back)
        }
        // The iPhone's floating tab panel sits at the top right: its buttons go on the left.
        if traitCollection.userInterfaceIdiom == .phone {
            navigationItem.rightBarButtonItems = nil
            navigationItem.leftBarButtonItems = left + [settings, search]
        } else {
            navigationItem.leftBarButtonItems = left
            navigationItem.rightBarButtonItems = [settings, search]
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        onScreen = true
        updateBarItems()
        // (Under a note fading out the list stays as it was until the fade is over.)
        if !library.holdsReload { showLibrary() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onScreen = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        ciMenuIfAsked()
    }

    /// CI screenshots: `-FlowNoteHomeMenu note` (or `folder`) opens the chevron's bubble of the
    /// first note (folder) of a folder's list.
    private var ciMenuPending = UserDefaults.standard.string(forKey: "FlowNoteHomeMenu")

    private func ciMenuIfAsked() {
        guard isFolder, let kind = ciMenuPending else { return }
        ciMenuPending = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, let index = self.items.firstIndex(where: { $0.isFolder == (kind == "folder") }) else { return }
            let path = IndexPath(item: index, section: 0)
            let cell = self.collectionView.cellForItem(at: path)
            guard let chevron = (cell as? HomeListCell)?.chevron ?? (cell as? HomeGridCell)?.chevron else { return }
            self.showItemMenu(self.items[index], from: chevron)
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
        navigationItem.largeTitleDisplayMode = on || isFolder ? .never : .always
        selectionBar.isHidden = !on
        updateBarItems()
        selectionChanged()
        view.setNeedsLayout()
        navigationController?.navigationBar.setNeedsLayout()
        collectionView.reloadData()
    }

    private func toggleAll() {
        let all = Set(items.map(\.key))
        checked = checked == all ? [] : all
        collectionView.reloadData()
        selectionChanged()
    }

    private var enabledActions: Set<HomeSelectionBar.Action> {
        guard !checked.isEmpty else { return [] }
        var actions = Set(HomeSelectionBar.Action.allCases)
        // Folders are not copied (as in the chevron's bubble).
        if checkedItems.contains(where: \.isFolder) { actions.remove(.duplicate) }
        return actions
    }

    private func selectionChanged() {
        selectionBar.setEnabled(enabledActions)
        let all = !items.isEmpty && checked.count == items.count
        selectAllItem.title = all ? "すべての選択を解除" : "すべてを選択"
    }

    private var checkedItems: [HomeItem] {
        items.filter { checked.contains($0.key) }
    }

    private func run(_ action: HomeSelectionBar.Action, from source: UIView) {
        let chosen = checkedItems
        guard !chosen.isEmpty, enabledActions.contains(action) else { return }
        switch action {
        case .export:
            library.export(chosen)
        case .duplicate:
            library.duplicate(chosen.compactMap(\.entry)) { [weak self] in self?.setSelecting(false) }
        case .move:
            library.showMove(chosen) { [weak self] in self?.setSelecting(false) }
        case .trash:
            library.trash(chosen, from: self) { [weak self] in self?.setSelecting(false) }
        }
    }
}

/// The row under the large title: the filter (☰ すべて) on the left; ＋新規 (its bubble) and the
/// view menu on the right. Its menus are made when they open.
final class HomeHeaderRow: UIView {
    var filterTitle = "すべて"
    var viewIcon = "home-view-list"
    var showsNewButton = true { didSet { newButton.isHidden = !showsNewButton } }
    /// ＋新規 was tapped (the button, for its bubble to point at).
    var onNew: ((UIView) -> Void)?
    var onFilterMenu: (() -> UIMenu)?
    var onViewMenu: (() -> UIMenu)?
    private let filterButton = UIButton(type: .custom)
    private let filterIcon = UIImageView()
    private let filterLabel = UILabel()
    let newButton = UIButton(type: .custom)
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
        newButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onNew?(self.newButton)
        }, for: .touchUpInside)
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
