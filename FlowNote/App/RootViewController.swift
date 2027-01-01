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
        /// Where the note was (its place in the library) and its name: the tab is opened from
        /// there and named without looking for it in the library. (Tabs remembered by builds
        /// before 107 have neither: found by the id, as they were.)
        var place: String? = nil
        var title: String? = nil
        /// When it was last looked at in this window (「ノートに戻る」).
        var seen: Date? = nil
        /// This tab, wherever it is moved (not remembered).
        var key = UUID()

        private enum CodingKeys: String, CodingKey { case noteID, state, place, title, seen }
    }
    private struct Session: Codable {
        var tabs: [Tab]
        var selected: Int?
    }

    let sessionID: String
    /// The first window of this app run: if iPadOS forgot its window (the app was closed from
    /// the app switcher), it gets the tabs any window remembered last.
    let firstWindow: Bool
    private static var windowsMade = 0
    private let sessions = TabSessionStore(defaults: .standard)
    private var tabs: [Tab] = [] {
        didSet { madeLibrary?.hasTabs = !tabs.isEmpty }
    }
    /// The tabs' notes (nil: a tab of the last run not looked at yet; its note is opened when it is).
    private var tabNotes: [NoteDocument?] = []
    /// The tab whose note is being opened with nothing else to show (the start, the tab next to
    /// a closed one): an empty screen under the tabs.
    private var waiting: UUID?
    /// Tabs whose notes are being opened.
    private var openingTabs = Set<UUID>()
    /// Tabs whose notes were not in the library, and since when.
    private var missingTabs: [UUID: CFTimeInterval] = [:]
    private lazy var waitingScreen: UIViewController = {
        let screen = UIViewController()
        screen.view.backgroundColor = .systemGray5
        return screen
    }()
    /// nil: the library is shown.
    private var selected: Int?
    private var editor: InkNoteViewController?
    /// When the note on screen was last looked at (shown, scrolled or zoomed).
    private var seenAt = Date()
    /// The last picture of tabs left (their canvas as it was), shown first when they come back
    /// (see `InkNoteViewController.showPicture`): the most recently left `maxPictures` tabs, each
    /// one screen-sized image (about 23 MB on a 13-inch iPad); all dropped when memory is short.
    private var pictures: [(noteID: UUID, state: NoteViewState?, view: UIView)] = []
    static let maxPictures = 3
    private var memoryObserver: NSObjectProtocol?
    private lazy var library: LibraryViewController = {
        let home = LibraryViewController()
        home.delegate = self
        home.hasTabs = !self.tabs.isEmpty
        self.madeLibrary = home
        return home
    }()
    /// (`library` once it is made: it is not made only to be told of the tabs.)
    private weak var madeLibrary: LibraryViewController?
    private var current: UIViewController?
    /// The note screen fading out over the home screen (`ContentFade`).
    var fade: ContentFade?
    /// Counts the changes of tab: a fade to the home screen waiting a frame (for the colour
    /// strip to go) is dropped when another change came meanwhile.
    private var tabChanges = 0
    private let tabBar = UIStackView()
    private var tabPanel: UIView!
    /// iPad: the dark blue band under the status bar and the tab strip (as Goodnotes); the
    /// library or the open note is shown under them, in `content`. The iPhone keeps its small
    /// floating tab panel.
    private let statusBand = UIView()
    private let tabStrip = TabStripView()
    private let content = UIView()
    private var usesTabStrip: Bool { traitCollection.userInterfaceIdiom != .phone }

    /// The home screen is shown without the band and the tabs (as Goodnotes): the content then
    /// starts at the window's top; a note is shown under them.
    private var contentUnderStrip: NSLayoutConstraint?
    private var contentAtTop: NSLayoutConstraint?
    var showsHome: Bool { selected == nil && waiting == nil }
    /// The home screen (CI runs in other files).
    var homeScreen: LibraryViewController { library }
    /// The note shown (CI).
    var shownEditor: InkNoteViewController? { editor }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        if quickMemo != nil { return statusBarStaysDark ? .default : .lightContent }
        return usesTabStrip && !statusBarStaysDark && (!showsHome || statusBarStaysLight) ? .lightContent : .default
    }
    /// Opening a note from the home screen with a fade: the status bar stays dark (over the
    /// home screen, fading) until the note screen is half there.
    private var statusBarStaysDark = false {
        didSet { if statusBarStaysDark != oldValue { setNeedsStatusBarAppearanceUpdate() } }
    }
    /// 「ノートを開くときにフェードする」 (home settings; on unless turned off).
    static let fadesOnOpenKey = "FlowNoteFadesOnOpen"
    static var fadesOnOpen: Bool {
        get { UserDefaults.standard.object(forKey: fadesOnOpenKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: fadesOnOpenKey) }
    }
    /// When a note was asked for from the home screen (its fade counted from then).
    private var openPressedAt: CFTimeInterval?
    /// Going home: the status bar stays light (over the note's dark band, fading) until the note
    /// screen is half gone.
    private var statusBarStaysLight = false {
        didSet { if statusBarStaysLight != oldValue { setNeedsStatusBarAppearanceUpdate() } }
    }
    let isDemo: Bool
    /// The remembered tabs are being read back (or not yet): nothing is remembered meanwhile,
    /// so the library shown first never replaces them.
    private(set) var restoringSession = false
    private var libraryObserver: NSObjectProtocol?
    private var checkObserver: NSObjectProtocol?

    /// クイックメモ, over everything on the window while it is open (`RootQuickMemo.swift`).
    var quickMemo: QuickMemoViewController?
    /// It was asked for and is getting ready; what was on the window stays until it is.
    var quickMemoOpening: QuickMemoOpening?
    /// Opened again at launch: what was under it, until the tabs are back.
    var restoredOrigin: QuickMemo.Origin?
    let quickMemoBand = QuickMemoBand()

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
                        "FlowNoteDemoShapes", "FlowNoteFingerDraws", "FlowNoteOpenDemo", "FlowNoteTextSelectProbe"]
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
            _ = NotificationCenter.default.addObserver(forName: Theme.changed, object: nil, queue: .main) { [weak self] _ in
                self?.statusBand.backgroundColor = ChromeStyle.band
            }
            tabStrip.onHome = { [weak self] in self?.showHome() }
            tabStrip.onSelect = { [weak self] id in
                if let self, let i = self.tabIndex(id) { self.select(i) }
            }
            tabStrip.onClose = { [weak self] id in
                if let self, let i = self.tabIndex(id) { self.closeTab(i, byHand: true) }
            }
            tabStrip.onMenu = { [weak self] id, chevron in
                if let self, let i = self.tabIndex(id) { self.showTabMenu(i, from: chevron) }
            }
            tabStrip.onMove = { [weak self] from, to in self?.moveTab(from, to: to) }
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
            ])
            contentUnderStrip = content.topAnchor.constraint(equalTo: tabStrip.bottomAnchor)
            contentAtTop = content.topAnchor.constraint(equalTo: view.topAnchor)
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
            NoteLibrary.shared.awaitsPlace = CloudStorage.shared.location == nil
            showRemembered()
            showRememberedQuickMemo()
            CloudStorage.shared.prepare { [weak self] _ in
                guard let self else { return }
                self.restoreSession()
                // A question that was being looked into when the app was ended goes on (once).
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    if let self { AIRunner.shared.resume(window: self.sessionID) }
                }
                CloudStorage.showKeepDownloadedGuideOnce(from: self)
            }
        }
        refresh()
        aiBands.start(in: self)
        // CI screenshots: `-FlowNoteShare <kind>` (see `runShareDemo`).
        if let kind = UserDefaults.standard.string(forKey: "FlowNoteShare") {
            DispatchQueue.main.asyncAfter(deadline: .now() + (isDemo ? 6 : 3)) { [weak self] in self?.runShareDemo(kind) }
        }
        // CI: the home search and the move screen (`-FlowNoteHomeSearchShot <kind>`, see
        // `runHomeSearchShot`), and their speed (`-FlowNoteHomeSearchTiming YES`).
        if let kind = UserDefaults.standard.string(forKey: "FlowNoteHomeSearchShot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.runHomeSearchShot(kind) }
        }
        if UserDefaults.standard.bool(forKey: "FlowNoteHomeSearchTiming") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.runHomeSearchTiming() }
        }
        // CI: a library of 1570 notes (`runLargeTiming`), from the start on.
        if let mode = UserDefaults.standard.string(forKey: "FlowNoteLargeTiming") { runLargeTiming(mode) }
        // CI: frame drops of the share screens (`-FlowNoteShareTiming small|large`, see `runShareTiming`).
        // CI: frame drops of the fade between the home screen and a note (`runFadeTiming`).
        if UserDefaults.standard.bool(forKey: "FlowNoteFadeTiming") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.runFadeTiming() }
        }
        // CI: a tab sent to another window with other windows there (`runWindowScenario`).
        if let scenario = UserDefaults.standard.string(forKey: "FlowNoteCIWindowScenario") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.runWindowScenario(scenario) }
        }
        // CI: a note → the home screen, for a screen recording (`runFadeRecord`).
        if UserDefaults.standard.bool(forKey: "FlowNoteFadeRecord") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.runFadeRecord() }
        }
        // CI: the home screen → a note, for a screen recording (`runFadeOpenRecord`).
        if UserDefaults.standard.bool(forKey: "FlowNoteFadeOpenRecord") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.runFadeOpenRecord() }
        }
        if let mode = UserDefaults.standard.string(forKey: "FlowNoteShareTiming") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.runShareTiming(mode) }
        }
        libraryObserver = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            self?.followLibrary()
            self?.leaveDeletedQuickMemo()
        }
        _ = NotificationCenter.default.addObserver(forName: .flowNoteDeletedOutside, object: nil, queue: .main) { [weak self] _ in
            self?.leaveDeletedQuickMemo()
        }
        checkObserver = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChecked, object: nil, queue: .main) { [weak self] _ in
            self?.followLibrary()
            NotePlaces.shared.tidy(NoteLibrary.shared)
        }
    }

    // MARK: - Tabs

    /// Opens a note in a new tab (or selects the tab already showing it, unless `newTab`). The
    /// note is read in the background; `opened` runs once its tab is shown. The note is there
    /// at once (no fade), from the home screen too. A new tab starts where the note was last
    /// looked at (`NotePlaces`); `resumes` false: at the top (the page to show is known).
    func openNote(at url: URL, newTab: Bool = false, fades: Bool = true, resumes: Bool = true, opened: (() -> Void)? = nil) {
        cancelQuickMemoOpening()
        // (Something else is shown: the quick memo is closed first.)
        if quickMemo != nil {
            return closeQuickMemo(then: { [weak self] in
                self?.openNote(at: url, newTab: newTab, fades: fades, resumes: resumes, opened: opened)
            })
        }
        if selected == nil, fades { openPressedAt = CACurrentMediaTime() }
        showLoading(true)
        NoteLibrary.shared.open(url) { [weak self] result in
            guard let self else { return }
            self.showLoading(false)
            switch result {
            case .success(let note):
                if !newTab, let index = self.tabs.firstIndex(where: { $0.noteID == note.id }) {
                    if self.tabNotes[index] == nil { self.tabNotes[index] = note } else { NoteLibrary.shared.close(note) }
                    self.select(index)
                } else {
                    self.tabs.append(Tab(noteID: note.id, state: resumes ? self.lastPlace(of: note.id) : nil))
                    self.tabNotes.append(note)
                    self.select(self.tabs.count - 1)
                }
                opened?()
            case .failure(let error):
                // Moved or renamed since the library was looked at (the app was closed, say).
                let library = NoteLibrary.shared, key = NoteLibrary.key(url)
                guard let id = library.entry(at: url)?.id else { return self.showError(error) }
                library.notesChanged([url])
                self.showLoading(true)
                library.refreshList { [weak self] _ in
                    guard let self else { return }
                    self.showLoading(false)
                    guard let now = library.url(of: id) else {
                        return self.showMessage("ノートが見つかりません", "このノートは、アプリを閉じている間に削除されたか、ほかの場所に移されています。")
                    }
                    guard NoteLibrary.key(now) != key else { return self.showError(error) }
                    self.openNote(at: now, newTab: newTab, fades: fades, resumes: resumes, opened: opened)
                }
            }
        }
    }

    /// Opens a note at a page: there from its first frame.
    func openNote(at url: URL, page: Int) {
        openNote(at: url, resumes: false) { [weak self] in
            let editor = self?.editor
            editor?.whenReady { [weak editor] in editor?.showPage(page) }
        }
    }

    // MARK: - AIに聞く

    /// What questions asked in this window are doing (and memos being made).
    private lazy var aiBands = AIBandStack(sessionID: sessionID)

    /// How far from the bottom the bands are: over the home screen's bottom bar when it shows.
    var aiBandInset: CGFloat {
        if quickMemo != nil { return view.safeAreaInsets.bottom + 14 }
        let bar = showsHome && traitCollection.horizontalSizeClass == .compact
        // (「AIに聞く」: over the field to ask in, too.)
        let field: CGFloat = showsHome && library.page == .ai ? 62 : 0
        return field + (bar ? HomeBottomBar.gap + HomeBottomBar.height + 10 : view.safeAreaInsets.bottom + 14)
    }

    /// The room the bands take at the bottom now.
    var aiBandsHeight: CGFloat { aiBands.isHidden ? 0 : aiBands.bounds.height + 8 }

    func placeBands() {
        aiBands.refresh()
        quickMemoBand.place()
    }

    /// A conversation: on the home screen its page, over a note as a sheet (the note stays).
    func showAIChat(_ chat: UUID) {
        if showsHome, quickMemo == nil { return library.showAIChat(chat) }
        let screen = AIChatViewController(chat: chat)
        screen.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak screen] _ in
            screen?.dismiss(animated: true)
        })
        let stack = UINavigationController(rootViewController: screen)
        stack.modalPresentationStyle = .pageSheet
        aiPresent(stack)
    }

    func showAIMemos(of note: UUID?, at url: URL) {
        let library = NoteLibrary.shared
        if let id = note ?? library.id(of: url) {
            if let open = library.openDocument(id) { return showAIMemos(open.toc) }
        }
        let place = note.flatMap(library.url) ?? url
        DispatchQueue.global(qos: .userInitiated).async {
            guard let toc = try? NoteFileStore.readTOC(at: place) else { return }
            DispatchQueue.main.async { [weak self] in self?.showAIMemos(toc) }
        }
    }

    private func showAIMemos(_ toc: NoteTOC) {
        guard presentedViewController == nil else { return }
        AIMemoViewController.show(toc, from: self) { [weak self] page in
            if toc.pages.indices.contains(page) { self?.openAIPage(note: toc.id, page: toc.pages[page].id) }
        }
    }

    private func aiPresent(_ screen: UIViewController) {
        guard presentedViewController != nil else { return present(screen, animated: true) }
        dismiss(animated: true) { [weak self] in self?.present(screen, animated: true) }
    }

    /// A page an answer names: in the tab showing its note, else in a new one.
    func openAIPage(note: UUID, page: UUID) {
        let open = { [weak self] () -> Void in
            guard let self else { return }
            guard let url = NoteLibrary.shared.url(of: note) else {
                return self.showMessage("ノートが見つかりません", "削除されたか、まだこの端末に届いていません。")
            }
            self.openNote(at: url, resumes: false) { [weak self] in
                let editor = self?.editor
                editor?.whenReady { [weak editor] in
                    guard let editor, let index = editor.note.toc.pages.firstIndex(where: { $0.id == page }) else { return }
                    editor.showPage(index)
                }
            }
        }
        if presentedViewController != nil { dismiss(animated: true, completion: open) } else { open() }
    }

    // MARK: - Where notes were last looked at

    /// Where a new tab of the note starts (nil: at the top): the last place, of the windows
    /// showing it now too.
    func lastPlace(of note: UUID) -> NoteViewState? {
        guard !isDemo else { return nil }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for case let root as RootViewController in scene.windows.map(\.rootViewController) where root.shownNoteID == note {
                root.rememberPlace(seen: root.seenAt)
            }
        }
        return NotePlaces.shared.place(of: note)
    }

    /// The note of the tab shown (or on its way).
    var currentNoteID: UUID? {
        (selected ?? waitingIndex).flatMap { tabs.indices.contains($0) ? tabs[$0].noteID : nil }
    }

    func finishFade() { fade?.finish() }

    func closeTabs(of id: UUID) {
        for _ in tabs {
            guard let index = tabs.firstIndex(where: { $0.noteID == id }) else { return }
            closeTab(index)
        }
    }

    private var shownNoteID: UUID? {
        guard editor != nil, let selected, tabs.indices.contains(selected) else { return nil }
        return tabs[selected].noteID
    }

    private func rememberPlace(seen: Date) {
        guard !isDemo, let editor, let id = shownNoteID else { return }
        NotePlaces.shared.set(editor.currentViewState(), of: id, seen: seen)
    }

    /// The window goes to the background.
    func keepPlace() {
        keepQuickMemoPlace()
        rememberPlace(seen: seenAt)
        NotePlaces.shared.save()
    }

    /// The note a link goes to, only to read, over the tab (`LinkViewerViewController`): at the
    /// link's page (the first when it has none or the page is gone). Its tab button opens the
    /// note in a tab of this window (the one showing it, if there is one) at the page shown.
    /// Tests: the note the window shows and its page.
    var shownNoteForTesting: (title: String, page: Int)? { editor.map { ($0.note.title, $0.currentPageIndex) } }

    func showLinkedNote(_ link: NoteLink) {
        guard presentedViewController == nil, let url = NoteLibrary.shared.url(of: link.note) else { return }
        NoteLibrary.shared.open(url) { [weak self] result in
            guard case .success(let note) = result else {
                // Moved since the library was looked at: where it is now.
                NoteLibrary.shared.refreshList { [weak self] _ in
                    guard let now = NoteLibrary.shared.url(of: link.note), NoteLibrary.key(now) != NoteLibrary.key(url) else { return }
                    self?.showLinkedNote(link)
                }
                return
            }
            guard let self, self.presentedViewController == nil else { return NoteLibrary.shared.close(note) }
            let page = link.page.flatMap { id in note.toc.pages.firstIndex { $0.id == id } } ?? 0
            let viewer = LinkViewerViewController(note: note, page: page,
                                                  window: self.view.bounds.inset(by: self.view.safeAreaInsets).size)
            viewer.onClosed = { NoteLibrary.shared.close(note) }
            viewer.onOpenInTab = { [weak self, weak viewer] note, shown in
                guard let self else { return }
                let noteURL = note.url
                viewer?.dismiss(animated: true) { self.openNote(at: noteURL, page: shown) }
            }
            self.present(viewer, animated: true)
        }
    }

    /// A note sent to this window (a new one) as a user activity: in a new tab. Says so once its
    /// tab is shown (`noteOpenedInWindow`).
    func openNote(id: UUID) {
        let opened = { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: Self.noteOpenedInWindow, object: nil,
                                            userInfo: ["noteID": id, "window": self.sessionID])
        }
        if let url = NoteLibrary.shared.url(of: id) { return openNote(at: url, newTab: true, opened: opened) }
        NoteLibrary.shared.refreshList { [weak self] _ in
            guard let url = NoteLibrary.shared.url(of: id) else { return }
            self?.openNote(at: url, newTab: true, opened: opened)
        }
    }

    /// A note package tapped in the Files app: opened in place when it is in the library;
    /// anything else goes through 「FlowNoteに読み込む」 (`receive`).
    func openFile(_ url: URL) {
        receive([url])
    }

    /// Files shared to FlowNote (several at once when shared together). A note of the library
    /// itself opens as it is; the others are copied in at once and the sheet
    /// 「FlowNoteに読み込む」 asks where they go.
    func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let root = NoteLibrary.key(NoteLibrary.shared.root)
        if urls.count == 1, urls[0].pathExtension.lowercased() == NoteFormat.fileExtension,
           NoteLibrary.key(urls[0]).hasPrefix(root + "/") {
            return openNote(at: urls[0])
        }
        showLoading(true)
        DispatchQueue.global(qos: .userInitiated).async {
            let received = Result { try SharedFiles.receive(urls) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.showLoading(false)
                switch received {
                case .failure(let error): self.showError(error)
                case .success(let (files, skipped)):
                    if files.files.isEmpty {
                        files.discard()
                        return self.showMessage("読み込めない形式です", skipped.joined(separator: "\n"))
                    }
                    self.showShareSheet(files, skipped: skipped)
                }
            }
        }
    }

    /// Where files shared to this window go first: the folder this window's home screen has
    /// open; Documents when a note is open or the home screen shows 書類 / よく使う項目 itself.
    var shareStart: ShareDestination { .folder(showsHome && quickMemo == nil ? library.openFolder : "") }

    /// CI: the folder `-FlowNoteCIOpenFolders` gave this window, opened once the remembered
    /// tabs are back.
    var ciFolderPending: String?

    func ciOpenPendingFolder() {
        guard let path = ciFolderPending else { return }
        guard !restoringSession else {
            CIWindows.folderState = "waiting"
            return
        }
        ciFolderPending = nil
        ciOpenFolder(path)
    }

    /// CI (`-FlowNoteCIOpenFolders`): the home screen with `path` open, each folder pushed in
    /// turn as tapping it does (made first when missing).
    func ciOpenFolder(_ path: String) {
        // After the remembered tabs are back (one of them may be chosen then).
        guard !restoringSession else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.ciOpenFolder(path) }
            return
        }
        let names = path.split(separator: "/").map(String.init)
        var parent = ""
        for name in names {
            let here = parent.isEmpty ? name : parent + "/" + name
            if (try? NoteLibrary.shared.existingDirectory(here)) == nil { _ = try? NoteLibrary.shared.createFolder(named: name, in: parent) }
            parent = here
        }
        select(nil)
        library.select(.documents)
        guard let stack = library.stack(of: .documents) else { return }
        stack.popToRootViewController(animated: false)
        var opened = ""
        for name in names {
            opened = opened.isEmpty ? name : opened + "/" + name
            stack.pushViewController(DocumentListViewController(page: .documents, library: library, folder: opened), animated: false)
        }
        CIWindows.folderState = "opened \(library.openFolder)"
    }

    /// The sheet over whatever is on top (the home screen, or the note being written in).
    func showShareSheet(_ files: SharedFiles, skipped: [String] = []) {
        let start = shareStart
        CIWindows.shareStart = start
        let writing = quickMemo != nil ? quickMemo?.editor : showsHome ? nil : editor
        let sheet = ShareImportViewController(files: files, editor: writing, destination: start) { [weak self] open, report in
            guard let self else { return }
            if let open {
                let (url, page) = open
                if let page { self.openNote(at: url, page: page) } else { self.openNote(at: url) }
            }
            if let report {
                self.showMessage(report.0, report.1)
            }
        }
        var top: UIViewController = self
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        top.present(sheet.inSheet(), animated: true) { [weak self] in
            if !skipped.isEmpty { self?.showMessage("読み込めない形式のファイルがありました", skipped.joined(separator: "\n")) }
        }
    }

    func showMessage(_ title: String, _ text: String) {
        var top: UIViewController = self
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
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
    func showLoading(_ on: Bool, after wait: Double = 0.2) {
        loadingCount = max(loadingCount + (on ? 1 : -1), 0)
        if loadingCount == 0 {
            spinner.stopAnimating()
            return
        }
        guard on, loadingCount == 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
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

    private func createNote(fromPDF data: Data, name: String, in folder: String = "") {
        showLoading(true)
        NoteLibrary.shared.create(title: name, pdf: data, in: folder) { [weak self] result in
            self?.showLoading(false)
            switch result {
            case .success(let url):
                AIMemoAuto.shared.made([url])
                self?.openNote(at: url, newTab: true)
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

    /// The share sheet (save to Files, AirDrop, other apps) for an exported file.
    func share(_ file: URL) {
        UIActivityViewController(activityItems: [file], applicationActivities: nil).present(inMiddleBy: self)
    }

    // MARK: - PDF picker for "PDFを挿入"

    private var pendingInsert: (editor: InkNoteViewController, index: Int)?

    private func pickPDF(into editor: InkNoteViewController, at index: Int) {
        pendingInsert = (editor, index)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// Back to the home screen (the home button). `fade`: the whole note screen fades out over
    /// the home screen (`ContentFade`): in the first frame only the pen's colour strip goes;
    /// from the next, the note screen as it was then (a picture of it, fixed) fades.
    func showHome(fade: Bool = true) {
        guard fade, let editor, selected != nil, view.window != nil else { return select(nil) }
        // A stroke being written ends first (it is never lost by switching tabs).
        if editor.isWriting {
            editor.whenPenUp { [weak self] in self?.showHome(fade: fade) }
            return
        }
        fadeToHome(closing: nil)
    }

    /// The last tab closed by hand: the home screen comes exactly as with the home button, the
    /// tab being gone from it.
    private func closeLastTab(_ key: UUID) {
        guard closingLast != key else { return }  // (tapped twice)
        closingLast = key
        fadeToHome(closing: key)
    }

    /// The last tab, while the note screen is about to fade out for good.
    private var closingLast: UUID?

    private func fadeToHome(closing key: UUID?) {
        cancelQuickMemoOpening()
        tabChanges += 1
        let change = tabChanges
        editor?.showsColourStrip = false
        editor?.hidePageNumber()
        // Something else was chosen in between: the tab is closed all the same, with no fade.
        let only = { [weak self] in
            guard let self else { return }
            self.editor?.showsColourStrip = true
            guard let key else { return }
            self.closingLast = nil
            if let index = self.tabs.firstIndex(where: { $0.key == key }) { self.closeTab(index) }
        }
        // The next frame (the colour strip gone): the picture of the note screen laid over it
        // and sent to the screen at once, fading from there (its second value, as that frame is
        // the second); the home screen is put under it after, while it already fades (that work
        // takes a while: the fade runs on the render server meanwhile).
        DisplayLinkLoop { [weak self] done in
            done = true
            guard let self, self.tabChanges == change, self.selected != nil,
                  let picture = self.view.snapshotView(afterScreenUpdates: false) else { return only() }
            self.fade?.finish()
            let fade = ContentFade(picture, over: self.view, from: CACurrentMediaTime() - ContentFade.times[1])
            self.fade = fade
            // The next frame, once the picture went to the screen (sent at the end of this turn
            // of the run loop: work queued now would come first and hold it back).
            DisplayLinkLoop { [weak self] done in
                done = true
                guard let self, self.tabChanges == change, self.selected != nil,
                      key == nil || self.editor?.isWriting == false && self.editor?.hasPendingLifts == false else {
                    fade.finish()
                    return only()
                }
                if let key, let index = self.tabs.firstIndex(where: { $0.key == key }) {
                    self.closingLast = nil
                    // The note as it was left: what was written, selected or typed is kept, then
                    // saved as it is let go. Its screen stays under the picture until the fade ends.
                    self.editor?.finishForClosing()
                    self.letGo(index)
                    self.editor = nil
                    self.selected = nil
                }
                self.selectTab(nil, leaving: fade)
            }.start()
        }.start()
    }

    /// CI: a fade is under way, and how much of the note screen still shows.
    var fadeForCI: (running: Bool, leftShown: CGFloat?, at: Double?) {
        (fade?.isRunning ?? false, fade?.shown, fade?.elapsed)
    }

    /// Any change of tab but the fade to the home screen: at once.
    func select(_ index: Int?) {
        selectTab(index, leaving: nil)
    }

    /// `leaving`: going home, the note screen fading out over it (`ContentFade`, already running).
    private func selectTab(_ index: Int?, leaving: ContentFade?) {
        UserActivity.shared.moved()
        quickMemoBand.hide()
        cancelQuickMemoOpening()
        tabChanges += 1
        editor?.showsColourStrip = true
        // A stroke being written ends first (it is never lost by switching tabs).
        if let editor, editor.isWriting {
            let target = index.map { tabs[$0].key }
            editor.whenPenUp { [weak self] in
                guard let self else { return }
                self.select(target.flatMap { key in self.tabs.firstIndex { $0.key == key } })
            }
            return
        }
        // A tab of the last run not opened yet: its note first (what is shown stays meanwhile).
        if let index, tabNotes[index] == nil { return openThenSelect(index) }
        waiting = nil
        if fade !== leaving { fade?.finish() }
        fade = nil
        let leaving = index == nil ? leaving : nil
        // From the home screen to a note: the home screen as it is, laid over the note screen
        // and faded out (the note screen fading in under it, nothing in it moving).
        // Only a note asked for there (tapped, a search result, after a move): not the tabs read
        // back at launch.
        let pressed = openPressedAt
        openPressedAt = nil
        let homePicture = index != nil && pressed != nil && selected == nil && editor == nil && Self.fadesOnOpen && !restoringSession
            && view.window != nil && current === library ? view.snapshotView(afterScreenUpdates: false) : nil
        if let editor, let old = selected, old < tabs.count {
            tabs[old].state = editor.currentViewState()
            tabs[old].seen = Date()
            rememberPlace(seen: Date())
            NotePlaces.shared.save()
            // Leaving a note: its changes are saved right away.
            editor.flushEdits()
            editor.note.save()
            // Its picture (and PDF tiles) kept for when the tab is shown again.
            keepPicture(editor.leave(), noteID: tabs[old].noteID, state: tabs[old].state)
        }
        selected = index
        if let index {
            guard let note = tabNotes[index] else { return }
            tabs[index].seen = Date()
            let editor = InkNoteViewController(note: note, state: tabs[index].state)
            editor.onViewStateChange = { [weak self, weak editor] state in
                guard let self, let editor, let i = self.selected, self.editor === editor else { return }
                self.tabs[i].state = state
                self.seenAt = Date()
                self.saveSession()
            }
            wire(editor)
            editor.isCovered = quickMemo != nil
            note.onDeletedOutside = { [weak self, weak note] in
                guard let self, let note else { return }
                while let index = self.tabNotes.firstIndex(where: { $0 === note }) { self.closeTab(index) }
            }
            self.editor = editor
            seenAt = Date()
            show(editor)
            if LaunchLog.isOn {
                LaunchLog.mark("最初の画面（ノート）")
                whenFirstFrameDrawn { DispatchQueue.main.async { LaunchLog.mark("ノートに触れるようになった") } }
            }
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
            if held != nil {
                if shown { dropHeld() } else { editor.onSharpFrame = { [weak self] in self?.dropHeld() } }
            }
        } else {
            dropHeld()
            editor = nil
            // Under the fading note: the home screen's menu and header only, the lists (as last
            // shown) once the note is gone, then read again.
            if leaving?.isRunning == true {
                library.holdsReload = true
                library.hidesItems = true
            }
            // The note's screen stays under the home screen until the fade is over (taking it
            // out, its canvas above all, holds up the screen for a moment).
            let kept = show(library, keepingOld: leaving?.isRunning == true)
            library.reload()
            if let fade = leaving, fade.isRunning {
                fade.whenDone { kept?() }
                homeComes(under: fade)
            }
        }
        // Notes not on screen keep no ink in memory.
        let shown = index.flatMap { tabNotes[$0] }
        for case let note? in tabNotes where note !== shown {
            note.releaseInk(keeping: [])
        }
        refresh()
        saveSession()
        if let homePicture, let editor {
            fadeIn(editor, under: homePicture, pressed: pressed ?? CACurrentMediaTime())
        }
    }

    /// The home screen is under `fade` now (its lists held until it is over): the status bar turns
    /// dark halfway, the lists come at the end.
    func homeComes(under fade: ContentFade) {
        statusBarStaysLight = true
        let half = max(fade.start + ContentFade.halfGone - CACurrentMediaTime(), 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + half) { [weak self, weak fade] in
            guard let self, let fade, self.fade === fade else { return }
            self.statusBarStaysLight = false
        }
        fade.whenDone { [weak self] in
            self?.statusBarStaysLight = false
            self?.library.hidesItems = false
            self?.library.holdsReload = false
        }
        self.fade = fade
    }

    /// 「ノートに戻る」 on the home screen: the tab looked at last in this window, where it was,
    /// coming in as a note tapped there does.
    func goBackToNote() {
        guard showsHome, quickMemo == nil, !restoringSession, presentedViewController == nil, !tabs.isEmpty else { return }
        // (Tabs of earlier builds: when their notes were looked at.)
        let seen = tabs.map { $0.seen ?? NotePlaces.shared.seen($0.noteID) ?? .distantPast }
        guard let index = tabs.indices.max(by: { seen[$0] < seen[$1] }), !openingTabs.contains(tabs[index].key) else { return }
        openPressedAt = CACurrentMediaTime()
        select(index)
    }

    /// What an editor asks of its window: the page list, links, a PDF to insert, the search, the
    /// quick memo (a tab's, and the quick memo's own).
    func wire(_ editor: InkNoteViewController) {
        editor.onShowPageList = { [weak self, weak editor] in
            guard let self, let editor else { return }
            editor.flushEdits()
            let list = PageListViewController(note: editor.note, current: editor.currentPageIndex) { [weak editor] page in
                editor?.showPage(page)
            }
            // Pages moved to another note or a folder: there (this tab stays).
            list.onMoved = { [weak self] target, url, first in
                self?.dismiss(animated: true) { self?.showMoved(target, url: url, page: first) }
            }
            let nav = ClosingNavigationController(rootViewController: list)
            nav.setNavigationBarHidden(true, animated: false)
            nav.modalPresentationStyle = .custom
            nav.transitioningDelegate = PagePanelTransition.shared
            nav.onClose = { [weak editor] in editor?.sideMenuClosed(.pageList) }
            self.present(nav, animated: true)
        }
        editor.onNoteLink = { [weak self] link in self?.showLinkedNote(link) }
        editor.onInsertPDF = { [weak self, weak editor] index in
            guard let self, let editor else { return }
            self.pickPDF(into: editor, at: index)
        }
        editor.onSearch = { [weak self, weak editor] in
            guard let self, let editor else { return }
            let search = SearchViewController(scope: .note(editor.note))
            search.onSelectHit = { [weak editor] hits, index in editor?.showSearchHits(hits, current: index) }
            let nav = ClosingNavigationController(rootViewController: search)
            nav.onClose = { [weak editor] in editor?.sideMenuClosed(.search) }
            self.present(nav, animated: true)
        }
        editor.onQuickMemo = { [weak self] in self?.openQuickMemo() }
    }

    /// The note screen coming in under the home screen fading out (its opacity the going-home
    /// one turned round), all its bars in their places from the first frame; writing works all along.
    func fadeIn(_ editor: InkNoteViewController, under homePicture: UIView, pressed: CFTimeInterval) {
        UIView.performWithoutAnimation {
            view.layoutIfNeeded()
            editor.layOutBars()
        }
        let fade = ContentFade(homePicture, over: view, from: pressed, skipUpTo: ContentFade.times[2])
        self.fade = fade
        statusBarStaysDark = true
        let half = max(pressed + ContentFade.halfGone - CACurrentMediaTime(), 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + half) { [weak self, weak fade] in
            guard let self, let fade, self.fade === fade else { return }
            self.statusBarStaysDark = false
        }
        fade.whenDone { [weak self] in self?.statusBarStaysDark = false }
    }

    /// `byHand`: the person closed it (the last one: as with the home button, `closeLastTab`).
    private func closeTab(_ index: Int, byHand: Bool = false) {
        guard tabs.indices.contains(index) else { return }
        if selected == index, let editor, editor.isWriting {
            let closing = tabs[index].key
            editor.whenPenUp { [weak self] in
                guard let self, let i = self.tabs.firstIndex(where: { $0.key == closing }) else { return }
                self.closeTab(i, byHand: byHand)
            }
            return
        }
        // The stroke just written is still being tested for a scratch-out: close the tab once
        // that is done (the main thread does not wait for it).
        if selected == index, let editor, editor.hasPendingLifts {
            let closing = tabs[index].key
            editor.whenLiftsDone { [weak self] in
                guard let self, let i = self.tabs.firstIndex(where: { $0.key == closing }) else { return }
                self.closeTab(i, byHand: byHand)
            }
            return
        }
        if byHand, tabs.count == 1, selected == index, editor != nil, view.window != nil { return closeLastTab(tabs[index].key) }
        // Another tab than the one shown: only it goes; the note on screen is not touched at all.
        if let s = selected, s != index, editor != nil {
            letGo(index)
            if s > index { selected = s - 1 }
            refresh()
            return saveSession()
        }
        // The neighbour comes: without a picture of its own to show first, the screen as it is
        // stays until its first one is drawn.
        if selected == index, editor != nil, tabs.count > 1, view.window != nil {
            let neighbour = index + 1 < tabs.count ? index + 1 : index - 1
            let hasPicture = tabNotes[neighbour] != nil && pictures.contains {
                $0.noteID == tabs[neighbour].noteID && $0.state == tabs[neighbour].state
            }
            if !hasPicture, let seen = content.snapshotView(afterScreenUpdates: false) { hold(seen) }
        }
        if let s = selected, let editor, s < tabs.count { tabs[s].state = editor.currentViewState() }
        if selected == index { editor?.finishForClosing() }
        let tab = letGo(index)
        var next: Int? = selected
        if let s = selected {
            if s == index { next = tabs.isEmpty ? nil : min(index, tabs.count - 1) } else if s > index { next = s - 1 }
        }
        if waiting == tab.key {
            waiting = nil
            next = tabs.isEmpty ? nil : min(index, tabs.count - 1)
        } else if waiting != nil {
            // Another tab's note is on its way in: only this one goes.
            refresh()
            return saveSession()
        }
        if selected == index { editor = nil }
        selected = nil
        // (The next one not opened yet: an empty screen until it is, not the closed note.)
        if let next, tabNotes[next] == nil { showWaiting(next) }
        select(next)
    }

    /// Takes a tab out and lets its note go (saved then, if no other tab or window has it).
    @discardableResult
    private func letGo(_ index: Int) -> Tab {
        if selected == index, editor != nil {
            rememberPlace(seen: Date())
        } else if !isDemo, let state = tabs[index].state {
            NotePlaces.shared.setFirst(state, of: tabs[index].noteID)
        }
        NotePlaces.shared.save()
        let note = tabNotes.remove(at: index)
        let tab = tabs.remove(at: index)
        if let note { NoteLibrary.shared.close(note) }
        // (Unless another tab has the same note.)
        if !tabs.contains(where: { $0.noteID == tab.noteID }) {
            pictures.removeAll { $0.noteID == tab.noteID }
            TileShelf.shared.remove(tab.noteID)
        }
        return tab
    }

    /// The screen as it was, over the note coming in (touches go through to it): until that one's
    /// first sharp frame, `longestHold` at most.
    private var held: UIView?
    private static let longestHold: TimeInterval = 0.2

    private func hold(_ picture: UIView) {
        dropHeld()
        held = picture
        picture.frame = content.frame
        picture.isUserInteractionEnabled = false
        view.insertSubview(picture, aboveSubview: content)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longestHold) { [weak self, weak picture] in
            if let self, let picture, self.held === picture { self.dropHeld() }
        }
    }

    private func dropHeld() {
        held?.removeFromSuperview()
        held = nil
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
        showChrome()
        if usesTabStrip {
            if let demo = Self.demoTabs(tabTitles) {
                let ids = demo.titles.indices.map { tabs.indices.contains($0) ? tabs[$0].key : UUID() }
                tabStrip.setTabs(demo.titles, ids: ids, selected: demo.open)
                tabStrip.scrollTabs(to: demo.offset)
                return
            }
            tabStrip.setTabs(tabTitles, ids: tabs.map(\.key), selected: selected ?? waitingIndex)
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
        for (i, title) in tabTitles.enumerated() {
            let b = button(title, selected: selected == i) { [weak self] in self?.select(i) }
            b.accessibilityIdentifier = "tab-\(i)"
            tabBar.addArrangedSubview(b)
            let close = UIButton(type: .close, primaryAction: UIAction { [weak self] _ in self?.closeTab(i, byHand: true) })
            close.accessibilityLabel = "タブを閉じる"
            tabBar.addArrangedSubview(close)
        }
        view.bringSubviewToFront(tabPanel)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeBands()
    }

    /// The band and the tabs only over a note; the home screen fills the window.
    private func showChrome() {
        defer { aiBands.refresh() }
        let home = showsHome
        if usesTabStrip {
            statusBand.isHidden = home
            tabStrip.isHidden = home
            let place = home ? contentAtTop : contentUnderStrip
            if place?.isActive == false {
                (home ? contentUnderStrip : contentAtTop)?.isActive = false
                place?.isActive = true
            }
            setNeedsStatusBarAppearanceUpdate()
        } else {
            tabPanel?.isHidden = home
        }
    }

    /// `keepingOld`: the screen shown until now stays under the new one until the returned
    /// closure takes it out.
    @discardableResult
    private func show(_ child: UIViewController, keepingOld: Bool = false) -> (() -> Void)? {
        guard child !== current else { return nil }
        var takeOut: (() -> Void)?
        if let current {
            let old = current
            takeOut = {
                old.willMove(toParent: nil)
                old.view.removeFromSuperview()
                old.removeFromParent()
            }
            if !keepingOld {
                takeOut?()
                takeOut = nil
            }
        }
        addChild(child)
        child.view.frame = content.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.addSubview(child.view)
        if let tabPanel { view.bringSubviewToFront(tabPanel) }
        child.didMove(toParent: self)
        current = child
        return takeOut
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

    /// The tab strip (CI runs).
    var tabStripForCI: UIView { tabStrip }

    /// The editor on screen (CI runs).
    var ciEditor: InkNoteViewController? { editor }

    /// Runs `body` after the editor on screen has drawn its first frame.
    func whenFirstFrameDrawn(_ body: @escaping () -> Void) {
        guard let editor else { return body() }
        editor.onFirstFrame = body
    }

    // MARK: - Remembering tabs

    func saveSession() {
        rememberQuickMemo()
        guard !isDemo, !restoringSession else { return }
        if let editor, let i = selected, i < tabs.count { tabs[i].state = editor.currentViewState() }
        for (i, note) in tabNotes.enumerated() {
            guard let note else { continue }
            tabs[i].title = note.title
            tabs[i].place = NoteLibrary.shared.place(of: note.url) ?? tabs[i].place
        }
        let selected = self.selected ?? waitingIndex
        if let data = try? JSONEncoder().encode(Session(tabs: tabs, selected: selected)) {
            sessions.save(data, window: sessionID)
        }
    }

    private func remembered() -> Session? {
        sessions.load(window: sessionID, firstWindow: firstWindow).flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
    }

    /// The names on the tabs (a note not opened yet: as remembered, or as the library has it).
    private var tabTitles: [String] {
        zip(tabs, tabNotes).map { tab, note in
            note?.title ?? NoteLibrary.shared.entry(tab.noteID)?.title ?? tab.title ?? "読み込み中…"
        }
    }

    private func tabIndex(_ id: UUID) -> Int? { tabs.firstIndex { $0.key == id } }

    private var waitingIndex: Int? { waiting.flatMap { key in tabs.firstIndex { $0.key == key } } }

    /// The very first screen: the tabs of the last run by their names, and under them the note
    /// that was shown (opened as soon as the library's place is known) or the home screen.
    private func showRemembered() {
        guard let session = remembered(), !session.tabs.isEmpty else { return select(nil) }
        tabs = session.tabs
        tabNotes = session.tabs.map { _ in nil }
        if let index = session.selected, tabs.indices.contains(index) { showWaiting(index) } else { select(nil) }
    }

    /// An empty screen under the tabs, this one shown as the open one, until its note is there.
    private func showWaiting(_ index: Int) {
        selected = nil
        editor = nil
        waiting = tabs[index].key
        show(waitingScreen)
        refresh()
    }

    /// The tabs of the last run come back: only the note that was shown is opened, straight from
    /// where it was (the library is not waited for); the others when they are chosen.
    private func restoreSession() {
        let done = { [weak self] in
            guard let self else { return }
            self.restoringSession = false
            self.restoreUnderQuickMemo()
            CIWindows.restoreState = "done"
            self.followLibrary()
            self.saveSession()
            self.ciOpenPendingFolder()
            // The first screen is there: the work that can wait may begin (once nothing is touched).
            BackgroundWork.shared.screenShown()
        }
        loadQuickMemo()
        guard let index = waitingIndex else { return done() }
        CIWindows.restoreState = "0/\(tabs.count)"
        openThenSelect(index, then: done)
    }

    /// Opens a tab's note, then shows the tab (unless something else was chosen meanwhile).
    private func openThenSelect(_ index: Int, then: (() -> Void)? = nil) {
        let tab = tabs[index]
        tabChanges += 1
        // Where the notes are is not known yet (iCloud Drive is being looked for): this one is
        // opened as soon as it is (`restoreSession`).
        guard CloudStorage.shared.location != nil else { return showWaiting(index) }
        let change = tabChanges
        openingTabs.insert(tab.key)
        showLoading(true, after: 0.5)
        openRemembered(tab) { [weak self] note in
            guard let self else {
                if let note { NoteLibrary.shared.close(note) }
                return
            }
            self.showLoading(false)
            self.openingTabs.remove(tab.key)
            defer { then?() }
            guard let i = self.tabs.firstIndex(where: { $0.key == tab.key }) else {
                if let note { NoteLibrary.shared.close(note) }  // the tab was closed meanwhile
                return
            }
            if let note {
                if self.tabNotes[i] == nil { self.tabNotes[i] = note } else { NoteLibrary.shared.close(note) }
                if self.tabChanges == change { self.select(i) } else { self.refresh() }
            } else if self.tabNotes[i] == nil {
                self.openPressedAt = nil
                let waited = self.waiting == tab.key
                if self.isThere(tab) {
                    // There, but it cannot be read now (only in iCloud, and offline, say): the tab stays.
                    if waited { self.select(nil) }
                    self.showMessage("開けませんでした", "「\(tab.title ?? "ノート")」を読めませんでした。iCloudから届いていないときは、つながってからもう一度開いてください。")
                    return
                }
                // Gone while the app was closed: so does its tab.
                self.dropTabs([tab.key])
                if waited {
                    // The tab in its place, as when a tab is closed; else the home screen.
                    let next = self.tabs.indices.contains(i) ? i : nil
                    if let next, self.tabNotes[next] == nil { self.showWaiting(next) }
                    self.select(next)
                } else if !self.restoringSession {
                    self.showMessage("ノートが見つかりません", "「\(tab.title ?? "このノート")」は削除されています。")
                }
            }
        }
    }

    /// The note of a tab of the last run (main thread; nil: it is not there any more): straight
    /// from its place; if another note is there now, or none, wherever its id is in the library.
    private func openRemembered(_ tab: Tab, done: @escaping (NoteDocument?) -> Void) {
        let library = NoteLibrary.shared
        let find = {
            library.refreshList { _ in
                guard let url = library.url(of: tab.noteID) else { return done(nil) }
                library.open(url) { done(try? $0.get()) }
            }
        }
        // (Open in another window already: that one.)
        guard let url = library.openDocument(tab.noteID)?.url ?? tab.place.map(library.url(at:)) else { return find() }
        library.open(url) { result in
            guard let note = try? result.get() else { return find() }
            guard note.id == tab.noteID else {
                library.close(note)
                return find()
            }
            done(note)
        }
    }

    /// The tab's note is in the library as last read, or something not readable yet is at its place.
    private func isThere(_ tab: Tab) -> Bool {
        let library = NoteLibrary.shared
        if library.entry(tab.noteID) != nil { return true }
        guard let place = tab.place else { return false }
        let url = library.url(at: place)
        return NoteFileStore.exists(url) && library.entry(at: url)?.id == nil
    }

    /// Tabs that go without being closed by hand (their notes were never opened).
    private func dropTabs(_ keys: Set<UUID>) {
        for i in tabs.indices.reversed() where keys.contains(tabs[i].key) && tabNotes[i] == nil && i != selected {
            tabs.remove(at: i)
            tabNotes.remove(at: i)
            if let s = selected, s > i { selected = s - 1 }
        }
        if let key = waiting, !tabs.contains(where: { $0.key == key }) { waiting = nil }
        refresh()
        saveSession()
    }

    /// The library is different (or was looked at for the first time): the tabs not opened yet
    /// follow their notes — another name or place — and go when the note is gone.
    ///
    /// Gone: still not there two seconds later (a note being moved is missing for a moment), and
    /// never before the whole library was looked over in this run.
    private func followLibrary() {
        // (A tab held by the finger: the tabs stay as they are until it is let go.)
        guard CloudStorage.shared.location != nil, !tabStrip.isDraggingTab else { return }
        let library = NoteLibrary.shared
        var gone = Set<UUID>(), looksAgain = false
        for i in tabs.indices where tabNotes[i] == nil {
            let key = tabs[i].key
            if let entry = library.entry(tabs[i].noteID) {
                tabs[i].title = entry.title
                tabs[i].place = library.place(of: entry.url) ?? tabs[i].place
                missingTabs[key] = nil
            } else if library.isFresh, !library.entries.isEmpty, !restoringSession, !openingTabs.contains(key), waiting != key,
                      !isThere(tabs[i]) {
                if let first = missingTabs[key] {
                    if CACurrentMediaTime() - first > 1.9 { gone.insert(key) } else { looksAgain = true }
                } else {
                    missingTabs[key] = CACurrentMediaTime()
                    looksAgain = true
                }
            }
        }
        if gone.isEmpty { refresh() } else { dropTabs(gone) }
        guard looksAgain else { return }
        // (Everything is read once more before a tab goes for good.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            library.refreshList { [weak self] _ in self?.followLibrary() }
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
        // CI (`-FlowNoteLinkProbe YES`): a note of three pages to link to.
        if UserDefaults.standard.bool(forKey: "FlowNoteLinkProbe") {
            for entry in library.list() where entry.title == TextSelectProbe.linkTarget { try? library.delete(entry.url) }
            _ = try? library.createBlank(title: TextSelectProbe.linkTarget, pages: 3)
        }
        let pdf = (UserDefaults.standard.bool(forKey: "FlowNoteTextSelectProbe") ? TextSelectProbe.demoPDF() : nil)
            ?? Self.demoPagesPDF(UserDefaults.standard.string(forKey: "FlowNoteDemoTabs")) ?? NoteLibrary.bundledPDF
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
        openNote(at: url) { [weak self] in self?.runTabDemo() }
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
    func library(_ library: LibraryViewController, importPDFAsNewNote url: URL, in folder: String) {
        readInBackground(url) { [weak self] data in
            self?.createNote(fromPDF: data, name: url.deletingPathExtension().lastPathComponent, in: folder)
        }
    }

    func library(_ library: LibraryViewController, openFromSearch url: URL, query: String?) {
        // (Found by a word in it: its first match is gone to.)
        openNote(at: url, resumes: query == nil) { [weak self] in
            guard let query, let editor = self?.editor else { return }
            editor.continueSearch(query)
        }
    }

    func library(_ library: LibraryViewController, openMovedInto url: URL, at page: Int) {
        openNote(at: url, page: page)
    }

    /// Pages moved from a note: into a note, it opened at the first of them (in its tab, or a
    /// new one); into a folder, the home screen with that folder open (the new note in it).
    fileprivate func showMoved(_ target: PageTransfer.Target, url: URL, page: Int) {
        switch target {
        case .note:
            openNote(at: url, page: page)
        case .folder(let path):
            if quickMemo != nil {
                return closeQuickMemo(then: { [weak self] in self?.showMoved(target, url: url, page: page) })
            }
            select(nil)
            library.showFolder(path, animated: true)
        }
    }

    func library(_ library: LibraryViewController, share url: URL, from view: UIView?) {
        share(url)
    }

    func library(_ library: LibraryViewController, open url: URL, newTab: Bool) {
        // A note tapped (or 「新しいタブで開く」): there at once.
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
        while let index = tabs.firstIndex(where: { $0.noteID == id }) { closeTab(index) }
        select(nil)
    }

    func library(_ library: LibraryViewController, didRename url: URL) {
        refresh()
    }
}

// MARK: - The open tab's menu; a tab opened in another window

extension RootViewController {
    /// A note's tab shown in a window it was sent to (userInfo: "noteID", "window": that
    /// window's session). The window it came from then closes its own tab when it was moved.
    static let noteOpenedInWindow = Notification.Name("FlowNoteNoteOpenedInWindow")

    /// The open tab's chevron: a bubble under it with the note's name (typed over: renamed, as
    /// on the home screen), 「書き出す」 (all pages) and 「別ウィンドウで開く」 with 「コピーして開く」
    /// under it (on each time the bubble opens).
    fileprivate func showTabMenu(_ index: Int, from chevron: UIView) {
        guard tabs.indices.contains(index), index == selected, presentedViewController == nil, let note = tabNotes[index] else { return }
        let copy = UISwitch()
        copy.isOn = true
        copy.accessibilityLabel = "コピーして開く"
        copy.accessibilityIdentifier = "tabMenu.copy"
        let rows: [HomeItemMenu.Item] = [
            .init(title: "書き出す", icon: "export-all", id: "tabMenu.export") { [weak self] in
                _ = self?.editor?.showExport(pages: nil)
            },
            .init(title: "別ウィンドウで開く", icon: "open-window", id: "tabMenu.window", detail: SwitchLine(text: "コピーして開く", control: copy)) { [weak self] in
                self?.openInOtherWindow(note, copy: copy.isOn)
            },
        ]
        HomeItemMenu.show(name: note.title, items: rows, from: chevron, in: view, by: self, below: true) { [weak self] name, done in
            self?.rename(note, to: name, done: done)
        }
    }

    /// The note renamed (as the home screen does it); `done` gets the name it was given.
    private func rename(_ note: NoteDocument, to name: String, done: @escaping (String) -> Void) {
        NoteLibrary.shared.rename(note.url, to: name) { [weak self] result in
            switch result {
            case .success(let url):
                done(url.deletingPathExtension().lastPathComponent)
                self?.refresh()
                self?.library.reload()
            case .failure:
                done(note.title)
            }
        }
    }

    /// 「別ウィンドウで開く」. With another window on screen (connected, in front or behind):
    /// nothing is asked of iPadOS (asking to show a window that is there made it the only one
    /// on screen, the others made small); the note is handed to the one used last here, in the
    /// app, as a tab (its tab shown if it has one). With none on screen (no other window, or
    /// only ones made small): as build 93 did it (`openInOtherWindowAsBuild93`).
    /// `copy`: the tab stays here too (both windows write in the same note and see each other's
    /// ink); else it is closed here once it is shown there (then the next tab here, else the one
    /// before, else the home screen).
    func openInOtherWindow(_ note: NoteDocument, copy: Bool) {
        let mine = view.window?.windowScene
        guard !Self.ciBuild93, let target = Self.windowToAddTo(except: mine),
              let root = target.windows.compactMap({ $0.rootViewController as? RootViewController }).first else {
            return openInOtherWindowAsBuild93(note, copy: copy)
        }
        if !copy { closeWhenShownElsewhere(note) }
        root.openNote(at: note.url, fades: false) { [weak root] in
            guard let root else { return }
            NotificationCenter.default.post(name: Self.noteOpenedInWindow, object: nil, userInfo: ["noteID": note.id, "window": root.sessionID])
        }
        Self.bringForward(target, from: mine)
    }

    /// Build 93's 「別ウィンドウで開く」, as it was: of the other windows connected (in front, behind,
    /// or made small while still connected), the one used last gets the note in a tab and is
    /// asked of iPadOS to be shown; with none, iPadOS is asked for a new window with the note.
    private func openInOtherWindowAsBuild93(_ note: NoteDocument, copy: Bool) {
        let mine = view.window?.windowScene
        let others = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter {
            $0 !== mine && $0.activationState != .unattached && $0.windows.contains { $0.rootViewController is RootViewController }
        }
        let used = SceneDelegate.windowsUsed
        let target = others.min { (used.firstIndex(of: $0.session.persistentIdentifier) ?? .max) < (used.firstIndex(of: $1.session.persistentIdentifier) ?? .max) }
        if !copy { closeWhenShownElsewhere(note) }
        let options = Self.windowOptions(from: mine)
        if let target, let root = target.windows.compactMap({ $0.rootViewController as? RootViewController }).first {
            root.openNote(at: note.url) { [weak root] in
                guard let root else { return }
                NotificationCenter.default.post(name: Self.noteOpenedInWindow, object: nil,
                                                userInfo: ["noteID": note.id, "window": root.sessionID])
            }
            UIApplication.shared.requestSceneSessionActivation(target.session, userActivity: nil, options: options)
        } else {
            let activity = NSUserActivity(activityType: Self.openNoteActivity)
            activity.userInfo = ["noteID": note.id.uuidString]
            UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: options)
        }
    }

    /// Of the other windows on screen (connected, in front or behind: not made small), the one
    /// used last.
    static func windowToAddTo(except mine: UIWindowScene?) -> UIWindowScene? {
        let used = SceneDelegate.windowsUsed
        func rank(_ s: UIWindowScene) -> Int { used.firstIndex(of: s.session.persistentIdentifier) ?? .max }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter {
            $0 !== mine && ($0.activationState == .foregroundActive || $0.activationState == .foregroundInactive)
                && $0.windows.contains { $0.rootViewController is RootViewController }
        }.min { rank($0) < rank($1) }
    }

    /// The window a tab was handed to, brought to the front: not done (no way known yet leaves
    /// the other windows as they are). CI scenarios front-<way> try each (`ciBringForward`).
    static func bringForward(_ target: UIWindowScene, from mine: UIWindowScene?) {
        guard let way = ciFrontWay else { return }
        ciBringForward(target, from: mine, way: way)
    }

    /// CI: a window's remembered tabs (titles) and the open one.
    static func ciRememberedTabs(_ window: String) -> (titles: [String], selected: Int?) {
        guard let data = TabSessionStore(defaults: .standard).load(window: window, firstWindow: false),
              let session = try? JSONDecoder().decode(Session.self, from: data) else { return ([], nil) }
        let titles = session.tabs.map { NoteLibrary.shared.url(of: $0.noteID)?.deletingPathExtension().lastPathComponent ?? $0.title ?? "?" }
        return (titles, session.selected)
    }

    /// How a new window is asked for: from this window, placed by the system.
    static func windowOptions(from scene: UIWindowScene?) -> UIScene.ActivationRequestOptions {
        let options = UIWindowScene.ActivationRequestOptions()
        options.requestingScene = scene
        return options
    }

    /// Closes this window's tab of `note` once another window shows it (never if it does not
    /// within 20 s: the tab is not lost).
    private func closeWhenShownElsewhere(_ note: NoteDocument) {
        var observer: NSObjectProtocol?
        let stop = { if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil } }
        observer = NotificationCenter.default.addObserver(forName: Self.noteOpenedInWindow, object: nil, queue: .main) { [weak self] n in
            guard let self, n.userInfo?["noteID"] as? UUID == note.id, n.userInfo?["window"] as? String != self.sessionID else { return }
            stop()
            if let index = self.tabNotes.firstIndex(where: { $0 === note }) { self.closeTab(index, byHand: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { stop() }
    }

    /// CI: the tabs' titles and the open one.
    var ciTabs: (titles: [String], selected: Int?) { (tabTitles, selected) }
    /// CI, tests: the tabs whose notes are open.
    var ciOpenedTabs: Int { tabNotes.filter { $0 != nil }.count }
    /// A tab dragged to another place: the tabs in their new order (remembered), the same one
    /// open.
    fileprivate func moveTab(_ from: Int, to: Int) {
        guard tabs.indices.contains(from), tabs.indices.contains(to), from != to else { return refresh() }
        if let s = selected, let editor, s < tabs.count { tabs[s].state = editor.currentViewState() }
        tabs.insert(tabs.remove(at: from), at: to)
        tabNotes.insert(tabNotes.remove(at: from), at: to)
        if let s = selected {
            if s == from {
                selected = to
            } else if from < s, s <= to {
                selected = s - 1
            } else if to <= s, s < from {
                selected = s + 1
            }
        }
        refresh()
        saveSession()
    }

    /// CI (`-FlowNoteDemoTabs tab-menu|tab-drag`): the open tab's menu open; a tab lifted and
    /// held halfway past the next one (the others making room).
    fileprivate func runTabDemo() {
        switch UserDefaults.standard.string(forKey: "FlowNoteDemoTabs") {
        case "tab-menu":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, let i = self.selected, let chevron = self.tabStrip.openChevron else { return }
                self.showTabMenu(i, from: chevron)
            }
        case "tab-drag":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                let W = ChromeStyle.tabWidth, f = ChromeStyle.tabFlare
                self.tabStrip.beginDrag(at: CGPoint(x: f + 1.5 * W, y: ChromeStyle.tabStripHeight - ChromeStyle.tabHeight / 2))
                self.tabStrip.moveDrag(to: f + 3.1 * W)
            }
        case "tab-edge":
            // A tab lifted and held near the strip's right edge for 1.5 s: the strip scrolls by
            // itself (frames recorded at 120 Hz), the lifted tab under the finger.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                let strip = self.tabStrip, W = ChromeStyle.tabWidth, f = ChromeStyle.tabFlare
                let scroll: UIScrollView? = strip.ciScrollView
                let y = ChromeStyle.tabStripHeight - ChromeStyle.tabHeight / 2
                let offset0 = scroll?.contentOffset.x ?? 0
                strip.beginDrag(at: CGPoint(x: offset0 + f + 0.5 * W, y: y))
                let recorder = FrameRecorder()
                recorder.rate = 120
                recorder.start()
                recorder.mark()
                let width = scroll?.bounds.width ?? strip.bounds.width
                strip.ciHoldDrag(atVisibleX: width - 12)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self else { return }
                    var row = recorder.stop()
                    row["offsetBefore"] = Double(offset0)
                    row["offsetAfter"] = Double(scroll?.contentOffset.x ?? 0)
                    row["maxOffset"] = Double(max((scroll?.contentSize.width ?? 0) - width, 0))
                    row["width"] = Double(width)
                    if let data = try? JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted]) {
                        try? data.write(to: self.ciDocuments.appendingPathComponent("tab-edge.json"))
                    }
                }
            }
        case "tab-chevron":
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, let g = self.tabStrip.ciChevronGeometry,
                      let data = try? JSONSerialization.data(withJSONObject: g, options: [.prettyPrinted]) else { return }
                try? data.write(to: self.ciDocuments.appendingPathComponent("tab-chevron.json"))
            }
        default:
            break
        }
    }

    /// CI, tests: a tab's close button tapped.
    func ciTapClose(_ index: Int) {
        if tabs.indices.contains(index) { tabStrip.onClose?(tabs[index].key) }
    }
    /// Tests: the tabs' ids, and one's close button tapped by it (though it may be gone).
    var ciTabIDs: [UUID] { tabs.map(\.key) }
    func ciTapClose(id: UUID) { tabStrip.onClose?(id) }
    /// CI: a tab shown.
    func ciSelect(_ index: Int) { select(index) }
    var ciRestoring: Bool { restoringSession }
    func ciCloseAllTabs() {
        while !tabs.isEmpty { closeTab(tabs.count - 1) }
        select(nil)
    }
    /// CI: the note in the open tab.
    var ciOpenNote: NoteDocument? { selected.flatMap { tabNotes[$0] } }
}

/// A line under a menu row's title: grey small text and, at the right, a small switch.
final class SwitchLine: UIView {
    private let label = UILabel()
    let control: UISwitch
    static let scale: CGFloat = 0.7

    init(text: String, control: UISwitch) {
        self.control = control
        super.init(frame: .zero)
        label.text = text
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabel
        control.transform = CGAffineTransform(scaleX: Self.scale, y: Self.scale)
        addSubview(label)
        addSubview(control)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = control.intrinsicContentSize
        control.center = CGPoint(x: bounds.width - size.width * Self.scale / 2, y: bounds.midY)
        label.frame = CGRect(x: 0, y: 0, width: max(bounds.width - size.width * Self.scale - 8, 0), height: bounds.height)
    }
}
