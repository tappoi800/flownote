import UIKit
import UniformTypeIdentifiers

/// One window: the library and the open notes as tabs (prototype look).
///
/// - Only the selected tab has a live editor; the others keep just their note and where they
///   were (zoom, scroll position), so they cost almost no memory. Selecting a tab builds its
///   editor again and puts it back where it was.
/// - The tabs and positions of each window are remembered (`UserDefaults`, per scene session)
///   and come back when the app is opened again.
/// - The same note open in several tabs or windows is one shared `NoteDocument`.
/// - CI: any `-FlowNoteDemo…` / `-FlowNoteZoom` / `-FlowNoteFingerDraws` launch opens a fresh copy
///   of the bundled test PDF ("CIデモ") in a single tab instead (nothing remembered), and
///   `-FlowNoteMode PencilKit` shows the old PencilKit comparison version.
final class RootViewController: UIViewController {
    static let openNoteActivity = "com.tappoi800.flownote.openNote"

    private struct Tab: Codable {
        var noteID: UUID
        var state: NoteViewState?
    }
    private struct Session: Codable {
        var tabs: [Tab]
        var selected: Int?
    }

    private let sessionID: String
    /// The first window of this app run: if iPadOS forgot its window (the app was closed from
    /// the app switcher), it gets the tabs any window remembered last.
    private let firstWindow: Bool
    private static var windowsMade = 0
    private let sessions = TabSessionStore(defaults: .standard)
    private var tabs: [Tab] = []
    private var tabNotes: [NoteDocument] = []
    /// nil: the library is shown.
    private var selected: Int?
    private var editor: InkNoteViewController?
    /// The last picture of tabs left (their canvas as it was), shown first when they come back
    /// (see `InkNoteViewController.showPicture`): the most recently left `maxPictures` tabs, each
    /// one screen-sized image (about 23 MB on a 13-inch iPad); all dropped when memory is short.
    private var pictures: [(noteID: UUID, state: NoteViewState?, view: UIView)] = []
    static let maxPictures = 3
    private var memoryObserver: NSObjectProtocol?
    private lazy var library: UINavigationController = {
        let list = LibraryViewController()
        list.delegate = self
        return UINavigationController(rootViewController: list)
    }()
    private var current: UIViewController?
    private let tabBar = UIStackView()
    private var tabPanel: UIView!
    /// iPad: the dark blue band under the status bar and the tab strip (as Goodnotes); the
    /// library or the open note is shown under them, in `content`. The iPhone keeps its small
    /// floating tab panel.
    private let statusBand = UIView()
    private let tabStrip = TabStripView()
    private let content = UIView()
    private var usesTabStrip: Bool { traitCollection.userInterfaceIdiom != .phone }

    override var preferredStatusBarStyle: UIStatusBarStyle { usesTabStrip ? .lightContent : .default }
    private let isDemo: Bool
    /// The remembered tabs are being read back (or not yet): nothing is remembered meanwhile,
    /// so the library shown first never replaces them.
    private var restoringSession = false
    private var libraryObserver: NSObjectProtocol?

    init(sessionID: String) {
        self.sessionID = sessionID
        firstWindow = Self.windowsMade == 0
        Self.windowsMade += 1
        isDemo = Self.isDemoLaunch
        super.init(nibName: nil, bundle: nil)
    }

