import UIKit

/// The words searched on the home screen, newest first (kept on this device; the same word
/// once). A word is kept when a result is opened or the search key is pressed, not as it is typed.
struct HomeSearchHistory {
    static let key = "FlowNote.homeSearch.history"
    static let limit = 20
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var words: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    func add(_ word: String) {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        let key = SearchIndex.normalize(word)
        let rest = words.filter { SearchIndex.normalize($0) != key }
        defaults.set(Array(([word] + rest).prefix(Self.limit)), forKey: Self.key)
    }

    func clear() { defaults.removeObject(forKey: Self.key) }
}

/// The home screen's search, in place of the list (the sidebar stays): the round back button,
/// the search field (the keyboard at once), then
///
/// - with nothing typed: 「最近検索したキーワード」 and 消去, the words as grey chips that wrap
///   (each row spread to both edges, the last as it is); a chip searches its word.
/// - with a word: the results as the home grid shows notes and folders (name matches — folders,
///   then notes — then notes whose text matches), a short line when there are none.
///
/// Opened from inside a folder, 「このフォルダのみ」 (off at first) keeps the search to that
/// folder and the folders in it. Results come a moment after typing stops.
final class HomeSearchViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching, UITextFieldDelegate {
    static let fieldTop: CGFloat = 61.5          // under the safe area's top (85.5 on screen)
    static let fieldHeight: CGFloat = 45
    static let fieldSide: CGFloat = 19.5
    static let debounce: TimeInterval = 0.25

    /// The folder it was opened in ("" or nil: 書類 or よく使う項目: no 「このフォルダのみ」).
    let folder: String?
    private unowned let library: LibraryViewController
    private let history = HomeSearchHistory()

    private let backButton = GlassButton(.back)
    private let fieldBox = PlacePickerViewController.glassView()
    private let magnifier = UIImageView()
    let field = UITextField()
    private let clearButton = UIButton(type: .custom)
    private let scopeRow = UIView()
    private let scopeLabel = UILabel()
    let scopeSwitch = UISwitch()
    private let recent = HomeSearchRecentView()
    private var collectionView: UICollectionView!
    private let emptyLabel = UILabel()

    private(set) var results: [LibrarySearch.Found] = []
    private(set) var query = ""
    private var pending: DispatchWorkItem?
    private var generation = 0
    private var observers: [NSObjectProtocol] = []
    private static let queue = DispatchQueue(label: "flownote.home-search", qos: .userInitiated)
    /// Seconds from the last keystroke (or a chip) to the results on screen (CI).
    private(set) var lastSeconds: Double = 0
    private var typedAt: CFTimeInterval = 0
    var onResults: (() -> Void)?

