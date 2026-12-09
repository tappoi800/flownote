import UIKit
import UniformTypeIdentifiers

protocol LibraryViewControllerDelegate: AnyObject {
    func library(_ library: LibraryViewController, open url: URL, newTab: Bool)
    func library(_ library: LibraryViewController, openInNewWindow url: URL)
    func library(_ library: LibraryViewController, willDelete url: URL)
    func library(_ library: LibraryViewController, didRename url: URL)
    func library(_ library: LibraryViewController, importPDFAsNewNote url: URL)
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
        lists[page]?.show(NoteLibrary.shared.entries)
    }

    /// Shows the list as last read at once, and reads it again in the background.
    func reload() {
        lists.values.forEach { $0.show(NoteLibrary.shared.entries) }
        NoteLibrary.shared.refreshList { [weak self] entries in
            self?.lists.values.forEach { $0.show(entries) }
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

    func newMenu() -> UIMenu {
        let templates = UIMenu(title: "新規ノート", image: UIImage(systemName: "doc.badge.plus"), children: [
            UIDeferredMenuElement.uncached { completion in
                completion(TemplateLibrary.shared.items.map { item in
                    UIAction(title: item.name) { [weak self] _ in self?.create(template: item) }
                })
            },
        ])
        let bringIn = UIMenu(options: .displayInline, children: [
            UIAction(title: "PDFを取り込む", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in self?.pickPDF() },
            UIAction(title: "Goodnotesから取り込む", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.pickGoodnotes()
            },
            UIAction(title: "FlowNoteを読み込む", image: UIImage(systemName: "tray.and.arrow.down")) { [weak self] _ in
                self?.pickNotes()
            },
        ])
        let developer = UIMenu(title: "開発用", image: UIImage(systemName: "hammer"), children: [
            UIAction(title: "テストPDFから") { [weak self] _ in self?.createFromTestPDF() },
            UIAction(title: "PencilKit版") { [weak self] _ in self?.showPencilKit() },
        ])
        return UIMenu(children: [templates, bringIn, developer])
    }

    private func create(template item: TemplateLibrary.Item) {
        NoteLibrary.shared.createBlank(title: "ノート", template: TemplateLibrary.shared.noteTemplate(item)) { [weak self] result in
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

    private func pickPDF() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// The `.flownotez` file type (declared by the app).
    static let archiveType = UTType(NoteFormat.archiveTypeIdentifier)
        ?? UTType(filenameExtension: NoteFormat.archiveExtension) ?? .data

    private func pickNotes() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [Self.archiveType], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    /// Goodnotes notes (several at once): copied in by the picker, then imported in the background.
    private func pickGoodnotes() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [GoodnotesImporter.fileType], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let goodnotes = urls.filter { $0.pathExtension.lowercased() == "goodnotes" }
        GoodnotesImporter.shared.importFiles(goodnotes)
        let notes = urls.filter { $0.pathExtension.lowercased() == NoteFormat.archiveExtension }
        importNotes(notes, failures: [])
        for url in urls where url.pathExtension.lowercased() == "pdf" { delegate?.library(self, importPDFAsNewNote: url) }
    }

    /// FlowNote notes (`.flownotez`, several at once): each becomes a new note in the library
    /// (named as the note inside, a number after it when the name is taken), one after another.
    private func importNotes(_ urls: [URL], failures: [String]) {
        guard let url = urls.first else {
            if !failures.isEmpty { alert("読み込めませんでした", failures.joined(separator: "\n")) }
            return
        }
        NoteLibrary.shared.importFile(url) { [weak self] result in
            var failures = failures
            if case .failure(let error) = result {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            self?.reload()
            self?.importNotes(Array(urls.dropFirst()), failures: failures)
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
        guard GoodnotesImporter.shared.state == nil, isViewLoaded, view.window != nil, presentedViewController == nil,
              !GoodnotesImporter.shared.outcomes.isEmpty else { return }
        let outcomes = GoodnotesImporter.shared.takeOutcomes()
        guard !outcomes.isEmpty else { return }
        reload()
        let results = ImportResultsViewController(outcomes: outcomes)
        present(UINavigationController(rootViewController: results), animated: true)
    }

    /// Notes coming in from Goodnotes, or moving to iCloud Drive: a line over the title.
    private func showStorageState() {
        let prompt: String?
        if let state = GoodnotesImporter.shared.state {
            let pages = state.pages > 0 ? "（\(state.page)/\(state.pages)ページ）" : ""
            prompt = "Goodnotesから取り込み中：\(state.fileIndex)/\(state.fileCount)「\(state.file)」\(pages)"
        } else if CloudStorage.shared.migrating {
            prompt = "このiPadのノートをiCloud Driveへ移しています…"
        } else {
            prompt = nil
        }
        lists.values.forEach { $0.navigationItem.prompt = prompt }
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
                self?.trash([entry], from: self, done: {})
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

    /// Each note as a `.flownotez`, all shared at once.
    func export(_ entries: [NoteLibrary.Entry], from source: UIView) {
        var files: [URL] = []
        var failures: [String] = []
        func next(_ rest: ArraySlice<NoteLibrary.Entry>) {
            guard let entry = rest.first else {
                if !failures.isEmpty { alert("書き出せませんでした", failures.joined(separator: "\n")) }
                guard !files.isEmpty else { return }
                let share = UIActivityViewController(activityItems: files, applicationActivities: nil)
                share.popoverPresentationController?.sourceView = source
                share.popoverPresentationController?.sourceRect = source.bounds
                present(share, animated: true)
                return
            }
            NoteLibrary.shared.exportArchive(entry.url) { result in
                switch result {
                case .success(let file): files.append(file)
                case .failure(let error): failures.append("\(entry.title): \(error.localizedDescription)")
                }
                next(rest.dropFirst())
            }
        }
        next(entries[...])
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

    /// Into "最近削除した項目" (30 days; in settings), after asking. Their tabs close first.
    func trash(_ entries: [NoteLibrary.Entry], from presenter: UIViewController?, done: @escaping () -> Void) {
        guard !entries.isEmpty else { return }
        let title = entries.count == 1 ? "「\(entries[0].title)」をゴミ箱に入れますか？" : "\(entries.count)個の書類をゴミ箱に入れますか？"
        let alert = UIAlertController(title: title, message: "「最近削除した項目」（設定から開けます）に移します。30日以内なら元に戻せます。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "ゴミ箱に入れる", style: .destructive) { [weak self] _ in
            guard let self else { return }
            var failures: [String] = []
            func next(_ rest: ArraySlice<NoteLibrary.Entry>) {
                guard let entry = rest.first else {
                    self.reload()
                    if !failures.isEmpty { self.alert("削除できませんでした", failures.joined(separator: "\n")) }
                    return done()
                }
                self.delegate?.library(self, willDelete: entry.url)
                NoteLibrary.shared.delete(entry.url) { result in
                    if case .failure(let error) = result { failures.append("\(entry.title): \(error.localizedDescription)") }
                    next(rest.dropFirst())
                }
            }
            next(entries[...])
        })
        (presenter ?? self).present(alert, animated: true)
    }

    private func alert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        (presentedViewController ?? self).present(alert, animated: true)
    }
}