    /// CI: launched with a `-FlowNoteDemo…` (or timing, zoom, finger) argument. Such launches
    /// remember nothing (tabs, pen settings), so each CI step starts the same.
    static var isDemoLaunch: Bool {
        let defaults = UserDefaults.standard
        let demoKeys = ["FlowNoteDemoInk", "FlowNoteDemoLasso", "FlowNoteDemoScribble", "FlowNoteDemoScribbleSetup",
                        "FlowNoteDemoShapes", "FlowNoteFingerDraws", "FlowNoteOpenDemo"]
        return demoKeys.contains { defaults.bool(forKey: $0) } || defaults.double(forKey: "FlowNoteZoom") > 0
            || defaults.string(forKey: "FlowNoteOpenTiming") != nil || defaults.bool(forKey: "FlowNoteExportCheck")
            || defaults.bool(forKey: "FlowNoteAddPageTiming") || defaults.bool(forKey: "FlowNoteSearchTiming")
            || defaults.bool(forKey: "FlowNoteSyncTiming") || defaults.bool(forKey: "FlowNoteGoodnotesTiming")
            || defaults.string(forKey: "FlowNoteDemoTabs") != nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5

        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        if UserDefaults.standard.string(forKey: "FlowNoteMode") == "PencilKit" {
            content.frame = view.bounds
            content.translatesAutoresizingMaskIntoConstraints = true
            content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            show(PencilKitNoteViewController())
            return
        }
        if usesTabStrip {
            statusBand.backgroundColor = ChromeStyle.band
            tabStrip.onHome = { [weak self] in self?.select(nil) }
            tabStrip.onSelect = { [weak self] i in self?.select(i) }
            tabStrip.onClose = { [weak self] i in self?.closeTab(i) }
            for v in [statusBand, tabStrip] as [UIView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(v)
            }
            NSLayoutConstraint.activate([
                statusBand.topAnchor.constraint(equalTo: view.topAnchor),
                statusBand.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                statusBand.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                statusBand.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                tabStrip.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                tabStrip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                // CI (`-FlowNoteDemoTabs narrow`): the strip as narrow as in a small window.
                UserDefaults.standard.string(forKey: "FlowNoteDemoTabs") == "narrow"
                    ? tabStrip.widthAnchor.constraint(equalToConstant: 440)
                    : tabStrip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                tabStrip.heightAnchor.constraint(equalToConstant: ChromeStyle.tabStripHeight),
                content.topAnchor.constraint(equalTo: tabStrip.bottomAnchor),
            ])
        } else {
            tabBar.axis = .horizontal
            tabBar.spacing = 4
            tabPanel = makePanel([tabBar], axis: .horizontal)
            view.addSubview(tabPanel)
            NSLayoutConstraint.activate([
                tabPanel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
                tabPanel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                tabPanel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.5),
                content.topAnchor.constraint(equalTo: view.topAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        if isDemo {
            let defaults = UserDefaults.standard
            if let mode = defaults.string(forKey: "FlowNoteOpenTiming") {
                select(nil)
                runOpenTiming(mode)
            } else if defaults.bool(forKey: "FlowNoteExportCheck") {
                select(nil)
                runExportCheck()
            } else if defaults.bool(forKey: "FlowNoteAddPageTiming") {
                select(nil)
                runAddPageTiming()
            } else if defaults.bool(forKey: "FlowNoteGoodnotesTiming") {
                select(nil)
                runGoodnotesTiming()
            } else if defaults.bool(forKey: "FlowNoteSyncTiming") {
                select(nil)
                runSyncTiming()
            } else if defaults.bool(forKey: "FlowNoteSearchTiming") {
                select(nil)
                runSearchTiming()
            } else {
                openDemoNote()
            }
        } else {
            // The library's place (iCloud Drive or this device) is looked up in the background
            // first; notes kept on this device move to iCloud Drive meanwhile, if it is on.
            // The library shows meanwhile, without being remembered as this window's tabs.
            restoringSession = true
            select(nil)
            CloudStorage.shared.prepare { [weak self] _ in
                guard let self else { return }
                self.restoreSession()
                CloudStorage.showKeepDownloadedGuideOnce(from: self)
            }
        }
        refresh()
        libraryObserver = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
    }

    // MARK: - Tabs

    /// Opens a note in a new tab (or selects the tab already showing it, unless `newTab`). The
    /// note is read in the background; `opened` runs once its tab is shown.
    func openNote(at url: URL, newTab: Bool = false, opened: (() -> Void)? = nil) {
        showLoading(true)
        NoteLibrary.shared.open(url) { [weak self] result in
            guard let self else { return }
            self.showLoading(false)
            switch result {
            case .success(let note):
                if !newTab, let index = self.tabNotes.firstIndex(where: { $0 === note }) {
                    NoteLibrary.shared.close(note)
                    self.select(index)
                } else {
                    self.tabs.append(Tab(noteID: note.id, state: nil))
                    self.tabNotes.append(note)
                    self.select(self.tabs.count - 1)
                }
                opened?()
            case .failure(let error):
                self.showError(error)
            }
        }
    }

    func openNote(id: UUID) {
        if let url = NoteLibrary.shared.url(of: id) { return openNote(at: url, newTab: true) }
        NoteLibrary.shared.refreshList { [weak self] _ in
            guard let url = NoteLibrary.shared.url(of: id) else { return }
            self?.openNote(at: url, newTab: true)
        }
    }

    /// A note package tapped in the Files app: opened in place when it is in the library,
    /// otherwise copied into the library first (in the background).
    func openFile(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "goodnotes":
            // Imported in the background (the file itself is only read).
            GoodnotesImporter.shared.importFiles([url])
            select(nil)
        case "pdf":
            let scoped = url.startAccessingSecurityScopedResource()
            showLoading(true)
            DispatchQueue.global(qos: .userInitiated).async {
                let data = Result { try Data(contentsOf: url) }
                if scoped { url.stopAccessingSecurityScopedResource() }
                DispatchQueue.main.async { [weak self] in
                    self?.showLoading(false)
                    switch data {
                    case .success(let data): self?.receivePDF(data, name: url.deletingPathExtension().lastPathComponent)
                    case .failure(let error): self?.showError(error)
                    }
                }
            }
        default:
            let library = NoteLibrary.shared.root.standardizedFileURL.path
            if url.pathExtension.lowercased() == NoteFormat.fileExtension,
               url.standardizedFileURL.deletingLastPathComponent().path == library {
                return openNote(at: url)
            }
            showLoading(true)
            NoteLibrary.shared.importFile(url) { [weak self] result in
                self?.showLoading(false)
                switch result {
                case .success(let imported): self?.openNote(at: imported)
                case .failure(let error): self?.showError(error)
                }
            }
        }
    }

    // MARK: - Waiting for the background

    private var loadingCount = 0
    private lazy var spinner: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        return spinner
    }()

    /// A spinner while something is read or written in the background (shown only if it takes
    /// a moment; the screen keeps working meanwhile).
    private func showLoading(_ on: Bool) {
        loadingCount = max(loadingCount + (on ? 1 : -1), 0)
        if loadingCount == 0 {
            spinner.stopAnimating()
            return
        }
        guard on, loadingCount == 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.loadingCount > 0 else { return }
            // On the window: above the page list too, when the export started there.
            let host: UIView = self.view.window ?? self.view
            if self.spinner.superview !== host {
                self.spinner.removeFromSuperview()
                host.addSubview(self.spinner)
                NSLayoutConstraint.activate([self.spinner.centerXAnchor.constraint(equalTo: host.centerXAnchor),
                                             self.spinner.centerYAnchor.constraint(equalTo: host.centerYAnchor)])
            }
            host.bringSubviewToFront(self.spinner)
            self.spinner.startAnimating()
        }
    }

