import UIKit

/// 「場所を選択」's filter: what is listed and in which order. Kept for this screen (not the
/// home screen's): 表示 (notes and folders, or folders only) and 並べ替え (日付 = when made, 名前,
/// タイプ), the same one chosen again turning the order round.
struct PlaceOptions: Equatable {
    enum Show: String, CaseIterable { case all, folders }
    enum Sort: String, CaseIterable { case date, name, kind }

    var show: Show = .all
    var sort: Sort = .name
    var ascending = true

    static let key = "FlowNote.place.options"

    static func load(_ defaults: UserDefaults = .standard) -> PlaceOptions {
        let saved = defaults.dictionary(forKey: key) ?? [:]
        var options = PlaceOptions()
        options.show = (saved["show"] as? String).flatMap(Show.init) ?? .all
        options.sort = (saved["sort"] as? String).flatMap(Sort.init) ?? .name
        options.ascending = saved["ascending"] as? Bool ?? true
        return options
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(["show": show.rawValue, "sort": sort.rawValue, "ascending": ascending], forKey: Self.key)
    }

    /// The same sort again turns the order round; another starts as it starts on the home screen
    /// (the newest first for the date, else A to Z).
    mutating func choose(_ sort: Sort) {
        if sort == self.sort {
            ascending.toggle()
        } else {
            self.sort = sort
            ascending = sort != .date
        }
    }

    static func title(_ show: Show) -> String { show == .all ? "書類とフォルダ" : "フォルダのみ" }
    static func title(_ sort: Sort) -> String {
        switch sort {
        case .date: return "日付"
        case .name: return "名前"
        case .kind: return "タイプ"
        }
    }
}

/// One row of 「場所を選択」's tree.
struct PlaceRow: Equatable {
    enum Kind: Equatable {
        case documents, favorites
        case folder(String)
        case note(URL)
    }

    let kind: Kind
    let title: String
    let depth: Int
    /// Opens and closes (Documents, よく使う項目, a folder with something in it).
    let expandable: Bool
    let expanded: Bool
    /// Can be chosen as where the files go (not よく使う項目; not a note when a zip is shared).
    let selectable: Bool
    /// What remembers it open: "D:" (Documents) or "F:" (よく使う項目) and the folder's path.
    let key: String
}

/// The tree of 「場所を選択」: Documents and よく使う項目 at the top (closed at first), each
/// folder's folders then its notes (when shown) under it, ordered by the options. The starred
/// folders and notes are under よく使う項目 as shortcuts (opened there on their own).
enum PlaceTree {
    static let documentsKey = "D:"
    static let favoritesKey = "F:"