    init(folder: String?, library: LibraryViewController) {
        self.folder = folder
        self.library = library
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    var offersScope: Bool { !(folder ?? "").isEmpty }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "homeSearch"
        backButton.accessibilityIdentifier = "homeSearch.back"
        backButton.addAction(UIAction { [weak self] _ in self?.navigationController?.popViewController(animated: true) },
                             for: .touchUpInside)

        fieldBox.layer.cornerRadius = Self.fieldHeight / 2
        magnifier.image = HomeIcon.original("share-search")
            ?? UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        magnifier.tintColor = .label
        magnifier.contentMode = .center
        field.font = .systemFont(ofSize: 18)
        field.textColor = .label
        field.attributedPlaceholder = NSAttributedString(string: "検索", attributes: [.foregroundColor: HomeSearchStyle.placeholder])
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.clearButtonMode = .never
        field.delegate = self
        field.accessibilityIdentifier = "homeSearch.field"
        field.addAction(UIAction { [weak self] _ in self?.textChanged() }, for: .editingChanged)
        let clearImage = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
        clearButton.setImage(clearImage?.withRenderingMode(.alwaysOriginal).withTintColor(HomeSearchStyle.clear), for: .normal)
        clearButton.accessibilityLabel = "消去"
        clearButton.accessibilityIdentifier = "homeSearch.clear"
        clearButton.isHidden = true
        clearButton.addAction(UIAction { [weak self] _ in
            self?.field.text = ""
            self?.textChanged()
        }, for: .touchUpInside)
        for part in [magnifier, field, clearButton] as [UIView] { fieldBox.contentView.addSubview(part) }

        scopeLabel.text = "このフォルダのみ"
        scopeLabel.font = .systemFont(ofSize: 17)
        scopeSwitch.isOn = false
        scopeSwitch.accessibilityIdentifier = "homeSearch.scope"
        scopeSwitch.addAction(UIAction { [weak self] _ in self?.search(now: true) }, for: .valueChanged)
        scopeRow.addSubview(scopeLabel)
        scopeRow.addSubview(scopeSwitch)
        scopeRow.isHidden = !offersScope

        recent.onWord = { [weak self] word in self?.searchWord(word) }
        recent.onClear = { [weak self] in
            self?.history.clear()
            self?.showRecent()
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.register(HomeGridCell.self, forCellWithReuseIdentifier: HomeGridCell.id)
        collectionView.accessibilityIdentifier = "homeSearch.results"
        emptyLabel.text = "見つかりませんでした"
        emptyLabel.font = .systemFont(ofSize: 17)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.accessibilityIdentifier = "homeSearch.none"

        for part in [collectionView!, recent, scopeRow, fieldBox, backButton] as [UIView] { view.addSubview(part) }
        showRecent()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            self?.libraryRead()
        })
        observers.append(center.addObserver(forName: .flowNoteCoversChanged, object: nil, queue: .main) { [weak self] note in
            guard let self, let keys = note.userInfo?["notes"] as? Set<String> else { return }
            for (i, found) in self.results.enumerated() {
                guard case .note(var entry) = found.item, keys.contains(entry.key) else { continue }
                entry.cover = NoteLibrary.shared.listing.entry(at: entry.key)?.cover
                self.results[i].item = .note(entry)
                self.collectionView.reconfigureItems(at: [IndexPath(item: i, section: 0)])
            }
        })
        observers.append(center.addObserver(forName: LibraryText.updated, object: nil, queue: .main) { [weak self] _ in
            self?.textUpdated()
        })
        observers.append(center.addObserver(forName: HomeFavorites.changed, object: nil, queue: .main) { [weak self] _ in
            self?.collectionView.reloadData()
        })
        // The text of the notes, in the background (only what changed since it was last read).
        LibraryText.shared.isWaitedFor = true
        LibraryText.shared.update(NoteLibrary.shared.entries)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        LibraryText.shared.isWaitedFor = true
        showRecent()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if query.isEmpty { field.becomeFirstResponder() }
        // Back from a note: what changed meanwhile is read again (only those notes).
        if !isMovingToParent { libraryRead() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        field.resignFirstResponder()
        LibraryText.shared.isWaitedFor = false
        // Back on a list, or a folder opened from a result: the lists have their bar.
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, top = view.safeAreaInsets.top
        let size = GlassButton.size
        backButton.frame = CGRect(x: 32 - size / 2, y: top + 30.25 - size / 2, width: size, height: size)
        fieldBox.frame = CGRect(x: Self.fieldSide, y: top + Self.fieldTop, width: w - 2 * Self.fieldSide, height: Self.fieldHeight)
        let fw = fieldBox.bounds.width
        magnifier.frame = CGRect(x: 22.75 - 12, y: 0, width: 24, height: Self.fieldHeight)
        clearButton.frame = CGRect(x: fw - 44, y: 0, width: 44, height: Self.fieldHeight)
        field.frame = CGRect(x: 40.5, y: 0, width: fw - 40.5 - 44, height: Self.fieldHeight)
        var y = fieldBox.frame.maxY
        if offersScope {
            scopeRow.frame = CGRect(x: Self.fieldSide, y: y + 8, width: w - 2 * Self.fieldSide, height: 44)
            let toggle = scopeSwitch.sizeThatFits(.zero)
            scopeSwitch.frame = CGRect(x: scopeRow.bounds.width - toggle.width - 4, y: (44 - toggle.height) / 2,
                                       width: toggle.width, height: toggle.height)
            scopeLabel.frame = CGRect(x: 4, y: 0, width: scopeSwitch.frame.minX - 12, height: 44)
            y = scopeRow.frame.maxY
        }
        recent.frame = CGRect(x: 0, y: y + 24.5, width: w, height: max(0, view.bounds.height - y - 24.5))
        collectionView.frame = CGRect(x: 0, y: y + 8, width: w, height: max(0, view.bounds.height - y - 8))
    }