    // MARK: - PDF in

    /// A PDF from the Files app or the share sheet: a new note, or into the open note.
    private func receivePDF(_ data: Data, name: String) {
        guard let editor else {
            createNote(fromPDF: data, name: name)
            return
        }
        let alert = UIAlertController(title: "PDFを受け取りました", message: name, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "新しいノートとして作成", style: .default) { [weak self] _ in
            self?.createNote(fromPDF: data, name: name)
        })
        alert.addAction(UIAlertAction(title: "「\(editor.note.title)」に挿入", style: .default) { [weak self] _ in
            self?.insertPDF(data, into: editor, at: editor.currentPageIndex + 1)
        })
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }

    private func createNote(fromPDF data: Data, name: String) {
        showLoading(true)
        NoteLibrary.shared.create(title: name, pdf: data) { [weak self] result in
            self?.showLoading(false)
            switch result {
            case .success(let url): self?.openNote(at: url, newTab: true)
            case .failure(let error): self?.showError(error)
            }
        }
    }

    /// Which pages (all, or e.g. "1-3, 5") and where (after / before the current page, first, last).
    private func insertPDF(_ data: Data, into editor: InkNoteViewController, at suggested: Int) {
        let pageCount = CGDataProvider(data: data as CFData).flatMap { CGPDFDocument($0) }?.numberOfPages ?? 0
        let alert = UIAlertController(title: "PDFを挿入（全\(pageCount)ページ）",
                                      message: "挿入するページ（例: 1-3, 5）。空欄なら全ページ。", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "全ページ" }
        let current = editor.currentPageIndex
        let positions: [(String, Int)] = [("今のページの後", suggested), ("今のページの前", current),
                                          ("先頭", 0), ("最後", editor.note.pageCount)]
        for (title, index) in positions {
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak alert] _ in
                let pages = Self.parsePages(alert?.textFields?.first?.text ?? "", count: pageCount)
                self?.showLoading(true)
                editor.note.insertPDF(data, pages: pages, at: index) { error in
                    self?.showLoading(false)
                    if let error {
                        self?.showError(error)
                        return
                    }
                    editor.showPage(index)
                }
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }

    /// "1-3, 5" -> [0, 1, 2, 4] (0-based); empty -> nil (all pages).
    static func parsePages(_ text: String, count: Int) -> [Int]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var pages: [Int] = []
        for part in trimmed.split(whereSeparator: { $0 == "," || $0 == "、" }) {
            let bounds = part.split(separator: "-").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            if bounds.count == 1, let a = bounds[0] {
                pages.append(a - 1)
            } else if bounds.count == 2, let a = bounds[0], let b = bounds[1], a <= b {
                pages.append(contentsOf: (a - 1)...(b - 1))
            }
        }
        let valid = pages.filter { $0 >= 0 && $0 < count }
        return valid.isEmpty ? nil : valid
    }

    // MARK: - Export

    private func export(_ editor: InkNoteViewController) {
        let sheet = ClosingAlertController(title: "書き出し", message: nil, preferredStyle: .actionSheet)
        sheet.onClose = { [weak editor] in editor?.sideMenuClosed(.export) }
        sheet.addAction(UIAlertAction(title: "PDF（ノート全体）", style: .default) { [weak self] _ in
            self?.chooseWidth(editor, pages: nil)
        })
        sheet.addAction(UIAlertAction(title: "PDF（ページを選ぶ）", style: .default) { [weak self] _ in
            let alert = UIAlertController(title: "書き出すページ", message: "例: 1-3, 5", preferredStyle: .alert)
            alert.addTextField { $0.text = "\(editor.currentPageIndex + 1)" }
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            alert.addAction(UIAlertAction(title: "次へ", style: .default) { [weak alert] _ in
                let pages = Self.parsePages(alert?.textFields?.first?.text ?? "", count: editor.note.pageCount)
                self?.chooseWidth(editor, pages: pages)
            })
            self?.present(alert, animated: true)
        })
        sheet.addAction(UIAlertAction(title: "ノート（.flownotez）", style: .default) { [weak self] _ in
            guard let self else { return }
            self.showLoading(true)
            NoteLibrary.shared.exportArchive(editor.note.url) { [weak self] result in
                self?.showLoading(false)
                switch result {
                case .success(let file): self?.share(file, from: nil)
                case .failure(let error): self?.showError(error)
                }
            }
        })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: 380, y: 60, width: 1, height: 1)
        present(sheet, animated: true)
    }

    /// "Same size" is the default: every page the same width (A4, the widest page or the first page).
    /// `presenter`: where the questions and the share sheet show (the page list, when it started there).
    private func chooseWidth(_ editor: InkNoteViewController, pages: [Int]?, from presenter: UIViewController? = nil) {
        let alert = UIAlertController(title: "ページの大きさ", message: "標準は「同じサイズ（A4幅）」です。", preferredStyle: .alert)
        let choices: [(String, NoteExport.Width)] = [("同じサイズ（A4幅）", .a4), ("同じサイズ（いちばん広いページ）", .widest),
                                                     ("同じサイズ（最初のページ）", .first), ("元のページサイズのまま", .original)]
        for (title, width) in choices {
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                editor.flushEdits()
                self.showLoading(true)
                let title = editor.note.title
                NoteExport.pdf(editor.note, pages: pages, width: width) { data in
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
                    let file = folder.appendingPathComponent("\(title).pdf")
                    DispatchQueue.global(qos: .userInitiated).async {
                        let written = Result {
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            try data.write(to: file)
                        }
                        DispatchQueue.main.async { [weak self] in
                            self?.showLoading(false)
                            switch written {
                            case .success: self?.share(file, from: nil, presenter: presenter)
                            case .failure(let error): self?.showError(error)
                            }
                        }
                    }
                }
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        (presenter ?? self).present(alert, animated: true)
    }

    /// The share sheet (save to Files, AirDrop, other apps).
    func share(_ file: URL, from source: UIView?, presenter: UIViewController? = nil) {
        let host = presenter.flatMap { $0.viewIfLoaded?.window == nil ? nil : $0 } ?? self
        let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = source ?? host.view
        if source == nil {
            activity.popoverPresentationController?.sourceRect = CGRect(x: host.view.bounds.midX, y: 80, width: 1, height: 1)
        }
        host.present(activity, animated: true)
    }

    // MARK: - PDF picker for "PDFを挿入"

    private var pendingInsert: (editor: InkNoteViewController, index: Int)?

    private func pickPDF(into editor: InkNoteViewController, at index: Int) {
        pendingInsert = (editor, index)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func select(_ index: Int?) {
        // A stroke being written ends first (it is never lost by switching tabs).
        if let editor, editor.isWriting {
            let target = index.map { tabNotes[$0] }
            editor.whenPenUp { [weak self] in
                guard let self else { return }
                self.select(target.flatMap { note in self.tabNotes.firstIndex { $0 === note } })
            }
            return
        }
        if let editor, let old = selected, old < tabs.count {
            tabs[old].state = editor.currentViewState()
            // Leaving a note: its changes are saved right away.
            editor.flushEdits()
            editor.note.save()
            // Its picture (and PDF tiles) kept for when the tab is shown again.
            keepPicture(editor.leave(), noteID: tabs[old].noteID, state: tabs[old].state)
        }
        selected = index
        if let index {
            let note = tabNotes[index]
            let editor = InkNoteViewController(note: note, state: tabs[index].state)
            editor.onViewStateChange = { [weak self, weak editor] state in
                guard let self, let editor, let i = self.selected, self.editor === editor else { return }
                self.tabs[i].state = state
                self.saveSession()
            }
            editor.onShowPageList = { [weak self, weak editor] in
                guard let self, let editor else { return }
                editor.flushEdits()
                let list = PageListViewController(note: editor.note, current: editor.currentPageIndex) { [weak editor] page in
                    editor?.showPage(page)
                }
                list.onExport = { [weak self, weak editor] pages, from in
                    guard let self, let editor else { return }
                    self.chooseWidth(editor, pages: pages, from: from)
                }
                let nav = ClosingNavigationController(rootViewController: list)
                nav.setNavigationBarHidden(true, animated: false)
                nav.modalPresentationStyle = .custom
                nav.transitioningDelegate = PagePanelTransition.shared
                nav.onClose = { [weak editor] in editor?.sideMenuClosed(.pageList) }
                self.present(nav, animated: true)
            }
            editor.onInsertPDF = { [weak self, weak editor] index in
                guard let self, let editor else { return }
                self.pickPDF(into: editor, at: index)
            }
            editor.onExport = { [weak self, weak editor] in
                guard let self, let editor else { return }
                self.export(editor)
            }
            editor.onSearch = { [weak self, weak editor] in
                guard let self, let editor else { return }
                let search = SearchViewController(scope: .note(editor.note))
                search.onSelectHit = { [weak editor] hits, index in editor?.showSearchHits(hits, current: index) }
                let nav = ClosingNavigationController(rootViewController: search)
                nav.onClose = { [weak editor] in editor?.sideMenuClosed(.search) }
                self.present(nav, animated: true)
            }
            note.onDeletedOutside = { [weak self, weak note] in
                guard let self, let note else { return }
                while let index = self.tabNotes.firstIndex(where: { $0 === note }) { self.closeTab(index) }
            }
            self.editor = editor
            show(editor)
            // The tab's last picture from the very first frame, until the canvas draws it sharply.
            let noteID = tabs[index].noteID, state = tabs[index].state
            var shown = false
            pictureNoteForCI = "none kept (\(pictures.count) kept)"
            if let i = pictures.firstIndex(where: { $0.noteID == noteID }) {
                let kept = pictures.remove(at: i)
                if kept.state == state {
                    shown = editor.showPicture(kept.view)
                    pictureNoteForCI = shown ? "shown" : "size \(kept.view.bounds.size) vs \(editor.view.bounds.size)"
                } else {
                    pictureNoteForCI = "state \(String(describing: kept.state)) vs \(String(describing: state))"
                }
            }
            if Self.isDemoLaunch { onTabShownForCI?(editor, shown) }
        } else {
            editor = nil
            show(library)
            (library.viewControllers.first as? LibraryViewController)?.reload()
        }
        // Notes not on screen keep no ink in memory.
        let shown = index.map { tabNotes[$0] }
        for note in tabNotes where note !== shown {
            note.releaseInk(keeping: [])
        }
        refresh()
        saveSession()
    }

    private func closeTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        if selected == index, let editor, editor.isWriting {
            let closing = tabNotes[index]
            editor.whenPenUp { [weak self] in
                guard let self, let i = self.tabNotes.firstIndex(where: { $0 === closing }) else { return }
                self.closeTab(i)
            }
            return
        }
        // The stroke just written is still being tested for a scratch-out: close the tab once
        // that is done (the main thread does not wait for it).
        if selected == index, let editor, editor.hasPendingLifts {
            let closing = tabNotes[index]
            editor.whenLiftsDone { [weak self] in
                guard let self, let i = self.tabNotes.firstIndex(where: { $0 === closing }) else { return }
                self.closeTab(i)
            }
            return
        }
        if let s = selected, let editor, s < tabs.count { tabs[s].state = editor.currentViewState() }
        if selected == index { editor?.syncToNote() }
        let note = tabNotes.remove(at: index)
        tabs.remove(at: index)
        var next: Int? = selected
        if let s = selected {
            if s == index { next = tabs.isEmpty ? nil : min(index, tabs.count - 1) } else if s > index { next = s - 1 }
        }
        if selected == index { editor = nil }
        selected = nil
        NoteLibrary.shared.close(note)
        pictures.removeAll { $0.noteID == note.id }
        TileShelf.shared.remove(note.id)
        select(next)
    }

    private func keepPicture(_ view: UIView, noteID: UUID, state: NoteViewState?) {
        pictures.removeAll { $0.noteID == noteID }
        pictures.append((noteID, state, view))
        if pictures.count > Self.maxPictures { pictures.removeFirst(pictures.count - Self.maxPictures) }
        if memoryObserver == nil {
            memoryObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                self?.pictures.removeAll()
            }
        }
    }

    /// CI: why the last picture was or was not shown.
    var pictureNoteForCI = ""
    /// CI: a tab was shown (and whether its last picture was shown first).
    var onTabShownForCI: ((InkNoteViewController, Bool) -> Void)?

    /// The tab bar: "ライブラリ", then one button per tab with a close button.
    private func refresh() {
        if usesTabStrip {
            if let demo = Self.demoTabs(tabNotes.map(\.title)) {
                tabStrip.setTabs(demo.titles, selected: demo.open)
                tabStrip.scrollTabs(to: demo.offset)
                return
            }
            tabStrip.setTabs(tabNotes.map(\.title), selected: selected)
            return
        }
        guard tabPanel != nil else { return }
        tabBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func button(_ title: String, selected: Bool, action: @escaping () -> Void) -> UIButton {
            var config = selected ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
            config.title = title
            config.titleLineBreakMode = .byTruncatingTail
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
            let b = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
            b.widthAnchor.constraint(lessThanOrEqualToConstant: 160).isActive = true
            return b
        }
        let home = button("ライブラリ", selected: selected == nil) { [weak self] in self?.select(nil) }
        home.accessibilityIdentifier = "tab-library"
        tabBar.addArrangedSubview(home)
        for (i, note) in tabNotes.enumerated() {
            let b = button(note.title, selected: selected == i) { [weak self] in self?.select(i) }
            b.accessibilityIdentifier = "tab-\(i)"
            tabBar.addArrangedSubview(b)
            let close = UIButton(type: .close, primaryAction: UIAction { [weak self] _ in self?.closeTab(i) })
            close.accessibilityLabel = "タブを閉じる"
            tabBar.addArrangedSubview(close)
        }
        view.bringSubviewToFront(tabPanel)
    }

    private func show(_ child: UIViewController) {
        guard child !== current else { return }
        if let current {
            current.willMove(toParent: nil)
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        addChild(child)
        child.view.frame = content.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.addSubview(child.view)
        if let tabPanel { view.bringSubviewToFront(tabPanel) }
        child.didMove(toParent: self)
        current = child
    }

    private func showError(_ error: Error) {
        let alert = UIAlertController(title: "開けませんでした", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: - For CI runs

    func closeSelectedTab() {
        if let selected { closeTab(selected) }
    }

    /// Selects the tab after the selected one (wrapping around).
    func selectOtherTab() {
        guard !tabs.isEmpty else { return }
        select(((selected ?? -1) + 1) % tabs.count)
    }

    /// The editor on screen (CI runs).
    var ciEditor: InkNoteViewController? { editor }

    /// Runs `body` after the editor on screen has drawn its first frame.
    func whenFirstFrameDrawn(_ body: @escaping () -> Void) {
        guard let editor else { return body() }
        editor.onFirstFrame = body
    }

    // MARK: - Remembering tabs

    func saveSession() {
        guard !isDemo, !restoringSession else { return }
        if let editor, let i = selected, i < tabs.count { tabs[i].state = editor.currentViewState() }
        if let data = try? JSONEncoder().encode(Session(tabs: tabs, selected: selected)) {
            sessions.save(data, window: sessionID)
        }
    }

    /// The tabs of the last run come back: the library is listed and the notes are read in the
    /// background (the library shows meanwhile).
    private func restoreSession() {
        guard let data = sessions.load(window: sessionID, firstWindow: firstWindow),
              let session = try? JSONDecoder().decode(Session.self, from: data), !session.tabs.isEmpty else {
            restoringSession = false
            // Nothing remembered: as it is (a note opened meanwhile stays open), now remembered.
            if selected == nil { select(nil) } else { saveSession() }
            return
        }
        restoringSession = true
        select(nil)
        showLoading(true)
        NoteLibrary.shared.refreshList { [weak self] _ in
            guard let self else { return }
            var opened = [NoteDocument?](repeating: nil, count: session.tabs.count)
            var remaining = session.tabs.count
            func finished() {
                remaining -= 1
                guard remaining == 0 else { return }
                self.showLoading(false)
                self.restoringSession = false
                // Tabs opened by hand meanwhile stay, after the remembered ones.
                let restored = zip(session.tabs, opened).compactMap { tab, note in note.map { (tab, $0) } }
                self.tabs = restored.map(\.0) + self.tabs
                self.tabNotes = restored.map(\.1) + self.tabNotes
                let wasShowingLibrary = self.selected == nil
                if wasShowingLibrary, let index = session.selected, index < restored.count {
                    self.select(index)
                } else {
                    if let s = self.selected { self.selected = s + restored.count }
                    self.refresh()
                    self.saveSession()
                }
            }
            for (i, tab) in session.tabs.enumerated() {
                guard let url = NoteLibrary.shared.url(of: tab.noteID) else {
                    finished()
                    continue
                }
                NoteLibrary.shared.open(url) { result in
                    opened[i] = try? result.get()
                    finished()
                }
            }
        }
    }

    // MARK: - CI

    /// `-FlowNoteDemoTabs left|right|first|search` (CI screenshots, look only): many tabs, the
    /// open one held at the left or the right while they scroll, or the first one open. The
    /// tabs other than the real note cannot be used.
    static func demoTabs(_ real: [String]) -> (titles: [String], open: Int, offset: CGFloat)? {
        guard let mode = UserDefaults.standard.string(forKey: "FlowNoteDemoTabs"), let note = real.first else { return nil }
        let names = ["電気鉄道_第7回", "4.鉄道電力1", "あいうえお", "フーリエ変換", "フーリエ級数展開", "一般機械工学6",
                     "制御工学", "電磁気学 演習", "回路理論2", "線形代数", "確率統計", "材料力学", "熱力学", "英語"]
        let W = ChromeStyle.tabWidth
        func with(_ open: Int) -> [String] {
            var titles = names
            titles[open] = note
            return titles
        }
        switch mode {
        case "left": return (with(2), 2, 2 * W + 300)   // scrolled past it: held at the left
        case "right": return (with(11), 11, 100)        // far right of the view: held at the right
        case "narrow": return (with(5), 5, 0)           // a narrow strip: narrower tabs, held at the right
        default: return (with(0), 0, 0)                // the first one open
        }
    }

    /// CI (`-FlowNoteDemoTabs pages-slides|pages-portrait`): a note of slides only (4:3 and
    /// 16:9) or of portrait pages only (A4 and B5), for the page list's pictures; nil otherwise
    /// (the bundled PDF mixes both).
    static func demoPagesPDF(_ mode: String?) -> Data? {
        let sizes: [CGSize]
        switch mode {
        case "pages-slides": sizes = [CGSize(width: 1024, height: 768), CGSize(width: 960, height: 540)]
        case "pages-portrait": sizes = [CGSize(width: 595, height: 842), CGSize(width: 516, height: 729)]
        default: return nil
        }
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: sizes[0])).pdfData { context in
            for i in 0..<7 {
                let size = sizes[i % sizes.count]
                context.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                UIColor(red: 0.12, green: 0.23, blue: 0.45, alpha: 1).setFill()
                UIRectFill(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.12))
                "Page \(i + 1) – \(Int(size.width)) × \(Int(size.height))".draw(
                    at: CGPoint(x: size.width * 0.05, y: size.height * 0.03),
                    withAttributes: [.font: UIFont.boldSystemFont(ofSize: size.height * 0.05), .foregroundColor: UIColor.white])
            }
        }
    }

    /// A fresh "CIデモ" note made from the bundled test PDF, shown in a single tab.
    private func openDemoNote() {
        let library = NoteLibrary.shared
        for entry in library.list() where entry.title == "CIデモ" { try? library.delete(entry.url) }
        let pdf = Self.demoPagesPDF(UserDefaults.standard.string(forKey: "FlowNoteDemoTabs")) ?? NoteLibrary.bundledPDF
        guard let pdf, let url = try? library.create(title: "CIデモ", pdf: pdf) else {
            select(nil)
            return
        }
        // iPhone: the note is then only viewed (as on a real iPhone).
        if CloudStorage.viewingOnly {
            var policy = StoragePolicy()
            policy.readOnly = true
            library.use(root: library.root, trash: library.trash, policy: policy)
        }
        if UserDefaults.standard.string(forKey: "FlowNoteDemoTabs") == "tab-switch" {
            runTabSwitchDemo(pdfNote: url)
            return
        }
        openNote(at: url)
    }
}