    static func rows(folders: [NoteLibrary.Folder], notes: [NoteLibrary.Entry], favoriteFolders: Set<String>,
                     favoriteNotes: Set<UUID>, expanded: Set<String>, options: PlaceOptions, zip: Bool) -> [PlaceRow] {
        let showNotes = options.show == .all
        func sortedFolders(_ list: [NoteLibrary.Folder]) -> [NoteLibrary.Folder] {
            list.sorted { a, b in
                let ordered: Bool
                switch options.sort {
                case .date: ordered = a.created == b.created ? a.name.localizedStandardCompare(b.name) == .orderedAscending : a.created < b.created
                case .name, .kind: ordered = a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
                return options.ascending ? ordered : !ordered
            }
        }
        func sortedNotes(_ list: [NoteLibrary.Entry]) -> [NoteLibrary.Entry] {
            list.sorted { a, b in
                let ordered: Bool
                switch options.sort {
                case .date: ordered = a.created == b.created ? a.title.localizedStandardCompare(b.title) == .orderedAscending : a.created < b.created
                case .name, .kind: ordered = a.title.localizedStandardCompare(b.title) == .orderedAscending
                }
                return options.ascending ? ordered : !ordered
            }
        }
        func hasChildren(_ path: String) -> Bool {
            folders.contains { $0.parent == path } || (showNotes && notes.contains { $0.folder == path })
        }
        func noteRow(_ note: NoteLibrary.Entry, depth: Int, root: String) -> PlaceRow {
            PlaceRow(kind: .note(note.url), title: note.title, depth: depth, expandable: false, expanded: false,
                     selectable: !zip, key: root + note.url.lastPathComponent)
        }
        func children(of path: String, depth: Int, root: String) -> [PlaceRow] {
            var rows: [PlaceRow] = []
            for folder in sortedFolders(folders.filter { $0.parent == path }) {
                rows += branch(folder, depth: depth, root: root)
            }
            if showNotes {
                rows += sortedNotes(notes.filter { $0.folder == path }).map { noteRow($0, depth: depth, root: root) }
            }
            return rows
        }
        func branch(_ folder: NoteLibrary.Folder, depth: Int, root: String) -> [PlaceRow] {
            let key = root + folder.path
            let open = expanded.contains(key)
            let row = PlaceRow(kind: .folder(folder.path), title: folder.name, depth: depth, expandable: hasChildren(folder.path),
                               expanded: open, selectable: true, key: key)
            return [row] + (open ? children(of: folder.path, depth: depth + 1, root: root) : [])
        }

        let documentsOpen = expanded.contains(documentsKey)
        var rows = [PlaceRow(kind: .documents, title: "Documents", depth: 0, expandable: true, expanded: documentsOpen,
                             selectable: true, key: documentsKey)]
        if documentsOpen { rows += children(of: "", depth: 1, root: documentsKey) }

        let favoritesOpen = expanded.contains(favoritesKey)
        rows.append(PlaceRow(kind: .favorites, title: "よく使う項目", depth: 0, expandable: true, expanded: favoritesOpen,
                             selectable: false, key: favoritesKey))
        if favoritesOpen {
            for folder in sortedFolders(folders.filter { favoriteFolders.contains($0.path) }) {
                rows += branch(folder, depth: 1, root: favoritesKey)
            }
            if showNotes {
                rows += sortedNotes(notes.filter { $0.id.map(favoriteNotes.contains) ?? false })
                    .map { noteRow($0, depth: 1, root: favoritesKey) }
            }
        }
        return rows
    }
}

/// 「場所を選択」 (Goodnotes' layout, measured on its screen): ‹ and the title at the top, the
/// filter and folder-add buttons on one glass band at the right; a search field (its look only);
/// the tree on a white card, rows 44 high, each level 10 further in, a chevron at the right of
/// what opens. Choosing a row goes back with it. A folder made with ＋ goes into the folder opened
/// last (Documents when none).
final class PlacePickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    static let rowHeight: CGFloat = 44
    static let listTop: CGFloat = 128
    static let side: CGFloat = 16
    static let iconCentre: CGFloat = 26      // in the card (42 in the sheet)
    static let nameLeft: CGFloat = 49        // in the card (65 in the sheet)
    static let indent: CGFloat = 10
    static let chevronCentre: CGFloat = 20.5  // from the card's right edge (543.5 in the sheet)

    private let zip: Bool
    private let chosen: ShareDestination
    private let onChoose: (ShareDestination) -> Void
    private var options = PlaceOptions.load()
    private var expanded: Set<String> = []
    /// Where ＋ makes a folder: the folder opened last ("" Documents).
    private(set) var lastOpened = ""
    private(set) var rows: [PlaceRow] = []

    private let backButton = GlassButton(.back)
    private let titleLabel = UILabel()
    private let band = PlacePickerViewController.glassView()
    let filterButton = UIButton(type: .system)
    let addButton = UIButton(type: .system)
    private let search = PlacePickerViewController.glassView()
    private let searchIcon = UIImageView()
    private let searchLabel = UILabel()
    private let card = UIView()
    let table = UITableView(frame: .zero, style: .plain)
    private var observer: NSObjectProtocol?

