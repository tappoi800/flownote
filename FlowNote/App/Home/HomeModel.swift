import UIKit

// The home screen's rules that do not draw anything: its pages, how each page lists its notes
// (kept on this device), the favourites (kept on this device, by note id; nothing is written
// into the notes), the dates shown and the grid's sizes.

/// The home screen's pages (the sidebar, or the bottom bar in a narrow window).
enum HomePage: String, CaseIterable {
    case documents, favorites, ai

    var title: String {
        switch self {
        case .documents: return "書類"
        case .favorites: return "よく使う項目"
        case .ai: return "AIに聞く"
        }
    }

    /// The bottom bar's shorter label.
    var shortTitle: String {
        switch self {
        case .documents: return "書類"
        case .favorites: return "よく使う"
        case .ai: return "AIに聞く"
        }
    }

    var icon: String {
        switch self {
        case .documents: return "home-documents"
        case .favorites: return "home-favorites"
        case .ai: return "home-ai"
        }
    }
}

enum HomeLayout: String {
    case list, grid
}

enum HomeSort: String, CaseIterable {
    case created, modified, name, kind

    var title: String {
        switch self {
        case .created: return "作成日"
        case .modified: return "最終変更日"
        case .name: return "名前"
        case .kind: return "タイプ"
        }
    }

    /// The direction a sort starts in when it is chosen: dates newest first, names A to Z.
    var startsAscending: Bool { self == .name || self == .kind }
}

enum HomeFilter: String, CaseIterable {
    case all, documents, folders

    var title: String {
        switch self {
        case .all: return "すべて"
        case .documents: return "書類"
        case .folders: return "フォルダ"
        }
    }
}

/// A note or a folder in a list of the home screen.
enum HomeItem: Equatable {
    case note(NoteLibrary.Entry)
    case folder(NoteLibrary.Folder)

    var title: String {
        switch self {
        case .note(let entry): return entry.title
        case .folder(let folder): return folder.name
        }
    }
    var url: URL {
        switch self {
        case .note(let entry): return entry.url
        case .folder(let folder): return folder.url
        }
    }
    var created: Date {
        switch self {
        case .note(let entry): return entry.created
        case .folder(let folder): return folder.created
        }
    }
    var modified: Date {
        switch self {
        case .note(let entry): return entry.modified
        case .folder(let folder): return folder.modified
        }
    }
    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
    var entry: NoteLibrary.Entry? {
        if case .note(let entry) = self { return entry }
        return nil
    }
    var folder: NoteLibrary.Folder? {
        if case .folder(let folder) = self { return folder }
        return nil
    }
    /// The same item whatever form its URL has (a shortcut: its own file, apart from its note).
    var key: String {
        switch self {
        case .note(let entry):
            guard let link = entry.link else { return entry.key }
            return entry.knownLinkKey ?? NoteLibrary.key(link)
        case .folder(let folder):
            return folder.key
        }
    }
    /// Its name's place among all names (`NoteListing`; -1: not known).
    var namePlace: Int {
        switch self {
        case .note(let entry): return entry.namePlace
        case .folder(let folder): return folder.namePlace
        }
    }
    var isShortcut: Bool { entry?.isShortcut ?? false }
}

/// How one place lists its notes: the documents page (the top), the favourites page, each folder
/// on its own. Kept on this device (UserDefaults), never in a note.
struct HomeViewOptions: Equatable {
    var layout: HomeLayout = .list
    var sort: HomeSort = .name
    var ascending = true
    var filter: HomeFilter = .all

    /// The top keeps the documents page's key from before folders; a folder has its own (by its
    /// path, wherever it is opened from).
    static func key(_ page: HomePage, folder: String = "") -> String {
        folder.isEmpty ? "FlowNoteHome.\(page.rawValue)" : "\(folderPrefix)\(folder)"
    }
    static let folderPrefix = "FlowNoteHome.folder."

    static func load(_ page: HomePage, folder: String = "", from defaults: UserDefaults = .standard) -> HomeViewOptions {
        HomeFavorites.moveOldList(in: defaults)
        var options = HomeViewOptions()
        guard let saved = defaults.dictionary(forKey: key(page, folder: folder)) as? [String: String] else { return options }
        if let layout = saved["layout"].flatMap(HomeLayout.init) { options.layout = layout }
        if let sort = saved["sort"].flatMap(HomeSort.init) { options.sort = sort }
        if let ascending = saved["ascending"] { options.ascending = ascending == "yes" }
        if let filter = saved["filter"].flatMap(HomeFilter.init) { options.filter = filter }
        return options
    }

    func save(_ page: HomePage, folder: String = "", to defaults: UserDefaults = .standard) {
        HomeFavorites.moveOldList(in: defaults)
        defaults.set(["layout": layout.rawValue, "sort": sort.rawValue, "ascending": ascending ? "yes" : "no",
                      "filter": filter.rawValue], forKey: Self.key(page, folder: folder))
    }

