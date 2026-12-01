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

    private let sessionKey: String
    private var tabs: [Tab] = []
    private var tabNotes: [NoteDocument] = []
    /// nil: the library is shown.
    private var selected: Int?
    private var editor: InkNoteViewController?
    private lazy var library: UINavigationController = {
        let list = LibraryViewController()
        list.delegate = self
        return UINavigationController(rootViewController: list)
    }()
    private var current: UIViewController?
    private let tabBar = UIStackView()
    private var tabPanel: UIView!
    private let isDemo: Bool
    private var libraryObserver: NSObjectProtocol?

    init(sessionID: String) {
        sessionKey = "FlowNote.session.\(sessionID)"
        let defaults = UserDefaults.standard
        let demoKeys = ["FlowNoteDemoInk", "FlowNoteDemoLasso", "FlowNoteDemoScribble", "FlowNoteDemoScribbleSetup",
                        "FlowNoteDemoShapes", "FlowNoteFingerDraws", "FlowNoteOpenDemo"]
        isDemo = demoKeys.contains { defaults.bool(forKey: $0) } || defaults.double(forKey: "FlowNoteZoom") > 0
            || defaults.string(forKey: "FlowNoteOpenTiming") != nil || defaults.bool(forKey: "FlowNoteExportCheck")
            || defaults.bool(forKey: "FlowNoteAddPageTiming") || defaults.bool(forKey: "FlowNoteSearchTiming")
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5

        if UserDefaults.standard.string(forKey: "FlowNoteMode") == "PencilKit" {
            show(PencilKitNoteViewController())
            return
        }

        tabBar.axis = .horizontal
        tabBar.spacing = 4
        tabPanel = makePanel([tabBar], axis: .horizontal)
        view.addSubview(tabPanel)
        NSLayoutConstraint.activate([
            tabPanel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            tabPanel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            tabPanel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.5),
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
            } else if defaults.bool(forKey: "FlowNoteSearchTiming") {
                select(nil)
                runSearchTiming()
            } else {
                openDemoNote()
            }
        } else {
            restoreSession()
        }
        refresh()
        libraryObserver = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            let start = CACurrentMediaTime()
            self?.refresh()
            FrameLog.shared.mark(String(format: "タブを作り直した（ライブラリの変化） %.1fms", (CACurrentMediaTime() - start) * 1000))
        }
    }

    // MARK: - Tabs

    /// Opens a note in a new tab (or selects the tab already showing it, unless `newTab`).
    func openNote(at url: URL, newTab: Bool = false) {
        do {
            let note = try NoteLibrary.shared.open(url)
            if !newTab, let index = tabNotes.firstIndex(where: { $0 === note }) {
                NoteLibrary.shared.close(note)
                select(index)
                return
            }
            tabs.append(Tab(noteID: note.id, state: nil))
            tabNotes.append(note)
            select(tabs.count - 1)
        } catch {
            showError(error)
        }
    }

    func openNote(id: UUID) {
        guard let url = NoteLibrary.shared.url(of: id) else { return }
        openNote(at: url, newTab: true)
    }

    /// A note package tapped in the Files app: opened in place when it is in the library,
    /// otherwise copied into the library first.
    func openFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            switch url.pathExtension.lowercased() {
            case NoteFormat.archiveExtension:
                openNote(at: try NoteLibrary.shared.importArchive(Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent))
            case "pdf":
                receivePDF(try Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
            default:
                let library = NoteLibrary.shared.root.standardizedFileURL.path
                if url.standardizedFileURL.deletingLastPathComponent().path == library {
                    openNote(at: url)
                } else {
                    openNote(at: try NoteLibrary.shared.importNote(from: url))
                }
            }
        } catch {
            showError(error)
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
        do {
            openNote(at: try NoteLibrary.shared.create(title: name, pdf: data), newTab: true)
        } catch {
            showError(error)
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
                do {
                    try editor.note.insertPDF(data, pages: pages, at: index)
                    editor.showPage(index)
                } catch {
                    self?.showError(error)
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
        let sheet = UIAlertController(title: "書き出し", message: nil, preferredStyle: .actionSheet)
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
            do {
                self.share(try NoteLibrary.shared.exportArchive(editor.note.url), from: nil)
            } catch {
                self.showError(error)
            }
        })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: 380, y: 60, width: 1, height: 1)
        present(sheet, animated: true)
    }

    /// "Same size" is the default: every page the same width (A4, the widest page or the first page).
    private func chooseWidth(_ editor: InkNoteViewController, pages: [Int]?) {
        let alert = UIAlertController(title: "ページの大きさ", message: "標準は「同じサイズ（A4幅）」です。", preferredStyle: .alert)
        let choices: [(String, NoteExport.Width)] = [("同じサイズ（A4幅）", .a4), ("同じサイズ（いちばん広いページ）", .widest),
                                                     ("同じサイズ（最初のページ）", .first), ("元のページサイズのまま", .original)]
        for (title, width) in choices {
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                let data = NoteExport.pdf(editor.note, pages: pages, width: width)
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
                let file = folder.appendingPathComponent("\(editor.note.title).pdf")
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: file)
                    self.share(file, from: nil)
                } catch {
                    self.showError(error)
                }
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }

    /// The share sheet (save to Files, AirDrop, other apps).
    func share(_ file: URL, from source: UIView?) {
        let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = source ?? view
        if source == nil {
            activity.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: 80, width: 1, height: 1)
        }
        present(activity, animated: true)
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
        if let editor, let old = selected, old < tabs.count {
            tabs[old].state = editor.currentViewState()
            // Leaving a note: its changes are saved right away.
            editor.flushEdits()
            editor.note.save()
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
                let list = PageListViewController(note: editor.note) { [weak editor] page in editor?.showPage(page) }
                self.present(UINavigationController(rootViewController: list), animated: true)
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
                self.present(UINavigationController(rootViewController: search), animated: true)
            }
            note.onDeletedOutside = { [weak self, weak note] in
                guard let self, let note else { return }
                while let index = self.tabNotes.firstIndex(where: { $0 === note }) { self.closeTab(index) }
            }
            self.editor = editor
            show(editor)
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
        select(next)
    }

    /// The tab bar: "ライブラリ", then one button per tab with a close button.
    private func refresh() {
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
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if let tabPanel {
            view.insertSubview(child.view, belowSubview: tabPanel)
        } else {
            view.addSubview(child.view)
        }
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
        guard !isDemo else { return }
        if let editor, let i = selected, i < tabs.count { tabs[i].state = editor.currentViewState() }
        if let data = try? JSONEncoder().encode(Session(tabs: tabs, selected: selected)) {
            UserDefaults.standard.set(data, forKey: sessionKey)
        }
    }

    private func restoreSession() {
        guard let data = UserDefaults.standard.data(forKey: sessionKey),
              let session = try? JSONDecoder().decode(Session.self, from: data) else {
            select(nil)
            return
        }
        for tab in session.tabs {
            guard let url = NoteLibrary.shared.url(of: tab.noteID), let note = try? NoteLibrary.shared.open(url) else { continue }
            tabs.append(tab)
            tabNotes.append(note)
        }
        let index = session.selected.flatMap { $0 < tabs.count ? $0 : nil }
        select(index)
    }

    // MARK: - CI

    /// A fresh "CIデモ" note made from the bundled test PDF, shown in a single tab.
    private func openDemoNote() {
        let library = NoteLibrary.shared
        for entry in library.list() where entry.title == "CIデモ" { try? library.delete(entry.url) }
        guard let pdf = NoteLibrary.bundledPDF, let url = try? library.create(title: "CIデモ", pdf: pdf) else {
            select(nil)
            return
        }
        openNote(at: url)
    }
}