    init(zip: Bool, chosen: ShareDestination, onChoose: @escaping (ShareDestination) -> Void) {
        self.zip = zip
        self.chosen = chosen
        self.onChoose = onChoose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    /// A rounded glass surface (Liquid Glass on iPadOS 26; a light material before).
    static func glassView() -> UIVisualEffectView {
        let effect: UIVisualEffect?
        if GlassButton.ciPlain {
            effect = nil
        } else if #available(iOS 26.0, *) {
            effect = UIGlassEffect()
        } else {
            effect = UIBlurEffect(style: .systemThinMaterialLight)
        }
        let view = UIVisualEffectView(effect: effect)
        if effect == nil { view.backgroundColor = GlassButton.plainFill }
        view.clipsToBounds = true
        view.layer.cornerCurve = .continuous
        return view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShareColors.background
        view.accessibilityIdentifier = "place"
        backButton.accessibilityIdentifier = "place.back"
        backButton.addAction(UIAction { [weak self] _ in self?.navigationController?.popViewController(animated: true) }, for: .touchUpInside)
        titleLabel.text = "場所を選択"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center

        for (button, icon, label, id) in [(filterButton, "home-filter", "絞り込み", "place.filter"),
                                          (addButton, "share-folder-add", "フォルダを追加", "place.add")] {
            button.setImage(HomeIcon.image(icon), for: .normal)
            button.tintColor = .label
            button.accessibilityLabel = label
            button.accessibilityIdentifier = id
            band.contentView.addSubview(button)
        }
        filterButton.addAction(UIAction { [weak self] _ in self?.showFilter() }, for: .touchUpInside)
        addButton.addAction(UIAction { [weak self] _ in self?.addFolder() }, for: .touchUpInside)

        searchIcon.image = HomeIcon.image("share-search")
        searchIcon.tintColor = .label
        searchIcon.contentMode = .center
        searchLabel.text = "検索"
        searchLabel.font = .systemFont(ofSize: 17)
        searchLabel.textColor = ShareColors.placeholder
        search.contentView.addSubview(searchIcon)
        search.contentView.addSubview(searchLabel)
        search.isAccessibilityElement = true
        search.accessibilityLabel = "検索"
        search.accessibilityIdentifier = "place.search"

        card.backgroundColor = ShareColors.card
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        card.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        card.clipsToBounds = true
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.register(PlaceCell.self, forCellReuseIdentifier: PlaceCell.id)
        table.accessibilityIdentifier = "place.list"
        card.addSubview(table)
        for part in [card, search, band, backButton, titleLabel] as [UIView] { view.addSubview(part) }

        observer = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
        reload()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height, size = GlassButton.size
        backButton.frame = CGRect(x: 32 - size / 2, y: 32 - size / 2, width: size, height: size)
        titleLabel.frame = CGRect(x: 90, y: 31.5 - 12, width: w - 180, height: 24)
        band.frame = CGRect(x: w - 10 - 100.5, y: 9.5, width: 100.5, height: 44.5)
        band.layer.cornerRadius = band.bounds.height / 2
        filterButton.frame = CGRect(x: 493 - 469.5 - 22, y: 0, width: 44, height: 44.5)
        addButton.frame = CGRect(x: 547 - 469.5 - 22, y: 0, width: 44, height: 44.5)
        search.frame = CGRect(x: 15.5, y: 73.5, width: w - 31, height: 44.5)
        search.layer.cornerRadius = search.bounds.height / 2
        searchIcon.frame = CGRect(x: 38.25 - 15.5 - 12, y: 0, width: 24, height: 44.5)
        searchLabel.frame = CGRect(x: 56 - 15.5, y: 0, width: search.bounds.width - 60, height: 44.5)
        card.frame = CGRect(x: Self.side, y: Self.listTop, width: w - 2 * Self.side, height: h - Self.listTop)
        table.frame = card.bounds
        table.contentInset.bottom = view.safeAreaInsets.bottom + 12
    }

    func reload() {
        let library = NoteLibrary.shared
        rows = PlaceTree.rows(folders: library.folders, notes: library.entries.filter { $0.id != nil },
                              favoriteFolders: HomeFavorites.shared.folders, favoriteNotes: HomeFavorites.shared.ids,
                              expanded: expanded, options: options, zip: zip)
        table.reloadData()
    }