    // MARK: Typing and searching

    private func textChanged() {
        let text = field.text ?? ""
        clearButton.isHidden = text.isEmpty
        typedAt = CACurrentMediaTime()
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            pending?.cancel()
            generation += 1
            query = ""
            results = []
            showRecent()
            return
        }
        search(now: false)
    }

    /// A word from a chip (or CI): in the field, searched now.
    func searchWord(_ word: String) {
        loadViewIfNeeded()
        field.text = word
        clearButton.isHidden = word.isEmpty
        typedAt = CACurrentMediaTime()
        search(now: true)
    }

    /// Searches the field's word: after typing stops (`debounce`), or `now`.
    private func search(now: Bool, timed: Bool = true) {
        pending?.cancel()
        let text = field.text ?? ""
        guard !SearchIndex.normalize(text).isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in self?.run(text, timed: timed) }
        pending = work
        if now {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounce, execute: work)
        }
    }

    private func run(_ text: String, timed: Bool) {
        generation += 1
        let mine = generation
        let shared = NoteLibrary.shared
        let entries = shared.entries, shortcuts = shared.shortcuts, folders = shared.folders
        let scope = LibrarySearch.Scope(folder: offersScope && scopeSwitch.isOn ? folder : nil)
        let started = typedAt
        Self.queue.async {
            let found = LibrarySearch.search(text, scope: scope, entries: entries, shortcuts: shortcuts, folders: folders,
                                             text: LibraryText.shared)
            DispatchQueue.main.async { [weak self] in
                guard let self, mine == self.generation else { return }
                self.query = text
                let same = self.isViewLoaded && !self.collectionView.isHidden && self.results == found
                self.results = found
                if timed { self.lastSeconds = CACurrentMediaTime() - started }
                // (The same results: nothing is drawn again.)
                if !same || found.isEmpty { self.showResults() }
                self.onResults?()
            }
        }
    }

    /// More notes' text is ready: searched again, at most once a second (a large library's text
    /// comes note by note).
    private func textUpdated() {
        guard !query.isEmpty, view.window != nil, !searchesAgain else { return }
        searchesAgain = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.searchesAgain = false
            guard !self.query.isEmpty, self.view.window != nil else { return }
            self.search(now: true, timed: false)
        }
    }
    private var searchesAgain = false

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.isTracking || scrollView.isDecelerating { UserActivity.shared.moved() }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        CoverStore.shared.prepare(entries(indexPaths))
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        CoverStore.shared.stopPreparing(entries(indexPaths))
    }

    private func entries(_ paths: [IndexPath]) -> [NoteLibrary.Entry] {
        paths.compactMap { results.indices.contains($0.item) ? results[$0.item].item.entry : nil }
    }

    /// The library was read again: the results (or the chips' screen) follow it.
    private func libraryRead() {
        // Only while it is on screen (nothing runs behind an open note).
        guard view.window != nil else { return }
        LibraryText.shared.update(NoteLibrary.shared.entries)
        if query.isEmpty { return }
        search(now: true, timed: false)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        history.add(textField.text ?? "")
        textField.resignFirstResponder()
        search(now: true)
        return true
    }

    private func showRecent() {
        guard isViewLoaded else { return }
        let typed = !(field.text ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        recent.isHidden = typed
        collectionView.isHidden = !typed
        if !typed {
            recent.words = history.words
            results = []
            collectionView.reloadData()
        }
    }

    private func showResults() {
        // Before its view is made (pushed on a stack not on screen) there is nothing to show yet.
        guard isViewLoaded else { return }
        recent.isHidden = true
        collectionView.isHidden = false
        collectionView.backgroundView = results.isEmpty ? emptyLabel : nil
        collectionView.reloadData()
    }

    // MARK: Results (the home grid's cells)

    private var narrow: Bool { traitCollection.horizontalSizeClass == .compact }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] _, environment in
            let metrics = HomeGridMetrics.make(width: environment.container.effectiveContentSize.width, narrow: self?.narrow ?? false)
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(metrics.pitch),
                                                                                 heightDimension: .absolute(metrics.rowHeight)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(metrics.pitch * CGFloat(metrics.columns)),
                                                   heightDimension: .absolute(metrics.rowHeight)),
                repeatingSubitem: item, count: metrics.columns)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: metrics.side, bottom: 24, trailing: metrics.side)
            return section
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { results.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let item = results[indexPath.item].item
        let metrics = HomeGridMetrics.make(width: collectionView.bounds.width, narrow: narrow)
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeGridCell.id, for: indexPath) as! HomeGridCell
        cell.configure(model(item, narrow: metrics.narrow), metrics: metrics)
        cell.onStar = { [weak self] in self?.toggleStar(item) }
        cell.onChevron = { [weak self] source in
            guard let self else { return }
            self.library.showItemMenu(item, from: source, in: self.view, by: self)
        }
        return cell
    }

    private func starred(_ item: HomeItem) -> Bool {
        switch item {
        case .note(let entry): return HomeFavorites.shared.contains(entry.id)
        case .folder(let folder): return HomeFavorites.shared.contains(folder: folder.path)
        }
    }

    private func model(_ item: HomeItem, narrow: Bool) -> HomeCellModel {
        let date = item.entry.map { $0.id == nil } == true ? "iCloudから読み込み中…" : HomeDate.text(item.modified, withTime: !narrow)
        return HomeCellModel(item: item, starred: starred(item), selecting: false, checked: false, dateText: date,
                             canStar: item.isFolder || item.entry?.id != nil)
    }

    private func toggleStar(_ item: HomeItem) {
        switch item {
        case .note(let entry):
            guard let id = entry.id else { return }
            HomeFavorites.shared.set(id, starred: !starred(item))
        case .folder(let folder):
            HomeFavorites.shared.set(folder: folder.path, starred: !starred(item))
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        open(results[indexPath.item])
    }

    /// A result: a folder opens (on this page's stack); a note opens with the cross-fade — found
    /// by its text, with the search going on in it (the strip, the first match).
    func open(_ found: LibrarySearch.Found) {
        history.add(query)
        field.resignFirstResponder()
        switch found.item {
        case .folder(let folder):
            let list = DocumentListViewController(page: library.page, library: library, folder: folder.path)
            navigationController?.pushViewController(list, animated: true)
        case .note(let entry):
            library.openFromSearch(entry.url, query: found.byName ? nil : query)
        }
    }
}