/// A screen that calls `onClose` the moment it starts to close, however it is closed (its close
/// button, a tap outside, a swipe down, or a choice that closes it), without waiting for the
/// closing animation. A swipe down counts once the finger lets go and it does close.
final class ClosingNavigationController: UINavigationController {
    var onClose: (() -> Void)?

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        closing(self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        closed(self)
    }

    fileprivate var callback: (() -> Void)? {
        get { onClose }
        set { onClose = newValue }
    }
}

/// A menu (action sheet) that calls `onClose` the moment it starts to close (cancelled, a tap
/// outside, or an item chosen).
final class ClosingAlertController: UIAlertController {
    var onClose: (() -> Void)?

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        closing(self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        closed(self)
    }

    fileprivate var callback: (() -> Void)? {
        get { onClose }
        set { onClose = newValue }
    }
}

private protocol Closing: UIViewController {
    var callback: (() -> Void)? { get set }
}
extension ClosingNavigationController: Closing {}
extension ClosingAlertController: Closing {}

/// Being dismissed: the callback now, or (a swipe) once the finger lets go and it does close.
private func closing(_ controller: some Closing) {
    guard controller.isBeingDismissed else { return }
    if let coordinator = controller.transitionCoordinator, coordinator.isInteractive {
        coordinator.notifyWhenInteractionChanges { [weak controller] context in
            guard let controller, !context.isCancelled else { return }
            controller.callback?()
            controller.callback = nil
        }
    } else {
        controller.callback?()
        controller.callback = nil
    }
}

