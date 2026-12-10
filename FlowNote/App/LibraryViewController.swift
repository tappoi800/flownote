import UIKit
import UniformTypeIdentifiers

protocol LibraryViewControllerDelegate: AnyObject {
    func library(_ library: LibraryViewController, open url: URL, newTab: Bool)
    func library(_ library: LibraryViewController, openInNewWindow url: URL)
    func library(_ library: LibraryViewController, willDelete url: URL)
    func library(_ library: LibraryViewController, didRename url: URL)
    func library(_ library: LibraryViewController, importPDFAsNewNote url: URL, in folder: String)
    func library(_ library: LibraryViewController, share url: URL, from view: UIView?)
    func libraryOpensSearch(_ library: LibraryViewController)
}

/// The home screen (Goodnotes' look): the sidebar with 書類 and よく使う項目 — in a narrow window
/// a floating bar at the bottom instead — and the chosen page's list of notes, each page in its
/// own navigation stack (settings open in it). ＋新規 holds new notes and every way of bringing
/// notes in; the trash and templates are in settings.
final class LibraryViewController: UIViewController, UIDocumentPickerDelegate {
    weak var delegate: LibraryViewControllerDelegate?
    private(set) var page: HomePage = .documents
    private var lists: [HomePage: DocumentListViewController] = [:]
    private var stacks: [HomePage: UINavigationController] = [:]
    private let sidebar = HomeSidebar()
    private let bottomBar = HomeBottomBar()
    private var observers: [NSObjectProtocol] = []

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The sidebar shows when the window is wide (regular width); else the bottom bar.
    private var showsSidebar: Bool { traitCollection.horizontalSizeClass != .compact }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        for page in HomePage.allCases {
            let list = DocumentListViewController(page: page, library: self)
            let stack = UINavigationController(rootViewController: list)
            stack.navigationBar.prefersLargeTitles = true
            lists[page] = list
            stacks[page] = stack
        }
        view.addSubview(sidebar)
        view.addSubview(bottomBar)
        sidebar.onSelect = { [weak self] page in self?.select(page) }
        bottomBar.onSelect = { [weak self] page in self?.select(page) }
        select(.documents)
        let center = NotificationCenter.default
        // The Files app (or another window) changed the library.
        observers.append(center.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        })
        observers.append(center.addObserver(forName: .flowNoteStorageChanged, object: nil, queue: .main) { [weak self] _ in
            self?.showStorageState()
        })
        observers.append(center.addObserver(forName: .flowNoteImportChanged, object: nil, queue: .main) { [weak self] _ in
            self?.showStorageState()
            self?.showImportResultsIfDone()
        })
        observers.append(center.addObserver(forName: Theme.changed, object: nil, queue: .main) { [weak self] _ in
            self?.sidebar.update()
            self?.bottomBar.update()
        })
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _: UITraitCollection) in
            self.view.setNeedsLayout()
        }
        showStorageState()
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showImportResultsIfDone()
        ciOpenFolderIfAsked()
    }

    /// CI screenshots: `-FlowNoteHomeFolder 化学` opens that folder from the documents page (made
    /// first, with a folder and a note in it, when it is not there).
    private var ciFolderPending = UserDefaults.standard.string(forKey: "FlowNoteHomeFolder")

    private func ciOpenFolderIfAsked() {
        guard let name = ciFolderPending, let list = lists[.documents] else { return }
        ciFolderPending = nil
        let library = NoteLibrary.shared
        if (try? library.existingDirectory(name)) == nil {
            _ = try? library.createFolder(named: name)
            _ = try? library.createFolder(named: "有機化学", in: name)
            _ = try? library.createBlank(title: "講義ノート", pages: 2, in: name)
        }
        library.refreshList { [weak self] _ in
            self?.allLists.forEach { $0.showLibrary() }
            guard let folder = library.folder(name) else { return }
            list.open(folder)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        sidebar.isHidden = !showsSidebar
        bottomBar.isHidden = showsSidebar
        guard let stack = stacks[page] else { return }
        if showsSidebar {
            sidebar.frame = CGRect(x: 0, y: 0, width: HomeSidebar.width, height: bounds.height)
            stack.view.frame = CGRect(x: HomeSidebar.width, y: 0, width: bounds.width - HomeSidebar.width, height: bounds.height)
            stack.additionalSafeAreaInsets.bottom = 0
        } else {
            stack.view.frame = bounds
            let width = HomeBottomBar.width
            bottomBar.frame = CGRect(x: (bounds.width - width) / 2, y: bounds.height - HomeBottomBar.gap - HomeBottomBar.height,
                                     width: width, height: HomeBottomBar.height)
            stack.additionalSafeAreaInsets.bottom = max(0, HomeBottomBar.gap + HomeBottomBar.height + 8 - view.safeAreaInsets.bottom)
        }
        view.bringSubviewToFront(bottomBar)
        // The large title 20 in from the list's left edge (beside the sidebar the bar's own
        // margin came out as 0).
        let bar = stack.navigationBar
        if bar.directionalLayoutMargins.leading < 20 {
            var margins = bar.directionalLayoutMargins
            margins.leading = 20
            bar.preservesSuperviewLayoutMargins = false
            bar.directionalLayoutMargins = margins
        }
    }

    /// Shows a page (its list keeps its place and settings).
    func select(_ page: HomePage) {
        let old = stacks[self.page]
        self.page = page
        sidebar.selected = page
        bottomBar.selected = page
        guard let stack = stacks[page] else { return }
        if old !== stack, let old, old.parent === self {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        if stack.parent !== self {
            addChild(stack)
            view.insertSubview(stack.view, at: 0)
            stack.didMove(toParent: self)
        }
        view.setNeedsLayout()
        lists[page]?.showLibrary()
    }

    /// Every list on screen or under it: each page and the folders opened in it.
    private var allLists: [DocumentListViewController] {
        stacks.values.flatMap { $0.viewControllers.compactMap { $0 as? DocumentListViewController } }
    }

    /// Shows the list as last read at once, and reads it again in the background.
    func reload() {
        allLists.forEach { $0.showLibrary() }
        NoteLibrary.shared.refreshList { [weak self] _ in
            self?.allLists.forEach { $0.showLibrary() }
        }
    }

    // MARK: Opening

    func open(_ entry: NoteLibrary.Entry) {
        delegate?.library(self, open: entry.url, newTab: false)
    }

    func openSearch() {
        delegate?.libraryOpensSearch(self)
    }

    // MARK: ＋新規 (new notes and bringing notes in)

    /// ＋新規 in a folder ("" the top): what is made or brought in goes there.
    func newMenu(in folder: String) -> UIMenu {
        let newFolder = UIAction(title: "フォルダを作成", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
            self?.createFolder(in: folder)
        }
        let templates = UIMenu(title: "新規ノート", image: UIImage(systemName: "doc.badge.plus"), children: [
            UIDeferredMenuElement.uncached { completion in
                completion(TemplateLibrary.shared.items.map { item in
                    UIAction(title: item.name) { [weak self] _ in self?.create(template: item, in: folder) }
                })
            },
        ])
        let bringIn = UIMenu(options: .displayInline, children: [
            UIAction(title: "PDFを取り込む", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in self?.pickPDF(into: folder) },
            UIAction(title: "Goodnotesから取り込む（ノート・フォルダのzip）", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.pickGoodnotes(into: folder)
            },
            UIAction(title: "FlowNoteを読み込む（ノート・フォルダのzip）", image: UIImage(systemName: "tray.and.arrow.down")) { [weak self] _ in
                self?.pickNotes(into: folder)
            },
        ])
        let developer = UIMenu(title: "開発用", image: UIImage(systemName: "hammer"), children: [
            UIAction(title: "テストPDFから") { [weak self] _ in self?.createFromTestPDF() },
            UIAction(title: "PencilKit版") { [weak self] _ in self?.showPencilKit() },
        ])
        return UIMenu(children: [UIMenu(options: .displayInline, children: [newFolder, templates]), bringIn, developer])
    }

    /// A name, then the folder ("フォルダ 2" when the name is taken there). Empty names are not taken.
    private func createFolder(in parent: String) {
        let alert = UIAlertController(title: "フォルダを作成", message: nil, preferredStyle: .alert)
        let create = UIAlertAction(title: "作成", style: .default) { [weak self, weak alert] _ in
            let name = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            NoteLibrary.shared.createFolder(named: name, in: parent) { result in
                guard let self else { return }
                if case .failure(let error) = result { return self.alert("作成できませんでした", error.localizedDescription) }
                self.reload()
            }
        }
        alert.addTextField { field in
            field.text = "フォルダ"
            field.clearButtonMode = .whileEditing
            field.accessibilityIdentifier = "newFolder.name"
            field.addAction(UIAction { [weak create, weak field] _ in
                create?.isEnabled = !(field?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(create)
        alert.preferredAction = create
        present(alert, animated: true)
    }

    private func create(template item: TemplateLibrary.Item, in folder: String) {
        NoteLibrary.shared.createBlank(title: "ノート", template: TemplateLibrary.shared.noteTemplate(item), in: folder) { [weak self] result in
            self?.created(result)
        }
    }

    private func created(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            reload()
            delegate?.library(self, open: url, newTab: true)
        case .failure(let error):
            alert("作成できませんでした", error.localizedDescription)
        }
    }

    private func createFromTestPDF() {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let pdf = NoteLibrary.bundledPDF else { return }
            DispatchQueue.main.async {
                NoteLibrary.shared.create(title: "テストPDF", pdf: pdf) { [weak self] in self?.created($0) }
            }
        }
    }

    /// Where picked files go ("" the top).
    private var pickFolder = ""

    private func pickPDF(into folder: String) {
        pickFolder = folder
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// The `.flownotez` file type (declared by the app).
    static let archiveType = UTType(NoteFormat.archiveTypeIdentifier)
        ?? UTType(filenameExtension: NoteFormat.archiveExtension) ?? .data

    private func pickNotes(into folder: String) {
        pickFolder = folder
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [Self.archiveType, .zip], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    /// Goodnotes notes, or Goodnotes' folder zips (several at once): copied in by the picker,
    /// then imported in the background.
    private func pickGoodnotes(into folder: String) {
        pickFolder = folder
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [GoodnotesImporter.fileType, .zip], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let folder = pickFolder
        let goodnotes = urls.filter { $0.pathExtension.lowercased() == "goodnotes" }
        GoodnotesImporter.shared.importFiles(goodnotes, into: folder)
        FolderZipImporter.shared.importZips(urls.filter { $0.pathExtension.lowercased() == "zip" }, into: folder)
        let notes = urls.filter { $0.pathExtension.lowercased() == NoteFormat.archiveExtension }
        importNotes(notes, into: folder, failures: [])
        for url in urls where url.pathExtension.lowercased() == "pdf" { delegate?.library(self, importPDFAsNewNote: url, in: folder) }
    }

    /// FlowNote notes (`.flownotez`, several at once): each becomes a new note in the library
    /// (named as the note inside, a number after it when the name is taken), one after another.
    private func importNotes(_ urls: [URL], into folder: String, failures: [String]) {
        guard let url = urls.first else {
            if !failures.isEmpty { alert("読み込めませんでした", failures.joined(separator: "\n")) }
            return
        }
        NoteLibrary.shared.importFile(url, in: folder) { [weak self] result in
            var failures = failures
            if case .failure(let error) = result {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            self?.reload()
            self?.importNotes(Array(urls.dropFirst()), into: folder, failures: failures)
        }
    }

    private func showPencilKit() {
        let vc = PencilKitNoteViewController()
        let nav = UINavigationController(rootViewController: vc)
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak nav] _ in
            nav?.dismiss(animated: true)
        })
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    // MARK: Import progress and results

    /// When every file is imported: what came in, and what could not (page by page). Only while
    /// the library is on screen (not over a note being written in); otherwise when it comes back.
    private func showImportResultsIfDone() {
        guard FolderZipImporter.shared.state == nil, isViewLoaded, view.window != nil, presentedViewController == nil else { return }
        let zips = FolderZipImporter.shared.takeOutcomes()
        if !zips.isEmpty {
            reload()
            return alert("フォルダのzipを読み込みました", zips.map(Self.describe).joined(separator: "\n\n"))
        }
        guard GoodnotesImporter.shared.state == nil, !GoodnotesImporter.shared.outcomes.isEmpty else { return }
        let outcomes = GoodnotesImporter.shared.takeOutcomes()
        guard !outcomes.isEmpty else { return }
        reload()
        let results = ImportResultsViewController(outcomes: outcomes)
        present(UINavigationController(rootViewController: results), animated: true)
    }

    /// One zip's result: how many of how many, and the notes that could not be read.
    static func describe(_ outcome: FolderZipImporter.Outcome) -> String {
        if let error = outcome.error { return "「\(outcome.file)」を読み込めませんでした：\(error)" }
        var text = "「\(outcome.file)」：\(outcome.total)冊中\(outcome.imported)冊を読み込みました。"
        if !outcome.failed.isEmpty { text += "\n読み込めなかったノート：\n" + outcome.failed.joined(separator: "\n") }
        return text
    }

    /// Notes coming in from Goodnotes, or moving to iCloud Drive: a line over the title.
    private func showStorageState() {
        let prompt: String?
        if let state = FolderZipImporter.shared.state {
            let notes = state.notes > 0 ? "\(state.note)/\(state.notes)冊" : "準備中"
            prompt = "フォルダのzipを読み込み中：「\(state.file)」\(notes)"
        } else if let state = GoodnotesImporter.shared.state {
            let pages = state.pages > 0 ? "（\(state.page)/\(state.pages)ページ）" : ""
            prompt = "Goodnotesから取り込み中：\(state.fileIndex)/\(state.fileCount)「\(state.file)」\(pages)"
        } else if CloudStorage.shared.migrating {
            prompt = "このiPadのノートをiCloud Driveへ移しています…"
        } else {
            prompt = nil
        }
        allLists.forEach { $0.navigationItem.prompt = prompt }
    }

    // MARK: A note's menu (long press)

    func contextMenu(for entry: NoteLibrary.Entry, source: @escaping () -> UIView?) -> UIMenu {
        let newTab = UIAction(title: "新しいタブで開く", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
            guard let self else { return }
            self.delegate?.library(self, open: entry.url, newTab: true)
        }
        if CloudStorage.viewingOnly { return UIMenu(children: [newTab]) }
        return UIMenu(children: [
            newTab,
            UIAction(title: "新しいウインドウで開く", image: UIImage(systemName: "macwindow.badge.plus")) { [weak self] _ in
                guard let self else { return }
                self.delegate?.library(self, openInNewWindow: entry.url)
            },
            UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.rename(entry) },
            UIAction(title: "取り込み結果（Goodnotes）", image: UIImage(systemName: "list.bullet.rectangle")) { [weak self] _ in
                ImportResultsViewController.loadReport(of: entry.url) { [weak self] report in
                    guard let self else { return }
                    guard let report else {
                        return self.alert("取り込み結果はありません", "このノートはGoodnotesから取り込んだものではありません。")
                    }
                    let results = ImportResultsViewController(title: entry.title, report: report)
                    self.present(UINavigationController(rootViewController: results), animated: true)
                }
            },
            UIAction(title: "書き出し（.flownotez）", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                NoteLibrary.shared.exportArchive(entry.url) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success(let file):
                        self.delegate?.library(self, share: file, from: source())
                    case .failure(let error):
                        self.alert("書き出せませんでした", error.localizedDescription)
                    }
                }
            },
            UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.trash([.note(entry)], from: self, done: {})
            },
        ])
    }

    private func rename(_ entry: NoteLibrary.Entry) {
        let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = entry.title }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak self, weak alert] _ in
            guard let self, let title = alert?.textFields?.first?.text, !title.isEmpty else { return }
            NoteLibrary.shared.rename(entry.url, to: title) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let url):
                    self.reload()
                    self.delegate?.library(self, didRename: url)
                case .failure(let error):
                    self.alert("変更できませんでした", error.localizedDescription)
                }
            }
        })
        present(alert, animated: true)
    }

    // MARK: Selection mode's buttons

    /// The usual export screen (PDF, イメージ, FlowNote) for the chosen notes and folders, each
    /// note whole. Folders or several items make one zip.
    func export(_ items: [HomeItem]) {
        guard !items.isEmpty else { return }
        present(ExportViewController(items: items), animated: true)
    }

    /// A copy of each note ("講義 2"), one after another.
    func duplicate(_ entries: [NoteLibrary.Entry], done: @escaping () -> Void) {
        var failures: [String] = []
        func next(_ rest: ArraySlice<NoteLibrary.Entry>) {
            guard let entry = rest.first else {
                reload()
                if !failures.isEmpty { alert("複製できませんでした", failures.joined(separator: "\n")) }
                return done()
            }
            NoteLibrary.shared.duplicate(entry.url) { result in
                if case .failure(let error) = result { failures.append("\(entry.title): \(error.localizedDescription)") }
                next(rest.dropFirst())
            }
        }
        next(entries[...])
    }

    /// Into "最近削除した項目" (30 days; in settings), after asking: notes, and folders with what
    /// is in them. The tabs of the notes close first.
    func trash(_ items: [HomeItem], from presenter: UIViewController?, done: @escaping () -> Void) {
        guard !items.isEmpty else { return }
        let title = items.count == 1 ? "「\(items[0].title)」をゴミ箱に入れますか？" : "\(items.count)個の項目をゴミ箱に入れますか？"
        let alert = UIAlertController(title: title, message: "「最近削除した項目」（設定から開けます）に移します。30日以内なら元に戻せます。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "ゴミ箱に入れる", style: .destructive) { [weak self] _ in
            guard let self else { return }
            var failures: [String] = []
            func next(_ rest: ArraySlice<HomeItem>) {
                guard let item = rest.first else {
                    self.reload()
                    if !failures.isEmpty { self.alert("削除できませんでした", failures.joined(separator: "\n")) }
                    return done()
                }
                let finished: (Result<Void, Error>) -> Void = { result in
                    if case .failure(let error) = result { failures.append("\(item.title): \(error.localizedDescription)") }
                    next(rest.dropFirst())
                }
                switch item {
                case .note(let entry):
                    self.delegate?.library(self, willDelete: entry.url)
                    NoteLibrary.shared.delete(entry.url, done: finished)
                case .folder(let folder):
                    for entry in NoteLibrary.shared.entries where entry.folder == folder.path || entry.folder.hasPrefix(folder.path + "/") {
                        self.delegate?.library(self, willDelete: entry.url)
                    }
                    NoteLibrary.shared.deleteFolder(folder.url) { result in
                        if case .success = result { self.folderGone(folder.path) }
                        finished(result)
                    }
                }
            }
            next(items[...])
        })
        (presenter ?? self).present(alert, animated: true)
    }

    // MARK: Folders renamed, moved, gone

    /// A new name from the chevron's bubble; `done` gets the name it was given.
    func rename(_ item: HomeItem, to name: String, done: @escaping (String) -> Void) {
        switch item {
        case .note(let entry):
            NoteLibrary.shared.rename(entry.url, to: name) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let url):
                    done(url.deletingPathExtension().lastPathComponent)
                    self.reload()
                    self.delegate?.library(self, didRename: url)
                case .failure(let error):
                    done(entry.title)
                    self.alert("変更できませんでした", error.localizedDescription)
                }
            }
        case .folder(let folder):
            NoteLibrary.shared.renameFolder(folder.url, to: name) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let url):
                    done(url.lastPathComponent)
                    self.folderMoved(from: folder.path, to: NoteLibrary.shared.folderPath(of: url) ?? folder.path)
                case .failure(let error):
                    done(folder.name)
                    self.alert("変更できませんでした", error.localizedDescription)
                }
            }
        }
    }

    /// Notes and folders dragged onto a folder, one after another.
    func move(_ items: [HomeItem], into folder: String) {
        var failures: [String] = []
        func next(_ rest: ArraySlice<HomeItem>) {
            guard let item = rest.first else {
                reload()
                if !failures.isEmpty { alert("移動できませんでした", failures.joined(separator: "\n")) }
                return
            }
            NoteLibrary.shared.move(item.url, into: folder) { [weak self] result in
                switch result {
                case .success(let url):
                    if case .folder(let moved) = item {
                        self?.folderMoved(from: moved.path, to: NoteLibrary.shared.folderPath(of: url) ?? moved.path)
                    } else if let self {
                        self.delegate?.library(self, didRename: url)
                    }
                case .failure(let error):
                    failures.append("\(item.title): \(error.localizedDescription)")
                }
                next(rest.dropFirst())
            }
        }
        next(items[...])
    }

    /// A folder is somewhere else now: its settings, its star and its open lists follow it.
    private func folderMoved(from old: String, to new: String) {
        guard old != new else { return reload() }
        HomeViewOptions.moveFolder(from: old, to: new)
        HomeFavorites.shared.moveFolder(from: old, to: new)
        for list in allLists {
            guard let path = list.folder, path == old || path.hasPrefix(old + "/") else { continue }
            list.folderMoved(to: new + path.dropFirst(old.count))
        }
        reload()
    }

    /// A folder went to the trash: its lists (and the ones inside it) close.
    private func folderGone(_ path: String) {
        for stack in stacks.values {
            guard let index = stack.viewControllers.firstIndex(where: {
                guard let list = $0 as? DocumentListViewController, let shown = list.folder else { return false }
                return shown == path || shown.hasPrefix(path + "/")
            }), index > 0 else { continue }
            stack.popToViewController(stack.viewControllers[index - 1], animated: true)
        }
    }

    private func alert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        (presentedViewController ?? self).present(alert, animated: true)
    }
}