/// The search screen's colours: the theme's ("home.search.…"), else plain ones.
enum HomeSearchStyle {
    static var placeholder: UIColor { HomeColors.color("search.placeholder", ThemeColor.hex(0x949494)) }
    static var clear: UIColor { HomeColors.color("search.clear", UIColor(white: 0.55, alpha: 1)) }
    static var chip: UIColor { HomeColors.color("search.chip", ThemeColor.hex(0xEEEEEF)) }
    static var chipText: UIColor { HomeColors.color("search.chipText", ThemeColor.hex(0x3C3C43)) }
    static var clearAll: UIColor { HomeColors.color("search.clearAll", .systemBlue) }
}

/// 「最近検索したキーワード」 with 消去 at the right, then the words as chips (30 high, rounded
/// fully, 12 in on each side): rows 54 apart, at least 20 between chips; each full row spread
/// from the left edge (16) to the right (26 in), the last row left as it is.
final class HomeSearchRecentView: UIView {
    static let left: CGFloat = 16
    static let right: CGFloat = 26
    static let chipHeight: CGFloat = 30
    static let rowPitch: CGFloat = 54
    static let minGap: CGFloat = 20
    static let chipsTop: CGFloat = 35.5   // under the heading's top
    static let chipFont = UIFont.systemFont(ofSize: 16)