/// Gone without a dismissal seen before (as before: then, at the latest).
private func closed(_ controller: some Closing) {
    guard controller.isBeingDismissed || controller.presentingViewController == nil else { return }
    controller.callback?()
    controller.callback = nil
}

extension RootViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let pending = pendingInsert, let url = urls.first else { return }
        pendingInsert = nil
        readInBackground(url) { [weak self] data in self?.insertPDF(data, into: pending.editor, at: pending.index) }
    }

    /// Reads a picked file (a copy in the app's inbox) off the main thread.
    private func readInBackground(_ url: URL, then use: @escaping (Data) -> Void) {
        showLoading(true)
        DispatchQueue.global(qos: .userInitiated).async {
            let data = Result { try Data(contentsOf: url) }
            DispatchQueue.main.async { [weak self] in
                self?.showLoading(false)
                switch data {
                case .success(let data): use(data)
                case .failure(let error): self?.showError(error)
                }
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        pendingInsert = nil
    }
}

extension RootViewController: LibraryViewControllerDelegate {
    func library(_ library: LibraryViewController, importPDFAsNewNote url: URL) {
        readInBackground(url) { [weak self] data in
            self?.createNote(fromPDF: data, name: url.deletingPathExtension().lastPathComponent)
        }
    }

    func libraryOpensSearch(_ library: LibraryViewController) {
        let search = SearchViewController(scope: .library)
        search.onSelectNote = { [weak self] url, hits, index in
            self?.openNote(at: url) {
                if let index, let editor = self?.ciEditor { editor.showSearchHits(hits, current: index) }
            }
        }
        present(UINavigationController(rootViewController: search), animated: true)
    }

    func library(_ library: LibraryViewController, share url: URL, from view: UIView?) {
        share(url, from: view)
    }

    func library(_ library: LibraryViewController, open url: URL, newTab: Bool) {
        openNote(at: url, newTab: newTab)
    }

    func library(_ library: LibraryViewController, openInNewWindow url: URL) {
        guard let id = NoteLibrary.shared.id(of: url) else { return }
        let activity = NSUserActivity(activityType: Self.openNoteActivity)
        activity.userInfo = ["noteID": id.uuidString]
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil)
    }

    func library(_ library: LibraryViewController, willDelete url: URL) {
        guard let id = NoteLibrary.shared.id(of: url) else { return }
        // Close every tab of the note in this window first.
        while let index = tabNotes.firstIndex(where: { $0.id == id }) { closeTab(index) }
        select(nil)
    }

    func library(_ library: LibraryViewController, didRename url: URL) {
        refresh()
    }
}