extension RootViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let pending = pendingInsert, let url = urls.first, let data = try? Data(contentsOf: url) else { return }
        pendingInsert = nil
        insertPDF(data, into: pending.editor, at: pending.index)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        pendingInsert = nil
    }
}

extension RootViewController: LibraryViewControllerDelegate {
    func library(_ library: LibraryViewController, importPDFAsNewNote url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        createNote(fromPDF: data, name: url.deletingPathExtension().lastPathComponent)
    }

    func libraryOpensSearch(_ library: LibraryViewController) {
        let search = SearchViewController(scope: .library)
        search.onSelectNote = { [weak self] url, hits, index in
            guard let self else { return }
            self.openNote(at: url)
            if let index, let editor = self.ciEditor { editor.showSearchHits(hits, current: index) }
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
        guard let id = try? NoteFileStore.readTOC(at: url).id else { return }
        let activity = NSUserActivity(activityType: Self.openNoteActivity)
        activity.userInfo = ["noteID": id.uuidString]
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil)
    }

    func library(_ library: LibraryViewController, willDelete url: URL) {
        guard let id = try? NoteFileStore.readTOC(at: url).id else { return }
        // Close every tab of the note in this window first.
        while let index = tabNotes.firstIndex(where: { $0.id == id }) { closeTab(index) }
        select(nil)
    }

    func library(_ library: LibraryViewController, didRename url: URL) {
        refresh()
    }
}