    // MARK: Rows

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: PlaceCell.id, for: indexPath) as! PlaceCell
        let row = rows[indexPath.row]
        cell.show(row, icon: icon(for: row), chosen: destination(of: row) == chosen, last: indexPath.row == rows.count - 1)
        cell.onChevron = { [weak self] in self?.toggle(row) }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        choose(rows[indexPath.row])
    }

    /// Choosing a row: where the files go (back to the sheet); よく使う項目 opens and closes.
    func choose(_ row: PlaceRow) {
        guard row.selectable, let destination = destination(of: row) else {
            if row.expandable { toggle(row) }
            return
        }
        onChoose(destination)
        navigationController?.popViewController(animated: true)
    }

    private func destination(of row: PlaceRow) -> ShareDestination? {
        switch row.kind {
        case .documents: return .folder("")
        case .favorites: return nil
        case .folder(let path): return .folder(path)
        case .note(let url): return .note(url)
        }
    }

    func toggle(_ row: PlaceRow) {
        guard row.expandable else { return }
        if expanded.contains(row.key) {
            expanded.remove(row.key)
        } else {
            expanded.insert(row.key)
            switch row.kind {
            case .documents: lastOpened = ""
            case .folder(let path): lastOpened = path
            default: break
            }
        }
        reload()
    }

    private func icon(for row: PlaceRow) -> UIImage? {
        switch row.kind {
        case .documents:
            return HomeIcon.original("home-documents-selected") ?? Self.symbol("folder.fill", HomeColors.folder)
        case .favorites:
            return HomeIcon.original("home-favorites-selected") ?? Self.symbol("star.fill", ThemeColor.tint)
        case .folder:
            return HomeIcon.original("share-folder") ?? Self.symbol("folder.fill", ShareColors.folder)
        case .note(let url):
            let entry = NoteLibrary.shared.entries.first { NoteLibrary.key($0.url) == NoteLibrary.key(url) }
            return entry?.thumbnail.map { Self.fitted($0, in: CGSize(width: 22, height: 22)) }
                ?? Self.symbol("book.closed", .secondaryLabel)
        }
    }

    static func symbol(_ name: String, _ color: UIColor) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }

    static func fitted(_ image: UIImage, in box: CGSize) -> UIImage {
        let scale = min(box.width / max(image.size.width, 1), box.height / max(image.size.height, 1))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
            UIColor.black.withAlphaComponent(0.12).setStroke()
            UIBezierPath(rect: CGRect(origin: .zero, size: size).insetBy(dx: 0.25, dy: 0.25)).stroke()
        }
    }

    // MARK: Filter and folder add

    private func filterGroups() -> [[CheckMenu.Row]] {
        [PlaceOptions.Show.allCases.map { CheckMenu.Row(title: PlaceOptions.title($0), checked: options.show == $0, id: "show.\($0.rawValue)") },
         PlaceOptions.Sort.allCases.map {
             CheckMenu.Row(title: PlaceOptions.title($0), checked: options.sort == $0,
                           arrow: options.sort == $0 ? (options.ascending ? "home-sort-up" : "home-sort-down") : nil,
                           id: "sort.\($0.rawValue)")
         }]
    }

    func showFilter() {
        let menu = CheckMenu(groups: filterGroups(), keepsOpen: true) { [weak self] id in
            guard let self else { return [] }
            if id.hasPrefix("show."), let show = PlaceOptions.Show(rawValue: String(id.dropFirst(5))) {
                self.options.show = show
            } else if id.hasPrefix("sort."), let sort = PlaceOptions.Sort(rawValue: String(id.dropFirst(5))) {
                self.options.choose(sort)
            }
            self.options.save()
            self.reload()
            return self.filterGroups()
        }
        Bubble.present(menu, from: band, rect: filterButton.frame, by: self, arrows: [.up])
    }

    private func addFolder() {
        let parent = lastOpened
        let screen = NewFolderViewController(folder: parent) { [weak self] result in
            guard let self, case .success = result else { return }
            // Shown where it went: its folder open.
            self.expanded.insert(PlaceTree.documentsKey)
            if !parent.isEmpty { self.expanded.insert(PlaceTree.documentsKey + parent) }
            NoteLibrary.shared.refreshList { [weak self] _ in self?.reload() }
        }
        present(screen, animated: true)
    }
}

/// A row of 「場所を選択」: the icon (a folder, or the note's picture in 22 × 22), the name, the
/// chevron for what opens, the line under it from the name to the card's edge.
final class PlaceCell: UITableViewCell {
    static let id = "place"
    private let icon = UIImageView()
    private let name = UILabel()
    private let chevron = UIButton(type: .custom)
    private let line = UIView()
    private var depth = 0
    var onChevron: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        icon.contentMode = .center
        name.font = .systemFont(ofSize: 17)
        chevron.tintColor = ShareColors.chevron
        chevron.addAction(UIAction { [weak self] _ in self?.onChevron?() }, for: .touchUpInside)
        line.backgroundColor = ShareColors.separator
        [icon, name, chevron, line].forEach(contentView.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ row: PlaceRow, icon image: UIImage?, chosen: Bool, last: Bool) {
        depth = row.depth
        icon.image = image
        name.text = row.title
        name.textColor = row.selectable || row.kind == .favorites ? .label : .tertiaryLabel
        icon.alpha = row.selectable || row.kind == .favorites ? 1 : 0.4
        chevron.isHidden = !row.expandable
        chevron.setImage(HomeIcon.image(row.expanded ? "share-chevron-down" : "share-chevron-right"), for: .normal)
        chevron.accessibilityLabel = row.expanded ? "閉じる" : "開く"
        chevron.accessibilityIdentifier = "place.chevron.\(row.title)"
        line.isHidden = last
        contentView.backgroundColor = chosen ? ShareColors.separator.withAlphaComponent(0.6) : .clear
        accessibilityIdentifier = "place.row.\(row.title)"
        accessibilityTraits = chosen ? [.button, .selected] : .button
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = contentView.bounds.height
        let shift = CGFloat(depth) * PlacePickerViewController.indent
        icon.frame = CGRect(x: PlacePickerViewController.iconCentre + shift - 15, y: 0, width: 30, height: h)
        let left = PlacePickerViewController.nameLeft + shift - (depth > 0 ? CGFloat(depth) : 0)
        name.frame = CGRect(x: left, y: 0, width: w - left - 44, height: h)
        chevron.frame = CGRect(x: w - PlacePickerViewController.chevronCentre - 22, y: 0, width: 44, height: h)
        // The line starts where the next level's names do (Documents' under its folders' names).
        let lineLeft = depth == 0 ? PlacePickerViewController.nameLeft + PlacePickerViewController.indent - 1 : left
        line.frame = CGRect(x: lineLeft, y: h - 1, width: w - lineLeft, height: 1)
    }
}
