import UIKit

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

    init(sessionID: String) {
        sessionKey = "FlowNote.session.\(sessionID)"
        let defaults = UserDefaults.standard
        let demoKeys = ["FlowNoteDemoInk", "FlowNoteDemoLasso", "FlowNoteDemoScribble", "FlowNoteDemoScribbleSetup",
                        "FlowNoteDemoShapes", "FlowNoteFingerDraws", "FlowNoteOpenDemo"]
        isDemo = demoKeys.contains { defaults.bool(forKey: $0) } || defaults.double(forKey: "FlowNoteZoom") > 0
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
            openDemoNote()
        } else {
            restoreSession()
        }
        refresh()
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
        let library = NoteLibrary.shared.root.standardizedFileURL.path
        if url.standardizedFileURL.deletingLastPathComponent().path == library {
            openNote(at: url)
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            openNote(at: try NoteLibrary.shared.importNote(from: url))
        } catch {
            showError(error)
        }
    }

    private func select(_ index: Int?) {
        if let editor, let old = selected, old < tabs.count {
            tabs[old].state = editor.currentViewState()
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

extension RootViewController: LibraryViewControllerDelegate {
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