    private let heading = UILabel()
    private let clearButton = UIButton(type: .system)
    private let scroll = UIScrollView()
    private var chips: [UIButton] = []
    var onWord: ((String) -> Void)?
    var onClear: (() -> Void)?
    var words: [String] = [] { didSet { if words != oldValue { buildChips() }; isEmptyNow = words.isEmpty } }
    private var isEmptyNow = true { didSet { heading.isHidden = isEmptyNow; clearButton.isHidden = isEmptyNow } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        heading.text = "最近検索したキーワード"
        heading.font = .systemFont(ofSize: 22, weight: .bold)
        heading.textColor = .label
        clearButton.setTitle("消去", for: .normal)
        clearButton.titleLabel?.font = .systemFont(ofSize: 18)
        clearButton.accessibilityIdentifier = "homeSearch.clearHistory"
        clearButton.addAction(UIAction { [weak self] _ in self?.onClear?() }, for: .touchUpInside)
        scroll.alwaysBounceVertical = false
        scroll.keyboardDismissMode = .onDrag
        addSubview(scroll)
        addSubview(heading)
        addSubview(clearButton)
        heading.isHidden = true
        clearButton.isHidden = true
        accessibilityIdentifier = "homeSearch.recent"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func buildChips() {
        chips.forEach { $0.removeFromSuperview() }
        chips = words.map { word in
            var config = UIButton.Configuration.filled()
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
            config.attributedTitle = AttributedString(word, attributes: AttributeContainer([.font: Self.chipFont]))
            config.titleLineBreakMode = .byTruncatingTail
            let chip = UIButton(configuration: config)
            chip.accessibilityIdentifier = "homeSearch.chip.\(word)"
            chip.addAction(UIAction { [weak self] _ in self?.onWord?(word) }, for: .touchUpInside)
            scroll.addSubview(chip)
            return chip
        }
        colour()
        setNeedsLayout()
    }

    private func colour() {
        clearButton.setTitleColor(HomeSearchStyle.clearAll, for: .normal)
        for chip in chips {
            chip.configuration?.baseBackgroundColor = HomeSearchStyle.chip
            chip.configuration?.baseForegroundColor = HomeSearchStyle.chipText
        }
    }

    /// Where each chip goes in a row `width` wide (from `left`): each full row spread out.
    static func layout(_ widths: [CGFloat], width: CGFloat) -> [CGRect] {
        let usable = width - left - right
        var rows: [[CGFloat]] = [[]]
        var used: CGFloat = 0
        for w in widths.map({ min($0, usable) }) {
            if !rows[rows.count - 1].isEmpty, used + minGap + w > usable {
                rows.append([])
                used = 0
            }
            used += (rows[rows.count - 1].isEmpty ? 0 : minGap) + w
            rows[rows.count - 1].append(w)
        }
        var frames: [CGRect] = []
        for (r, row) in rows.enumerated() where !row.isEmpty {
            let total = row.reduce(0, +)
            let last = r == rows.count - 1
            let gap = !last && row.count > 1 ? (usable - total) / CGFloat(row.count - 1) : minGap
            var x = left
            for w in row {
                frames.append(CGRect(x: x, y: CGFloat(r) * rowPitch, width: w, height: chipHeight))
                x += w + gap
            }
        }
        return frames
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        heading.frame = CGRect(x: Self.left + 0.5, y: 0, width: w - 140, height: 19 + 8)
        heading.frame.origin.y = -4
        let clearSize = clearButton.sizeThatFits(.zero)
        clearButton.frame = CGRect(x: w - 17 - clearSize.width, y: heading.frame.midY - clearSize.height / 2,
                                   width: clearSize.width, height: clearSize.height)
        scroll.frame = CGRect(x: 0, y: Self.chipsTop - 2, width: w, height: max(0, bounds.height - Self.chipsTop + 2))
        let widths = chips.map { ceil($0.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: Self.chipHeight)).width) }
        let frames = Self.layout(widths, width: w)
        for (chip, frame) in zip(chips, frames) { chip.frame = frame.offsetBy(dx: 0, dy: 2) }
        scroll.contentSize = CGSize(width: w, height: (frames.last?.maxY ?? 0) + 24)
    }
}