    /// A folder renamed or moved keeps its settings (and the folders in it theirs).
    static func moveFolder(from old: String, to new: String, in defaults: UserDefaults = .standard) {
        guard old != new, !old.isEmpty else { return }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(folderPrefix) {
            let path = String(key.dropFirst(folderPrefix.count))
            guard path == old || path.hasPrefix(old + "/") else { continue }
            let moved = new + path.dropFirst(old.count)
            defaults.set(defaults.object(forKey: key), forKey: folderPrefix + moved)
            defaults.removeObject(forKey: key)
        }
    }

    /// Choosing a sort in the menu: the one in use again turns its direction round; another
    /// starts in its own direction.
    mutating func choose(_ sort: HomeSort) {
        if sort == self.sort {
            ascending.toggle()
        } else {
            self.sort = sort
            ascending = sort.startsAscending
        }
    }

    /// The items to show, in order: the folders first (each kind in the chosen order), as the
    /// filter allows.
    func arrange(_ items: [HomeItem]) -> [HomeItem] {
        let shown = items.filter {
            switch filter {
            case .all: return true
            case .documents: return !$0.isFolder
            case .folders: return $0.isFolder
            }
        }
        // What is compared, taken out once; the names by their places in order when the library
        // gave them (comparing the names themselves takes long with many notes).
        let folders = shown.map(\.isFolder), places = shown.map(\.namePlace)
        let placed = !places.contains(-1)
        let dates = sort == .created ? shown.map(\.created) : (sort == .modified ? shown.map(\.modified) : [])
        func order<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
            a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
        }
        let sorted = shown.indices.sorted { a, b in
            if folders[a] != folders[b] { return folders[a] }
            var result: ComparisonResult = dates.isEmpty ? .orderedSame : order(dates[a], dates[b])
            if result == .orderedSame {
                result = placed ? order(places[a], places[b]) : shown[a].title.localizedStandardCompare(shown[b].title)
            }
            if result == .orderedSame { result = shown[a].url.path < shown[b].url.path ? .orderedAscending : .orderedDescending }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
        return sorted.map { shown[$0] }
    }
}

/// The starred notes ("よく使う項目"), by note id, kept on this device (UserDefaults).
final class HomeFavorites {
    static let shared = HomeFavorites()
    /// Posted (main thread) when a note is starred or unstarred.
    static let changed = Notification.Name("FlowNoteFavoritesChanged")
    static let key = "FlowNoteHome.favoriteNotes"

    /// Up to build 110 the starred notes were kept under the favourites page's settings' key, each
    /// writing over the other. A list still there goes to its own key (unless stars are there
    /// already); settings there stay. Called before either is read or written.
    static func moveOldList(in defaults: UserDefaults) {
        let old = HomeViewOptions.key(.favorites)
        guard let list = defaults.object(forKey: old) as? [Any] else { return }
        if (defaults.stringArray(forKey: key) ?? []).isEmpty {
            defaults.set(list.compactMap { $0 as? String }, forKey: key)
        }
        defaults.removeObject(forKey: old)
    }

