import PhotosUI
import UIKit
import UniformTypeIdentifiers

protocol LibraryViewControllerDelegate: AnyObject {
    func library(_ library: LibraryViewController, open url: URL, newTab: Bool)
    func library(_ library: LibraryViewController, openInNewWindow url: URL)
    func library(_ library: LibraryViewController, willDelete url: URL)
    func library(_ library: LibraryViewController, didRename url: URL)
    func library(_ library: LibraryViewController, importPDFAsNewNote url: URL, in folder: String)
    func library(_ library: LibraryViewController, share url: URL, from view: UIView?)
    /// A note chosen in the home search: opened (with the cross-fade); found by its text, with
    /// the search for `query` going on in it.
    func library(_ library: LibraryViewController, openFromSearch url: URL, query: String?)
    /// Notes' pages moved (or copied) into a note: opened at the first of them.
    func library(_ library: LibraryViewController, openMovedInto url: URL, at page: Int)
}

/// The home screen (Goodnotes' look): the sidebar with 書類 and よく使う項目 — in a narrow window
/// a floating bar at the bottom instead — and the chosen page's list of notes, each page in its
/// own navigation stack (settings open in it). ＋新規 makes notes and folders and brings files and
/// pictures in; the trash, templates and covers are in settings.
final class LibraryViewController: UIViewController, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    weak var delegate: LibraryViewControllerDelegate?
    private(set) var page: HomePage = .documents
    private var lists: [HomePage: DocumentListViewController] = [:]
    private var stacks: [HomePage: UINavigationController] = [:]
    private let ai = AIHomeViewController()
    private let sidebar = HomeSidebar()
    private let bottomBar = HomeBottomBar()
    private var observers: [NSObjectProtocol] = []

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The window has a tab to go back to.
    var hasTabs = false {
        didSet {
            guard hasTabs != oldValue else { return }
            backToNoteItems.allObjects.forEach { $0.isEnabled = hasTabs }
        }
    }
    private let backToNoteItems = NSHashTable<UIBarButtonItem>.weakObjects()

    /// 「ノートに戻る」: the tab looked at last in this window (pale, and not to be pressed, without one).
    func backToNoteItem() -> UIBarButtonItem {
        let item = UIBarButtonItem(image: HomeIcon.image("home-tabs"), primaryAction: UIAction { [weak self] _ in
            (self?.view.window?.rootViewController as? RootViewController)?.goBackToNote()
        })
        item.accessibilityLabel = "ノートに戻る"
        item.accessibilityIdentifier = "home.backToNote"
        item.isEnabled = hasTabs
        backToNoteItems.add(item)
        return item
    }

    /// The sidebar shows when the window is wide (regular width); else the bottom bar.
    private var showsSidebar: Bool { traitCollection.horizontalSizeClass != .compact }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        ai.home = self
        for page in HomePage.allCases {
            // (Not a list of notes: its own screen.)
            if page == .ai {
                stacks[page] = UINavigationController(rootViewController: ai)
                continue
            }
            let list = DocumentListViewController(page: page, library: self)
            let stack = UINavigationController(rootViewController: list)
            stack.navigationBar.prefersLargeTitles = true
            lists[page] = list
            stacks[page] = stack
        }
        view.addSubview(sidebar)
        view.addSubview(bottomBar)
        sidebar.onSelect = { [weak self] page in self?.pressed(page) }
        bottomBar.onSelect = { [weak self] page in self?.pressed(page) }
        select(.documents)
        let center = NotificationCenter.default
        // Something in the library is different (changed here, in another window, in the Files app).
        observers.append(center.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            self?.showLists()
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

    /// While the home screen fades in, its lists stay as they were last shown (reading the
    /// library again and redrawing every list would stop the fade for a moment); they are read
    /// again once it is over.
    var holdsReload = false {
        didSet {
            guard !holdsReload, reloadHeld else { return }
            reloadHeld = false
            reload()
        }
    }
    private var reloadHeld = false
    /// The lists' rows and tiles not shown (the menu and the headers are): the home screen
    /// under a note fading out, the lists coming once it is gone.
    var hidesItems = false {
        didSet { allLists.forEach { $0.hidesItems = hidesItems } }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showImportResultsIfDone()
        ciOpenFolderIfAsked()
        ciNewIfAsked()
    }

    /// CI screenshots: `-FlowNoteHomeNew bubble` opens ＋新規's bubble on the documents page;
    /// `note` and `folder` its new-note and new-folder screens.
    private var ciNewPending = UserDefaults.standard.string(forKey: "FlowNoteHomeNew")

    private func ciNewIfAsked() {
        guard let kind = ciNewPending else { return }
        ciNewPending = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            switch kind {
            case "note": self.new(.note, in: "")
            case "folder": self.new(.folder, in: "")
            default:
                guard let button = self.lists[.documents]?.newButton else { return }
                self.showNewMenu(in: "", from: button)
            }
        }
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

    /// The folder open on the page shown ("" none: 書類 or よく使う項目 itself), as this window
    /// shows it now: where files shared to this window go first.
    var openFolder: String {
        let lists = stacks[page]?.viewControllers.compactMap { $0 as? DocumentListViewController } ?? []
        return lists.last?.folder ?? ""
    }

    /// The stack of a page's lists (a folder opened is pushed on it).
    func stack(of page: HomePage) -> UINavigationController? { stacks[page] }

    /// The sidebar or the bottom bar was pressed: the page shown goes back to its first screen
    /// (from any folder, the search or the settings, in one slide); another page is shown as it was.
    private func pressed(_ page: HomePage) {
        guard page == self.page, let stack = stacks[page], stack.viewControllers.count > 1 else { return select(page) }
        // (Already sliding: that goes to its end.)
        guard stack.transitionCoordinator == nil else { return }
        stack.popToRootViewController(animated: true)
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

    /// How far the list on screen is scrolled.
    var scrolled: Double { (stacks[page]?.topViewController as? DocumentListViewController)?.scrolled ?? 0 }

    /// The home screen as it was when the app ended: a page, the folder open on it (the page's own
    /// list when it is gone) and how far that was scrolled.
    func restore(_ page: HomePage, folder: String, scrolled: Double) {
        loadViewIfNeeded()
        if page == .documents { showFolder("") } else { select(page) }
        if !folder.isEmpty {
            guard NoteLibrary.shared.folder(folder) != nil else { return }
            if page == .documents {
                showFolder(folder)
            } else {
                stacks[page]?.pushViewController(DocumentListViewController(page: page, library: self, folder: folder), animated: false)
            }
        }
        view.layoutIfNeeded()
        (stacks[page]?.topViewController as? DocumentListViewController)?.scroll(to: scrolled)
    }

    /// 「AIに聞く」 with a conversation open (nil: a new one).
    func showAIChat(_ chat: UUID?) {
        loadViewIfNeeded()
        select(.ai)
        view.layoutIfNeeded()
        ai.show(chat)
    }

    /// Every list on screen or under it: each page and the folders opened in it.
    private var allLists: [DocumentListViewController] {
        stacks.values.flatMap { $0.viewControllers.compactMap { $0 as? DocumentListViewController } }
    }

    /// Shows the list as it is known at once (what is looked at again and found different is shown
    /// when it comes: `flowNoteLibraryChanged`).
    func reload() {
        guard !holdsReload else {
            reloadHeld = true
            return
        }
        showLists()
        NoteLibrary.shared.lookWhenShown()
    }

    /// The lists on screen as the library was last read (the others when they are shown).
    private func showLists() {
        guard !holdsReload else {
            reloadHeld = true
            return
        }
        allLists.forEach { $0.showLibrary() }
    }

    /// The lists open now (tests, CI).
    var listsForTesting: [DocumentListViewController] { allLists }

    // MARK: Opening

    func open(_ entry: NoteLibrary.Entry) {
        delegate?.library(self, open: entry.url, newTab: false)
    }

    /// The search screen, in place of the list (the sidebar stays); ‹ goes back to where it was
    /// opened. From inside a folder it offers 「このフォルダのみ」.
    func openSearch() {
        guard let stack = stacks[page] else { return }
        if let shown = stack.topViewController as? HomeSearchViewController {
            shown.field.becomeFirstResponder()
            return
        }
        let folder = (stack.topViewController as? DocumentListViewController).flatMap { $0.isFolder ? $0.folder : nil }
        stack.pushViewController(HomeSearchViewController(folder: folder, library: self), animated: true)
    }

    /// The search screen on the page shown (CI).
    var searchScreen: HomeSearchViewController? { stacks[page]?.topViewController as? HomeSearchViewController }

    func openFromSearch(_ url: URL, query: String?) {
        delegate?.library(self, openFromSearch: url, query: query)
    }

    // MARK: ＋新規 (new notes and bringing notes in)

    /// ＋新規 in a folder ("" the top): its bubble (ノート, フォルダ, 読み込む, イメージ) out of
    /// `button`; what is made or brought in goes there.
    func showNewMenu(in folder: String, from button: UIView) {
        NewItemBubble.show(from: button, by: self) { [weak self] kind in self?.new(kind, in: folder) }
    }

    func new(_ kind: NewItemKind, in folder: String) {
        switch kind {
        case .note:
            present(NewNoteViewController(folder: folder) { [weak self] in self?.created($0) }, animated: true)
        case .folder:
            present(NewFolderViewController(folder: folder) { [weak self] result in
                guard let self else { return }
                if case .failure(let error) = result { return self.alert("作成できませんでした", error.localizedDescription) }
                self.reload()
            }, animated: true)
        case .importFiles:
            pickFiles(into: folder)
        case .image:
            pickImages(into: folder)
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

    /// Where picked files go ("" the top).
    private var pickFolder = ""

    /// The `.flownotez` file type (declared by the app).
    static let archiveType = UTType(NoteFormat.archiveTypeIdentifier)
        ?? UTType(filenameExtension: NoteFormat.archiveExtension) ?? .data

    /// 読み込む: PDFs, FlowNote notes, Goodnotes notes and zips of folders, several at once.
    private func pickFiles(into folder: String) {
        pickFolder = folder
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: FileImportBatch.types, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        FileImportBatch.shared.run(urls, into: pickFolder)
    }

    /// イメージ: pictures from the photo library, numbered in the order chosen; they become the
    /// pages of one new note (each page the picture's shape), which then opens.
    private func pickImages(into folder: String) {
        pickFolder = folder
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 0
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else { return }
        let folder = pickFolder
        showWorking(true)
        var images = [UIImage?](repeating: nil, count: results.count)
        let group = DispatchGroup()
        for (i, result) in results.enumerated() where result.itemProvider.canLoadObject(ofClass: UIImage.self) {
            group.enter()
            result.itemProvider.loadObject(ofClass: UIImage.self) { object, _ in
                DispatchQueue.main.async {
                    images[i] = object as? UIImage
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            let chosen = images.compactMap { $0 }
            guard !chosen.isEmpty else {
                self?.showWorking(false)
                self?.alert("作成できませんでした", "写真を読めませんでした")
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let data = ImagePages.pdf(chosen, width: Self.imagePageWidth)
                DispatchQueue.main.async {
                    NoteLibrary.shared.create(title: Self.imageNoteTitle, pdf: data, in: folder) { [weak self] result in
                        self?.showWorking(false)
                        if case .success(let url) = result { AIMemoAuto.shared.made([url]) }
                        self?.created(result)
                    }
                }
            }
        }
    }

    /// A note made from pictures: its pages are A4's width, each as high as its picture's shape.
    static let imagePageWidth: CGFloat = 595
    static let imageNoteTitle = "イメージ"

    /// A spinner over the home screen while pictures are being made into a note.
    private func showWorking(_ on: Bool) {
        let tag = 0x1A6E
        if on {
            guard view.viewWithTag(tag) == nil else { return }
            let spinner = UIActivityIndicatorView(style: .large)
            spinner.tag = tag
            spinner.color = .gray
            spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
            view.addSubview(spinner)
            spinner.startAnimating()
        } else {
            view.viewWithTag(tag)?.removeFromSuperview()
        }
    }

    // MARK: Import progress and results

    /// When every file is imported: what came in, and what could not (page by page). Only while
    /// the library is on screen (not over a note being written in); otherwise when it comes back.
    private func showImportResultsIfDone() {
        guard FolderZipImporter.shared.state == nil, isViewLoaded, view.window != nil, presentedViewController == nil else { return }
        if FileImportBatch.shared.state == nil, let batch = FileImportBatch.shared.takeOutcome() {
            reload()
            let title = batch.imported == batch.total ? "読み込みました" : "読み込めなかったものがあります"
            return alert(title, FileImportBatch.describe(batch))
        }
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
        if let state = FileImportBatch.shared.state {
            let part = state.part.map { "（\($0.done)/\($0.all)）" } ?? ""
            prompt = "読み込み中：\(state.index)/\(state.count)「\(state.file)」\(part)"
        } else if let state = FolderZipImporter.shared.state {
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
            revertGoodnotes(entry),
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

    /// Goodnotes' text boxes and images, made editable, put back as the pictures they were
    /// (`GoodnotesUpgrade.revert`); only for a note converted when it was opened, and closed.
    private func revertGoodnotes(_ entry: NoteLibrary.Entry) -> UIMenuElement {
        guard GoodnotesUpgrade.marker(entry.url)?.state == "done" else { return UIMenu(options: .displayInline, children: []) }
        return UIAction(title: "Goodnotesの文字ボックス・画像を絵に戻す", image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
            guard let self else { return }
            guard NoteLibrary.shared.openDocument(at: entry.url) == nil else {
                return self.alert("ノートを閉じてください", "開いているタブを閉じてから戻してください。")
            }
            NoteDocument.saveQueue.async {
                let result = Result { try GoodnotesUpgrade.revert(entry.url) }
                DispatchQueue.main.async { [weak self] in
                    if case .failure(let error) = result { self?.alert("戻せませんでした", error.localizedDescription) }
                    else { self?.alert("戻しました", "文字ボックスと画像を、取り込んだときの絵に戻しました。") }
                }
            }
        }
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
            let copied: (Result<URL, Error>) -> Void = { result in
                if case .failure(let error) = result { failures.append("\(entry.title): \(error.localizedDescription)") }
                next(rest.dropFirst())
            }
            // A shortcut's copy goes where the shortcut is (a note of its own).
            if entry.isShortcut {
                NoteLibrary.shared.copy(entry.url, into: entry.folder, done: copied)
            } else {
                NoteLibrary.shared.duplicate(entry.url, done: copied)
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
                    // A shortcut: only that placement goes (the note stays).
                    if let link = entry.link { return NoteLibrary.shared.removeShortcut(link, done: finished) }
                    self.delegate?.library(self, willDelete: entry.url)
                    NoteLibrary.shared.delete(entry.url, done: finished)
                case .folder(let folder):
                    let inside = folder.path + "/"
                    for entry in NoteLibrary.shared.entries where entry.folder == folder.path || entry.folder.hasPrefix(inside) {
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

    /// Notes and folders dragged onto a folder, one after another; `done` after the last.
    func move(_ items: [HomeItem], into folder: String, done: @escaping () -> Void = {}) {
        var failures: [String] = []
        func next(_ rest: ArraySlice<HomeItem>) {
            guard let item = rest.first else {
                reload()
                if !failures.isEmpty { alert("移動できませんでした", failures.joined(separator: "\n")) }
                return done()
            }
            let moved: (Result<URL, Error>) -> Void = { [weak self] result in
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
            if let link = item.entry?.link {
                NoteLibrary.shared.moveShortcut(link, into: folder) { result in
                    // Only the shortcut moved: nothing open follows it.
                    if case .failure(let error) = result { failures.append("\(item.title): \(error.localizedDescription)") }
                    next(rest.dropFirst())
                }
            } else {
                NoteLibrary.shared.move(item.url, into: folder, done: moved)
            }
        }
        next(items[...])
    }

    // MARK: A note's or folder's bubble

    /// The chevron's bubble: the name, then 複製 (notes), 移動, 書き出す, AIメモを作る (with a key), ゴミ箱に入れる. Pointed
    /// at where the chevron is now, in `view` of `presenter` (a cell may be given to another item
    /// while the bubble is open). The home lists and the search results use it.
    func showItemMenu(_ item: HomeItem, from source: UIView, in view: UIView, by presenter: UIViewController) {
        guard !CloudStorage.viewingOnly else { return }
        var rows: [HomeItemMenu.Item] = []
        if case .note(let entry) = item {
            rows.append(.init(title: "複製", icon: "page-duplicate", id: "itemMenu.duplicate") { [weak self] in
                self?.duplicate([entry]) {}
            })
        }
        rows.append(.init(title: "移動", icon: "item-move", id: "itemMenu.move") { [weak self] in self?.showMove([item]) })
        rows.append(.init(title: "書き出す", icon: "item-export", id: "itemMenu.export") { [weak self] in
            self?.export([item])
        })
        if AIKey.isSet {
            rows.append(.init(title: "AIメモを作る", icon: "detail-ai-make", id: "itemMenu.aiMemo") { [weak self, weak presenter] in
                guard let host: UIViewController = presenter ?? self else { return }
                AIMemoAsk.ask(AIMemoSurvey.targets([item]), from: host)
            })
        }
        rows.append(.init(title: "ゴミ箱に入れる", icon: "page-trash", destructive: true, id: "itemMenu.trash") { [weak self, weak presenter] in
            self?.trash([item], from: presenter) {}
        })
        HomeItemMenu.show(name: item.title, items: rows, from: source, in: view, by: presenter) { [weak self] name, done in
            self?.rename(item, to: name, done: done)
        }
    }

    // MARK: The move screen

    /// 移動 (the chevron's bubble, selection mode): the move screen, then what was chosen.
    func showMove(_ items: [HomeItem], done: @escaping () -> Void = {}) {
        guard !items.isEmpty else { return }
        let screen = MoveScreen.make(.items(items)) { [weak self] choice in
            self?.perform(choice, on: items, done: done)
        }
        (presentedViewController ?? self).present(screen, animated: true)
    }

    /// Moves or copies the items, one after another:
    ///
    /// - Into a folder: notes and folders go in (copies with 「コピーして移動」; shortcuts instead
    ///   of copies with 「コピー元と同期する」). A shortcut moved moves only itself.
    /// - Into a note: each note's pages go after its last page and the note goes to the trash
    ///   (stays, with 「コピーして移動」). A shortcut's note gives its pages; only the shortcut goes.
    func perform(_ choice: MoveChoice, on items: [HomeItem], done: @escaping () -> Void = {}) {
        switch choice.destination {
        case .folder(let folder):
            // Then that folder's list (the items there now).
            guard choice.copy else {
                move(items, into: folder) { [weak self] in
                    self?.showFolder(folder, animated: true)
                    done()
                }
                return
            }
            var failures: [String] = []
            func next(_ rest: ArraySlice<HomeItem>) {
                guard let item = rest.first else {
                    reload()
                    showFolder(folder, animated: true)
                    if !failures.isEmpty { alert("コピーできませんでした", failures.joined(separator: "\n")) }
                    return done()
                }
                let finished: (Result<URL, Error>) -> Void = { result in
                    if case .failure(let error) = result { failures.append("\(item.title): \(error.localizedDescription)") }
                    next(rest.dropFirst())
                }
                if choice.sync, let entry = item.entry, let id = entry.id {
                    NoteLibrary.shared.makeShortcut(to: id, in: folder, done: finished)
                } else {
                    NoteLibrary.shared.copy(item.url, into: folder, done: finished)
                }
            }
            next(items[...])
        case .note(let target):
            var failures: [String] = []
            var trashed: [HomeItem] = []
            // Where the first page went in (the note is opened there at the end).
            var firstPage: Int?
            func next(_ rest: ArraySlice<HomeItem>) {
                guard let item = rest.first else {
                    reload()
                    if !failures.isEmpty { alert("移動できませんでした", failures.joined(separator: "\n")) }
                    return finish()
                }
                guard let entry = item.entry else {
                    failures.append("\(item.title): フォルダはノートには入れられません")
                    return next(rest.dropFirst())
                }
                NoteLibrary.shared.open(entry.url) { result in
                    switch result {
                    case .failure(let error):
                        failures.append("\(item.title): \(error.localizedDescription)")
                        next(rest.dropFirst())
                    case .success(let document):
                        PageTransfer.send(Array(document.toc.pages.indices), of: document, to: .note(target), copy: true,
                                          placed: { firstPage = firstPage ?? $0 }) { result in
                            NoteLibrary.shared.close(document)
                            switch result {
                            case .success:
                                if !choice.copy { trashed.append(item) }
                            case .failure(let error):
                                failures.append("\(item.title): \(error.localizedDescription)")
                            }
                            next(rest.dropFirst())
                        }
                    }
                }
            }
            /// The notes whose pages went in leave (to the trash; a shortcut only goes away). Then
            /// the note they went into, at the first of them.
            func finish() {
                let opened = { [weak self] in
                    guard let self else { return done() }
                    if let firstPage { self.delegate?.library(self, openMovedInto: target, at: firstPage) }
                    done()
                }
                guard !trashed.isEmpty else { return opened() }
                var left = trashed[...]
                func remove() {
                    guard let item = left.popFirst(), let entry = item.entry else { reload(); return opened() }
                    if let link = entry.link {
                        NoteLibrary.shared.removeShortcut(link) { _ in remove() }
                    } else {
                        delegate?.library(self, willDelete: entry.url)
                        NoteLibrary.shared.delete(entry.url) { _ in remove() }
                    }
                }
                remove()
            }
            next(items[...])
        }
    }

    /// 書類 with `path` open ("": 書類 itself): where items were moved to. Its parents lie under
    /// it in order (the back button goes up one by one), the lists already open for them kept.
    /// `animated`: it comes in as a folder tapped does (the standard push), however far it is
    /// from what was shown; nothing moves when it is shown already.
    func showFolder(_ path: String, animated: Bool = false) {
        select(.documents)
        guard let stack = stack(of: .documents), let root = stack.viewControllers.first else { return }
        let shown = (stack.topViewController as? DocumentListViewController)?.folder ?? ""
        let names = path.split(separator: "/").map(String.init)
        var lists: [UIViewController] = [root]
        var opened = ""
        for (k, name) in names.enumerated() {
            opened = opened.isEmpty ? name : opened + "/" + name
            let isLast = k == names.count - 1
            // The list already there for a parent; the folder gone to gets a new one (pushed, so
            // it comes in as tapping a folder does), unless it is the one shown.
            let existing = stack.viewControllers.dropFirst().first { ($0 as? DocumentListViewController)?.folder == opened }
            if isLast, path == shown, let top = stack.topViewController {
                lists.append(top)
            } else if !isLast, let existing {
                lists.append(existing)
            } else {
                lists.append(DocumentListViewController(page: .documents, library: self, folder: opened))
            }
        }
        if path.isEmpty, shown != "", animated, stack.viewControllers.count > 1 {
            // 書類 itself: back to it.
            stack.popToRootViewController(animated: true)
        } else {
            stack.setViewControllers(lists, animated: animated && path != shown)
        }
        reload()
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