    private let defaults: UserDefaults
    private(set) var ids: Set<UUID>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.moveOldList(in: defaults)
        ids = Set((defaults.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init(uuidString:)))
        folders = Set(defaults.stringArray(forKey: Self.foldersKey) ?? [])
    }

    func contains(_ id: UUID?) -> Bool {
        id.map(ids.contains) ?? false
    }

    func set(_ id: UUID, starred: Bool) {
        let before = ids
        if starred { ids.insert(id) } else { ids.remove(id) }
        guard ids != before else { return }
        changes += 1
        defaults.set(ids.map(\.uuidString).sorted(), forKey: Self.key)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    // Folders, by their path.
    static let foldersKey = "FlowNoteHome.favoriteFolders"

    private(set) var folders: Set<String>
    /// Counts the changes (a list not on screen meanwhile shows its stars again).
    private(set) var changes = 0

    func contains(folder path: String) -> Bool { folders.contains(path) }

    func set(folder path: String, starred: Bool) {
        var paths = folders
        let before = paths
        if starred { paths.insert(path) } else { paths.remove(path) }
        guard paths != before else { return }
        changes += 1
        folders = paths
        defaults.set(paths.sorted(), forKey: Self.foldersKey)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// A folder renamed or moved stays starred (and the starred folders in it).
    func moveFolder(from old: String, to new: String) {
        guard old != new else { return }
        let paths = Set(folders.map { path -> String in
            path == old || path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
        })
        guard paths != folders else { return }
        changes += 1
        folders = paths
        defaults.set(paths.sorted(), forKey: Self.foldersKey)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

/// The date under a note: "今日 9:11", "昨日 …", "一昨日 …", else "2025/10/14 9:11"; without the
/// time in a narrow grid.
enum HomeDate {
    /// Made once (making one takes longer than using it; a list asks for every row).
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }
    private static let days = formatter("yyyy/MM/dd")
    private static let times = formatter("H:mm")

    static func text(_ date: Date, now: Date = Date(), calendar: Calendar = .current, withTime: Bool = true) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 99
        for formatter in [Self.days, times] where formatter.timeZone != calendar.timeZone { formatter.timeZone = calendar.timeZone }
        let day: String
        switch days {
        case 0: day = "今日"
        case 1: day = "昨日"
        case 2: day = "一昨日"
        default:
            day = Self.days.string(from: date)
        }
        guard withTime else { return day }
        return "\(day) \(times.string(from: date))"
    }
}

/// The grid's sizes for a width (Goodnotes' measured: beside the sidebar, 144 × 160 previews
/// 182 apart, 15 at the sides; in a narrow window, 92 × 102 previews about 126 apart, dates
/// without the time). At least three across: where they do not fit, the previews are smaller.
struct HomeGridMetrics: Equatable {
    let columns: Int
    let pitch: CGFloat
    let side: CGFloat
    let box: CGSize
    let rowHeight: CGFloat
    let narrow: Bool
    /// The previews are smaller than measured (three would not fit).
    let isShrunk: Bool

    static func make(width: CGFloat, narrow: Bool) -> HomeGridMetrics {
        let side: CGFloat = narrow ? 9 : 15
        let full = narrow ? CGSize(width: 92, height: 102) : CGSize(width: 144, height: 160)
        let columns = max(3, Int((width - 2 * side) / (narrow ? 126 : 182)))
        let pitch = (width - 2 * side) / CGFloat(columns)
        // (Not laid out yet, the width may be 0.)
        let boxWidth = max(1, min(full.width, (pitch * 0.8).rounded(.down)))
        let isShrunk = boxWidth < full.width
        let box = isShrunk ? CGSize(width: boxWidth, height: (boxWidth * full.height / full.width).rounded()) : full
        return HomeGridMetrics(columns: columns, pitch: pitch, side: side, box: box,
                               rowHeight: (narrow ? 190 : 289.5) - (full.height - box.height), narrow: narrow, isShrunk: isShrunk)
    }
}

/// The home screen's colours: the theme's ("home.…" in its colors), else FlowNote's plain look.
enum HomeColors {
    static func color(_ id: String, _ standard: UIColor) -> UIColor {
        Theme.shared.color("home.\(id)") ?? standard
    }

    static var sidebar: UIColor { color("sidebar.background", ThemeColor.hex(0xEFE7DD)) }
    static var sidebarSelected: UIColor { color("sidebar.selected", ThemeColor.hex(0xE0D3C4)) }
    static var tabBarSelected: UIColor { color("tabbar.selected", ThemeColor.hex(0xE9E1D7)) }
    /// The chosen page's icon in the sidebar and in the tab bar.
    static var sidebarSelectedIcon: UIColor { color("sidebar.selectedIcon", ThemeColor.hex(0xC2611A)) }
    static var tabBarSelectedIcon: UIColor { color("tabbar.selectedIcon", ThemeColor.hex(0xC2611A)) }
    static var label: UIColor { color("label", .label) }
    static var secondaryLabel: UIColor { color("secondaryLabel", .secondaryLabel) }
    static var separator: UIColor { color("separator", .separator) }
    static var newButton: UIColor { color("newButton", ThemeColor.hex(0xC2611A)) }
    static var newButtonText: UIColor { color("newButtonText", .white) }
    static var selectionCircle: UIColor { color("selectionCircle", ThemeColor.hex(0xD9771E)) }
    static var selectionCircleEmpty: UIColor { color("selectionCircleEmpty", .systemFill) }
    static var star: UIColor { color("star", ThemeColor.hex(0xE0A030)) }
    static var toolbarEnabled: UIColor { color("toolbar.enabled", .label) }
    static var toolbarDisabled: UIColor { color("toolbar.disabled", .tertiaryLabel) }
    static var toolbarDisabledLabel: UIColor { color("toolbar.disabledLabel", .tertiaryLabel) }
    static var toolbarDestructive: UIColor { color("toolbar.destructive", .systemRed) }
    static var chevron: UIColor { color("chevron", .label) }
    static var chevronSmall: UIColor { color("chevronSmall", .tertiaryLabel) }
    static var folder: UIColor { color("folder", ThemeColor.hex(0xC9A27A)) }
    static var folderChevron: UIColor { color("disclosure", .tertiaryLabel) }
    static var menuDestructive: UIColor { color("menu.destructive", .systemRed) }
    static var nameField: UIColor { color("menu.nameField", ThemeColor.hex(0xECE5DD)) }
}
