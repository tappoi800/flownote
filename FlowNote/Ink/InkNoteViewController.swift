import Metal
import PDFKit
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// The Ink version of the note: the bundled PDF in a zooming scroll view, with strokes modeled
/// by Google's Ink Stroke Modeler and drawn by FlowNote itself.
///
/// - Coordinate system: one canvas unit is one screen point when the page column fits the
///   window width (zoom 1.0), as in the PencilKit version.
/// - Pen: one constant-width black pen; pressure and tilt are ignored. Width is in page units
///   (1000 = width of the widest page), independent of the zoom at which it is written: zooming
///   in makes ink look thicker, zooming out thinner, like ink on paper.
/// - Rendering: PDF and ink are both drawn with Metal by `NoteRenderer`, in one pass with one
///   transform per frame, so they never drift apart. The UIScrollView is kept only for its finger
///   gestures and physics (pan, pinch, deceleration, rubber-band bounce): its content view is empty
///   and transparent, and every display-link tick reads where the content actually is on screen
///   (its presentation layer, so animations such as the zoom bounce are followed frame by frame).
///   Ink is rendered every frame at the current zoom and screen resolution; the stroke being
///   written and committed strokes use the same shader.
/// - Apple Pencil draws; fingers scroll and pinch-zoom only.
/// - Erasing (prototype UI): a scribble erases every stroke it touches or that lies mostly inside
///   the scribbled area; the eraser
///   tool cuts out the touched part of strokes (Goodnotes-style). Pen/eraser switch, undo/redo,
///   Apple Pencil double-tap toggles the tool. Tuning sliders in the bottom-left corner.
/// - Notes: the editor shows one `NoteDocument` (shared with other tabs / windows showing the same
///   note). Only the pages around the visible ones are loaded (`loadedPages`); their strokes live
///   in the scene in canvas units. After each finished action the scene is compared page by page
///   with what the note holds, and changed pages are handed to the note (`syncToNote`), which
///   records one undo step, autosaves, and tells the other views. Undo / redo act on the note.
final class InkNoteViewController: UIViewController, UIScrollViewDelegate, UIPencilInteractionDelegate,
    UIGestureRecognizerDelegate, NoteObserver {
    static let maxZoomFactor: CGFloat = 8
    /// The furthest one can zoom out, as in Goodnotes: about `pages` (1.13) of the tallest page
    /// fit in the height below the toolbar, unless fit width comes first (a slide in a narrow
    /// window): then fit width. Zoom 1 is fit width.
    static func zoomOutLimit(availableHeight: CGFloat, pageHeight: CGFloat, pages: CGFloat) -> CGFloat {
        guard availableHeight > 0, pageHeight > 0, pages > 0 else { return 1 }
        return min(availableHeight / (pages * pageHeight), 1)
    }

    /// Settings: every page shown at the same width (on by default); off: pages in proportion
    /// to their PDF sizes, centred. How pages are shown only; the ink is not changed.
    static let equalPageWidthKey = "FlowNoteEqualPageWidth"
    static var equalPageWidth: Bool { UserDefaults.standard.object(forKey: equalPageWidthKey) as? Bool ?? true }
    /// Settings 「調整用のUIを表示」 (off by default): the tuning button in the corner and its
    /// panels. Hidden, the values set with them still apply.
    static let showsTuningKey = "FlowNoteShowsTuningUI"
    static var showsTuning: Bool { UserDefaults.standard.bool(forKey: showsTuningKey) }
    static let tuningShownChanged = Notification.Name("FlowNoteTuningShownChanged")
    /// Grid cell for scribble detection, in page units.
    static let scribbleCell: CGFloat = 8
    static let maxUndo = 200

    enum Tool { case pen, eraser, lasso, text }

    let note: NoteDocument
    /// Zoom and scroll position to restore when the view is first laid out.
    private var pendingViewState: NoteViewState?
    /// Called when the zoom or scroll position settles (tabs remember it).
    var onViewStateChange: ((NoteViewState) -> Void)?
    /// Pages whose ink is in the scene, and what the note had for them (scene objects).
    private(set) var loadedPages = Set<Int>() {
        didSet { renderer.setInkPages(loadedPages) }
    }
    private var syncedPages: [Int: [InkStroke]] = [:]
    /// Pages whose ink was read and turned into canvas strokes in the background, for the layout
    /// of that generation (a new layout makes them stale).
    private var convertedPages: [Int: (generation: Int, strokes: [InkStroke])] = [:]
    private var layoutGeneration = 0
    private static let convertQueue = DispatchQueue(label: "flownote.ink-convert", qos: .userInitiated)
    /// Pages changed elsewhere while this view was busy (applied when it is idle again).
    private var pendingReload = Set<Int>()
    private var syncScheduled = false
    /// Pages loaded around the visible ones, and how far away loaded pages may stay.
    static let prefetchPages = 2
    static let keepPages = 4

    /// `viewer`: only read (a note a link goes to): no tools, nothing written.
    init(note: NoteDocument, state: NoteViewState? = nil, viewer: Bool = false) {
        self.note = note
        isViewer = viewer
        pendingViewState = state
        super.init(nibName: nil, bundle: nil)
        note.addObserver(self)
        flushObserver = NotificationCenter.default.addObserver(forName: .flowNoteFlushEdits, object: nil, queue: .main) { [weak self] _ in
            self?.flushEdits()
        }
        layoutObserver = NotificationCenter.default.addObserver(forName: .flowNotePageLayoutChanged, object: nil, queue: .main) { [weak self] _ in
            self?.relayoutKeepingPlace()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        note.removeObserver(self)
        if let flushObserver { NotificationCenter.default.removeObserver(flushObserver) }
        if let layoutObserver { NotificationCenter.default.removeObserver(layoutObserver) }
        if let tuningObserver { NotificationCenter.default.removeObserver(tuningObserver) }
    }

    private var flushObserver: NSObjectProtocol?
    private var layoutObserver: NSObjectProtocol?
    private var tuningObserver: NSObjectProtocol?

    /// The gap slider moved: lay out again once it rests a moment (laying out reloads the ink).
    private var relayoutScheduled = false
    private func scheduleRelayoutForGap() {
        guard !relayoutScheduled else { return }
        relayoutScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.relayoutScheduled = false
            self?.relayoutKeepingPlace()
        }
    }

    /// The page layout settings changed (equal widths, the gap): lay the pages out again.
    private func relayoutKeepingPlace() {
        guard layoutWidth > 0, isViewLoaded else { return }
        let place = topPlace()
        relayout(forWidth: layoutWidth, keeping: place)
        if let place { resizePlace = (place, scrollView.contentOffset, scrollView.zoomScale) }
    }
    /// Pages whose ink is being read in the background, and pages ready to be put into the scene.
    private var requestedPages = Set<Int>()
    private var readyPages: [Int] = []
    private var wantedPages = Set<Int>()
    private var visibleRange = 0...0
    /// The tab / window asks for: the page list, inserting a PDF at a position, exporting.
    var onShowPageList: (() -> Void)?
    var onInsertPDF: ((Int) -> Void)?
    var onSearch: (() -> Void)?
    /// The tool bar's クイックメモ.
    var onQuickMemo: (() -> Void)?
    /// A finger on a link to a note (it is there: not in the trash, not gone).
    var onNoteLink: ((NoteLink) -> Void)?
    /// Only reading (the link viewer).
    let isViewer: Bool
    private var whenLaidOut: [() -> Void] = []
    /// The link screen's last choice (tests).
    var linkChosenForTesting: (NoteLink, String)?
    /// Tests: chooses instead of the link screen.
    var linkChooserForTesting: ((@escaping (NoteLink, String) -> Void) -> Void)?

    /// Runs `block` once the pages are laid out (now if they are).
    func whenReady(_ block: @escaping () -> Void) {
        if layout != nil { block() } else { whenLaidOut.append(block) }
    }

    // Search results shown in the note: highlighted on the page, stepped through with ◀︎ ▶︎.
    private var searchHits: [NoteSearch.Hit] = []
    private var searchIndex = 0
    private let searchHighlight = CAShapeLayer()
    private let searchBar = UIStackView()
    private let searchLabel = UILabel()
    private var pendingSearch: ([NoteSearch.Hit], Int)?
    /// A word from the home search, for when the pages are laid out.
    private var pendingQuery: String?
    /// The next results go to their first hit and leave the strip (the home search's word).
    private var jumpsToFirstHit = false

    /// Opened from the home search: the note as after searching `query` in the panel and closing
    /// it with ×: the strip at the bottom (the word, the count, ‹ ›), every match coloured, the
    /// first one gone to. Nothing found: nothing shows.
    func continueSearch(_ query: String) {
        guard layout != nil else {
            pendingQuery = query
            return
        }
        let panel = searchPanel ?? makeSearchPanel()
        panel.setQuery(query)
        jumpsToFirstHit = true
        panel.run(query)
    }

    /// Shows search hits: goes to hit `index`, highlights it, and offers ◀︎ / ▶︎ to step.
    func showSearchHits(_ hits: [NoteSearch.Hit], current index: Int) {
        guard layout != nil else {
            pendingSearch = (hits, index)
            return
        }
        searchHits = hits
        searchBar.superview?.isHidden = hits.isEmpty
        goToSearchHit(index)
    }

    private func goToSearchHit(_ index: Int) {
        guard !searchHits.isEmpty else { return }
        searchIndex = (index + searchHits.count) % searchHits.count
        searchLabel.text = "\(searchIndex + 1) / \(searchHits.count)"
        searchPanel?.setCurrent(searchIndex, scroll: true)
        let hit = searchHits[searchIndex]
        // By page id: page operations since the search do not send it to the wrong page.
        guard let page = note.toc.pages.firstIndex(where: { $0.id == hit.pageID }), let layout else { return }
        let frame = layout.pages[page].frame
        let k = frame.width / CGFloat(note.toc.pages[page].width)
        let target = hit.rects.reduce(CGRect.null) { $0.union($1) }
        let zoom = scrollView.zoomScale
        let y = (target.isNull ? frame.minY : frame.minY + target.midY * k - scrollView.bounds.height / zoom / 3)
        jumpedPage = hit.pageID
        scrollView.setContentOffset(snapped(CGPoint(x: scrollView.contentOffset.x, y: y * zoom + pagesDown)), animated: true)
        updateLoadedPages()
    }

    private func clearSearch() {
        searchHits = []
        searchMarks = [:]
        searchBar.superview?.isHidden = true
        searchHighlight.path = nil
    }

    // MARK: Search panel (iPad): out of the left edge; × leaves the strip at the bottom

    /// The panel (made the first time search is opened), and whether it is out.
    private(set) var searchPanel: SearchPanelView?
    private(set) var searchPanelShown = false
    /// The strip at the bottom while a search goes on with the panel closed.
    private(set) var searchStrip: SearchStripView?
    private(set) var searchStripShown = false
    /// Every match's coloured part, by page (what is drawn on the pages).
    private var searchMarks: [UUID: [CGRect]] = [:]
    /// How far the pages and the sub bar are moved right (the panel's width while it is out).
    private var pagesShift: CGFloat = 0
    private var subBarLeading: NSLayoutConstraint?

    var searchPanelWidth: CGFloat { min(SearchStyle.panelWidth, max(view.bounds.width - 320, 280)) }

    /// The tool bar's search button: the panel comes out (or goes back, as ×).
    func toggleSearchPanel() {
        if searchPanelShown { closeSearchPanel() } else { openSearchPanel(focus: searchHits.isEmpty) }
    }

    func openSearchPanel(focus: Bool) {
        let panel = searchPanel ?? makeSearchPanel()
        toolBarView.sideTool = .search
        guard !searchPanelShown else {
            if focus { panel.focus() }
            return
        }
        flushEdits()
        view.layoutIfNeeded()  // anything pending first (it would put the panel out at once)
        let width = searchPanelWidth
        panel.isHidden = false
        panel.frame = CGRect(x: -width, y: ChromeStyle.toolBarHeight, width: width, height: max(view.bounds.height - ChromeStyle.toolBarHeight, 0))
        panel.layoutIfNeeded()
        view.bringSubviewToFront(panel)
        searchPanelShown = true
        pagesShift = width
        subBarLeading?.constant = width
        if focus { panel.focus() }
        setSearchStrip(shown: false)
        ChromeStyle.animateSwitch({
            self.layoutSearch()
            self.view.layoutIfNeeded()
        })
    }

    /// ×: the panel goes back; the search goes on (the strip) while there is a word.
    func closeSearchPanel() {
        guard searchPanelShown, let panel = searchPanel else { return }
        searchPanelShown = false
        panel.field.resignFirstResponder()
        if toolBarView.sideTool == .search { toolBarView.sideTool = nil }
        pagesShift = 0
        subBarLeading?.constant = 0
        ChromeStyle.animateSwitch({
            self.layoutSearch()
            self.view.layoutIfNeeded()
        }, completion: { [weak self] in
            guard let self, !self.searchPanelShown else { return }
            panel.isHidden = true
        })
        setSearchStrip(shown: !panel.query.isEmpty)
    }

    /// "閉じる" in the strip: the search ends (the strip and the colours go).
    func endSearch() {
        if searchPanelShown { closeSearchPanel() }
        setSearchStrip(shown: false)
        searchPanel?.field.text = ""
        searchPanel?.run("")
        clearSearch()
    }

    private func makeSearchPanel() -> SearchPanelView {
        let panel = SearchPanelView(note: note)
        panel.isHidden = true
        panel.onClose = { [weak self] in self?.closeSearchPanel() }
        panel.onResults = { [weak self] hits, query in self?.searchResults(hits, query: query) }
        panel.onChoose = { [weak self] index in self?.goToSearchHit(index) }
        panel.onStep = { [weak self] step in self?.stepSearch(step) }
        view.addSubview(panel)
        searchPanel = panel
        return panel
    }

    private func makeSearchStrip() -> SearchStripView {
        let strip = SearchStripView()
        strip.isHidden = true
        strip.onEnd = { [weak self] in self?.endSearch() }
        strip.onReopen = { [weak self] in self?.openSearchPanel(focus: true) }
        strip.onStep = { [weak self] step in self?.stepSearch(step) }
        view.addSubview(strip)
        searchStrip = strip
        return strip
    }

    private func stepSearch(_ step: Int) {
        guard !searchHits.isEmpty else { return }
        // Nothing chosen yet: › goes to the first, ‹ to the last.
        if searchPanel?.current == nil { return goToSearchHit(step > 0 ? 0 : searchHits.count - 1) }
        goToSearchHit(searchIndex + step)
    }

    /// New results: every match coloured on the pages; none is gone to until one is chosen.
    private func searchResults(_ hits: [NoteSearch.Hit], query: String) {
        searchHits = hits
        searchIndex = 0
        var marks: [UUID: [CGRect]] = [:]
        for hit in hits { marks[hit.pageID, default: []] += hit.marks.isEmpty ? hit.rects : hit.marks }
        searchMarks = marks
        searchStrip?.show(query: query, count: hits.count)
        updateSearchHighlight()
        if jumpsToFirstHit {
            jumpsToFirstHit = false
            guard !hits.isEmpty, !searchPanelShown else { return }
            setSearchStrip(shown: true)
            goToSearchHit(0)
        }
    }

    private func setSearchStrip(shown: Bool) {
        guard shown != searchStripShown else { return }
        searchStripShown = shown
        layoutPageNumber()
        let strip = searchStrip ?? makeSearchStrip()
        if shown {
            strip.show(query: searchPanel?.query ?? "", count: searchHits.count)
            strip.isHidden = false
            view.bringSubviewToFront(strip)
            strip.frame = stripFrame(shown: false)
            strip.alpha = 0
        }
        UIView.animate(withDuration: shown ? 0.25 : 0.2, delay: 0, options: [shown ? .curveEaseOut : .curveEaseIn, .beginFromCurrentState]) {
            strip.frame = self.stripFrame(shown: shown)
            strip.alpha = shown ? 1 : 0
        } completion: { _ in
            if !self.searchStripShown { strip.isHidden = true }
        }
    }

    private func stripFrame(shown: Bool) -> CGRect {
        let height = SearchStyle.stripHeight + view.safeAreaInsets.bottom
        return CGRect(x: 0, y: view.bounds.height - (shown ? height : 0), width: view.bounds.width, height: height)
    }

    /// The panel and the strip in place (called in layout and inside their animations).
    private func layoutSearch() {
        if let panel = searchPanel {
            let width = searchPanelWidth
            panel.frame = CGRect(x: searchPanelShown ? 0 : -width, y: ChromeStyle.toolBarHeight,
                                 width: width, height: max(view.bounds.height - ChromeStyle.toolBarHeight, 0))
        }
        if let strip = searchStrip, searchStripShown { strip.frame = stripFrame(shown: true) }
        layoutPageNumber()
        let pages = pagesFrame
        for v in [metalView, scrollView, overlay.view] where v.frame != pages { v.frame = pages }
    }

    /// Where the pages are: under the bars, moved right of the search panel while it is out
    /// (as wide as ever: the zoom and the pages stay; their right part goes past the edge).
    private var pagesFrame: CGRect {
        let top = usesChrome ? ChromeStyle.barsHeight : 0
        return CGRect(x: pagesShift, y: top, width: view.bounds.width, height: max(view.bounds.height - top, 0))
    }

    /// CI: the search panel with a word typed and a match chosen (`search-open`), then closed
    /// to the strip (`search-closed`), or closing (`search-closing`: the screen as shown 0.04 s
    /// and 0.1 s in, whether search is still selected, and whether the panel is still there).
    private func runSearchDemo(_ demo: String) {
        chromeTapped(.search)
        guard let panel = searchPanel else { return }
        panel.field.text = "e"
        panel.run("e")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            panel.field.resignFirstResponder()
            if !self.searchHits.isEmpty { self.goToSearchHit(min(1, self.searchHits.count - 1)) }
            guard demo != "search-open" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, let window = self.view.window else { return }
                self.closeSearchPanel()
                guard demo == "search-closing" else { return }
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                var report = ""
                for (k, delay) in [0.04, 0.1].enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self else { return }
                        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
                        }
                        try? image.pngData()?.write(to: documents.appendingPathComponent("closing-\(k).png"))
                        report += "after \(delay)s: search selected \(self.toolBarView.sideTool == .search), "
                            + "panel out \(self.searchPanelShown), strip \(self.searchStripShown)" + "\n"
                        try? report.write(to: documents.appendingPathComponent("closing.txt"), atomically: true, encoding: .utf8)
                    }
                }
            }
        }
    }

    private func subBarLeadingConstraint(_ subBar: UIView) -> NSLayoutConstraint {
        let c = subBar.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        subBarLeading = c
        return c
    }

    // MARK: Detail (the … button)

    func showDetailMenu() {
        guard let button = toolBarView.buttons[.more] else { return }
        if presentedViewController != nil { return sideMenuClosed(.more) }
        flushEdits()
        toolBarView.sideTool = .more
        let page = currentPageIndex
        let menu = DetailMenu.show(from: button, note: note, page: page, by: self,
                                   copy: { [weak self] in self?.copyPage(page) },
                                   trash: { [weak self] in self?.trashPage(page) },
                                   makeMemos: { [weak self] in
                                       self?.sideMenuClosed(.more)
                                       self?.makeAIMemos()
                                   },
                                   showMemos: { [weak self] in
                                       self?.sideMenuClosed(.more)
                                       self?.showAIMemos()
                                   })
        menu.onClosed = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.presentedViewController == nil else { return }
                self.sideMenuClosed(.more)
            }
        }
    }

    /// "AIメモを作る": what it will send and about what it costs first, then, in the background,
    /// a memo of each page not looked at since it changed (`AIMemoMaker`; its band says how far).
    private func makeAIMemos() {
        guard !AIMemoMaker.shared.isMaking(note.id) else { return showNotice("AIメモを作っているところです") }
        let target = AIMemoSurvey.Target(id: note.id, url: note.url, title: note.title, modified: note.toc.modified)
        AIMemoAsk.ask([target], from: self)
    }

    /// "AIメモを見る": the note's memos, page by page.
    private func showAIMemos() {
        AIMemoViewController.show(note.toc, from: self) { [weak self] page in self?.showPage(page) }
    }

    /// "ページをコピー": as the page list's copy (kept 24 hours; "ページをペースト" adds it).
    func copyPage(_ index: Int) {
        guard note.toc.pages.indices.contains(index) else { return }
        flushEdits()
        PageClipboard.shared.copy(note.clipSource([index])) { [weak self] error in
            if let error {
                self?.present(ConfirmDialog(title: "コピーできませんでした", message: error.localizedDescription, action: nil), animated: true)
            } else {
                self?.showNotice("ページをコピーしました")
            }
        }
    }

    /// "ページをゴミ箱に移動": into the note's trash (as from the page list; kept 30 days), then
    /// the page next to it is shown (the one after, or before it for the last page).
    func trashPage(_ index: Int, done: (() -> Void)? = nil) {
        guard note.toc.pages.indices.contains(index) else { return }
        guard note.pageCount > 1 else {
            present(ConfirmDialog(title: "すべてのページはゴミ箱に入れられません", message: "ノートには1ページ以上が必要です。", action: nil),
                    animated: true)
            return
        }
        flushEdits()
        let id = note.toc.pages[index].id
        // Its ink is read first (kept for undo and the trash).
        note.loadInk(index) { [weak self] in
            guard let self, let index = self.note.toc.pages.firstIndex(where: { $0.id == id }) else { return }
            if self.note.trashPages([index]) {
                self.showPage(min(index, self.note.pageCount - 1))
                self.showNotice("ゴミ箱に移動しました")
            }
            done?()
        }
    }

    private lazy var noticeLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        label.backgroundColor = UIColor(white: 0.15, alpha: 0.9)
        label.textAlignment = .center
        label.layer.cornerRadius = 16
        label.clipsToBounds = true
        label.alpha = 0
        view.addSubview(label)
        return label
    }()

    /// The last notice shown (tests).
    private(set) var noticeForTesting: String?

    /// A short note at the bottom that goes by itself.
    private func showNotice(_ text: String) {
        noticeForTesting = text
        let label = noticeLabel
        label.text = text
        let width = label.sizeThatFits(CGSize(width: 600, height: 32)).width + 36
        label.frame = CGRect(x: pagesShift + (view.bounds.width - pagesShift - width) / 2,
                             y: view.bounds.height - view.safeAreaInsets.bottom - 32 - 80, width: width, height: 32)
        view.bringSubviewToFront(label)
        label.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.2) { label.alpha = 1 } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 1.4) { label.alpha = 0 }
        }
    }

    /// What the log should know about the screen: zoom, what kind of page is shown, how many pages.
    private var frameLogContext: String {
        var kind = "-"
        if let layout {
            let mid = (scrollView.contentOffset.y - pagesDown + scrollView.bounds.height / 2) / scrollView.zoomScale
            if let index = layout.pages.firstIndex(where: { $0.frame.maxY >= mid }), note.toc.pages.indices.contains(index) {
                kind = note.toc.pages[index].background.kind == .pdf ? "PDF" : "テンプレート"
            }
        }
        return String(format: "拡大 %.2f / 表示中のページ %@ / 全%dページ", scrollView.zoomScale, kind, note.pageCount)
    }

    /// The highlight follows the page on screen (called every frame).
    private func updateSearchHighlight() {
        guard !searchHits.isEmpty, let layout else {
            if searchHighlight.superlayer != nil {
                searchHighlight.path = nil
                searchHighlight.removeFromSuperlayer()
            }
            return
        }
        // The layer is in the view tree only while hits are shown (nothing extra to composite otherwise).
        if searchHighlight.superlayer == nil { overlay.view.layer.addSublayer(searchHighlight) }
        let t = canvasTransform()
        let path = UIBezierPath()
        func add(_ rects: [CGRect], page: Int, rounded: Bool) {
            guard layout.pages.indices.contains(page) else { return }
            let frame = layout.pages[page].frame
            let k = frame.width / CGFloat(note.toc.pages[page].width)
            for r in rects {
                let canvas = CGRect(x: frame.minX + r.minX * k, y: frame.minY + r.minY * k, width: r.width * k, height: r.height * k)
                let screen = CGRect(x: canvas.minX * t.scale + t.origin.x, y: canvas.minY * t.scale + t.origin.y,
                                    width: canvas.width * t.scale, height: canvas.height * t.scale)
                path.append(rounded ? UIBezierPath(roundedRect: screen.insetBy(dx: -3, dy: -2), cornerRadius: 3)
                                    : UIBezierPath(rect: screen.insetBy(dx: -1.5 * t.scale, dy: -1 * t.scale)))
            }
        }
        if searchPanel != nil {
            // Every match on the pages near the screen, coloured as in the list (iPad).
            let low = max(visibleRange.lowerBound - 1, 0), high = min(visibleRange.upperBound + 1, note.toc.pages.count - 1)
            if low <= high {
                for page in low...high {
                    if let rects = searchMarks[note.toc.pages[page].id] { add(rects, page: page, rounded: false) }
                }
            }
        } else {
            let hit = searchHits[searchIndex]
            guard let page = note.toc.pages.firstIndex(where: { $0.id == hit.pageID }) else { return }
            add(hit.rects, page: page, rounded: true)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        searchHighlight.path = path.cgPath
        CATransaction.commit()
    }
    /// Called once after the next frame is drawn (CI: time until a note is on screen).
    var onFirstFrame: (() -> Void)?

    // MARK: Tabs: the last picture shown first

    /// The tab's last picture (the canvas as it was when the tab was left), shown over the canvas
    /// from the very first frame until a sharp frame of its own is on screen.
    private var picture: UIView?
    private var pictureAsked = false
    private var pictureTransform: CanvasTransform?
    /// CI: the picture stays this long even once the canvas is sharp (for screenshots).
    static var pictureHoldForCI: TimeInterval = 0
    /// CI: the picture was taken away (by a sharp frame, a touch, or after a while).
    var onPictureGone: ((String) -> Void)?

    /// Leaving the note's tab: its PDF tiles go to the shelf, and the canvas (showing the last
    /// frame drawn) is returned to be shown first when the tab comes back (`showPicture`).
    func leave() -> UIView {
        if layout != nil { renderer.shelveTiles(noteID: note.id, pageIDs: layoutPageIDs) }
        dropPicture("left")
        return metalView
    }

    /// The tab shown again: its last picture (from `leave`) shown over the canvas until the
    /// canvas has drawn the same sharply. Not shown if the window's size changed meanwhile.
    @discardableResult
    func showPicture(_ view: UIView) -> Bool {
        loadViewIfNeeded()
        self.view.layoutIfNeeded()  // the canvas at its place under the bars
        guard view.bounds.size == metalView.bounds.size, view.bounds.width > 0 else { return false }
        picture?.removeFromSuperview()
        view.frame = metalView.frame
        view.autoresizingMask = []
        view.isUserInteractionEnabled = false
        self.view.insertSubview(view, aboveSubview: metalView)
        picture = view
        pictureAsked = false
        pictureTransform = nil
        // Never for long: something slow to draw shows as it comes after a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1.5, Self.pictureHoldForCI + 1)) { [weak self, weak view] in
            guard let self, let view, self.picture === view else { return }
            self.dropPicture("time")
        }
        return true
    }

    /// CI: the renderer whose frames `SwitchWatch` counts.
    var rendererWatchID: ObjectIdentifier { renderer.watchID }

    private func dropPicture(_ reason: String) {
        guard let picture else { return }
        picture.removeFromSuperview()
        self.picture = nil
        onPictureGone?(reason)
        onPictureGone = nil
    }

    /// Called once the visible pages are on screen, ink and PDF sharp.
    var onSharpFrame: (() -> Void)?

    private func checkSharpFrame() {
        guard let done = onSharpFrame, layout != nil, visibleInkPending.isEmpty, !inkWaits else { return }
        onSharpFrame = nil
        renderer.afterSharpFrame(done)
    }

    /// Runs `done` once the visible pages are on screen, sharp (also while another screen lies over
    /// this one), or after `seconds` whatever happens.
    func whenSharp(within seconds: TimeInterval, _ done: @escaping () -> Void) {
        var waits: (() -> Void)? = done
        let once: () -> Void = {
            let run = waits
            waits = nil
            run?()
        }
        let before = onSharpFrame
        onSharpFrame = {
            before?()
            once()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: once)
    }

    /// Every display frame while the picture shows: once the visible ink is loaded, ask for a
    /// sharp frame; scrolled or zoomed meanwhile, the picture goes at once.
    private func checkPicture() {
        guard picture != nil else { return }
        let t = canvasTransform()
        if let shown = pictureTransform, shown != t {
            dropPicture("moved")
            return
        }
        pictureTransform = t
        guard !pictureAsked, visibleInkPending.isEmpty else { return }
        pictureAsked = true
        let asked = CACurrentMediaTime()
        renderer.afterSharpFrame { [weak self] in
            guard let self else { return }
            let wait = Self.pictureHoldForCI - (CACurrentMediaTime() - asked)
            if wait > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.dropPicture("sharp") }
            } else {
                self.dropPicture("sharp")
            }
        }
    }

    // Pull past the last page to add a page.
    private let pullSlider = TuningSlider(title: "追加の引っ張り", range: 30...240, value: 90, format: "%.0f", identifier: "pullToAdd")
    /// The tabs' width when two do not fit (part of their usual width).
    private let narrowTabSlider = TuningSlider(title: "狭い時のタブ幅", range: 0.3...1, value: 0.6, format: "%.2f",
                                               identifier: "narrowTabWidth")
    private let pullLabel = UILabel()
    private var pullArmed = false

    /// Hands unfinished changes to the note now (the app goes to the background, export, ...).
    func flushEdits() {
        if selection != nil { commitSelection() }
        syncToNote()
    }

    /// The note's tab is being closed: what is typed, selected or just written goes into the note.
    func finishForClosing() {
        if textEditor != nil { endTextEditing() }
        flushEdits()
    }

    /// The page gone to last (page list, search, a link, a page added), until the note is scrolled
    /// by hand: it is the current one, though it may not come as far as the middle.
    private var jumpedPage: UUID?

    /// The page in the middle of the screen. In a note whose first or last page does not reach
    /// the middle when scrolled all the way there (low pages), the place looked at goes towards
    /// that end near it (`PagePlacement.look`).
    var currentPageIndex: Int {
        if let jumpedPage, let index = note.toc.pages.firstIndex(where: { $0.id == jumpedPage }) { return index }
        let zoom = max(scrollView.zoomScale, 0.0001)
        let down = pagesDown
        let middle = pageIndex(atY: (scrollView.contentOffset.y - down + (scrollView.bounds.height + (down > 0 ? topCovered : 0)) / 2) / zoom)
        let height = scrollView.bounds.height - topCovered
        let range = scrollView.contentSize.height - height
        // (A point or less: every page is in the window.)
        guard range > 1, height > 0, let count = layout?.pages.count, count > 1 else { return middle }
        let top = pageIndex(atY: height / 2 / zoom) > 0
        let bottom = pageIndex(atY: (range + height / 2) / zoom) < count - 1
        guard top || bottom else { return middle }
        let scrolled = min(max(scrollView.contentOffset.y + topCovered, 0), range)
        let look = PagePlacement.look(scrolled: scrolled, range: range, height: height, top: top, bottom: bottom)
        return pageIndex(atY: (scrolled + look * height) / zoom)
    }

    private func currentPageSize() -> CGSize {
        let page = note.toc.pages[min(currentPageIndex, note.pageCount - 1)]
        return CGSize(width: page.width, height: page.height)
    }

    /// Inserts a page with the template `item` at `index` (a paper at the current page's size, a
    /// PDF or picture template at its own; see `TemplateLibrary.pageSize`).
    /// The new page's tiles (ruled lines, PDF) are drawn first, for everything the scroll will
    /// pass over and stop on; only then does the smooth scroll start, so nothing appears late
    /// during the animation. (Stops waiting after 0.6 s whatever happens.)
    func insertPage(_ item: TemplateLibrary.Item, at target: Int) {
        FrameLog.shared.begin("メニューからページを挿入")
        let index = min(max(target, 0), note.pageCount)
        let size = TemplateLibrary.shared.pageSize(of: item, current: currentPageSize())
        note.insertPage(template: TemplateLibrary.shared.noteTemplate(item), size: size, at: index)
        scrollToInserted(index)
    }

    /// "現在のテンプレート": a page with the current page's paper only, at `target`.
    func insertPaperCopy(at target: Int) {
        FrameLog.shared.begin("今のページの紙でページを挿入")
        let index = note.insertPaperCopy(of: currentPageIndex, at: target)
        scrollToInserted(index)
    }

    /// Goes to the page just put in at `index`, once its tiles are drawn (see `insertPage`).
    func scrollToInserted(_ index: Int) {
        guard let layout, layout.pages.indices.contains(index) else { return }
        let zoom = max(scrollView.zoomScale, 0.0001)
        let size = CGSize(width: scrollView.bounds.width / zoom, height: scrollView.bounds.height / zoom)
        let from = CGRect(origin: CGPoint(x: scrollView.contentOffset.x / zoom, y: (scrollView.contentOffset.y - pagesDown) / zoom), size: size)
        let to = CGRect(origin: CGPoint(x: from.minX, y: layout.pages[index].frame.minY), size: size)
        let level = PDFTileCache.level(forPixelsPerUnit: zoom * screenScale)
        var started = false
        func start(_ ready: Bool) {
            guard !started else { return }
            started = true
            FrameLog.shared.mark(ready ? "タイル準備完了・スクロール開始" : "タイル準備が間に合わず（0.6秒）・スクロール開始")
            onInsertScrollStart?(ready)
            showPage(index, animated: true)
        }
        FrameLog.shared.mark("挿入した・タイルを準備")
        renderer.prepareTiles(region: from.union(to), level: level) { start(true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { start(false) }
    }

    /// "ページをペースト": the copied pages go in at `target`, in their order.
    func pastePages(at target: Int) {
        flushEdits()
        PageClipboard.shared.read(known: note.attachmentHashes) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let copied):
                let index = min(max(target, 0), self.note.pageCount)
                guard self.note.paste(copied.clip, pdfs: copied.pdfs, at: index) > 0 else { return }
                self.showPage(index, animated: true)
            case .failure:
                let alert = UIAlertController(title: "ペーストできませんでした", message: nil, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(alert, animated: true)
            }
        }
    }

    /// Tests: called when the scroll to an inserted page starts (true: its tiles were ready).
    var onInsertScrollStart: ((Bool) -> Void)?

    private let scrollView = UIScrollView()
    /// "40 / 79" while the note is scrolled by hand (not in the link viewer).
    private let pageNumber = PageNumberView()

    /// The note is being left: the page number goes at once (it is not in the picture that fades).
    func hidePageNumber() { pageNumber.hide() }

    private func layoutPageNumber() {
        let strip = searchStripShown ? SearchStyle.stripHeight + view.safeAreaInsets.bottom : 0
        pageNumber.place(left: pagesShift, bottom: view.bounds.height - strip)
    }

    /// What covers the top of the pages (the link viewer's buttons; 0 in the editor): the first
    /// page starts below it and the scroll bar runs below it; scrolled, the pages pass under it.
    /// Fixed in points: the same at every zoom, size and orientation.
    var topCovered: CGFloat = 0 {
        didSet {
            guard topCovered != oldValue, isViewLoaded else { return }
            updateZoomOutLimit()
            centerContent()
            if scrollView.contentOffset.y < -topCovered { scrollView.contentOffset.y = -topCovered }
        }
    }
    private let contentView = UIView()
    private lazy var renderer: NoteRenderer = {
        guard let renderer = NoteRenderer() else { fatalError("Metal is not available") }
        return renderer
    }()
    /// The note is drawn into this view by the render thread.
    private var metalView: MetalCanvasView { renderer.view }
    /// The ink model (strokes, live stroke, prediction) drawn by the renderer.
    private var inkView: InkScene { renderer.scene }
    private var displayLink: CADisplayLink?
    private var layout: PDFLayout?
    private var layoutWidth: CGFloat = 0
    /// Page ids in layout order (to follow pages through inserts, moves and deletes).
    private var layoutPageIDs: [UUID] = []

    private let modeler = InkModeler()
    private let input = PencilStrokeRecognizer(target: nil, action: nil)
    private var appliedDebugOptions = false

    // Tools and history
    private var tool: Tool = .pen {
        // Switching tools puts any lasso selection down.
        didSet {
            if tool != oldValue, textEditor != nil { endTextEditing() }
            if tool != oldValue, selection != nil { commitSelection() }
            if tool != oldValue {
                // Kept: the app opens with the tool last used.
                PenSettings.shared.setTool([Tool.pen, .eraser, .lasso].firstIndex(of: tool) ?? 0)
                chromeWritingTool = Self.chromeTool(for: tool)
                updateChrome()
            }
        }
    }

    // MARK: - Goodnotes-like bars (iPad): tool bar and sub bar over the pages

    /// The tool bar and the sub bar (iPad); the iPhone keeps its small floating bar.
    let toolBarView = ToolBarView()
    private var subBarView: SubBarView?
    /// The sub bar (the pen's colour strip) shown: hidden in the first frame of going back to
    /// the home screen (the rest of the note screen then fades out as it is).
    var showsColourStrip = true {
        didSet { subBarView?.isHidden = !showsColourStrip }
    }
    /// The sub bar with its contents laid out for the window now (before the screen fades in).
    func layOutBars() {
        subBarView?.setNeedsLayout()
        subBarView?.layoutIfNeeded()
    }
    private var usesChrome: Bool { !viewingOnly }
    // The eraser's size (screen points across: `PenSettings.eraserDiameters`), the pen's widths
    // and colours: `PenSettings` (the same in every window).
    /// A pen-up waits: what waits for the stroke being written to end (a tab switch).
    private var afterPenUp: [() -> Void] = []

    /// The writing tool selected in the tool bar (pen, eraser, lasso, or one that does nothing
    /// yet: text box, image, laser, sticker).
    private var chromeWritingTool: ChromeTool = .pen
    /// Read only (the tool bar's 読む専用モード): nothing is written; the writing tools are hidden.
    private(set) var readingMode = false

    static func chromeTool(for tool: Tool) -> ChromeTool {
        switch tool {
        case .pen: return .pen
        case .eraser: return .eraser
        case .lasso: return .lasso
        case .text: return .textBox
        }
    }

    private func setTool(_ newTool: Tool) {
        tool = newTool
        chromeWritingTool = Self.chromeTool(for: newTool)
        toolSwitch.selectedSegmentIndex = [Tool.pen, .eraser, .lasso].firstIndex(of: newTool) ?? 0
        updateChrome()
    }

    /// Read only on or off (after the stroke being written, if any).
    private func setReadingMode(_ on: Bool) {
        guard on != readingMode else { return }
        if isWriting { return whenPenUp { [weak self] in self?.setReadingMode(on) } }
        if on, selection != nil { commitSelection() }
        readingMode = on
        input.isEnabled = !on
        selectionPan.isEnabled = !on
        // The Pencil then does what a finger does: scrolls, and goes back to fit width with a
        // double tap.
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let touchTypes = on ? fingers + [NSNumber(value: UITouch.TouchType.pencil.rawValue)] : fingers
        scrollView.panGestureRecognizer.allowedTouchTypes = touchTypes
        doubleTapToFit.allowedTouchTypes = touchTypes
        if UserDefaults.standard.bool(forKey: "FlowNoteFingerDraws") {
            // CI: two fingers scroll while one draws; when nothing draws, one scrolls.
            scrollView.panGestureRecognizer.minimumNumberOfTouches = on ? 1 : 2
        }
        if on { setPullArmed(false) }
        toolBarView.readOnly = on
        updateHistoryButtons()
        updateChrome()
    }

    /// Nothing of a switch of tool is animated (`takeTools`).
    private var switchesAtOnce = false

    /// The tool chosen on `other` (the screen this one takes the place of, or comes back from), at
    /// once: the bars look the same before and after. (Widths and colours are the same everywhere.)
    func takeTools(of other: InkNoteViewController) {
        guard usesChrome, other.usesChrome else { return }
        loadViewIfNeeded()
        switchesAtOnce = true
        defer { switchesAtOnce = false }
        if tool != other.tool { setTool(other.tool) }
        if chromeWritingTool != other.chromeWritingTool {
            chromeWritingTool = other.chromeWritingTool
            updateChrome()
        }
        if toolBarView.rulerShown != other.toolBarView.rulerShown { toolBarView.rulerShown = other.toolBarView.rulerShown }
    }

    /// The tool bar's selection and the sub bar's contents for the current tool.
    private func updateChrome() {
        guard usesChrome, let subBarView else { return }
        // A different writing tool: the switch is animated (as Goodnotes); the tool itself is
        // in use at once (the Pencil writes with it during the animation).
        let animated = !switchesAtOnce && toolBarView.writingTool != chromeWritingTool
        toolBarView.setWritingTool(chromeWritingTool, animated: animated)
        if readingMode {
            subBarView.setItems(SubBarItems.note("読む専用モード（書けません）"), animated: animated)
            return
        }
        guard chromeWritingTool == Self.chromeTool(for: tool) else {
            // Nothing to set for it yet: the sub bar keeps only undo / redo.
            subBarView.setItems([], animated: animated)
            return
        }
        switch tool {
        case .pen:
            // The pen's bar follows the settings itself (`PenSettings.changed`): made once.
            guard !(subBarView.content is PenBarView) else { return }
            subBarView.setContent(PenBarView(presenter: { [weak self] in self }), animated: animated)
        case .eraser:
            subBarView.setItems(SubBarItems.eraser(sizes: PenSettings.eraserDiameters.count, selected: PenSettings.shared.eraserSize,
                                                   onSize: { i in PenSettings.shared.setEraserSize(i) },
                                                   onKind: { [weak self] source in self?.openEraserKind(from: source) }),
                                animated: animated)
        case .lasso:
            subBarView.setItems([], animated: animated)  // nothing to set: only undo / redo
        case .text:
            let bar = (subBarView.content as? TextBarView) ?? TextBarView()
            bar.onChange = { [weak self] change in self?.applyTextStyle(change) }
            bar.onFont = { [weak self] source in self?.openFontPicker(from: source) }
            if subBarView.content !== bar { subBarView.setContent(bar, animated: animated) }
            updateTextBar()
        }
    }

    func chromeTapped(_ item: ChromeTool) {
        switch item {
        case .pen: setTool(.pen)
        case .eraser: setTool(.eraser)
        case .lasso: setTool(.lasso)
        case .textBox: setTool(.text)
        case .image:
            // The photo picker; the tool in use stays (shown selected while the picker is open).
            chromeWritingTool = item
            updateChrome()
            pickImage()
        case .laser, .sticker:
            // Not working yet: only selected.
            chromeWritingTool = item
            updateChrome()
        case .ruler:
            toolBarView.rulerShown.toggle()  // shown or not (look only for now)
        case .readOnly:
            setReadingMode(!readingMode)
        case .more:
            showDetailMenu()
        case .search:
            toggleSearchPanel()
        case .quickMemo:
            onQuickMemo?()
        case .pageList, .export, .addPage:
            // One of the left / right tools is selected (the writing tool stays) while its menu
            // or screen is open (the existing screens for now): `sideMenuClosed` takes it off.
            toolBarView.sideTool = item
            switch item {
            case .pageList: onShowPageList?()
            case .export: showExportMenu()
            case .addPage: showAddPagePanel()
            default: break
            }
        }
    }

    /// CI: the window as shown on screen now, animations included (their presentation
    /// state), saved to Documents as `<name>.png`, with the time since `start` in `<name>.txt`.
    private func saveShownScreen(_ name: String, since start: CFTimeInterval) {
        guard let window = view.window else { return }
        let elapsed = CACurrentMediaTime() - start
        let layer = window.layer.presentation() ?? window.layer
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { context in
            layer.render(in: context.cgContext)
        }
        // Encoded and written off the main thread: the next frame (0.1 s later) is not delayed.
        DispatchQueue.global(qos: .utility).async {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? image.pngData()?.write(to: documents.appendingPathComponent("\(name).png"))
            try? String(format: "%.3f s", elapsed).write(to: documents.appendingPathComponent("\(name).txt"),
                                                         atomically: true, encoding: .utf8)
        }
    }

    /// CI: the window made as narrow as half the screen (Split View) or its width changing, as
    /// the system does it (the window's frame).
    /// - `tuning-wide`, `tuning-narrow-top`, `tuning-narrow-bottom`: the tuning panels open,
    ///   their rows scrolled to the top or the end.
    /// - `resize`: the width going back and forth between the screen's and half of it (as a
    ///   Split View divider dragged), then kept changing a little around 700 (the divider held
    ///   but moving: still resizing, never settled) for screenshots taken meanwhile; 25 s in
    ///   all. The frames drawn meanwhile without any PDF tile are counted (`resize.txt`).
    private func runWindowDemo(_ demo: String) {
        guard let window = view.window else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let screen = window.bounds.size
        // The tuning panels: in a window as high as an 11-inch iPad's in landscape (820), whole
        // width or half of it (Split View); the simulator's screen is higher.
        let full = demo.hasPrefix("tuning-") ? CGSize(width: screen.width, height: min(screen.height, 820)) : screen
        let half = CGSize(width: (full.width * 0.49).rounded(), height: full.height)
        if demo.hasPrefix("tuning-") {
            window.frame = CGRect(origin: .zero, size: demo.contains("narrow") ? half : full)
            tuningPanels.forEach { $0.isHidden = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let panels = self?.tuningPanelViews else { return }
                let end = demo.hasSuffix("bottom")
                panels.left.scroll(toEnd: end)
                panels.right.scroll(toEnd: end)
                let text = "tuning \(demo): left \(panels.left.frame) scrolls \(panels.left.scrolls), right \(panels.right.frame) scrolls \(panels.right.scrolls)"
                try? text.write(to: documents.appendingPathComponent("\(demo).txt"), atomically: true, encoding: .utf8)
            }
            return
        }
        let start = CACurrentMediaTime()
        TileWatch.shared.start()
        var log = ""
        var lastLog = -1.0
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            let t = CACurrentMediaTime() - start
            guard t < 25 else {
                window.frame = CGRect(origin: .zero, size: full)
                return timer.invalidate()
            }
            // Back and forth every 3 s, slowing at the ends (as a finger), twice; then around 700.
            let width: CGFloat
            if t < 6 {
                let k = (1 - cos(t / 3 * 2 * .pi)) / 2
                width = (full.width - (full.width - half.width) * k).rounded()
            } else if t < 7 {
                width = (full.width + (700 - full.width) * CGFloat(t - 6)).rounded()
            } else {
                width = (700 + 12 * sin((t - 7) * 2 * .pi * 2)).rounded()
            }
            window.frame = CGRect(origin: .zero, size: CGSize(width: width, height: full.height))
            window.layoutIfNeeded()
            if t - lastLog >= 0.25 {
                lastLog = t
                let counts = TileWatch.shared.counts
                log += String(format: "%.2f s: asked %.0f, window %.0f, pages %.0f, frames %d, without PDF %d\n", t, width,
                              window.bounds.width, self?.metalView.bounds.width ?? -1, counts.frames, counts.white)
                try? log.write(to: documents.appendingPathComponent("resize.txt"), atomically: true, encoding: .utf8)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// CI: `pen-narrow-<width>[-dropdown]`: the sub bar's width.
    private static var demoSubBarWidth: CGFloat? {
        guard let demo = UserDefaults.standard.string(forKey: "FlowNoteDemoTabs"), demo.hasPrefix("pen-narrow-"),
              let width = Double(demo.dropFirst("pen-narrow-".count).prefix { $0.isNumber }) else { return nil }
        return CGFloat(width)
    }

    /// CI screenshots of the pen's sub bar (look only): the second width dashed and the third
    /// dotted (`pen-styles`), their stroke settings open (`pen-stroke`; `pen-stroke-short`: in a
    /// popover 150 high, as in a short window, scrolled to the end), the selected colour's
    /// picker open (`pen-picker`), a colour tapped (`pen-press`: the screen saved as shown at
    /// several times), narrow (`pen-narrow-<width>`, with `-dropdown`: the widths' dropdown).
    private func runPenDemo(_ demo: String) {
        let settings = PenSettings.shared
        settings.selectSlot(1)
        settings.setStyle(.dashed)
        settings.selectSlot(2)
        settings.setStyle(.dotted)
        settings.selectSlot(1)
        if demo == "pen-styles" {
            // Two added colours (after the seven first ones).
            settings.addColor(SIMD3(0.2, 0.7, 0.75))
            settings.addColor(SIMD3(0.55, 0.35, 0.2))
            settings.selectColor(InkColors.defaultIndex)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, let bar = self.subBarView?.content as? PenBarView else { return }
            switch demo {
            case "pen-stroke": bar.demoOpenStrokeSettings()
            case "pen-stroke-short": bar.demoOpenStrokeSettings(height: 150)
            case "pen-picker": bar.demoOpenPicker()
            case "pen-thick-dotted": bar.demoThickest(.dotted)
            case "pen-thick-dashed": bar.demoThickest(.dashed)
            case "pen-draw":
                // Written as with the Pencil: a solid, a dashed and a dotted line, a dashed wave,
                // then the eraser across the dashed and dotted lines (the pattern stays put).
                var time: TimeInterval = 1
                func write(_ points: [CGPoint]) {
                    self.handle(.down, [.init(location: points[0], time: time)])
                    for p in points.dropFirst().dropLast() {
                        time += 1 / 240
                        self.handle(.move, [.init(location: p, time: time)])
                    }
                    time += 1 / 240
                    self.handle(.up, [.init(location: points[points.count - 1], time: time)])
                    time += 0.5
                }
                func line(_ y: CGFloat) -> [CGPoint] { (0...120).map { CGPoint(x: 120 + CGFloat($0) * 5, y: y) } }
                for (slot, y) in [(0, 380), (1, 440), (2, 500)] as [(Int, CGFloat)] {
                    settings.selectSlot(slot)
                    write(line(y))
                }
                settings.selectSlot(1)
                write((0...120).map { CGPoint(x: 120 + CGFloat($0) * 5, y: 580 + sin(CGFloat($0) / 8) * 30) })
                self.setTool(.eraser)
                write((0...40).map { CGPoint(x: 400, y: 420 + CGFloat($0) * 2.5) })
                self.setTool(.pen)
            case "pen-press":
                let start = CACurrentMediaTime()
                bar.demoTap(color: 0)
                for delay in [0.05, 0.15, 0.27, 0.4, 0.6, 1.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.saveShownScreen("press-\(delay)", since: start)
                    }
                }
            default:
                if demo.hasSuffix("-dropdown") { bar.demoOpenDropdown() }
            }
        }
    }

    // MARK: - Export

    /// The tool bar's export button: a bubble with "このページを書き出す" and "すべてを書き出す",
    /// either of which opens the export screen. The button stays selected until both are gone.
    func showExportMenu() {
        flushEdits()
        guard let button = toolBarView.buttons[.export], presentedViewController == nil else { return sideMenuClosed(.export) }
        let menu = ExportMenu.show(from: button, by: self, page: { [weak self] in
            guard let self else { return }
            self.showExport(pages: [self.currentPageIndex])
        }, all: { [weak self] in
            self?.showExport(pages: nil)
        })
        AddPageFlow.closing(menu) { [weak self] in self?.exportClosed() }
    }

    /// The export screen for these pages (nil: all of them), in the middle of the window.
    @discardableResult
    func showExport(pages: [Int]?) -> ExportViewController? {
        flushEdits()
        guard presentedViewController == nil else { return nil }
        let screen = ExportViewController(note: note, pages: pages)
        AddPageFlow.closing(screen) { [weak self] in self?.exportClosed() }
        present(screen, animated: true)
        return screen
    }

    private func exportClosed() {
        // The menu's choice opens the screen: the button stays selected until it is gone.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            self.sideMenuClosed(.export)
        }
    }

    /// A left / right tool's menu or screen was closed (any way): it is no longer selected.
    func sideMenuClosed(_ tool: ChromeTool) {
        if toolBarView.sideTool == tool { toolBarView.sideTool = searchPanelShown ? .search : nil }
    }

    /// A stroke is being written (the Pencil is down).
    var isWriting: Bool { inkView.live != nil }

    /// Runs `action` now, or once the stroke being written has ended (a tab switched while
    /// writing never loses the stroke).
    func whenPenUp(_ action: @escaping () -> Void) {
        if inkView.live == nil { action() } else { afterPenUp.append(action) }
    }
    private let toolSwitch = UISegmentedControl(items: ["ペン", "消しゴム", "投げ縄"])
    private var penColor: SIMD3<Float> { PenSettings.shared.color }
    private var penColorIndex: Int { PenSettings.shared.selectedColor }
    private var colorButtons: [UIButton] = []

    // Lasso: circle, move, transform block, cut and paste
    private let overlay = SelectionOverlay()
    private var selection: InkSelection? {
        didSet {
            inkView.selection = selection?.render
            // Its pictures stay in the note while it is held (saves do not take their files away).
            note.images.held = Set(selection?.strokes.compactMap(\.element?.image) ?? [])
            selectedElementOriginal = nil
            updateHistoryButtons()
            updateTextBar()
        }
    }
    private var lassoPoints: [CGPoint]?
    /// What was copied or cut, in this note or another (`InkClipboard`), at this editor's scale.
    private var clipboard: [InkStroke] {
        get { InkClipboard.shared.strokes(unitsPerPoint: canvasPerPoint(page: activePage), images: note.images) }
        set { InkClipboard.shared.set(newValue, unitsPerPoint: canvasPerPoint(page: activePage), images: note.images) }
    }
    private var pasteCanvasPoint: CGPoint?
    private var pencilManipulating = false
    private enum Manipulation {
        case move(start: CGPoint, startTransform: CGAffineTransform)
        case scale(anchor: CGPoint, startDistance: CGFloat, startTransform: CGAffineTransform)
        case rotate(center: CGPoint, startAngle: CGFloat, startTransform: CGAffineTransform)
        /// A text box's left (0) or right (1) edge: its own width.
        case side(edge: Int, start: PageElement)
    }
    private var manipulation: Manipulation?
    /// Turning: the quarter turn (0-3: 0°, 90°, 180°, 270° to the page) the selection is held at.
    private var rotationSnap: Int?
    /// Within this of level or upright, a turn is held there.
    static let rotationSnapAngle: CGFloat = 5 * .pi / 180
    private var rotationSnapFeedbacks = 0
    /// Writing in a text box (the text tool).
    private var textEditor: TextBoxEditor?
    /// Writing in a text box: the box shown and handled as when it is held (frame, side and turn
    /// handles, the bar) while it is written in; never put on the page or drawn by the renderer
    /// (the text view shows the text).
    private var editingSelection: InkSelection?
    /// What the handles and the bar act on: the selection, or the box being written in.
    private var held: InkSelection? { selection ?? editingSelection }
    /// The keyboard's frame on the screen (nil: none out).
    private var keyboardScreenFrame: CGRect?
    /// Room added under the last page while writing near it (points), so the line written on can
    /// come above the keyboard.
    private var keyboardInset: CGFloat = 0
    /// Where the note is scrolling to, to bring the caret's line above the keyboard.
    private var caretScrollTarget: CGFloat?
    /// The caret's line is kept this far above the keyboard (points).
    static let keyboardGap: CGFloat = 16
    /// The Pencil touched down with the text tool here (a tap there makes or picks a text box).
    private var textPencilStart: CGPoint?
    /// This touch only ended writing or put a selection down: it makes no new text box.
    private var textTapConsumed = false
    /// The Pencil's touch that ended writing in a text box (ignored until it is lifted).
    private var endedTextWithThisTouch = false
    /// Selecting text with a finger (PDF pages, text boxes), as in Safari (see `TextSelectionView`).
    let textSelection = TextSelectionView()
    /// PDF pages' text and web links, read in the background (by page, for the layout of
    /// `pdfTextsGeneration`).
    private var pdfTexts: [Int: PDFText] = [:]
    private var pdfTextsRequested: Set<Int> = []
    private var pdfTextsGeneration = -1
    private var boxTexts: [ObjectIdentifier: BoxText] = [:]
    /// When the finger of the tap now ending touched down (`tappedCanvas`).
    private var tapTouchBegan: TimeInterval = 0
    /// Where it was put down: on the selected text (or its handles), elsewhere.
    private var tapPlace = TextSelectionView.Place.nothingSelected
    /// Web links opened (or, CI, only noted) and text copied, in order.
    private(set) var openedLinksForTesting: [URL] = []
    private(set) var copiedTextsForTesting: [String] = []
    /// Tests: writing ends without going back to the pen.
    private var keepToolWhenWritingEnds = false
    /// A text box or picture held as a block: the stroke it was taken from.
    private var selectedElementOriginal: InkStroke?
    private let selectionPan = UIPanGestureRecognizer()
    private let tapToCommit = UITapGestureRecognizer()
    private let longPressToPaste = UILongPressGestureRecognizer()
    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private var eraserSnapshot: [InkStroke]?
    private var eraserChanged = false
    private var lastEraserCenter: CGPoint?
    private let eraserCursor = CAShapeLayer()

    // Tuning (page units: 1000 = width of the widest page)
    /// The sub bar's width marks: their thickness is the pen's width times this.
    private let penIconRatioSlider = TuningSlider(title: "太さアイコン比", range: 0.3...2, value: 1, format: "%.2f",
                                                  identifier: "penIconRatio")
    /// How much thicker the pen writes on a page as tall as A4 (a slide: 1, as set). Read at each
    /// stroke's start, so it holds from the next stroke, in every tab.
    private let portraitScaleSlider = TuningSlider(title: "A4の太さ倍率", range: 1...2, value: 1.333, format: "%.2f",
                                                   identifier: "penPortraitScale")
    /// The pen's width on a page of this shape, by what is set: 1 up to 4:3 landscape, the
    /// slider's from A4 portrait on, straight between them.
    static func penScale(on page: CGSize) -> CGFloat {
        guard page.width > 0 else { return 1 }
        let saved = UserDefaults.standard.object(forKey: TuningSlider.key("penPortraitScale")) as? Double
        let k = CGFloat(saved ?? 1.333), slide: CGFloat = 0.75, portrait: CGFloat = 1.414
        let r = min(max(page.height / page.width, slide), portrait)
        return 1 + (k - 1) * (r - slide) / (portrait - slide)
    }
    /// On (at first): the new scratch-out rule (`ScribbleJudge`); off: the one before, with the
    /// values below. Read at each stroke's end, so it holds from the next stroke, in every tab.
    private let newRuleToggle = TuningToggle(title: "新しいゴシゴシ判定", isOn: true, identifier: "scribbleNewRule", titleWidth: 124)
    static var usesNewScribbleRule: Bool {
        let defaults = UserDefaults.standard, key = TuningSlider.key("scribbleNewRule")
        return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }
    /// The new rule keeps the long line under a dot or small circle up to this size (mm on A4,
    /// 210 wide; 0: erases it). Read at each stroke's end too.
    private let dotSizeSlider = TuningSlider(title: "点を守る大きさ", range: 0...12, value: 5.46, format: "%.1f", identifier: "scribbleDotSize")
    private let dotSizeNote = makeTuningNote("長い線の上の、これより小さい丸や点では消しません（mm）")
    /// The same in the rule's units (1000 = the page's width).
    static var scribbleDotSide: Double {
        let saved = UserDefaults.standard.object(forKey: TuningSlider.key("scribbleDotSize")) as? Double
        return (saved ?? 5.46) / 0.21
    }
    /// Only the rows of the rule in use are shown.
    private func showScribbleRows() {
        let new = newRuleToggle.isOn
        for row in [dotSizeSlider, dotSizeNote] as [UIView] { row.isHidden = !new }
        for row in [swingsSlider, inkCrossSlider, speedSlider, densitySlider, scribbleAreaSlider, turnsToggle] as [UIView] { row.isHidden = new }
    }
    private let swingsSlider = TuningSlider(title: "ゴシゴシ折返し", range: 1...10, value: 3, format: "%.0f", identifier: "scribbleSwings")
    private let inkCrossSlider = TuningSlider(title: "インク通過", range: 1...10, value: 5, format: "%.0f", identifier: "scribbleInkCrossings")
    /// Minimum scribble pace: reversals per second (independent of size and zoom).
    private let speedSlider = TuningSlider(title: "ゴシゴシ速さ", range: 0...12, value: 3, format: "%.1f", identifier: "scribbleSpeed")
    /// Maximum spacing between swings, relative to the swing height.
    private let densitySlider = TuningSlider(title: "ゴシゴシ密度", range: 0.2...1.5, value: 0.6, format: "%.2f", identifier: "scribbleDensity")
    private var strokeStartTime: TimeInterval = 0
    /// Raw Pencil positions of the stroke being written (scribble detection uses these).
    private var liveRaw: [CGPoint] = []
    /// The same with time and pressure, and the modeler's scale when the stroke began (cutting
    /// the hook at the end models the stroke again from these).
    private var liveUnitsPerPoint: CGFloat = 1
    /// Hooks of the stroke being written (nil when off): its samples with pressure, how many
    /// were cut at its start, and the modeler state saved before the last sample with pressure.
    private var hookTracker: PenHookTrim.Tracker?
    private var hookStart = 0
    private var headDecided = true
    private var savedIndex: Int?
    private var savedPointCount = 0
    // Hooks: the flick at the end (and start) of a stroke. 0 = off, strokes exactly as before.
    /// The gap between pages, in page units (1000 = page width); Goodnotes leaves about 11.
    private let pageGapSlider = TuningSlider(title: "ページの間隔", range: 0...40, value: Float(PDFLayout.defaultGap), format: "%.0f",
                                             identifier: "pageGap")
    /// The pages' shadow (screen points; defaults measured on Goodnotes screenshots).
    private let shadowOpacitySlider = TuningSlider(title: "影の濃さ", range: 0...0.6, value: Float(PageShadow.Settings.goodnotes.opacity),
                                                   format: "%.2f", identifier: "shadowOpacity")
    private let shadowBlurSlider = TuningSlider(title: "影のぼかし", range: 0.5...8, value: Float(PageShadow.Settings.goodnotes.sigma),
                                                format: "%.1f", identifier: "shadowBlur")
    private let shadowOffsetSlider = TuningSlider(title: "影のずれ", range: 0...6, value: Float(PageShadow.Settings.goodnotes.offset),
                                                  format: "%.2f", identifier: "shadowOffset")
    private var shadowSettings: PageShadow.Settings {
        PageShadow.Settings(opacity: CGFloat(shadowOpacitySlider.value), sigma: CGFloat(shadowBlurSlider.value),
                            offset: CGFloat(shadowOffsetSlider.value))
    }
    /// How many pages (of the tallest) fit in the height when zoomed out all the way (Goodnotes: 1.13).
    private let zoomOutPagesSlider = TuningSlider(title: "縮小の限界(枚)", range: 1...3, value: 1.13, format: "%.2f",
                                                  identifier: "zoomOutPages")
    /// The toolbar (the zoom-out limit leaves the height under it) and the corner button that
    /// shows and hides the tuning panels (hidden at first).
    private var toolbarPanel: UIView?
    private let tuningButton = UIButton(type: .system)
    private var tuningPanels: [UIView] = []
    /// The two tuning panels (left, right), for CI.
    private var tuningPanelViews: (left: ScrollingPanel, right: ScrollingPanel)?
    private let hookStrengthSlider = TuningSlider(title: "ヒゲ取り", range: 0...1, value: 0.5, format: "%.2f", identifier: "hookStrength")
    /// "Nearly no pressure": fraction of the stroke's typical pressure (at strength 0.5).
    private let hookForceSlider = TuningSlider(title: "ヒゲの筆圧", range: 0.02...0.5, value: 0.15, format: "%.2f", identifier: "hookForce")
    /// Longest part cut, points on screen (at strength 0.5).
    private let hookLengthSlider = TuningSlider(title: "ヒゲの長さ", range: 1...20, value: 6, format: "%.0f", identifier: "hookLength")
    /// Smallest turn that is a hook (at strength 0.5).
    private let hookAngleSlider = TuningSlider(title: "ヒゲの角度", range: 10...120, value: 45, format: "%.0f°", identifier: "hookAngle")
    private let eraseExtraSlider = TuningSlider(title: "消える区間", range: 0...40, value: 10, format: "%.0f", identifier: "eraseExtra")
    private let scribbleAreaSlider = TuningSlider(title: "塗りの割合", range: 0.2...1, value: 0.7, format: "%.2f", identifier: "scribbleArea")
    /// On: going round a stroke twice or more is a scribble even without touching it.
    private let turnsToggle = TuningToggle(title: "2周で消す", isOn: true, identifier: "scribbleTurns")

    // Shapes: hold the Pencil still to turn the stroke into a shape, then keep moving to adjust it.
    private let holdTimeSlider = TuningSlider(title: "止める時間", range: 0.2...1.5, value: 0.5, format: "%.2f", identifier: "shapeHoldTime")
    /// How still the Pencil must be (points on screen).
    private let holdRadiusSlider = TuningSlider(title: "止める範囲", range: 1...12, value: 4, format: "%.0f", identifier: "shapeHoldRadius")
    private let lineTolSlider = TuningSlider(title: "直線のゆるさ", range: 0.01...0.2, value: 0.06, format: "%.2f", identifier: "shapeLine")
    private let cornerTolSlider = TuningSlider(title: "角の検出", range: 0.02...0.2, value: 0.08, format: "%.2f", identifier: "shapeCorner")
    private let closeTolSlider = TuningSlider(title: "閉じる距離", range: 0.05...0.5, value: 0.25, format: "%.2f", identifier: "shapeClose")
    private let circleRatioSlider = TuningSlider(title: "円と楕円の境目", range: 0.5...1, value: 0.85, format: "%.2f", identifier: "shapeCircle")
    private let shapeTolSlider = TuningSlider(title: "形のゆるさ", range: 0.02...0.15, value: 0.06, format: "%.2f", identifier: "shapeFit")
    private let angleSnapSlider = TuningSlider(title: "角度の吸い付き", range: 0...15, value: 3, format: "%.0f°", identifier: "shapeAngleSnap")
    private let squareSnapSlider = TuningSlider(title: "正方形の吸い付き", range: 0...0.2, value: 0.08, format: "%.2f", identifier: "shapeSquareSnap")
    private let triangleSnapSlider = TuningSlider(title: "三角形の吸い付き", range: 0...0.2, value: 0.08, format: "%.2f", identifier: "shapeTriangleSnap")
    private let hapticsToggle = TuningToggle(title: "触覚", isOn: true, identifier: "shapeHaptics")
    private var shapeEdit: ShapeEdit?
    private var holdAnchor = CGPoint.zero
    private var holdStart: TimeInterval = 0
    private var holdTried = false
    private var holdTimer: Timer?
    private var lastSampleTime: TimeInterval = 0
    private lazy var canvasFeedback: AnyObject? = {
        if #available(iOS 17.5, *) { return UICanvasFeedbackGenerator(view: view) }
        return nil
    }()
    private let impactFeedback = UIImpactFeedbackGenerator(style: .light)
    /// CI only: what the shape demo recognised, snapped and committed.
    private var shapeLog: [[String: Any]] = []
    private var shapeLogCase = ""

    private var shapeTuning: ShapeTuning {
        ShapeTuning(lineTolerance: CGFloat(lineTolSlider.value), cornerTolerance: CGFloat(cornerTolSlider.value),
                    closeTolerance: CGFloat(closeTolSlider.value), circleRatio: CGFloat(circleRatioSlider.value),
                    shapeTolerance: CGFloat(shapeTolSlider.value), angleSnapDegrees: CGFloat(angleSnapSlider.value),
                    squareSnap: CGFloat(squareSnapSlider.value), triangleSnap: CGFloat(triangleSnapSlider.value))
    }

    private var screenScale: CGFloat { view.window?.screen.scale ?? traitCollection.displayScale }
    private var pixel: CGFloat { 1 / max(screenScale, 1) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5

        metalView.frame = view.bounds
        // (Sized in `viewDidLayoutSubviews` only, with the pages: not by the window beforehand.)
        metalView.autoresizingMask = []
        metalView.isUserInteractionEnabled = false
        view.addSubview(metalView)

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = []
        scrollView.delegate = self
        // A tap on the status bar does not jump to the first page.
        scrollView.scrollsToTop = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.alwaysBounceVertical = true
        scrollView.bouncesZoom = true
        // Zoomed in, the sides stop dead (no rubber band sideways); top and bottom still bounce.
        if #available(iOS 17.4, *) {
            scrollView.bouncesHorizontally = false
        }
        scrollView.backgroundColor = .clear
        inkView.images = note.images
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)
        eraserCursor.fillColor = UIColor.systemGray.withAlphaComponent(0.12).cgColor
        eraserCursor.strokeColor = UIColor.systemGray.cgColor
        eraserCursor.zPosition = 2
        eraserCursor.isHidden = true
        contentView.layer.addSublayer(eraserCursor)

        // Fingers scroll and zoom; the Pencil draws.
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.panGestureRecognizer.allowedTouchTypes = fingers
        // A double tap with a finger goes back to fit width (the Pencil's double tap is separate).
        doubleTapToFit.numberOfTapsRequired = 2
        doubleTapToFit.allowedTouchTypes = fingers
        doubleTapToFit.addTarget(self, action: #selector(doubleTapped(_:)))
        scrollView.addGestureRecognizer(doubleTapToFit)
        // Viewing only (iPhone): scrolling, zooming and search; nothing that writes.
        guard !viewingOnly else {
            setUpControls()
            return
        }
        input.coordinateView = contentView
        input.onInput = { [weak self] phase, samples in self?.handle(phase, samples) }
        if UserDefaults.standard.bool(forKey: "FlowNoteFingerDraws") {
            // CI only: a single finger draws (UI tests cannot use a Pencil); two fingers scroll.
            input.allowedTouchTypes = fingers + [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
        }
        scrollView.addGestureRecognizer(input)

        // Lasso lines above the content; controls are added above them.
        overlay.view.frame = view.bounds
        overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlay.view)
        overlay.onAction = { [weak self] action in self?.selectionAction(action) }
        overlay.onColorButton = { [weak self] source in self?.openLassoColors(from: source) }

        // Fingers: a drag that starts on the selection moves it (any other drag scrolls as
        // before); a tap elsewhere puts it down.
        selectionPan.allowedTouchTypes = fingers
        selectionPan.maximumNumberOfTouches = 1
        selectionPan.delegate = self
        selectionPan.addTarget(self, action: #selector(selectionPanned(_:)))
        scrollView.addGestureRecognizer(selectionPan)
        scrollView.panGestureRecognizer.require(toFail: selectionPan)
        tapToCommit.allowedTouchTypes = fingers
        tapToCommit.addTarget(self, action: #selector(tappedCanvas(_:)))
        scrollView.addGestureRecognizer(tapToCommit)
        // Finger long-press shows "paste" when something was cut.
        longPressToPaste.allowedTouchTypes = fingers
        longPressToPaste.addTarget(self, action: #selector(longPressed(_:)))
        longPressToPaste.delegate = self
        tapToCommit.delegate = self
        scrollView.addGestureRecognizer(longPressToPaste)
        // A finger's long press on text selects it, as in Safari (a clear view over the text).
        textSelection.finder = { [weak self] p in self?.selectableText(atScroll: p) }
        textSelection.placer = { [weak self] text in self?.placeTextSelection(text) }
        textSelection.onCopy = { [weak self] text in
            self?.copiedTextsForTesting.append(text)
            self?.textSelectionProbeChanged()
        }
        textSelection.onChange = { [weak self] in self?.textSelectionProbeChanged() }
        scrollView.addSubview(textSelection)

        setUpControls()
        pencilTaps.delegate = self
        view.addInteraction(pencilTaps)
    }

    private let pencilTaps = UIPencilInteraction()

    /// Off while this screen is only getting ready under another one.
    var hearsPencilTaps = true {
        didSet { pencilTaps.isEnabled = hearsPencilTaps && !isCovered }
    }

    /// The quick memo's screen lies over this one, which stays as it is under it: what is typed
    /// or selected goes into the note, nothing is drawn and the Pencil's taps are not for it.
    var isCovered = false {
        didSet {
            guard isCovered != oldValue else { return }
            pencilTaps.isEnabled = hearsPencilTaps && !isCovered
            guard isViewLoaded, view.window != nil else { return }
            if isCovered {
                finishForClosing()
                stopDrawing()
            } else {
                startDrawing()
            }
        }
    }

    /// (The log goes on with this screen, when one under or over it stopped it.)
    func resumeFrameLog() {
        if displayLink != nil { FrameLog.shared.startIfEnabled() }
    }

    private func startDrawing() {
        FrameLog.shared.startIfEnabled()
        renderer.setRunning(true)
        startDisplayLink()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !isCovered else { return }
        startDrawing()
        if UserDefaults.standard.bool(forKey: "FlowNoteTextSelectProbe") { TextSelectProbe.shared.start(self) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDrawing()
    }

    private func stopDrawing() {
        hidePageNumber()
        // (Covered: the log is the screen's over it.)
        if displayLink != nil { FrameLog.shared.stop() }
        if selection != nil { commitSelection() }
        syncToNote()
        onViewStateChange?(currentViewState())
        displayLink?.invalidate()
        displayLink = nil
        renderer.setRunning(false)
    }

    // MARK: - Frames

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = Self.mainFrameRateRange(moving: false)
        link.add(to: .main, forMode: .common)
        displayLink = link
        motion = nil
        moving = false
    }

    /// The main display link's rate. While the view moves it is held at 120 Hz: this link is
    /// what reads the scroll / zoom position for each frame (UIKit moves the view on it too), so
    /// at 60 Hz the screen would move at 60 Hz whatever the render thread does. iPadOS lowers a
    /// 60-120 link for slow motion (the end of a fling, the bounce back).
    static func mainFrameRateRange(moving: Bool) -> CAFrameRateRange {
        moving ? CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
               : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    }

    /// How the view is moving now (nil: still).
    enum Motion: String {
        case drag = "指で動かす", fling = "慣性", bounce = "ゴム", zoom = "拡大縮小", animation = "アニメーション"
    }
    private(set) var motion: Motion?
    /// Moving or stopped less than `settleTime` ago: every frame at 120 Hz.
    private var moving = false
    private var lastMoved: CFTimeInterval = 0
    private static let settleTime: CFTimeInterval = 0.3

    /// The view's motion this frame, from the scroll view's state and whether the position moved.
    private func currentMotion(moved: Bool) -> Motion? {
        if scrollView.isZooming || scrollView.isZoomBouncing { return .zoom }
        let inset = scrollView.adjustedContentInset
        let offset = scrollView.contentOffset
        let maxY = max(-inset.top, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        let maxX = max(-inset.left, scrollView.contentSize.width + inset.right - scrollView.bounds.width)
        let outside = offset.y < -inset.top - 0.5 || offset.y > maxY + 0.5 || offset.x < -inset.left - 0.5 || offset.x > maxX + 0.5
        if scrollView.isTracking || scrollView.isDragging, !scrollView.isDecelerating { return .drag }
        if scrollView.isDecelerating { return outside ? .bounce : .fling }
        if moved { return outside ? .bounce : .animation }
        return nil
    }

    /// Holds both display links at 120 Hz from the first frame the view moves until it has been
    /// still for `settleTime`.
    private func updateMotion(moved: Bool, at time: CFTimeInterval) {
        let now = currentMotion(moved: moved)
        motion = now
        if now != nil || moved {
            lastMoved = time
            UserActivity.shared.moved()
        }
        let shouldMove = now != nil || time - lastMoved < Self.settleTime
        FrameLog.shared.motion(now?.rawValue, newPosition: moved)
        guard shouldMove != moving else { return }
        moving = shouldMove
        displayLink?.preferredFrameRateRange = Self.mainFrameRateRange(moving: shouldMove)
        renderer.setMoving(shouldMove)
        FrameLog.shared.mark(shouldMove ? "動き始め：120Hzに固定" : "止まった：固定を解除")
    }

    /// Tests: the display links' rate now.
    var isHeldAt120ForTesting: Bool { moving }

    /// CI only: when set, every tick appends (whole tick, 0) in milliseconds.
    static var ciFrameLog: [(tick: Double, draw: Double)]?

    /// The main thread's part of a frame: page loading steps, handing the scroll / zoom position
    /// (for this display frame) to the render thread, and the overlays. Nothing is drawn here and
    /// nothing here waits for the render thread.
    @objc private func tick(_ link: CADisplayLink) {
        guard renderer.layout != nil else { return }
        let tickStart = CACurrentMediaTime()
        defer {
            if Self.ciFrameLog != nil {
                Self.ciFrameLog?.append(((CACurrentMediaTime() - tickStart) * 1000, 0))
            }
            if FrameLog.shared.isRunning {
                FrameLog.shared.editorFrame(work: (CACurrentMediaTime() - tickStart) * 1000, y: Double(scrollView.contentOffset.y))
                FrameLog.shared.context = frameLogContext
            }
        }
        finishResizing(ifStill: true)
        updateLoadedPages()
        doPageWork()
        let moved = renderer.setTransform(canvasTransform(), at: link.targetTimestamp)
        updateMotion(moved: moved, at: link.targetTimestamp)
        checkPicture()
        checkSharpFrame()
        // The first frame counts once the visible pages' ink is in it.
        if let done = onFirstFrame, visibleInkPending.isEmpty, !inkWaits {
            onFirstFrame = nil
            renderer.afterNextFrame(done)
        }
        updateOverlay()
    }

    private func updateOverlay() {
        updateSearchHighlight()
        let t = canvasTransform()
        if let textEditor {
            let overlayView = overlay.view
            textEditor.layout(toScreen: { [view] p in
                overlayView.convert(CGPoint(x: p.x * t.scale + t.origin.x, y: p.y * t.scale + t.origin.y), to: view)
            }, scale: t.scale, screenScale: screenScale)
        }
        syncEditingSelection()
        overlay.update(lasso: lassoPoints, selection: held,
                       toScreen: { CGPoint(x: $0.x * t.scale + t.origin.x, y: $0.y * t.scale + t.origin.y) },
                       handleOffset: 30 / max(t.scale, 0.01),
                       barHidden: manipulation != nil || pencilManipulating)
        syncTextSelection()
    }

    /// Where canvas (0, 0) is in the Metal view and the points per canvas unit, as currently shown
    /// on screen. Uses presentation layers, so zoom and scroll animations (including the bounce
    /// back after pinching past the minimum zoom) are followed frame by frame.
    private func canvasTransform() -> CanvasTransform {
        let content = contentView.layer.presentation() ?? contentView.layer
        let scroller = scrollView.layer.presentation() ?? scrollView.layer
        if placedAnew {
            // Laid out at a new size: what is on screen is still the old one until UIKit's next
            // commit. The new place is the one set, not that.
            guard content.bounds.size == contentView.bounds.size, scroller.bounds.size == scrollView.bounds.size else {
                return placeSet()
            }
            placedAnew = false
        }
        return canvasTransform(content, scroller)
    }

    /// The pages were laid out at a new size, not yet on screen (see `canvasTransform`).
    private var placedAnew = false

    /// The place set (not where an animation has it now).
    private func placeSet() -> CanvasTransform { canvasTransform(contentView.layer, scrollView.layer) }

    private func canvasTransform(_ content: CALayer, _ scroller: CALayer) -> CanvasTransform {
        let scale = content.affineTransform().a
        // Top-left of the content in the scroll view's bounds coordinates.
        let topLeft = CGPoint(x: content.position.x - content.bounds.width * content.anchorPoint.x * scale,
                              y: content.position.y - content.bounds.height * content.anchorPoint.y * scale)
        let origin = CGPoint(x: topLeft.x - scroller.bounds.minX + scrollView.frame.minX - metalView.frame.minX,
                             y: topLeft.y - scroller.bounds.minY + scrollView.frame.minY - metalView.frame.minY)
        return CanvasTransform(origin: origin, scale: scale)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The pages under the tool bar and the sub bar (iPad); the whole view on the iPhone.
        if layout == nil {
            layoutSearch()
            renderer.setViewSize(metalView.bounds.size, scale: screenScale)
            if scrollView.bounds.width > 0 { relayout(forWidth: scrollView.bounds.width, keeping: nil) }
            updateZoomOutLimit()
            placePages()
        } else {
            resizePages()
        }
        applyDebugOptionsIfNeeded()
        // Turned, or the window resized: the line written on kept above the keyboard.
        if textEditor != nil { DispatchQueue.main.async { self.keepCaretAboveKeyboard() } }
    }

    /// The pages at the view's size now. A new size, the pages laid out for it and where they are
    /// go to the render thread as one, so no frame has one without the others.
    private func resizePages() {
        let size = pagesFrame.size, before = scrollView.bounds.size
        let widthChanges = size.width > 0 && abs(size.width - layoutWidth) > 0.01
        let place = widthChanges ? topPlace() : nil
        renderer.together {
            layoutSearch()
            renderer.setViewSize(metalView.bounds.size, scale: screenScale)
            if widthChanges { relayout(forWidth: size.width, keeping: place) }
            updateZoomOutLimit()
            placePages()
            if widthChanges {
                // The pages are at their new place at once, also where the window is animated (turned,
                // a bar sliding in): the canvas, stretched with its view, is what moves.
                scrollView.layer.removeAllAnimations()
                contentView.layer.removeAllAnimations()
                if let place { resizePlace = (place, scrollView.contentOffset, scrollView.zoomScale) }
            }
            if widthChanges || (size != before && UIView.inheritedAnimationDuration == 0) {
                placedAnew = true
                renderer.place(placeSet())
            }
        }
    }

    /// What is at the top left of the window: a spot on a page, whatever the pages' size.
    private struct TopPlace {
        var page: UUID
        /// Below the page's top (above it, in the gap: negative), in page widths.
        var down: CGFloat
        /// From the pages' left, in their width.
        var across: CGFloat
        var zoom: CGFloat
    }
    /// The place the last resize kept, and the scroll position and zoom it came to. While nothing
    /// has moved since, the next one keeps the same place (not where rounding, or the note's end
    /// coming into view, left it), so any number of small steps adds up to nothing.
    private var resizePlace: (place: TopPlace, offset: CGPoint, zoom: CGFloat)?

    private func topPlace() -> TopPlace? {
        guard let layout, layoutWidth > 0, layout.pages.count == layoutPageIDs.count else { return nil }
        let offset = scrollView.contentOffset, zoom = max(scrollView.zoomScale, 0.0001)
        if let kept = resizePlace, abs(kept.offset.x - offset.x) < 0.01, abs(kept.offset.y - offset.y) < 0.01,
           abs(kept.zoom - zoom) < 0.0001 { return kept.place }
        let top = (offset.y - pagesDown + topCovered) / zoom
        guard let i = layout.pages.firstIndex(where: { $0.frame.maxY > top }) ?? layout.pages.indices.last else { return nil }
        let frame = layout.pages[i].frame
        return TopPlace(page: layoutPageIDs[i], down: (top - frame.minY) / max(frame.width, 1),
                        across: offset.x / zoom / layoutWidth, zoom: zoom)
    }

    /// The width changed a moment ago and may go on changing: the ink kept from before is shown
    /// stretched, and the pages' own is laid out again once it rests.
    private var inkWaits = false
    private var inkWaitsUntil: CFTimeInterval = 0
    private static let resizeSettle: CFTimeInterval = 0.2

    /// The ink laid out at the size now: at once (the pen comes down, say), or `ifStill`.
    private func finishResizing(ifStill: Bool = false) {
        guard inkWaits, !ifStill || CACurrentMediaTime() >= inkWaitsUntil else { return }
        inkWaits = false
        renderer.together { loadVisiblePages() }
        updateLoadedPages()
    }

    // MARK: - Controls (prototype)

    private func setUpControls() {
        if !isViewer { view.addSubview(pageNumber) }
        toolSwitch.selectedSegmentIndex = 0
        toolSwitch.addTarget(self, action: #selector(toolSwitched), for: .valueChanged)
        toolSwitch.accessibilityIdentifier = "toolSwitch"
        undoButton.setImage(UIImage(systemName: "arrow.uturn.backward"), for: .normal)
        undoButton.addTarget(self, action: #selector(undo), for: .touchUpInside)
        undoButton.accessibilityLabel = "取り消し"
        redoButton.setImage(UIImage(systemName: "arrow.uturn.forward"), for: .normal)
        redoButton.addTarget(self, action: #selector(redo), for: .touchUpInside)
        redoButton.accessibilityLabel = "やり直し"
        [undoButton, redoButton].forEach { $0.widthAnchor.constraint(equalToConstant: 36).isActive = true }
        updateHistoryButtons()

        for (index, color) in InkColors.all.enumerated() {
            let b = UIButton(type: .system)
            b.backgroundColor = color.ui
            b.layer.cornerRadius = 12
            b.layer.borderColor = ChromeStyle.action.cgColor
            b.layer.borderWidth = index == penColorIndex ? 3 : 0
            b.accessibilityLabel = color.name
            b.widthAnchor.constraint(equalToConstant: 24).isActive = true
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.selectPenColor(index) }, for: .touchUpInside)
            colorButtons.append(b)
        }
        let exportButton = UIButton(type: .system)
        exportButton.setImage(UIImage(systemName: "square.and.arrow.up"), for: .normal)
        exportButton.accessibilityLabel = "書き出し"
        exportButton.addAction(UIAction { [weak self] _ in
            self?.showExport(pages: nil)
        }, for: .touchUpInside)
        let searchButton = UIButton(type: .system)
        searchButton.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
        searchButton.accessibilityLabel = "検索"
        searchButton.addAction(UIAction { [weak self] _ in self?.onSearch?() }, for: .touchUpInside)
        // The iPhone (viewing only) keeps the small floating bar with search; the iPad has the
        // Goodnotes-like tool bar and sub bar (undo and redo in the sub bar).
        let toolbar = makePanel(viewingOnly && !isViewer ? [searchButton] : [], axis: .horizontal)
        toolbar.isHidden = !viewingOnly || isViewer
        _ = exportButton
        if usesChrome {
            let subBar = SubBarView(undo: undoButton, redo: redoButton)
            subBarView = subBar
            toolBarView.onTap = { [weak self] item, _ in self?.chromeTapped(item) }
            // CI screenshots: search opened (and closed again, or being closed: the closing then
            // slowed down so a screenshot catches it halfway), or a writing tool selected.
            if let demo = UserDefaults.standard.string(forKey: "FlowNoteDemoTabs") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    if demo.hasPrefix("pen-") {
                        self?.runPenDemo(demo)
                        return
                    }
                    if demo.hasPrefix("addpage") {
                        self?.runAddPageDemo(demo)
                        return
                    }
                    if demo.hasPrefix("export-") {
                        self?.runExportDemo(demo)
                        return
                    }
                    if demo.hasPrefix("pages-") {
                        // The page list (in a window as big as an 11-inch iPad's in landscape, as
                        // Goodnotes was measured), then its menu / selection / the trash question
                        // / the trash.
                        if let window = self?.view.window {
                            let screen = window.bounds.size
                            window.frame = CGRect(x: 0, y: 0, width: min(screen.width, 1210), height: min(screen.height, 834))
                        }
                        self?.chromeTapped(.pageList)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                            let nav = self?.view.window?.rootViewController?.presentedViewController as? UINavigationController
                            (nav?.viewControllers.first as? PageListViewController)?.demo(demo)
                        }
                        return
                    }
                    if demo.hasPrefix("tool-"), let tool = ChromeTool(rawValue: String(demo.dropFirst(5))) {
                        self?.chromeTapped(tool)
                        return
                    }
                    if demo == "switch-eraser" {
                        // Pen to eraser: the screen as shown 0.1 s and 0.2 s in, and after.
                        self?.chromeTapped(.eraser)
                        let start = CACurrentMediaTime()
                        for (name, delay) in [("0.1", 0.1), ("0.2", 0.2), ("end", 0.8)] {
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                                self?.saveShownScreen("switch-\(name)", since: start)
                            }
                        }
                        return
                    }
                    if demo.hasPrefix("tuning-") || demo == "resize" {
                        self?.runWindowDemo(demo)
                        return
                    }
                    if demo == "detail" {
                        self?.chromeTapped(.more)
                        return
                    }
                    if demo.hasPrefix("lasso-") {
                        self?.runLassoDemo(demo)
                        return
                    }
                    guard demo.hasPrefix("search") else { return }
                    self?.runSearchDemo(demo)
                }
            }
            for bar in [toolBarView, subBar] as [UIView] {
                bar.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(bar)
            }
            NSLayoutConstraint.activate([
                toolBarView.topAnchor.constraint(equalTo: view.topAnchor),
                toolBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                toolBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                toolBarView.heightAnchor.constraint(equalToConstant: ChromeStyle.toolBarHeight),
                subBar.topAnchor.constraint(equalTo: toolBarView.bottomAnchor),
                subBarLeadingConstraint(subBar),
                // CI (`-FlowNoteDemoTabs pen-narrow-<width>`): the sub bar as narrow as in a small window.
                Self.demoSubBarWidth.map { subBar.widthAnchor.constraint(equalToConstant: $0) }
                    ?? subBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                subBar.heightAnchor.constraint(equalToConstant: ChromeStyle.subBarHeight + 1),
            ])
            updateChrome()
            // The tool last used (kept on the device).
            let saved = PenSettings.shared.tool
            if saved != 0 { setTool([Tool.pen, .eraser, .lasso][saved]) }
        }
        // The eraser's size: kept with the pen's settings (the same in every window).
        shownEraserSize = PenSettings.shared.eraserSize
        NotificationCenter.default.addObserver(self, selector: #selector(penSettingsChanged), name: PenSettings.changed, object: nil)
        // Writing in a text box: its line kept above the keyboard.
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)), name: name, object: nil)
        }
        // Search hits: highlight layer and the ◀︎ n / m ▶︎ ✕ bar.
        // iPad: the matches coloured as Goodnotes does (see `SearchStyle.markOver`); the iPhone's
        // single hit keeps its outline.
        searchHighlight.fillColor = (usesChrome ? SearchStyle.markOver : UIColor.systemYellow.withAlphaComponent(0.35)).cgColor
        searchHighlight.strokeColor = usesChrome ? nil : UIColor.systemOrange.cgColor
        searchHighlight.lineWidth = 1.5
        func stepButton(_ name: String, _ label: String, _ action: @escaping () -> Void) -> UIButton {
            let b = UIButton(type: .system, primaryAction: UIAction { _ in action() })
            b.setImage(UIImage(systemName: name), for: .normal)
            b.accessibilityLabel = label
            return b
        }
        searchLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        for view in [stepButton("chevron.left", "前へ") { [weak self] in self?.goToSearchHit((self?.searchIndex ?? 0) - 1) },
                     searchLabel,
                     stepButton("chevron.right", "次へ") { [weak self] in self?.goToSearchHit((self?.searchIndex ?? 0) + 1) },
                     stepButton("xmark", "検索を閉じる") { [weak self] in self?.clearSearch() }] {
            searchBar.addArrangedSubview(view)
        }
        let searchPanel = makePanel([searchBar], axis: .horizontal)
        searchPanel.isHidden = true
        view.addSubview(searchPanel)
        NSLayoutConstraint.activate([
            searchPanel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            searchPanel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 60),
        ])
        pageGapSlider.onChange = { [weak self] _ in self?.scheduleRelayoutForGap() }
        for slider in [shadowOpacitySlider, shadowBlurSlider, shadowOffsetSlider] {
            slider.onChange = { [weak self] _ in
                guard let self else { return }
                self.renderer.setShadow(self.shadowSettings)
            }
        }
        renderer.setShadow(shadowSettings)
        zoomOutPagesSlider.onChange = { [weak self] _ in self?.updateZoomOutLimit() }
        penIconRatioSlider.onChange = { _ in NotificationCenter.default.post(name: ChromeStyle.penIconRatioChanged, object: nil) }
        let tuning = ScrollingPanel([penIconRatioSlider, portraitScaleSlider, pageGapSlider, zoomOutPagesSlider, shadowOpacitySlider, shadowBlurSlider, shadowOffsetSlider, hookStrengthSlider, hookForceSlider, hookLengthSlider, hookAngleSlider, newRuleToggle, dotSizeSlider, dotSizeNote, swingsSlider, inkCrossSlider, speedSlider, densitySlider, scribbleAreaSlider, turnsToggle, eraseExtraSlider, pullSlider, narrowTabSlider])
        newRuleToggle.toggle.addAction(UIAction { [weak self] _ in self?.showScribbleRows() }, for: .valueChanged)
        showScribbleRows()
        narrowTabSlider.onChange = { _ in NotificationCenter.default.post(name: ChromeStyle.tabWidthChanged, object: nil) }
        pullLabel.text = "離すとページを追加"
        pullLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        pullLabel.textColor = .white
        pullLabel.backgroundColor = ThemeColor.pullLabel.withAlphaComponent(0.9)
        pullLabel.textAlignment = .center
        pullLabel.layer.cornerRadius = 14
        pullLabel.clipsToBounds = true
        pullLabel.isHidden = true
        pullLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pullLabel)
        NSLayoutConstraint.activate([
            pullLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pullLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            pullLabel.widthAnchor.constraint(equalToConstant: 200),
            pullLabel.heightAnchor.constraint(equalToConstant: 36),
        ])
        let shapeTuningPanel = ScrollingPanel([holdTimeSlider, holdRadiusSlider, lineTolSlider, cornerTolSlider, closeTolSlider,
                                               circleRatioSlider, shapeTolSlider, angleSnapSlider, squareSnapSlider,
                                               triangleSnapSlider, hapticsToggle])
        view.addSubview(toolbar)
        view.addSubview(tuning)
        view.addSubview(shapeTuningPanel)
        toolbarPanel = toolbar
        // The tuning panels: hidden at first, shown and hidden with the button in the corner.
        tuningPanels = [tuning, shapeTuningPanel]
        tuningPanels.forEach { $0.isHidden = true }
        tuningButton.setImage(UIImage(systemName: "slider.horizontal.3"), for: .normal)
        tuningButton.accessibilityLabel = "調整パネル"
        tuningButton.accessibilityIdentifier = "tuningButton"
        tuningButton.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.85)
        tuningButton.layer.cornerRadius = 20
        tuningButton.translatesAutoresizingMaskIntoConstraints = false
        tuningButton.isHidden = viewingOnly || !Self.showsTuning
        tuningObserver = NotificationCenter.default.addObserver(forName: Self.tuningShownChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.tuningButton.isHidden = self.viewingOnly || !Self.showsTuning
            if !Self.showsTuning { self.tuningPanels.forEach { $0.isHidden = true } }
        }
        tuningButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let show = self.tuningPanels.first?.isHidden ?? true
            // (It may have been switched in another tab.)
            self.newRuleToggle.toggle.isOn = Self.usesNewScribbleRule
            self.dotSizeSlider.reload()
            self.portraitScaleSlider.reload()
            self.showScribbleRows()
            self.tuningPanels.forEach { $0.isHidden = !show }
        }, for: .touchUpInside)
        view.addSubview(tuningButton)
        NSLayoutConstraint.activate([
            tuningButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            tuningButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            tuningButton.widthAnchor.constraint(equalToConstant: 40),
            tuningButton.heightAnchor.constraint(equalToConstant: 40),
            shapeTuningPanel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            shapeTuningPanel.bottomAnchor.constraint(equalTo: tuningButton.topAnchor, constant: -8),
            toolbar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            toolbar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            tuning.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            tuning.bottomAnchor.constraint(equalTo: tuningButton.topAnchor, constant: -8),
        ])
        // Only over the pages: under the tool bar and the sub bar (never over or behind them),
        // scrolling when the rows do not fit; side by side, each at most half the width.
        let pagesTop = usesChrome ? ChromeStyle.barsHeight : 0
        for panel in [tuning, shapeTuningPanel] {
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: pagesTop + 8),
                panel.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
                panel.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, multiplier: 0.5, constant: -18),
            ])
        }
        tuningPanelViews = (tuning, shapeTuningPanel)
    }

    /// The note is only viewed here (iPhone): no writing, erasing, lasso, pages or undo.
    private var viewingOnly: Bool { note.policy.readOnly || isViewer }

    /// The eraser's size changed (here or in another window): the sub bar shows it.
    @objc private func penSettingsChanged() {
        let size = PenSettings.shared.eraserSize
        guard shownEraserSize != size else { return }
        shownEraserSize = size
        if tool == .eraser, chromeWritingTool == .eraser, !readingMode {
            updateChrome()  // the eraser's bar is made again: the selected size moves
        }
    }

    @objc private func toolSwitched() {
        tool = [Tool.pen, .eraser, .lasso][toolSwitch.selectedSegmentIndex]
    }

    private func toggleTool() {
        setTool(tool == .pen ? .eraser : .pen)
    }

    private func selectPenColor(_ index: Int) {
        PenSettings.shared.selectColor(index)
        for (i, b) in colorButtons.enumerated() { b.layer.borderWidth = i == index ? 3 : 0 }
        if tool == .eraser || tool == .lasso {
            setTool(.pen)
        } else {
            updateChrome()
        }
    }

    // Apple Pencil double-tap toggles pen / eraser.
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        toggleTool()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        toggleTool()
    }

    // MARK: - Undo / redo (snapshots of the stroke list; strokes are never mutated in place)

    /// An action is about to change the strokes: hand the result to the note once it is done.
    /// (The snapshot is no longer needed: the note keeps the history.)
    private func pushUndo(_ snapshot: [InkStroke]) {
        scheduleSync()
    }

    @objc func undo() {
        if textEditor != nil { endTextEditing() }
        if selection != nil {
            cancelSelection()
            return
        }
        // A scratch-out test still running for the stroke just written: undo once it is done
        // (it may erase strokes, in the same undo step as the stroke).
        guard pendingLifts == 0 else { return whenLiftsDone { [weak self] in self?.undo() } }
        guard inkView.live == nil, eraserSnapshot == nil else { return }
        noteUndoneScribble()
        syncToNote()
        note.undo()
    }

    @objc func redo() {
        if textEditor != nil { endTextEditing() }
        if selection != nil { commitSelection() }
        guard pendingLifts == 0 else { return whenLiftsDone { [weak self] in self?.redo() } }
        guard inkView.live == nil, eraserSnapshot == nil else { return }
        syncToNote()
        note.redo()
    }

    private func updateHistoryButtons() {
        // A selection changed (recoloured, moved) can be undone too: back to before it was taken.
        undoButton.isEnabled = (note.canUndo || selection?.isModified == true) && !readingMode
        redoButton.isEnabled = note.canRedo && !readingMode
        // Black when there is something to undo or redo; the pale grey as before when not.
        for button in [undoButton, redoButton] {
            button.tintColor = button.isEnabled ? ChromeStyle.historyMarkEnabled : ChromeStyle.historyMark
        }
    }

    // MARK: - Note (pages in the scene, sync, changes from elsewhere)

    func note(_ note: NoteDocument, didChangePages pages: Set<Int>) {
        finishResizing()
        reloadPages(pages)
    }

    func noteWillChangeStructure(_ note: NoteDocument) {
        flushEdits()
    }

    /// When the Pencil last touched (changes from other devices wait until it has rested a moment).
    private var lastPencilInput: CFTimeInterval = 0

    func noteCanTakeChangesNow(_ note: NoteDocument) -> Bool {
        !isBusy && CACurrentMediaTime() - lastPencilInput > 0.5
    }

    func noteDidChangeStructure(_ note: NoteDocument) {
        guard layoutWidth > 0 else { return }
        let start = CACurrentMediaTime()
        OpenTimings.measure("add: editor applies the difference") { applyStructureChange() }
        pageNumber.pagesChanged(page: currentPageIndex, count: note.pageCount)
        FrameLog.shared.mark(String(format: "ページの並びを反映 %.1fms", (CACurrentMediaTime() - start) * 1000))
    }

    /// Pages were inserted, moved or removed. Only the difference is applied: the new layout is
    /// computed (cheap), pages that stay keep their rendered PDF tiles and their strokes (moved
    /// along when the page moved), and only pages that are new and near the screen are loaded.
    /// Adding a page after the last one moves nothing at all.
    private func applyStructureChange() {
        guard let old = layout else { return }
        resizePlace = nil
        let newLayout = PDFLayout(note: note, width: layoutWidth, pixel: pixel, equalWidth: Self.equalPageWidth, gap: CGFloat(pageGapSlider.value))
        let newIDs = note.toc.pages.map(\.id)
        let newIndex = Dictionary(newIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var pageMap: [Int: Int] = [:]
        for (i, id) in layoutPageIDs.enumerated() {
            if let j = newIndex[id] { pageMap[i] = j }
        }

        var newSynced: [Int: [InkStroke]] = [:]
        var newLoaded = Set<Int>()
        var moved = false
        var movedStrokes: [InkStroke] = []
        var removed = Set<ObjectIdentifier>()
        for page in loadedPages {
            let strokes = syncedPages[page] ?? []
            guard let j = pageMap[page], old.pages.indices.contains(page) else {
                removed.formUnion(strokes.map(ObjectIdentifier.init))
                continue
            }
            let dx = newLayout.pages[j].frame.minX - old.pages[page].frame.minX
            let dy = newLayout.pages[j].frame.minY - old.pages[page].frame.minY
            if dx != 0 || dy != 0 {
                for stroke in strokes { stroke.points = stroke.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
                moved = true
                movedStrokes += strokes
            }
            newSynced[j] = strokes
            newLoaded.insert(j)
        }
        if !removed.isEmpty { inkView.strokes.removeAll { removed.contains(ObjectIdentifier($0)) } }
        if moved { inkView.strokesEditedInPlace(movedStrokes) }
        loadedPages = newLoaded
        syncedPages = newSynced
        requestedPages.removeAll()
        readyPages.removeAll()

        layout = newLayout
        layoutPageIDs = newIDs
        layoutGeneration += 1
        convertedPages.removeAll()
        renderer.setLayout(newLayout, pageMap: pageMap)
        // A taller (or shorter) column; the zoom and the spot on screen stay. Zoomed out, the
        // pages stay in the middle (`centerContent`), not at the left edge.
        let zoom = scrollView.zoomScale
        let offset = scrollView.contentOffset, down = pagesDown
        contentView.bounds = CGRect(origin: .zero, size: newLayout.contentSize)
        contentView.center = CGPoint(x: newLayout.contentSize.width * zoom / 2, y: newLayout.contentSize.height * zoom / 2)
        scrollView.contentSize = CGSize(width: newLayout.contentSize.width * zoom, height: newLayout.contentSize.height * zoom)
        centerContent()
        scrollView.contentOffset = snapped(CGPoint(x: offset.x, y: offset.y + pagesDown - down))
        updateZoomOutLimit()
        placePages()
        // Pages that were in the middle of the window (or are now): they glide to their new place.
        let jump = (down - offset.y) - (pagesDown - scrollView.contentOffset.y)
        if view.window != nil, down > 0 || pagesDown > 0, abs(jump) > 1, abs(scrollView.zoomScale - zoom) < 0.0001 {
            let glide = CABasicAnimation(keyPath: "position.y")
            glide.isAdditive = true
            glide.fromValue = jump
            glide.toValue = 0
            glide.duration = 0.25
            glide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            contentView.layer.add(glide, forKey: "pages-glide")
        }
        renderer.setNeedsRender()
        updateLoadedPages()
    }

    func noteHistoryDidChange(_ note: NoteDocument) {
        updateHistoryButtons()
    }

    /// Something is in progress (writing, erasing, lasso): the scene is not settled.
    private var isBusy: Bool {
        inkView.live != nil || selection != nil || eraserSnapshot != nil || lassoPoints != nil || pencilManipulating
    }

    private func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncScheduled = false
            // A stroke still being worked out: it schedules the sync itself when done.
            guard self.pendingLifts == 0 else { return }
            self.syncToNote()
        }
    }

    /// Canvas units per ink unit on `page` (1000 ink units = the note's unit width). Pages shown
    /// at the same width have scales of their own; the ink keeps its units.
    private func canvasPerInkUnit(page: Int) -> CGFloat {
        guard let layout else { return CGFloat(note.toc.unitWidth) / 1000 }
        let scale = layout.pages.indices.contains(page) ? layout.pages[page].scale : layout.scale
        return scale * CGFloat(note.toc.unitWidth) / 1000
    }

    private func canvasStroke(_ stroke: PageStroke, page: Int) -> InkStroke {
        Self.canvasStroke(stroke, origin: layout?.pages[page].frame.origin ?? .zero, k: canvasPerInkUnit(page: page),
                          pointsPerInkUnit: CGFloat(note.toc.unitWidth) / 1000)
    }

    private static func canvasStroke(_ stroke: PageStroke, origin: CGPoint, k: CGFloat, pointsPerInkUnit: CGFloat) -> InkStroke {
        if let element = stroke.e {
            // Lengths: ink units -> canvas units; text sizes: points -> canvas units. A text box
            // without margins gets them around its text (`padded`).
            return InkStroke(element: element.scaled(by: k, textBy: k / max(pointsPerInkUnit, 0.0001)).offset(origin.x, origin.y).padded())
        }
        let color = stroke.c.count == 3 ? SIMD3<Float>(stroke.c[0], stroke.c[1], stroke.c[2]) : SIMD3<Float>(0, 0, 0)
        let result = InkStroke(width: CGFloat(stroke.w) * k, color: color)
        result.points = stride(from: 0, to: stroke.p.count - 1, by: 2).map {
            CGPoint(x: origin.x + CGFloat(stroke.p[$0]) * k, y: origin.y + CGFloat(stroke.p[$0 + 1]) * k)
        }
        result.style = stroke.style
        result.phase = CGFloat(stroke.ph ?? 0) * k
        result.paints = stroke.paints
        result.written = StrokeTimes.times(of: stroke)
        return result
    }

    private func pageStroke(_ stroke: InkStroke, page: Int) -> PageStroke {
        let origin = layout?.pages[page].frame.origin ?? .zero
        let k = canvasPerInkUnit(page: page)
        if let element = stroke.element {
            let pointsPerInkUnit = CGFloat(note.toc.unitWidth) / 1000
            return .element(element.offset(-origin.x, -origin.y).scaled(by: 1 / k, textBy: pointsPerInkUnit / k))
        }
        var flat: [Float] = []
        flat.reserveCapacity(stroke.points.count * 2)
        for point in stroke.points {
            flat.append(Float((point.x - origin.x) / k))
            flat.append(Float((point.y - origin.y) / k))
        }
        var result = PageStroke(p: flat, w: Float(stroke.width / k), c: [stroke.color.x, stroke.color.y, stroke.color.z])
        if stroke.style != .solid {
            result.s = stroke.style.rawValue
            // Within one period of its pattern (the pattern is the same).
            let period = stroke.style.pattern(width: stroke.width)?.period ?? 0
            result.ph = Float((period > 0 ? stroke.phase.truncatingRemainder(dividingBy: period) : 0) / k)
        }
        if stroke.paints { result.m = PageStroke.paintMode }
        if let written = stroke.written { StrokeTimes.keep(written, for: result) }
        return result
    }

    /// The page a stroke belongs to: the one its middle is on (or the nearest one).
    private func pageIndex(of stroke: InkStroke) -> Int {
        let bounds = stroke.bounds
        return pageIndex(atY: bounds.isNull ? 0 : bounds.midY)
    }

    private func pageIndex(atY y: CGFloat) -> Int {
        layout?.pageIndex(atY: y) ?? 0
    }

    /// The same as saved: every stroke's points, width, colour, line style (and where along its
    /// pattern it starts), how it is drawn (painted or darkened), and a text box's or picture's
    /// contents (they have no points, width or colour of their own).
    static func same(_ a: [InkStroke], _ b: [InkStroke]) -> Bool {
        guard a.count == b.count else { return false }
        for (x, y) in zip(a, b) where x !== y {
            if x.points != y.points || x.width != y.width || x.color != y.color || x.style != y.style
                || x.phase != y.phase || x.paints != y.paints || x.element != y.element { return false }
        }
        return true
    }

    /// Hands the pages whose strokes changed to the note (one undo step).
    func syncToNote() {
        guard layout != nil, !isBusy, !isViewer else { return }
        var grouped: [Int: [InkStroke]] = [:]
        for stroke in inkView.strokes { grouped[pageIndex(of: stroke), default: []].append(stroke) }
        // Strokes moved onto a page that is not loaded: that page's ink comes in first. If it is
        // not in memory it is read in the background, and those strokes are handed over then
        // (they stay on screen meanwhile).
        let missing = Set(grouped.keys).subtracting(loadedPages)
        if !missing.isEmpty {
            var added: [InkStroke] = []
            var arrived = Set<Int>()
            for page in missing {
                guard let ink = note.cachedInk(page) else {
                    note.loadInk(page) { [weak self] in self?.scheduleSync() }
                    continue
                }
                let existing = ink.map { canvasStroke($0, page: page) }
                syncedPages[page] = existing
                grouped[page] = existing + (grouped[page] ?? [])
                added += existing
                arrived.insert(page)
            }
            loadedPages.formUnion(arrived)
            if !added.isEmpty { inkView.strokes = added + inkView.strokes }
        }
        var changes: [Int: [PageStroke]] = [:]
        for page in loadedPages {
            let now = grouped[page] ?? []
            if !Self.same(now, syncedPages[page] ?? []) {
                changes[page] = now.map { pageStroke($0, page: page) }
            }
            syncedPages[page] = now
        }
        note.apply(changes, origin: self)
        if !pendingReload.isEmpty { reloadPages(pendingReload) }
    }

    /// Replaces the strokes of these pages with what the note has now.
    private func reloadPages(_ pages: Set<Int>) {
        guard !isBusy else {
            pendingReload.formUnion(pages)
            return
        }
        pendingReload.subtract(pages)
        var affected = pages.intersection(loadedPages)
        // Ink that is not in memory (rare: it was just changed elsewhere) is read in the
        // background first; those pages are reloaded when it is in.
        for page in affected where note.cachedInk(page) == nil {
            affected.remove(page)
            note.loadInk(page) { [weak self] in self?.reloadPages([page]) }
        }
        guard !affected.isEmpty else { return }
        let old = Set(affected.flatMap { syncedPages[$0] ?? [] }.map(ObjectIdentifier.init))
        var strokes = inkView.strokes.filter { !old.contains(ObjectIdentifier($0)) }
        for page in affected.sorted() {
            let fresh = (note.cachedInk(page) ?? []).map { canvasStroke($0, page: page) }
            syncedPages[page] = fresh
            strokes += fresh
        }
        inkView.strokes = strokes
    }

    /// Pages that intersect the visible area.
    private func visiblePages() -> ClosedRange<Int>? {
        guard let layout, !layout.pages.isEmpty else { return nil }
        let zoom = max(scrollView.zoomScale, 0.0001)
        let visible = CGRect(x: scrollView.contentOffset.x / zoom, y: (scrollView.contentOffset.y - pagesDown) / zoom,
                             width: scrollView.bounds.width / zoom, height: scrollView.bounds.height / zoom)
        let hits = layout.pages.indices.filter { layout.pages[$0].frame.intersects(visible) }
        if let first = hits.first, let last = hits.last { return first...last }
        let page = pageIndex(atY: visible.midY)
        return page...page
    }

    /// Asks for the pages around the visible ones (visible ± `prefetchPages`): ink not in memory is
    /// read and decoded on a background queue, ahead of time. Putting pages into the scene and
    /// dropping far ones happen in `doPageWork`, a little per frame.
    func updateLoadedPages() {
        guard let layout, let visible = visiblePages() else { return }
        let count = layout.pages.count
        visibleRange = visible
        wantedPages = Set(max(visible.lowerBound - Self.prefetchPages, 0)...min(visible.upperBound + Self.prefetchPages, count - 1))
        guard !inkWaits else { return }
        let order = wantedPages.subtracting(loadedPages).subtracting(requestedPages).sorted {
            abs($0 - visible.lowerBound) < abs($1 - visible.lowerBound)  // nearest first
        }
        for page in order {
            requestedPages.insert(page)
            note.loadInk(page) { [weak self] in self?.convertInBackground(page) }
        }
        requestPDFTexts(wantedPages)
    }

    /// The page's ink is in memory: it is turned into canvas strokes on a background queue, then
    /// the page is ready to be put into the scene (`doPageWork`, main thread, only appends).
    private func convertInBackground(_ page: Int) {
        guard let layout, layout.pages.indices.contains(page), let ink = note.cachedInk(page) else {
            readyPages.append(page)
            return
        }
        let origin = layout.pages[page].frame.origin
        let k = canvasPerInkUnit(page: page)
        let generation = layoutGeneration
        let pointsPerInkUnit = CGFloat(note.toc.unitWidth) / 1000
        Self.convertQueue.async { [weak self] in
            let strokes = ink.map { Self.canvasStroke($0, origin: origin, k: k, pointsPerInkUnit: pointsPerInkUnit) }
            DispatchQueue.main.async {
                guard let self, self.layoutGeneration == generation else { return }
                self.convertedPages[page] = (generation, strokes)
                self.readyPages.append(page)
            }
        }
    }

    /// Per frame, small steps only (each well inside one frame): put one page whose ink is ready
    /// into the scene (visible pages first); when nothing moves and nothing is being written,
    /// drop one page that is far away. Nothing happens while the Pencil is writing, erasing or
    /// holding a selection: writing always comes first.
    private func doPageWork() {
        guard !isBusy, layout != nil, !inkWaits else { return }
        if let i = readyPages.firstIndex(where: { visibleRange.contains($0) }) ?? readyPages.indices.first {
            let page = readyPages.remove(at: i)
            requestedPages.remove(page)
            if wantedPages.contains(page), !loadedPages.contains(page), page < note.pageCount { integrate(page) }
            if readyPages.isEmpty { note.releaseInk(keeping: loadedPages.union(wantedPages)) }
            return
        }
        let still = !scrollView.isDragging && !scrollView.isDecelerating && !scrollView.isZooming && !scrollView.isZoomBouncing
        let keepRange = (visibleRange.lowerBound - Self.keepPages)...(visibleRange.upperBound + Self.keepPages)
        if still, let far = loadedPages.first(where: { !keepRange.contains($0) }) {
            drop(far)
        }
    }

    /// Puts a page's ink (already in memory) into the scene; only its strokes go to the GPU.
    private func integrate(_ page: Int) {
        guard let ink = note.cachedInk(page) else {
            note.loadInk(page) { [weak self] in self?.readyPages.append(page) }
            return
        }
        let start = CACurrentMediaTime()
        let fresh: [InkStroke]
        if let converted = convertedPages.removeValue(forKey: page), converted.generation == layoutGeneration,
           converted.strokes.count == ink.count {
            fresh = converted.strokes
        } else {
            fresh = ink.map { canvasStroke($0, page: page) }
        }
        syncedPages[page] = fresh
        loadedPages.insert(page)
        if fresh.isEmpty { renderer.setNeedsRender() } else { inkView.strokes += fresh }
        FrameLog.shared.mark(String(format: "線を反映 p%d（%d本、%.1fms）", page + 1, fresh.count, (CACurrentMediaTime() - start) * 1000))
    }

    /// Takes a far page's strokes out of the scene and lets the note drop its ink from memory.
    private func drop(_ page: Int) {
        let start = CACurrentMediaTime()
        syncToNote()  // its changes are handed over first
        let gone = Set((syncedPages[page] ?? []).map(ObjectIdentifier.init))
        if !gone.isEmpty { inkView.strokes.removeAll { gone.contains(ObjectIdentifier($0)) } }
        syncedPages[page] = nil
        loadedPages.remove(page)
        note.releaseInk(keeping: loadedPages.union(wantedPages))
        FrameLog.shared.mark(String(format: "離れたページを片付け p%d（%.1fms）", page + 1, (CACurrentMediaTime() - start) * 1000))
    }

    /// The visible pages first (opening a note): ink already in memory goes in now, the rest is
    /// read in the background and goes in as soon as it is read. The note is shown once the
    /// visible pages have their ink (`visibleInkPending`), so it never appears without it.
    private func loadVisiblePages() {
        guard let visible = visiblePages() else { return }
        let generation = layoutGeneration
        for page in visible where !loadedPages.contains(page) {
            if note.cachedInk(page) != nil {
                integrate(page)
                continue
            }
            visibleInkPending.insert(page)
            note.loadInk(page) { [weak self] in
                guard let self else { return }
                guard self.layoutGeneration == generation else {
                    // Laid out again meanwhile: page numbers may have changed; show the note.
                    self.visibleInkPending.removeAll()
                    return self.showWhenVisibleInkIsIn()
                }
                self.visibleInkPending.remove(page)
                if !self.loadedPages.contains(page), page < self.note.pageCount { self.integrate(page) }
                self.showWhenVisibleInkIsIn()
            }
        }
        showWhenVisibleInkIsIn()
    }

    /// Visible pages whose ink is still being read (the note is not shown until it is in).
    private var visibleInkPending = Set<Int>()
    private var inkShown = false

    private func showWhenVisibleInkIsIn() {
        // (Only a note being opened waits: one on screen stays, at whatever size.)
        let ready = visibleInkPending.isEmpty || inkShown
        if ready { inkShown = true }
        if metalView.isHidden == ready { metalView.isHidden = !ready }
    }

    /// Tests: finish every pending read and step (as if enough frames had passed).
    func settleForTesting() {
        let deadline = Date().addingTimeInterval(5)
        finishResizing()
        while Date() < deadline {
            updateLoadedPages()
            NoteDocument.waitForInkLoads()
            // Let the main queue deliver the finished reads.
            let pump = Date().addingTimeInterval(0.005)
            while Date() < pump { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001)) }
            for _ in 0..<50 { doPageWork() }
            let keepRange = (visibleRange.lowerBound - Self.keepPages)...(visibleRange.upperBound + Self.keepPages)
            let settled = readyPages.isEmpty && requestedPages.isEmpty && !note.isLoadingInk
                && wantedPages.isSubset(of: loadedPages) && !loadedPages.contains(where: { !keepRange.contains($0) })
            if settled { break }
        }
        note.releaseInk(keeping: loadedPages.union(wantedPages))
    }

    // MARK: - View state (tabs remember where they were)

    func currentViewState() -> NoteViewState {
        // Not laid out yet: still where it is going to be (not at the top).
        if let pendingViewState { return pendingViewState }
        let width = max(scrollView.contentSize.width, 1)
        // (Pages in the middle of the window, all of them shown: at their top.)
        let offsetY = pagesDown > 0 ? 0 : scrollView.contentOffset.y
        var state = NoteViewState(zoom: Double(scrollView.zoomScale),
                                  x: Double(scrollView.contentOffset.x / width),
                                  y: Double(offsetY / width))
        // The page at the screen's top (or the first one below it, in the gap between pages).
        if let layout, layout.pages.count == layoutPageIDs.count, scrollView.zoomScale > 0 {
            let top = offsetY / scrollView.zoomScale
            if let i = layout.pages.firstIndex(where: { $0.frame.maxY > top }) ?? layout.pages.indices.last {
                let frame = layout.pages[i].frame
                state.page = layoutPageIDs[i]
                state.pageY = Double((top - frame.minY) / max(frame.height, 1))
            }
        }
        return state
    }

    private func apply(_ state: NoteViewState) {
        jumpedPage = nil
        scrollView.zoomScale = snappedZoom(min(max(CGFloat(state.zoom), scrollView.minimumZoomScale), Self.maxZoomFactor))
        let width = scrollView.contentSize.width
        var y = CGFloat(state.y) * width
        // Back to the page it was on, wherever that page is now.
        if let page = state.page, let pageY = state.pageY, pageY.isFinite, let layout,
           layout.pages.count == layoutPageIDs.count, let i = layoutPageIDs.firstIndex(of: page) {
            let frame = layout.pages[i].frame
            y = (frame.minY + CGFloat(pageY) * frame.height) * scrollView.zoomScale
        }
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        // (`snapped`: pages in the middle of the window stay there.)
        scrollView.contentOffset = snapped(CGPoint(x: CGFloat(state.x) * width, y: min(max(y, 0), maxY)))
        renderer.setNeedsRender()
    }

    /// Scrolls by `dy` points on screen (CI: steady scrolling to compare with).
    func scrollBy(_ dy: CGFloat) {
        jumpedPage = nil
        scrollView.contentOffset = snapped(CGPoint(x: scrollView.contentOffset.x, y: scrollView.contentOffset.y + dy))
    }

    /// Zooms to `scale`, keeping the middle of the screen in place (CI: pinching, frame by frame).
    func zoomForTesting(_ scale: CGFloat) {
        let old = max(scrollView.zoomScale, 0.0001)
        let size = scrollView.bounds.size
        let mid = CGPoint(x: (scrollView.contentOffset.x + size.width / 2) / old, y: (scrollView.contentOffset.y - pagesDown + size.height / 2) / old)
        scrollView.zoomScale = scale
        let z = scrollView.zoomScale
        scrollView.contentOffset = CGPoint(x: max(mid.x * z - size.width / 2, 0), y: max(mid.y * z + pagesDown - size.height / 2, 0))
    }

    /// Scrolls so that page `index` is at the top (CI and tests).
    func showPage(_ index: Int, animated: Bool = false) {
        guard let layout, layout.pages.indices.contains(index) else { return }
        let zoom = scrollView.zoomScale
        jumpedPage = layoutPageIDs.indices.contains(index) ? layoutPageIDs[index] : nil
        // The page's top just below what covers the top (the link viewer's buttons).
        let target = snapped(CGPoint(x: scrollView.contentOffset.x, y: layout.pages[index].frame.minY * zoom + pagesDown - topCovered))
        if animated {
            scrollView.setContentOffset(target, animated: true)
        } else {
            scrollView.contentOffset = target
        }
        renderer.setNeedsRender()
        updateLoadedPages()
    }

    /// Strokes currently in the scene (tests).
    var sceneStrokeCount: Int { inkView.strokes.count }

    // MARK: - Layout (fit-width = zoom 1.0)

    private func relayout(forWidth width: CGFloat, keeping place: TopPlace?) {
        // What is being written or held goes into the note first, at the size it was written at.
        if textEditor != nil { endTextEditing() }
        if selection != nil { commitSelection() }
        syncToNote()
        if layout == nil {
            layOut(forWidth: width, keeping: nil)
        } else {
            renderer.together {
                UIView.performWithoutAnimation { layOut(forWidth: width, keeping: place) }
                placedAnew = true
                renderer.place(placeSet())
            }
        }
    }

    private func layOut(forWidth width: CGFloat, keeping place: TopPlace?) {
        let factor = layoutWidth > 0 ? width / layoutWidth : 1
        let zoom = scrollView.zoomScale
        // (Measured from below what covers the top: at the top, it stays at the top.)
        let offsetInUnits = CGPoint(x: scrollView.contentOffset.x / zoom, y: (scrollView.contentOffset.y - pagesDown + topCovered) / zoom)

        let hadLayout = layout != nil
        let oldPageIDs = layoutPageIDs
        let newLayout = OpenTimings.measure("4a show: page layout") { PDFLayout(note: note, width: width, pixel: pixel, equalWidth: Self.equalPageWidth, gap: CGFloat(pageGapSlider.value)) }
        layout = newLayout
        layoutPageIDs = note.toc.pages.map(\.id)
        layoutWidth = width
        layoutGeneration += 1
        convertedPages.removeAll()

        scrollView.zoomScale = 1
        contentView.frame = CGRect(origin: .zero, size: newLayout.contentSize)
        scrollView.contentSize = newLayout.contentSize

        // Pages that were shown keep their old picture (stretched) until the new one is drawn.
        if hadLayout {
            let newIndex = Dictionary(layoutPageIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            var pageMap: [Int: Int] = [:]
            for (old, id) in oldPageIDs.enumerated() { if let i = newIndex[id] { pageMap[old] = i } }
            renderer.setLayout(newLayout, stretchingFrom: pageMap, inkPages: loadedPages)
            dropPicture("resized")
        } else {
            renderer.setLayout(newLayout, pageMap: nil)
            // Shown again: the PDF tiles kept when its tab was left.
            renderer.restoreTiles(noteID: note.id, pageIDs: layoutPageIDs)
        }

        // The ink is reloaded from the note at the new size (the note keeps it in page units).
        loadedPages = []
        syncedPages = [:]
        inkView.strokes = []

        updateZoomOutLimit()
        scrollView.maximumZoomScale = Self.maxZoomFactor
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.zoomScale = snappedZoom(min(max(place?.zoom ?? zoom, scrollView.minimumZoomScale), Self.maxZoomFactor))
        centerContent()
        let z = scrollView.zoomScale
        if let place, let i = layoutPageIDs.firstIndex(of: place.page) {
            let frame = newLayout.pages[i].frame
            scrollView.contentOffset = snapped(CGPoint(x: place.across * width * z,
                                                       y: (frame.minY + place.down * frame.width) * z + pagesDown - topCovered))
        } else {
            scrollView.contentOffset = snapped(CGPoint(x: offsetInUnits.x * factor * z, y: offsetInUnits.y * factor * z + pagesDown - topCovered))
        }
        if let state = pendingViewState {
            pendingViewState = nil
            apply(state)
        }
        if !whenLaidOut.isEmpty {
            let ready = whenLaidOut
            whenLaidOut = []
            ready.forEach { $0() }
        }
        renderer.setNeedsRender()
        requestedPages.removeAll()
        readyPages.removeAll()
        visibleInkPending.removeAll()
        if hadLayout, displayLink != nil {
            inkWaits = true
            inkWaitsUntil = CACurrentMediaTime() + Self.resizeSettle
        } else {
            inkWaits = false
            OpenTimings.measure("4b show: ask for the ink of the visible pages and those around") {
                loadVisiblePages()
                updateLoadedPages()
            }
        }
        if let pending = pendingSearch {
            pendingSearch = nil
            DispatchQueue.main.async { self.showSearchHits(pending.0, current: pending.1) }
        }
        if let query = pendingQuery {
            pendingQuery = nil
            DispatchQueue.main.async { self.continueSearch(query) }
        }
        updateHistoryButtons()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        pageNumber.zoomed(scrollView)
        centerContent()
    }

    /// Zoomed out, the pages are narrower than the screen: centred, with the desk at the sides
    /// (never off to one side). The zoomed view itself is placed in the middle (as Apple's photo
    /// viewer does), not the scroll view's insets: changing the insets while a pinch zooms makes
    /// UIKit move the content to keep the pinch where it was, frame after frame, and back again
    /// (the pages and the ink then shake). The render thread reads where the view is, so the
    /// pages, their PDF, the shadows and the ink all follow the same place.
    ///
    /// Pages shorter than the visible height (a slide or two, at fit width) are in its middle from
    /// top to bottom in the same way: `pagesDown` is then between the scroll position and the
    /// pages, for everything that goes from one to the other.
    private func centerContent() {
        // (Pages shorter than the window: the room for the keyboard counts from its bottom.)
        let spare = keyboardInset > 0 ? max(scrollView.bounds.height - scrollView.contentSize.height, 0) : 0
        let insets = UIEdgeInsets(top: topCovered, left: 0, bottom: keyboardInset + spare, right: 0)
        if scrollView.contentInset != insets { scrollView.contentInset = insets }
        if scrollView.verticalScrollIndicatorInsets.top != topCovered { scrollView.verticalScrollIndicatorInsets.top = topCovered }
        let x = max(scrollView.bounds.width, scrollView.contentSize.width) / 2
        if abs(contentView.center.x - x) > 0.0001 { contentView.center.x = x }
        let down = PagePlacement.shift(contentHeight: scrollView.contentSize.height, height: scrollView.bounds.height - topCovered,
                                       covered: max(barBottom - topCovered, 0))
        if down > 0 || pagesDown > 0 {
            let y = scrollView.contentSize.height / 2 + down
            if abs(contentView.center.y - y) > 0.0001 { contentView.center.y = y }
        }
    }

    /// How far below the scroll view's content the first page's place starts (points): 0 unless
    /// the pages are shorter than the window (`centerContent`). A scroll offset less this, over
    /// the zoom, is a canvas height.
    private var pagesDown: CGFloat {
        let y = contentView.frame.minY
        return y > 0.01 ? y : 0
    }

    /// The floating toolbar's lower edge (iPhone), from the top of the pages' view.
    private var barBottom: CGFloat = 0

    /// The window or the pages changed: the zoom not under its limit, short pages in the middle.
    private func placePages() {
        guard let layout, !scrollView.isZooming, !scrollView.isZoomBouncing else { return }
        // Only where the limit is all the pages' height (else as it always was).
        let whole = PagePlacement.zoomOutLimit(0, visibleHeight: scrollView.bounds.height - max(barBottom, topCovered),
                                               contentHeight: layout.contentSize.height)
        let limit = scrollView.minimumZoomScale
        if whole >= limit - 0.0001, scrollView.zoomScale < limit - 0.0001 {
            let top = (scrollView.contentOffset.y - pagesDown + topCovered) / scrollView.zoomScale
            scrollView.zoomScale = snappedZoom(limit)
            centerContent()
            scrollView.contentOffset = snapped(CGPoint(x: scrollView.contentOffset.x,
                                                       y: top * scrollView.zoomScale + pagesDown - topCovered))
        } else {
            centerContent()
        }
    }

    /// The zoom-out limit for this window and these pages (see `zoomOutLimit`).
    private func updateZoomOutLimit() {
        guard let layout, let tallest = layout.pages.map(\.frame.height).max() else { return }
        let toolbarBottom = toolbarPanel.map { scrollView.convert(CGPoint(x: 0, y: $0.frame.maxY), from: view).y - scrollView.contentOffset.y } ?? 0
        let available = scrollView.bounds.height - max(0, toolbarBottom)
        barBottom = max(0, toolbarBottom)
        let limit = PagePlacement.zoomOutLimit(
            Self.zoomOutLimit(availableHeight: available, pageHeight: tallest, pages: CGFloat(zoomOutPagesSlider.value)),
            visibleHeight: scrollView.bounds.height - max(barBottom, topCovered), contentHeight: layout.contentSize.height)
        if abs(scrollView.minimumZoomScale - limit) > 0.0001 { scrollView.minimumZoomScale = limit }
    }

    // MARK: - Double tap: fit width, or zoomed out

    private let doubleTapToFit = UITapGestureRecognizer()

    /// A double tap with a finger: zoomed in or out, back to fit width; at fit width, out to the
    /// zoom-out limit. In 0.25 s, easing in and out, keeping the place tapped where it was on
    /// the screen (as far as it can).
    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, layout != nil else { return }
        let canvas = tap.location(in: contentView)
        let screenY = tap.location(in: scrollView).y - scrollView.contentOffset.y
        let target = doubleTapZoom
        guard abs(target - scrollView.zoomScale) > 0.001 else { return }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            self.zoom(to: target, keepingCanvasY: canvas.y, atScreenY: screenY)
        } completion: { _ in
            self.snapContentOffset()
            self.onViewStateChange?(self.currentViewState())
        }
    }

    /// Where a double tap goes from here.
    private var doubleTapZoom: CGFloat {
        abs(scrollView.zoomScale - 1) > 0.001 ? 1 : snappedZoom(scrollView.minimumZoomScale)
    }

    private func zoom(to target: CGFloat, keepingCanvasY canvasY: CGFloat, atScreenY screenY: CGFloat) {
        scrollView.zoomScale = target
        centerContent()
        var offset = Self.zoomOffset(canvasY: canvasY, screenY: screenY, zoom: scrollView.zoomScale)
        offset.y += pagesDown
        scrollView.contentOffset = snapped(offset)
    }

    /// The scroll offset at `zoom` that keeps canvas height `canvasY` at `screenY` (centred or
    /// fit width: no sideways offset).
    static func zoomOffset(canvasY: CGFloat, screenY: CGFloat, zoom: CGFloat) -> CGPoint {
        CGPoint(x: 0, y: canvasY * zoom - screenY)
    }

    /// Tests: a double tap at `point` (canvas units), without the animation.
    func doubleTapForTesting(at point: CGPoint) {
        let screenY = point.y * scrollView.zoomScale + pagesDown - scrollView.contentOffset.y
        zoom(to: doubleTapZoom, keepingCanvasY: point.y, atScreenY: screenY)
    }

    /// Tests: fit width again, as a double tap does when zoomed in or out.
    func fitWidthForTesting(tapAt point: CGPoint) {
        let screenY = point.y * scrollView.zoomScale + pagesDown - scrollView.contentOffset.y
        zoom(to: 1, keepingCanvasY: point.y, atScreenY: screenY)
    }
    var minimumZoomForTesting: CGFloat { scrollView.minimumZoomScale }
    /// Tests: a canvas point on the screen, as the render thread draws it and as UIKit has it.
    func screenPointsForTesting(_ p: CGPoint) -> (drawn: CGPoint, uikit: CGPoint) {
        let t = canvasTransform()
        return (CGPoint(x: p.x * t.scale + t.origin.x, y: p.y * t.scale + t.origin.y), contentView.convert(p, to: metalView))
    }
    var zoomScaleNowForTesting: CGFloat { scrollView.zoomScale }
    var pageFramesForTesting: [CGRect] { layout?.pages.map(\.frame) ?? [] }
    var scrollBoundsForTesting: CGRect { scrollView.bounds }
    var contentInsetForTesting: UIEdgeInsets { scrollView.contentInset }
    var contentFrameForTesting: CGRect { contentView.frame }
    /// Canvas units -> pixels of the frame the renderer draws (`RenderCore.captureForTesting`).
    func framePixelForTesting(_ p: CGPoint, frameWidth: Int) -> CGPoint {
        let t = canvasTransform()
        let inView = CGPoint(x: p.x * t.scale + t.origin.x, y: p.y * t.scale + t.origin.y)
        let k = CGFloat(frameWidth) / max(renderer.view.bounds.width, 1)
        return CGPoint(x: inView.x * k, y: inView.y * k)
    }
    /// Draws a frame now and hands over its texture (`RenderCore.captureForTesting`).
    func redrawForTesting() { renderer.setNeedsRender() }
    var contentOffsetForTesting: CGPoint {
        get { scrollView.contentOffset }
        set {
            jumpedPage = nil  // (as scrolled by hand)
            scrollView.contentOffset = newValue
        }
    }
    /// Tests: the page in the middle of the window, nothing else looked at.
    var middlePageForTesting: Int {
        pageIndex(atY: (scrollView.contentOffset.y + scrollView.bounds.height / 2) / max(scrollView.zoomScale, 0.0001))
    }
    var pagesFrameForTesting: CGRect { scrollView.frame }
    // The lasso, for tests: circle a rectangle (canvas units), press a button, put it down.
    var lassoBarForTesting: LassoBarView { overlay.bar }
    var lassoBarFrameForTesting: CGRect? {
        updateOverlay()
        return overlay.barFrame.map { overlay.view.convert($0, to: view) }
    }
    var lassoBarBelowForTesting: Bool { overlay.barBelow }
    var selectionForTesting: InkSelection? { selection }
    var undoEnabledForTesting: Bool { undoButton.isEnabled }
    /// Canvas units -> the editor view's points.
    /// A point in this view -> canvas units.
    func canvasForScreenPointForTesting(_ p: CGPoint) -> CGPoint {
        let t = canvasTransform()
        let q = view.convert(p, to: overlay.view)
        return CGPoint(x: (q.x - t.origin.x) / t.scale, y: (q.y - t.origin.y) / t.scale)
    }
    func screenPointForTesting(_ p: CGPoint) -> CGPoint {
        let t = canvasTransform()
        return overlay.view.convert(CGPoint(x: p.x * t.scale + t.origin.x, y: p.y * t.scale + t.origin.y), to: view)
    }
    func lassoForTesting(_ rect: CGRect) {
        selectStrokes(in: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                           CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)])
        updateOverlay()
    }
    func lassoActionForTesting(_ action: SelectionOverlay.Action) { selectionAction(action) }
    // The eraser, for tests: its circle on the screen, and one touch at a canvas point.
    var screenPerCanvasUnitForTesting: CGFloat { screenPerCanvasUnit }
    var eraserDiameterOnScreenForTesting: CGFloat { 2 * eraserRadius * screenPerCanvasUnit }
    /// Touches the eraser down at `point` (canvas units) and lifts it: the circle shown meanwhile
    /// (its width on the screen) is returned.
    @discardableResult
    func eraseForTesting(at point: CGPoint) -> CGFloat {
        handleEraser(.down, [.init(location: point, time: 1)])
        let shown = (eraserCursor.path?.boundingBox.width ?? 0) * screenPerCanvasUnit
        handleEraser(.up, [.init(location: point, time: 1.01)])
        return shown
    }
    /// The strokes on the canvas now (canvas units) and their widths.
    var canvasStrokesForTesting: [(points: [CGPoint], width: CGFloat)] { inkView.strokes.map { ($0.points, $0.width) } }
    /// A rectangle in page `index`'s ink units (as `PageStroke`), in canvas units.
    func canvasRectForTesting(page index: Int, pageUnits r: CGRect) -> CGRect {
        guard let frame = layout?.pages[index].frame else { return .zero }
        let k = canvasPerInkUnit(page: index)
        return CGRect(x: frame.minX + r.minX * k, y: frame.minY + r.minY * k, width: r.width * k, height: r.height * k)
    }
    func placeSelectionForTesting() { commitSelection() }
    func moveSelectionForTesting(by d: CGPoint) {
        guard let selection else { return }
        let from = selection.frameCenter
        beginManipulation(.move, at: from)
        updateManipulation(to: CGPoint(x: from.x + d.x, y: from.y + d.y))
    }
    func endManipulationForTesting() {
        manipulation = nil
        updateHistoryButtons()
        updateOverlay()
    }
    var manipulatingForTesting: Bool { manipulation != nil }
    func syncForTesting() { syncToNote() }
    var subBarFrameForTesting: CGRect { subBarView?.frame ?? .zero }
    /// What the sub bar shows besides undo / redo (its buttons and labels).
    var subBarContentForTesting: [UIView] {
        guard let content = subBarView?.content else { return [] }
        return (content as? UIStackView)?.arrangedSubviews ?? [content]
    }
    var searchHitsForTesting: [NoteSearch.Hit] { searchHits }
    var searchIndexForTesting: Int { searchIndex }
    var sideToolForTesting: ChromeTool? { toolBarView.sideTool }
    func setZoomForTesting(_ zoom: CGFloat) {
        scrollView.zoomScale = zoom
        centerContent()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        let zoom = snappedZoom(scale)
        if abs(zoom - scrollView.zoomScale) > 0.000001 {
            scrollView.zoomScale = zoom
        }
        snapContentOffset()
        onViewStateChange?(currentViewState())
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // (Before iOS 17.4, no sideways rubber band: held at the side.)
        if #unavailable(iOS 17.4), !scrollView.isZooming {
            let minX = -scrollView.contentInset.left
            let maxX = max(scrollView.contentSize.width - scrollView.bounds.width + scrollView.contentInset.right, minX)
            let x = min(max(scrollView.contentOffset.x, minX), maxX)
            if x != scrollView.contentOffset.x { scrollView.contentOffset.x = x }
        }
        if scrollView.isDragging { jumpedPage = nil }  // (the scroll bar's knob too)
        if !isViewer { pageNumber.scrolled(scrollView, page: { currentPageIndex }, count: note.pageCount) }
        if textEditor == nil, caretScrollTarget == nil { shrinkKeyboardInset() }
        defer { if Self.scrollProbe { recordScrollProbe() } }
        guard scrollView.isDragging, !viewingOnly, !readingMode else { return }
        let beyond = scrollView.contentOffset.y + scrollView.bounds.height - keyboardInset
            - max(scrollView.contentSize.height, scrollView.bounds.height)
        // Only the note itself pulled (a finger or the Pencil on the page), not the scroll bar's
        // knob dragged down to the end.
        setPullArmed(beyond > CGFloat(pullSlider.value) && pullingTheNote)
    }

    /// The note itself is being dragged by a finger or the Pencil, upwards (past the last page
    /// that is a pull). Dragging the scroll bar's knob also scrolls the note (`isDragging`), but
    /// not through the scroll view's pan: that is not active then, or (if it were) the finger
    /// goes down the screen while the note goes the same way.
    private var pullingTheNote: Bool {
        let pan = scrollView.panGestureRecognizer
        guard pan.state == .began || pan.state == .changed else { return false }
        return pan.translation(in: scrollView).y < 0
    }

    /// Pulled far enough past the last page ("離すとページを追加"): the new page is prepared now
    /// (its template adopted, its entry made), so letting go only has to show it.
    func setPullArmed(_ armed: Bool) {
        guard armed != pullArmed else { return }
        pullArmed = armed
        pullLabel.isHidden = !armed
        if armed {
            if hapticsToggle.isOn { impactFeedback.impactOccurred() }
            preparedPage = note.paperCopy(of: note.pageCount - 1)
            FrameLog.shared.mark("「離すと追加」表示・新しいページを準備")
        } else {
            preparedPage = nil  // pulled back: letting go now adds nothing
            FrameLog.shared.mark("「離すと追加」が消えた（戻した）")
        }
    }

    private var preparedPage: NotePage?

    /// Let go while armed: the prepared page (the last page's paper, as "現在のテンプレート") is added.
    func addPageFromPull() {
        guard pullArmed else { return }
        pullArmed = false
        pullLabel.isHidden = true
        let page = preparedPage ?? note.paperCopy(of: note.pageCount - 1)
        preparedPage = nil
        note.insertPages([page], at: note.pageCount)
        refreshScrollProbe()
    }

    /// Pull to add: the page is added as the finger lets go, before the scroll view starts to bounce
    /// back, so it simply comes to rest on the new page (no bounce interrupted half way).
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard pullArmed else { return }
        FrameLog.shared.begin("引っ張ってページを追加")
        FrameLog.shared.mark("離した")
        addPageFromPull()
        targetContentOffset.pointee = snapped(scrollView.contentOffset)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        FrameLog.shared.mark("スクロールのアニメーション終了")
        caretScrollTarget = nil
        if textEditor == nil { shrinkKeyboardInset() }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        FrameLog.shared.mark(decelerate ? "指を離した（慣性あり）" : "指を離した")
        if !decelerate {
            snapContentOffset()
            pageNumber.stopped()
            onViewStateChange?(currentViewState())
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        FrameLog.shared.mark("スクロール停止")
        snapContentOffset()
        pageNumber.stopped()
        onViewStateChange?(currentViewState())
    }

    private func snappedZoom(_ zoom: CGFloat) -> CGFloat {
        guard let layout else { return zoom }
        let widthInPixels = (layout.contentSize.width / pixel).rounded()
        let snapped = (zoom * widthInPixels).rounded() / widthInPixels
        return min(max(snapped, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
    }

    private func snapped(_ offset: CGPoint) -> CGPoint {
        let minX: CGFloat = 0
        let maxX = max(scrollView.contentSize.width - scrollView.bounds.width, minX)
        let maxY = max(scrollView.contentSize.height - scrollView.bounds.height, -topCovered) + keyboardInset
        let p = pixel
        return CGPoint(
            x: (min(max(offset.x, minX), maxX) / p).rounded() * p,
            y: (min(max(offset.y, -topCovered), maxY) / p).rounded() * p
        )
    }

    private func snapContentOffset() {
        let target = snapped(scrollView.contentOffset)
        if target != scrollView.contentOffset {
            scrollView.contentOffset = target
        }
    }

    // MARK: - Strokes

    /// Canvas units per page unit on the page being worked on (where the pen, eraser or lasso
    /// last came down): pen width, eraser size and shapes are in page units.
    private var canvasUnitsPerPageUnit: CGFloat { canvasPerInkUnit(page: activePage) }
    private var activePage = 0

    /// The page of the stroke being written (only its parts on that page are kept).
    private var strokeFrame: CGRect?

    /// The stroke just written as ink: its parts on its page, each its own stroke, cut at the
    /// page's edges. A stroke that never left the page is kept as it is (the same object: the
    /// renderer goes on drawing it until it is on the GPU); otherwise the first part keeps it.
    private func keepOnPage(_ stroke: InkStroke) -> [InkStroke] {
        stroke.clip = nil
        guard let frame = strokeFrame else { return [stroke] }
        let runs = Self.pieces(of: stroke.points, inside: frame)
        guard let first = runs.first else { return [] }
        if runs.count == 1, first.count == stroke.points.count { return [stroke] }
        // Dashed or dotted: each part keeps the pattern where it was along the whole line.
        let whole = stroke.points
        var along: CGFloat = 0
        var phases: [CGFloat] = []
        for run in runs {
            along = stroke.style == .solid ? 0 : InkGeometry.arcPosition(of: run[0], along: whole, from: along)
            phases.append(stroke.phase + along)
        }
        stroke.points = first
        stroke.phase = phases[0]
        return [stroke] + zip(runs.dropFirst(), phases.dropFirst()).map { run, phase in
            let piece = InkStroke(width: stroke.width, color: stroke.color)
            piece.points = run
            piece.style = stroke.style
            piece.phase = phase
            piece.paints = stroke.paints
            return piece
        }
    }

    /// The runs of `points` inside `frame`, each ending (and starting) at the edge where the
    /// line leaves (and comes back into) the frame.
    static func pieces(of points: [CGPoint], inside frame: CGRect) -> [[CGPoint]] {
        var runs: [[CGPoint]] = []
        var current: [CGPoint] = []
        var previous: CGPoint?
        for p in points {
            let inside = frame.contains(p)
            if let q = previous {
                let wasInside = frame.contains(q)
                if wasInside, !inside {
                    current.append(edgePoint(from: q, to: p, in: frame))
                    runs.append(current)
                    current = []
                } else if !wasInside, inside {
                    current = [edgePoint(from: p, to: q, in: frame)]
                }
            }
            if inside { current.append(p) }
            previous = p
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// Where the segment from `inside` to `outside` leaves `frame` (a hair inside it).
    static func edgePoint(from inside: CGPoint, to outside: CGPoint, in frame: CGRect) -> CGPoint {
        let inner = frame.insetBy(dx: 0.001, dy: 0.001)
        var t: CGFloat = 1
        let dx = outside.x - inside.x, dy = outside.y - inside.y
        if dx > 0, outside.x > inner.maxX { t = min(t, (inner.maxX - inside.x) / dx) }
        if dx < 0, outside.x < inner.minX { t = min(t, (inner.minX - inside.x) / dx) }
        if dy > 0, outside.y > inner.maxY { t = min(t, (inner.maxY - inside.y) / dy) }
        if dy < 0, outside.y < inner.minY { t = min(t, (inner.minY - inside.y) / dy) }
        t = max(0, min(1, t))
        return CGPoint(x: inside.x + dx * t, y: inside.y + dy * t)
    }

    /// The page containing `point` (canvas units), if any.
    private func page(containing point: CGPoint) -> Int? {
        layout?.pages.firstIndex { $0.frame.contains(point) }
    }

    /// Pencil input. Everything one input event changes in the scene reaches the renderer as one
    /// state (`InkScene.batch`): when the pen lifts, the live stroke ends and the same stroke is
    /// added to the committed ink in the same hand-over, so no frame is drawn without it.
    func handle(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        if phase == .down {
            dropPicture("pen")
            finishResizing()
        }
        // The Pencil writes: text selected with a finger is let go.
        if phase == .down, textSelection.hasSelectedText { textSelection.clear(.pen) }
        defer {
            if (phase == .up || phase == .cancel), inkView.live == nil, !afterPenUp.isEmpty {
                let actions = afterPenUp
                afterPenUp.removeAll()
                DispatchQueue.main.async { actions.forEach { $0() } }
            }
        }
        lastPencilInput = CACurrentMediaTime()
        let start = CACurrentMediaTime()
        var handled: CFTimeInterval = 0
        inkView.batch {
            handleInput(phase, samples)
            handled = CACurrentMediaTime()
        }
        if phase == .up {
            let end = CACurrentMediaTime()
            liftTimings["input"] = (handled - start) * 1000
            liftTimings["handOver"] = (end - handled) * 1000
            liftTimings["total"] = (end - start) * 1000
        }
        // Nothing that can wait runs while writing, nor in the seconds after.
        UserActivity.shared.touched(down: phase != .up && phase != .cancel)
    }

    /// Tests: how long lifting the pen took on the main thread, by part (ms).
    private(set) var liftTimings: [String: Double] = [:]
    private func markLift(_ name: String, since start: CFTimeInterval) -> CFTimeInterval {
        let now = CACurrentMediaTime()
        liftTimings[name] = (now - start) * 1000
        return now
    }

    private func handleInput(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        // The touch that ended writing in a text box: nothing more (no ink, no new box) until lifted.
        if endedTextWithThisTouch, phase != .down {
            if phase == .up || phase == .cancel { endedTextWithThisTouch = false }
            return
        }
        endedTextWithThisTouch = false
        if phase == .down { FrameLog.shared.begin("書く（ペンを置いた）") }
        if phase == .down, let first = samples.first, inkView.live == nil {
            activePage = page(containing: first.location) ?? pageIndex(atY: first.location.y)
        }
        // A selection: the Pencil grabs it (or a handle) when touching it, and puts it down when
        // touching elsewhere.
        if phase == .down, let first = samples.first, inkView.live == nil, eraserSnapshot == nil, lassoPoints == nil {
            overlay.hidePaste()
            textTapConsumed = false
            // Writing in a text box: its handles (and the frame round it) as when it is held,
            // writing going on; a touch elsewhere only ends it (no new box, nothing held).
            if textEditor != nil {
                if let editing = editingSelection,
                   let handle = editing.hit(first.location, tolerance: touchTolerance, handleOffset: handleOffset) {
                    // On the box itself (the text view takes the touches on the text): nothing.
                    if case .move = handle {
                        textTapConsumed = true
                        textPencilStart = nil
                        return
                    }
                    beginManipulation(handle, at: first.location)
                    pencilManipulating = true
                    textPencilStart = nil
                    return
                }
                // Ended: the pen is taken up again (`endTextEditing`); this touch does nothing else.
                endTextEditing()
                textTapConsumed = true
                endedTextWithThisTouch = true
                return
            }
            if let selection, let handle = selection.hit(first.location, tolerance: touchTolerance, handleOffset: handleOffset) {
                beginManipulation(handle, at: first.location)
                pencilManipulating = true
                textPencilStart = first.location
                return
            }
            if selection != nil {
                commitSelection()
                textTapConsumed = tool != .text
            }
        }
        if pencilManipulating {
            switch phase {
            case .move:
                if let last = samples.last { updateManipulation(to: last.location) }
            case .up, .cancel:
                manipulation = nil
                pencilManipulating = false
                // The text tool: a tap on the text box held as a block starts writing in it.
                if phase == .up, tool == .text, let start = textPencilStart, let end = samples.last?.location,
                   hypot(end.x - start.x, end.y - start.y) <= touchTolerance, let selection, selection.isTextBox {
                    beginEditingSelectedTextBox(at: start)
                }
                textPencilStart = nil
                updateHistoryButtons()
                updateOverlay()
            case .down:
                break
            }
            return
        }
        if tool == .text, inkView.live == nil, eraserSnapshot == nil, lassoPoints == nil {
            handleTextPencil(phase, samples)
            return
        }
        if (tool == .lasso && inkView.live == nil && eraserSnapshot == nil) || lassoPoints != nil {
            handleLasso(phase, samples)
            return
        }
        if (tool == .eraser && inkView.live == nil) || eraserSnapshot != nil {
            handleEraser(phase, samples)
            return
        }
        switch phase {
        case .down:
            guard let first = samples.first else { return }
            // Ink only on a page: touching down outside every page draws nothing (until lifted).
            guard let start = page(containing: first.location), let pageFrame = layout?.pages[start].frame else { return }
            strokeFrame = pageFrame
            let zoom = scrollView.zoomScale
            // Width in page units, converted to canvas units; not divided by the zoom. By the shape
            // of the page it begins on, for the whole stroke (a shape made of it too).
            let width = CGFloat(PenSettings.shared.width) * Self.penScale(on: pageFrame.size)
            let stroke = InkStroke(width: width * canvasUnitsPerPageUnit, color: penColor)
            stroke.style = PenSettings.shared.style
            // The pen's colour painted over the page, whatever is under it.
            stroke.paints = true
            // Drawn only on its page while written: off the page it is not shown (and not on
            // another page), back on the page it goes on (as Goodnotes).
            stroke.clip = pageFrame
            strokeStartTime = first.time
            lastSampleTime = first.time
            liveRaw = [first.location]
            liveUnitsPerPoint = 1 / zoom
            let hooks = hookSettings
            hookTracker = hooks.strength > 0 ? PenHookTrim.Tracker(hooks) : nil
            hookTracker?.add(PenHookTrim.Sample(point: first.location, time: first.time, force: first.force))
            hookStart = 0
            headDecided = hookTracker == nil
            savedIndex = nil
            inkView.live = stroke
            stroke.points += modeler.begin(at: first.location, time: first.time, unitsPerPoint: 1 / zoom)
            refreshLive(stroke, from: 0)
            shapeEdit = nil
            resetHold(at: first.location, time: first.time)
        case .move:
            guard let stroke = inkView.live else { return }
            if shapeEdit != nil {
                if let last = samples.last { lastSampleTime = last.time; updateShape(to: last.location) }
                return
            }
            let start = max(stroke.points.count - 1, 0)
            // Off the page the stroke goes on as one motion (the modeler, scratch-outs and shapes
            // see all of it); only its parts on the page are shown and kept.
            for sample in samples {
                feed(sample, into: stroke)
                liveRaw.append(sample.location)
            }
            // A hook at the start: told once the stroke has gone far enough, then cut at once.
            if !headDecided, let cut = hookTracker?.headCut(final: false) {
                headDecided = true
                if cut > 0, let count = hookTracker?.samples.count { cutHead(cut, upTo: count, stroke) }
            }
            refreshLive(stroke, from: start)
            // Holding the Pencil still turns the stroke into a shape.
            for sample in samples {
                lastSampleTime = sample.time
                let radius = CGFloat(holdRadiusSlider.value) / scrollView.zoomScale
                if hypot(sample.location.x - holdAnchor.x, sample.location.y - holdAnchor.y) > radius {
                    resetHold(at: sample.location, time: sample.time)
                } else if !holdTried, sample.time - holdStart >= Double(holdTimeSlider.value) {
                    recognizeShape(pen: sample.location)
                    if shapeEdit != nil { break }
                }
            }
            if shapeEdit != nil, let last = samples.last { updateShape(to: last.location) }
        case .up:
            guard let stroke = inkView.live, let last = samples.last else { return }
            holdTimer?.invalidate()
            if let edit = shapeEdit {
                // A shape: commit it as an ordinary stroke (one undo step); never a scribble.
                shapeEdit = nil
                stroke.points = edit.current.outline(step: canvasUnitsPerPageUnit)
                inkView.prediction = []
                inkView.live = nil
                pushUndo(inkView.strokes)
                let kept = keepOnPage(stroke)
                kept.forEach { $0.written = (strokeStartTime, last.time) }
                inkView.strokes += kept
                shapeLog.append(["case": shapeLogCase, "event": "committed"].merging(edit.current.summary) { $1 })
                return
            }
            var mark = CACurrentMediaTime()
            let previous = stroke.points
            var from = max(stroke.points.count - 1, 0)
            // The stroke ends here, without a hook at either end (see `endStroke`).
            from = min(from, endStroke(stroke, up: last))
            mark = markLift("modelerEnd", since: mark)
            if stroke.points.isEmpty { stroke.points = [last.location] }
            let dirty = Array(previous.isEmpty ? [] : previous[min(from, previous.count - 1)...])
                + Array(stroke.points[min(from, stroke.points.count - 1)...]) + inkView.prediction
            inkView.prediction = []
            inkView.live = nil
            // The stroke becomes ink in this same hand-over: its parts on its page (one stroke
            // when it never left it). Whether it was a scratch-out (and what it erases) is worked
            // out off the main thread from the whole motion, on and off the page; the result is
            // applied in one hand-over (`applyFinishedLifts`), and only then is the note told (one
            // undo step for the stroke and what it did).
            let motion = stroke.points
            let pieces = keepOnPage(stroke)
            pieces.forEach { $0.written = (strokeStartTime, last.time) }
            inkView.strokes += pieces
            inkView.invalidate(dirty, width: stroke.width)
            mark = markLift("commit", since: mark)
            if pieces.isEmpty { inkView.retire(stroke) }  // nothing on the page: not drawn any more
            if tool == .pen, !pieces.isEmpty {
                startLiftJob(pieces, motion: motion, up: last)
            } else {
                pushUndo(inkView.strokes)
            }
            _ = markLift("handOff", since: mark)
        case .cancel:
            holdTimer?.invalidate()
            shapeEdit = nil
            if let stroke = inkView.live {
                let dirty = stroke.points + inkView.prediction
                inkView.live = nil
                inkView.prediction = []
                inkView.retire(stroke)
                inkView.invalidate(dirty, width: stroke.width)
            }
        }
    }

    private var hookSettings: PenHookTrim.Settings {
        PenHookTrim.Settings(strength: CGFloat(hookStrengthSlider.value), forceRatio: CGFloat(hookForceSlider.value),
                             maxLength: CGFloat(hookLengthSlider.value) * liveUnitsPerPoint,
                             minAngle: CGFloat(hookAngleSlider.value) * .pi / 180)
    }

    // MARK: - Hooks (cut on the main thread, at once)

    /// Feeds one sample of the stroke being written. Before a sample with pressure (one a hook
    /// at the end would be cut after) the modeler's state is saved, so lifting can go back to it.
    private func feed(_ sample: PencilStrokeRecognizer.Sample, into stroke: InkStroke) {
        if hookTracker != nil {
            let index = hookTracker?.samples.count ?? 0
            let strong = hookTracker?.add(PenHookTrim.Sample(point: sample.location, time: sample.time, force: sample.force)) ?? false
            if strong, index >= hookStart + 1 { saveModeler(at: index, stroke) }
        }
        stroke.points += modeler.move(to: sample.location, time: sample.time)
    }

    private func saveModeler(at index: Int, _ stroke: InkStroke) {
        modeler.save()
        savedIndex = index
        savedPointCount = stroke.points.count
    }

    /// The hook at the start: the stroke modeled again from sample `p` (a few dozen samples at
    /// most: it is told within the stroke's first stretch).
    private func cutHead(_ p: Int, upTo end: Int, _ stroke: InkStroke) {
        guard let tracker = hookTracker, p < end else { return }
        let samples = tracker.samples
        let old = stroke.points
        savedIndex = nil
        stroke.points = modeler.begin(at: samples[p].point, time: samples[p].time, unitsPerPoint: liveUnitsPerPoint)
        for i in (p + 1)..<end {
            if tracker.strong[i] { saveModeler(at: i, stroke) }
            stroke.points += modeler.move(to: samples[i].point, time: samples[i].time)
        }
        hookStart = p
        inkView.invalidate(old + stroke.points, width: stroke.width)
    }

    /// Ends the stroke at the lifted sample, or, when its end is a hook, at the sample before
    /// the hook: back to the modeler's state saved just before that sample, which is then fed
    /// as the end (exactly the points the stroke would have had ending there). Returns the
    /// first point index that changed.
    private func endStroke(_ stroke: InkStroke, up last: PencilStrokeRecognizer.Sample) -> Int {
        let unchanged = max(stroke.points.count - 1, 0)
        guard hookTracker != nil else {
            stroke.points += modeler.end(at: last.location, time: last.time)
            return unchanged
        }
        hookTracker?.add(PenHookTrim.Sample(point: last.location, time: last.time, force: last.force))
        let count = hookTracker?.samples.count ?? 0
        var changedFrom = unchanged
        if !headDecided {
            headDecided = true
            if let cut = hookTracker?.headCut(final: true), cut > 0 {
                cutHead(cut, upTo: count - 1, stroke)
                changedFrom = 0
            }
        }
        let cut = hookTracker?.tailCut(start: hookStart) ?? 0
        let k = count - 1 - cut
        if cut > 0, savedIndex == k, modeler.canRestore, let samples = hookTracker?.samples {
            modeler.restore()
            stroke.points = Array(stroke.points[..<min(savedPointCount, stroke.points.count)])
            changedFrom = min(changedFrom, max(stroke.points.count - 1, 0))
            stroke.points += modeler.end(at: samples[k].point, time: samples[k].time)
        } else {
            stroke.points += modeler.end(at: last.location, time: last.time)
        }
        if hookStart > 0 || (cut > 0 && savedIndex == k) {
            hookLog.append(["cutStart": hookStart, "cutEnd": savedIndex == k ? cut : 0, "samples": count])
            if hookLog.count > 100 { hookLog.removeFirst() }
        }
        hookTracker = nil
        return changedFrom
    }

    // MARK: - Lifting the pen: the scratch-out test off the main thread

    /// What the background needs to decide about a stroke just written: copies only (nothing
    /// here is read on the main thread meanwhile), plus the objects to act on when it is back.
    private struct LiftJob {
        /// The ink kept: the stroke's parts on its page (main thread only), and their points then.
        let pieces: [InkStroke]
        let piecePoints: [[CGPoint]]
        /// The whole modeled motion, on and off the page (what the scratch-out test looks at).
        let points: [CGPoint]
        let width: CGFloat
        let color: SIMD3<Float>
        let raw: [CGPoint]
        let duration: TimeInterval
        let step: CGFloat
        let scribble: ScribbleTuning
        let others: [InkStroke]                 // copies of the strokes it could erase
        let originals: [InkStroke]              // the same, the real ones (main thread only)
        /// The new rule: the page, the scratch-out and every stroke of the page in the order
        /// written (`originals` too); nil: the rule before, with `scribble` and `others`.
        let page: PageInk?
    }

    private struct PageInk {
        let page: ScribbleJudge.Page
        let scribble: ScribbleJudge.Drawn
        let strokes: [ScribbleJudge.Drawn]
        let dotSide: Double

        func judge() -> ScribbleJudge.Answer { ScribbleJudge.judge(scribble, others: strokes, on: page, dotSide: dotSide) }
    }

    /// The page's strokes for the new rule: all of them (the ones before and after a stroke
    /// matter), lines only, in the order written.
    private func pageInk(raw: [CGPoint], width: CGFloat, until end: TimeInterval,
                         without own: Set<ObjectIdentifier>) -> (ink: PageInk, originals: [InkStroke])? {
        guard let layout, layout.pages.indices.contains(activePage) else { return nil }
        let originals = inkView.strokes.filter {
            !$0.isElement && pageIndex(of: $0) == activePage && !own.contains(ObjectIdentifier($0))
        }
        let ink = PageInk(page: .init(frame: layout.pages[activePage].frame),
                          scribble: .init(points: raw, width: width, from: strokeStartTime, to: end),
                          strokes: originals.map { .init(points: $0.points, width: $0.width, from: $0.written?.from, to: $0.written?.to) },
                          dotSide: Self.scribbleDotSide)
        return (ink, originals)
    }

    private struct ScribbleTuning {
        let minSwings: Int, minInkPasses: Int, minCoverage: CGFloat
        let minSwingsPerSecond: CGFloat, maxSpacing: CGFloat, byTurns: Bool
    }

    private enum LiftResult {
        case keep
        case scribble(erase: [Int], swings: Int, ms: Double)  // indexes into `originals`
    }

    private let liftQueue = DispatchQueue(label: "FlowNote.lift", qos: .userInteractive)
    private var pendingLifts = 0
    /// What waits for the scratch-out tests still running (undo, closing): run when they are done.
    private var afterLifts: [() -> Void] = []
    /// Results handed from `liftQueue` to the main thread.
    private final class LiftInbox {
        private let lock = NSLock()
        private var items: [(LiftJob, LiftResult)] = []
        func put(_ item: (LiftJob, LiftResult)) { lock.lock(); items.append(item); lock.unlock() }
        func take() -> [(LiftJob, LiftResult)] {
            lock.lock()
            defer { items.removeAll(); lock.unlock() }
            return items
        }
    }
    private let liftInbox = LiftInbox()

    private func startLiftJob(_ pieces: [InkStroke], motion: [CGPoint], up last: PencilStrokeRecognizer.Sample) {
        guard let stroke = pieces.first else { return }
        let own = Set(pieces.map(ObjectIdentifier.init))
        let step = 2 * canvasUnitsPerPageUnit
        let raw = liveRaw + [last.location]
        var others: [InkStroke] = [], originals: [InkStroke] = []
        let scribble = ScribbleTuning(minSwings: Int(swingsSlider.value.rounded()), minInkPasses: Int(inkCrossSlider.value.rounded()),
                                      minCoverage: CGFloat(scribbleAreaSlider.value), minSwingsPerSecond: CGFloat(speedSlider.value),
                                      maxSpacing: CGFloat(densitySlider.value), byTurns: turnsToggle.isOn)
        // Only strokes the scratch-out can reach (its raw outline, grown by the most it paints
        // beyond its path and a step) are looked at; copied, so the background reads nothing the
        // main thread may change.
        var page: PageInk?
        if Self.usesNewScribbleRule, let found = pageInk(raw: raw, width: stroke.width, until: last.time, without: own) {
            page = found.ink
            originals = found.originals
        }
        var box = CGRect.null
        for p in raw { box = box.union(CGRect(origin: p, size: .zero)) }
        box = box.insetBy(dx: -5 * step - 1, dy: -5 * step - 1)
        for other in (page == nil ? inkView.strokes : []) where !own.contains(ObjectIdentifier(other)) && !other.isElement
            && other.bounds.insetBy(dx: -other.width, dy: -other.width).intersects(box) {
            let copy = InkStroke(width: other.width, color: other.color)
            copy.points = other.points
            others.append(copy)
            originals.append(other)
        }
        let job = LiftJob(pieces: pieces, piecePoints: pieces.map(\.points), points: motion, width: stroke.width,
                          color: stroke.color, raw: raw,
                          duration: last.time - strokeStartTime, step: step, scribble: scribble,
                          others: others, originals: originals, page: page)
        pendingLifts += 1
        let inbox = liftInbox
        liftQueue.async { [weak self] in
            inbox.put((job, Self.decide(job)))
            DispatchQueue.main.async { self?.applyFinishedLifts() }
        }
    }

    /// On `liftQueue`: a scratch-out (and what it erases), or not.
    private static func decide(_ job: LiftJob) -> LiftResult {
        let start = CACurrentMediaTime()
        if let page = job.page {
            let answer = page.judge()
            return answer.erased.isEmpty ? .keep
                : .scribble(erase: answer.erased, swings: answer.swings, ms: (CACurrentMediaTime() - start) * 1000)
        }
        let tuning = job.scribble
        let scribble = InkStroke(width: job.width, color: job.color)
        scribble.points = job.points
        // Scribble-erase (pen only): erase the strokes the scratch-out paints over; the scribble
        // itself is not kept. A scribble that would erase nothing (it only painted a small part
        // of a long line, say) stays on the page as ordinary ink.
        guard let targets = InkGeometry.scribbleTargets(scribble, raw: job.raw, others: job.others,
                                                        minSwings: tuning.minSwings, minInkPasses: tuning.minInkPasses,
                                                        minCoverage: tuning.minCoverage, step: job.step,
                                                        duration: job.duration, minSwingsPerSecond: tuning.minSwingsPerSecond,
                                                        maxSpacing: tuning.maxSpacing, scribbleByTurns: tuning.byTurns),
              !targets.isEmpty else { return .keep }
        let ids = Set(targets.map(ObjectIdentifier.init))
        let erase = job.others.indices.filter { ids.contains(ObjectIdentifier(job.others[$0])) }
        let ms = (CACurrentMediaTime() - start) * 1000
        return .scribble(erase: erase, swings: InkGeometry.swingCount(job.raw, step: job.step, minSwing: job.step), ms: ms)
    }

    /// On the main thread: what the background decided, in one hand-over. A stroke changed or
    /// gone meanwhile (moved with the lasso, erased, undone) is left as it is.
    private func applyFinishedLifts() {
        let finished = liftInbox.take()
        guard !finished.isEmpty else { return }
        pendingLifts -= finished.count
        inkView.batch {
            for (job, result) in finished {
                let present = Set(inkView.strokes.map(ObjectIdentifier.init))
                guard case .scribble(let erase, let swings, let ms) = result, let first = job.pieces.first,
                      job.pieces.allSatisfy({ present.contains(ObjectIdentifier($0)) }),
                      zip(job.pieces, job.piecePoints).allSatisfy({ $0.points == $1 }) else { continue }
                let ids = Set(erase.map { ObjectIdentifier(job.originals[$0]) } + job.pieces.map(ObjectIdentifier.init))
                let before = inkView.strokes.count
                inkView.strokes.removeAll { ids.contains(ObjectIdentifier($0)) }
                noteScribble(new: job.page != nil, swings: swings, ms: ms, erased: before - inkView.strokes.count - job.pieces.count)
                // Dropped on purpose, in this same hand-over: the renderer stops drawing it as a
                // stroke just written (it may still be doing so, its committed copy not yet on
                // the GPU), in the same frame the strokes it erased go.
                inkView.retire(first)
                inkView.setNeedsDisplay()
            }
        }
        pushUndo(inkView.strokes)
        if pendingLifts == 0, !afterLifts.isEmpty {
            let actions = afterLifts
            afterLifts.removeAll()
            actions.forEach { $0() }
        }
    }

    // MARK: Scratch-outs in the log (「ログを書き出す」): counts only, no shapes, places or names

    /// The last scratch-out that erased: when, and its line.
    private var lastScribble: (at: CFTimeInterval, line: String)?
    private(set) var scribbleNotesForTesting: [String] = []

    private func noteScribble(new: Bool, swings: Int, ms: Double, erased: Int) {
        let line = "判定 \(new ? "新しい" : "前の") / 折返し \(swings)回 / 計算 \(String(format: "%.1f", ms))ms / 消した線 \(erased)本"
        lastScribble = (CACurrentMediaTime(), line)
        writeScribbleNote(line)
    }

    /// Undone within 3 seconds: it may have been a mistake of the rule.
    private func noteUndoneScribble() {
        guard let last = lastScribble else { return }
        lastScribble = nil
        let after = CACurrentMediaTime() - last.at
        if after <= 3 { writeScribbleNote("間違いかも（消えてから\(String(format: "%.1f", after))秒で元に戻した） / \(last.line)") }
    }

    private func writeScribbleNote(_ line: String) {
        scribbleNotesForTesting.append(line)
        if scribbleNotesForTesting.count > 100 { scribbleNotesForTesting.removeFirst() }
        FrameLog.shared.append("ゴシゴシの記録 \(line)\n")
    }

    /// Runs `action` now, or, while a scratch-out test is still running, once it is done (the
    /// main thread never waits for it).
    func whenLiftsDone(_ action: @escaping () -> Void) {
        if pendingLifts == 0 { action() } else { afterLifts.append(action) }
    }

    var hasPendingLifts: Bool { pendingLifts > 0 }

    /// Tests: wait for the scratch-out tests and apply them.
    func finishLiftsForTesting() {
        liftQueue.sync {}
        applyFinishedLifts()
    }

    /// Tests: the hook strength, and what was cut.
    func setHookTrimForTesting(strength: Float) { hookStrengthSlider.slider.value = strength }
    private(set) var hookLog: [[String: Int]] = []
    var committedTimesForTesting: [StrokeTimes.Times?] { inkView.strokes.map(\.written) }
    var committedPointsForTesting: [[CGPoint]] { inkView.strokes.map(\.points) }
    var predictionForTesting: [CGPoint] { inkView.prediction }
    var zoomScaleForTesting: CGFloat { scrollView.zoomScale }

    private func scribbleTargets(_ stroke: InkStroke, raw: [CGPoint], duration: TimeInterval, step: CGFloat) -> [InkStroke]? {
        InkGeometry.scribbleTargets(stroke, raw: raw, others: inkView.strokes.filter { !$0.isElement },
                                    minSwings: Int(swingsSlider.value.rounded()),
                                    minInkPasses: Int(inkCrossSlider.value.rounded()),
                                    minCoverage: CGFloat(scribbleAreaSlider.value), step: step,
                                    duration: duration,
                                    minSwingsPerSecond: CGFloat(speedSlider.value),
                                    maxSpacing: CGFloat(densitySlider.value),
                                    scribbleByTurns: turnsToggle.isOn)
    }

    // MARK: - Shapes

    /// The Pencil moved: hold detection starts again from here.
    private func resetHold(at point: CGPoint, time: TimeInterval) {
        holdAnchor = point
        holdStart = time
        holdTried = false
        holdTimer?.invalidate()
        guard let stroke = inkView.live else { return }
        // The Pencil may send no events while perfectly still, so a timer also watches.
        holdTimer = Timer.scheduledTimer(withTimeInterval: Double(holdTimeSlider.value), repeats: false) { [weak self] _ in
            guard let self, self.inkView.live === stroke, self.shapeEdit == nil, !self.holdTried else { return }
            self.recognizeShape(pen: self.liveRaw.last ?? self.holdAnchor)
        }
    }

    private func recognizeShape(pen: CGPoint) {
        guard tool == .pen, let stroke = inkView.live, shapeEdit == nil else { return }
        holdTried = true
        let step = 2 * canvasUnitsPerPageUnit
        // A scratch-out held still before lifting stays a scratch-out (erased on lift).
        if Self.usesNewScribbleRule,
           let page = pageInk(raw: liveRaw, width: stroke.width, until: lastSampleTime, without: [ObjectIdentifier(stroke)]) {
            if !page.ink.judge().erased.isEmpty { return }
        } else if let targets = scribbleTargets(stroke, raw: liveRaw, duration: lastSampleTime - strokeStartTime, step: step),
                  !targets.isEmpty { return }
        guard let shape = ShapeRecognizer.recognize(liveRaw, pen: pen, tuning: shapeTuning, step: step) else { return }
        shapeEdit = ShapeEdit(shape: shape, pen: pen)
        inkView.prediction = []
        stroke.points = shape.outline(step: canvasUnitsPerPageUnit)
        inkView.setNeedsDisplay()
        feedback(snap: false, at: pen)
        shapeLog.append(["case": shapeLogCase, "event": "recognized"].merging(shape.summary) { $1 })
    }

    private func updateShape(to pen: CGPoint) {
        guard var edit = shapeEdit, let stroke = inkView.live else { return }
        let snapped = edit.update(pen: pen, tuning: shapeTuning, minSize: 2 * canvasUnitsPerPageUnit)
        shapeEdit = edit
        stroke.points = edit.current.outline(step: canvasUnitsPerPageUnit)
        inkView.setNeedsDisplay()
        if snapped, let snap = edit.snap {
            feedback(snap: true, at: pen)
            shapeLog.append(["case": shapeLogCase, "event": "snap", "snap": snap])
        }
    }

    /// A light tap on Apple Pencil Pro (or the iPad) when a shape forms or snaps.
    private func feedback(snap: Bool, at canvasPoint: CGPoint) {
        guard hapticsToggle.isOn else { return }
        let t = canvasTransform()
        let point = CGPoint(x: canvasPoint.x * t.scale + t.origin.x, y: canvasPoint.y * t.scale + t.origin.y)
        if #available(iOS 17.5, *), let generator = canvasFeedback as? UICanvasFeedbackGenerator {
            if snap { generator.alignmentOccurred(at: point) } else { generator.pathCompleted(at: point) }
        } else {
            impactFeedback.impactOccurred()
        }
    }

    // MARK: - Lasso

    /// Touch slop and rotation-handle distance in canvas units (constant on screen).
    private var touchTolerance: CGFloat { 18 / scrollView.zoomScale }
    private var handleOffset: CGFloat { 30 / scrollView.zoomScale }

    private func handleLasso(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        switch phase {
        case .down:
            lassoPoints = samples.map(\.location)
        case .move:
            lassoPoints?.append(contentsOf: samples.map(\.location))
        case .up:
            var lasso = lassoPoints ?? []
            lasso.append(contentsOf: samples.map(\.location))
            lassoPoints = nil
            selectStrokes(in: lasso)
        case .cancel:
            lassoPoints = nil
        }
        updateOverlay()
    }

    /// Take the strokes inside (or touching) the lasso out of the list and hold them as the selection.
    private func selectStrokes(in lasso: [CGPoint]) {
        let picked = InkSelection.pick(inkView.strokes, lasso: lasso)
        guard !picked.isEmpty else { return }
        let snapshot = inkView.strokes
        let ids = Set(picked.map(ObjectIdentifier.init))
        inkView.strokes.removeAll { ids.contains(ObjectIdentifier($0)) }
        selection = InkSelection(mode: .lasso, strokes: picked, outline: lasso, snapshot: snapshot, isNew: false)
    }

    private func beginManipulation(_ handle: InkSelection.Handle, at point: CGPoint) {
        guard let selection = held else { return }
        let t = selection.transform
        switch handle {
        case .move:
            manipulation = .move(start: point, startTransform: t)
        case .corner(let index):
            let anchor = selection.frameCorners[(index + 2) % 4]
            let corner = selection.frameCorners[index]
            manipulation = .scale(anchor: anchor, startDistance: max(hypot(corner.x - anchor.x, corner.y - anchor.y), 0.001),
                                  startTransform: t)
        case .rotate:
            let c = selection.frameCenter
            manipulation = .rotate(center: c, startAngle: atan2(point.y - c.y, point.x - c.x), startTransform: t)
            rotationSnap = Self.quarterTurn(of: t).snap
            impactFeedback.prepare()
        case .side(let edge):
            guard let element = selection.strokes.first?.element else { return }
            manipulation = .side(edge: edge, start: element)
        }
    }

    private func updateManipulation(to point: CGPoint) {
        guard let selection = held, let manipulation else { return }
        func about(_ c: CGPoint, _ m: CGAffineTransform) -> CGAffineTransform {
            CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(m).concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        }
        switch manipulation {
        case let .move(start, t0):
            selection.transform = t0.concatenating(CGAffineTransform(translationX: point.x - start.x, y: point.y - start.y))
        case let .scale(anchor, d0, t0):
            // Uniform scale from the opposite corner; stroke widths follow (renderer and placing).
            let s = max(hypot(point.x - anchor.x, point.y - anchor.y) / d0, 0.05)
            selection.transform = t0.concatenating(about(anchor, CGAffineTransform(scaleX: s, y: s)))
        case let .rotate(c, a0, t0):
            var angle = atan2(point.y - c.y, point.x - c.x) - a0
            // Level or upright to the page (0°, 90°, 180°, 270°) within 5°: held there, with a
            // light tap as it takes hold; turned further, free again.
            let turn = Self.quarterTurn(of: t0.concatenating(about(c, CGAffineTransform(rotationAngle: angle))))
            if turn.snap != nil { angle -= turn.off }
            if turn.snap != rotationSnap {
                if turn.snap != nil {
                    impactFeedback.impactOccurred()
                    rotationSnapFeedbacks += 1
                }
                rotationSnap = turn.snap
            }
            selection.transform = t0.concatenating(about(c, CGAffineTransform(rotationAngle: angle)))
        case let .side(edge, start):
            // The box's own width: the edge follows the touch (in the box's upright space); the
            // other edge stays. Its height follows the text.
            let local = point.applying(selection.transform.inverted())
            let margins = PageText.insets(start)
            let minimum = 12 * canvasUnitsPerPageUnit + margins.left + margins.right
            var e = start
            let left = CGFloat(start.x), right = left + start.size.width
            if edge == 1 {
                e.w = Float(max(local.x - left, minimum))
            } else {
                let x = min(local.x, right - minimum)
                e.x = Float(x)
                e.w = Float(right - x)
            }
            e.wrap = nil
            selection.replace([InkStroke(element: e)])
        }
        if selection === editingSelection {
            // The box being written in: moved, turned or given a width, writing going on.
            if let editor = textEditor, let upright = selection.strokes.first?.element {
                editor.setGeometry(upright.transformed(selection.transform))
            }
        } else {
            inkView.selection = selection.render
        }
        updateOverlay()
    }

    /// How a transform is turned to the page: the nearest quarter turn (0-3) if within
    /// `rotationSnapAngle` of it, and how far off it it is (radians).
    static func quarterTurn(of t: CGAffineTransform) -> (snap: Int?, off: CGFloat) {
        let angle = atan2(t.b, t.a)
        let quarter = (angle / (.pi / 2)).rounded()
        let off = angle - quarter * .pi / 2
        guard abs(off) <= rotationSnapAngle + 1e-9 else { return (nil, off) }
        return ((Int(quarter) % 4 + 4) % 4, off)
    }

    /// Put the selection down where it is: its transform is baked into points and widths. Taking
    /// the selection, changing it and putting it down is one undo step.
    private func commitSelection() {
        guard let selection else { return }
        if selection.isModified {
            pushUndo(selection.snapshot)
            inkView.strokes += selection.placedStrokes()
        } else {
            inkView.strokes = selection.snapshot
        }
        self.selection = nil
        manipulation = nil
        pencilManipulating = false
        updateOverlay()
        scheduleSync()
    }

    /// Undo while selected: back to how it was before the selection was taken.
    private func cancelSelection() {
        guard let selection else { return }
        inkView.strokes = selection.snapshot
        self.selection = nil
        manipulation = nil
        pencilManipulating = false
        updateOverlay()
        scheduleSync()
    }

    /// The selection's strokes as they look now, centred on (0, 0), for the clipboard.
    private func clipboardCopy(of selection: InkSelection) -> [InkStroke] {
        let placed = selection.placedStrokes()
        var box = CGRect.null
        for s in placed { box = box.union(s.bounds) }
        return placed.map { $0.transformed(CGAffineTransform(translationX: -box.midX, y: -box.midY)) }
    }

    /// Remove the selection for good (cut / delete). One undo step.
    private func removeSelection() {
        guard let selection else { return }
        if !selection.isNew {
            pushUndo(selection.snapshot)  // the strokes are already out of the list
        }
        self.selection = nil
        scheduleSync()
    }

    private func selectionAction(_ action: SelectionOverlay.Action) {
        if selection == nil, textEditor != nil {
            editingAction(action)
            return
        }
        switch action {
        case .color(let rgb):
            guard let selection else { return }
            selection.recolor(rgb)
            inkView.selection = selection.render
            updateHistoryButtons()
        case .transform:
            selection?.mode = .block
        case .cut:
            guard let selection else { return }
            clipboard = clipboardCopy(of: selection)
            removeSelection()
        case .copy:
            // Copied, then put down (as Goodnotes): the lasso and the bar go.
            guard let selection else { return }
            clipboard = clipboardCopy(of: selection)
            commitSelection()
        case .duplicate:
            // The original is put down where it is; a copy, slightly offset, becomes the selection.
            guard let selection else { return }
            let offset = 20 * canvasUnitsPerPageUnit
            let copies = selection.placedStrokes().map { $0.transformed(CGAffineTransform(translationX: offset, y: offset)) }
            commitSelection()
            self.selection = InkSelection.block(copies, snapshot: inkView.strokes, isNew: true)
        case .delete:
            removeSelection()
        case .element:
            break  // making an element: not yet (the button is there, as Goodnotes)
        case .link:
            guard let selection, selection.strokes.count == 1, selection.strokes[0].element?.isText == true else { return }
            chooseLink { [weak self] link, title in
                guard let self, let held = self.selection, held === selection else { return }
                held.appendLink(title, to: link)
                self.inkView.selection = held.render
                self.updateHistoryButtons()
                self.updateOverlay()
            }
        case .paste:
            overlay.hidePaste()
            guard let point = pasteCanvasPoint, !InkClipboard.shared.isEmpty else { return }
            if selection != nil { commitSelection() }
            paste(at: point)
        }
        updateOverlay()
    }

    /// The bar while writing in a text box, as when it is held: colour (all its text) and copy
    /// go on writing; cut and delete remove it; duplicate puts it down and holds a copy.
    private func editingAction(_ action: SelectionOverlay.Action) {
        guard let editor = textEditor, let editing = editingSelection else { return }
        switch action {
        case .color(let rgb):
            editor.apply(.color(rgb), all: true)
            updateTextBar()
        case .copy:
            clipboard = clipboardCopy(of: editing)
        case .cut:
            clipboard = clipboardCopy(of: editing)
            editor.textView.text = ""
            endTextEditing()
        case .delete:
            editor.textView.text = ""
            endTextEditing()
        case .duplicate:
            if let stroke = endTextEditing() {
                selectElement(stroke)
                selectionAction(.duplicate)
            }
        case .link:
            let caret = editor.textView.selectedRange
            chooseLink { [weak self, weak editor] link, title in
                guard let self, let editor, self.textEditor === editor else { return }
                editor.textView.becomeFirstResponder()
                editor.textView.selectedRange = caret
                editor.insertLink(title, to: link)
                self.updateOverlay()
            }
        case .transform, .element, .paste:
            break
        }
        updateOverlay()
    }

    /// The link screen: a note (and a page of it) chosen, and the text for it.
    private func chooseLink(_ done: @escaping (NoteLink, String) -> Void) {
        if let chooser = linkChooserForTesting { return chooser(done) }
        guard presentedViewController == nil else { return }
        linkChosenForTesting = nil
        let screen = LinkScreen.make { [weak self] link, title in
            self?.linkChosenForTesting = (link, title)
            done(link, title)
        }
        present(screen, animated: true)
    }

    /// The box being written in, as held: rebuilt when the box changes (not while a handle is
    /// being dragged: the drag keeps its own frame).
    private func syncEditingSelection() {
        guard let editor = textEditor else {
            editingSelection = nil
            return
        }
        guard manipulation == nil || editingSelection == nil else { return }
        if editingSelection != nil, editingSelectionEditor === editor, editingSelectionRevision == editor.revision { return }
        editingSelectionRevision = editor.revision
        let element = editor.current
        var upright = element
        upright.r = nil
        let box = upright.box
        let c = CGPoint(x: box.midX, y: box.midY)
        let turn = element.rotation == 0 ? .identity : CGAffineTransform(translationX: -c.x, y: -c.y)
            .concatenating(CGAffineTransform(rotationAngle: element.rotation)).concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        if let editing = editingSelection, editingSelectionEditor === editor {
            if editing.strokes.first?.element != upright { editing.replace([InkStroke(element: upright)]) }
            if editing.transform != turn { editing.transform = turn }
        } else {
            editingSelection = InkSelection(element: InkStroke(element: element), snapshot: [], isNew: false)
            editingSelectionEditor = editor
        }
    }
    private weak var editingSelectionEditor: TextBoxEditor?
    private var editingSelectionRevision = -1

    /// A point in the text view written in that is on one of the box's handles (they lie over its
    /// edges): the page under it takes the touch.
    private func onEditingHandle(_ p: CGPoint, in textView: UIView) -> Bool {
        guard let editing = editingSelection else { return false }
        let t = canvasTransform()
        let q = textView.convert(p, to: overlay.view)
        let canvas = CGPoint(x: (q.x - t.origin.x) / t.scale, y: (q.y - t.origin.y) / t.scale)
        switch editing.hit(canvas, tolerance: touchTolerance, handleOffset: handleOffset) {
        case .side?, .rotate?: return true
        default: return false
        }
    }

    /// CI: a lasso selection with its bar. `lasso-one` (one colour, bar above), `lasso-mixed`
    /// (black and red: the rainbow), `lasso-colors` (its palette open), `lasso-below` (near the
    /// top: the bar below), `lasso-transform` (transforming: no transform button).
    private func runLassoDemo(_ demo: String) {
        guard let page = layout?.pages.first?.frame else { return }
        setTool(.pen)
        let top = demo == "lasso-below" ? page.minY + 40 : page.minY + 330
        let settings = PenSettings.shared
        let pen = settings.selectedColor
        func wave(_ y: CGFloat, _ start: Double) {
            let points = (0...220).map { i -> CGPoint in
                let x = CGFloat(i)
                return CGPoint(x: page.minX + 160 + x, y: y + sin(x / 11) * 14)
            }
            handle(.down, [.init(location: points[0], time: start)])
            for (i, p) in points.enumerated().dropFirst() { handle(.move, [.init(location: p, time: start + Double(i) / 240)]) }
            handle(.up, [.init(location: points.last!, time: start + Double(points.count) / 240)])
        }
        settings.selectColor(InkColors.defaultIndex)
        wave(top + 20, 40)
        if demo != "lasso-one", demo != "lasso-below" {
            settings.selectColor(InkColors.red)
            wave(top + 70, 42)
        }
        settings.selectColor(pen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.chromeTapped(.lasso)
            // A hand-drawn-looking loop round the writing.
            let c = CGPoint(x: page.minX + 270, y: top + 45)
            let loop = (0..<90).map { i -> CGPoint in
                let a = Double(i) / 90 * 2 * .pi
                let wobble = 1 + 0.06 * sin(a * 3)
                return CGPoint(x: c.x + CGFloat(cos(a) * 150 * wobble), y: c.y + CGFloat(sin(a) * 75 * wobble))
            }
            self.selectStrokes(in: loop)
            if demo == "lasso-transform" { self.selectionAction(.transform) }
            self.updateOverlay()
            if demo == "lasso-colors" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    guard let self else { return }
                    self.openLassoColors(from: self.overlay.bar.colorDot)
                }
            }
        }
    }

    /// The lasso's colour button: the pen's palette in a bubble (only those colours); one chosen
    /// colours every stroke picked, and the bubble closes.
    private func openLassoColors(from source: UIView) {
        guard let selection = held, presentedViewController == nil else { return }
        let palette = LassoColorsViewController(colors: PenSettings.shared.colors,
                                                current: LassoColor(selection.colors) ?? .mixed)
        palette.onPick = { [weak self, weak palette] rgb in
            self?.selectionAction(.color(rgb))
            palette?.dismiss(animated: true)
        }
        Bubble.present(palette, from: source, by: self, color: ChromeStyle.popover)
    }

    /// Paste the clipboard centred on `point` as a transformable block.
    private func paste(at point: CGPoint) {
        let copies = clipboard.map { $0.transformed(CGAffineTransform(translationX: point.x, y: point.y)) }
        selection = InkSelection.block(copies, snapshot: inkView.strokes, isNew: true)
    }

    // MARK: - Finger gestures for the selection

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === longPressToPaste {
            // On text the finger selects it (no paste there).
            return selectableText(atScroll: gestureRecognizer.location(in: scrollView)) == nil
        }
        guard gestureRecognizer === selectionPan else { return true }
        // Only a drag that starts on the selection moves it; anything else scrolls as before.
        guard let held else { return false }
        return held.hit(gestureRecognizer.location(in: contentView), tolerance: touchTolerance,
                        handleOffset: handleOffset) != nil
    }

    @objc private func selectionPanned(_ pan: UIPanGestureRecognizer) {
        let p = pan.location(in: contentView)
        switch pan.state {
        case .began:
            overlay.hidePaste()
            if let held, let handle = held.hit(p, tolerance: touchTolerance, handleOffset: handleOffset) {
                beginManipulation(handle, at: p)
            }
        case .changed:
            updateManipulation(to: p)
        default:
            manipulation = nil
            updateHistoryButtons()
            updateOverlay()
        }
    }

    /// A tap on text: the page's tap (a link opened, a box held, a selection ended) as well as
    /// the text interaction's own.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (gestureRecognizer === tapToCommit && other.view === textSelection)
            || (other === tapToCommit && gestureRecognizer.view === textSelection)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === tapToCommit {
            tapLanded(at: touch.location(in: scrollView), time: touch.timestamp)
        }
        return true
    }

    private func tapLanded(at p: CGPoint, time: TimeInterval) {
        tapTouchBegan = time
        tapPlace = textSelection.place(at: textSelection.convert(p, from: scrollView))
    }

    @objc private func tappedCanvas(_ tap: UITapGestureRecognizer) {
        tapEnded(at: tap.location(in: contentView))
    }

    private func tapEnded(at p: CGPoint) {
        // Put down on the selected text or a handle: the selection's touch, whatever it did.
        if tapPlace.keeps { return }
        // The finger selected text while it was down (a long press): not a tap on the page.
        if tapPlace == .nothingSelected, tapTouchBegan > 0, textSelection.selectionBegan >= tapTouchBegan { return }
        overlay.hidePaste()
        fingerTap(at: p)
    }

    /// Tests: the page's tap, its finger put down and lifted at canvas points.
    func tapLandedForTesting(at c: CGPoint) {
        tapLanded(at: contentView.convert(c, to: scrollView), time: ProcessInfo.processInfo.systemUptime)
    }
    func tapEndedForTesting(at c: CGPoint) { tapEnded(at: c) }

    @objc private func longPressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, !InkClipboard.shared.isEmpty else { return }
        pasteCanvasPoint = press.location(in: contentView)
        // In the overlay's own coordinates: it lies under the bars, not at the top of `view`.
        overlay.showPaste(at: press.location(in: overlay.view))
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        jumpedPage = nil
        pageNumber.dragBegan(scrollView)
        caretScrollTarget = nil
        dropPicture("scroll")
        overlay.hidePaste()
        FrameLog.shared.begin("スクロール")
    }

    // MARK: - Eraser

    /// The eraser's size the sub bar shows.
    private var shownEraserSize = 1

    /// Screen points per canvas unit now (the zoom and the window's width, not the page).
    private var screenPerCanvasUnit: CGFloat { max(canvasTransform().scale, 0.0001) }

    /// The eraser's circle (canvas units): a fixed size on the screen (`PenSettings.eraserDiameter`).
    private var eraserRadius: CGFloat { PenSettings.shared.eraserDiameter / 2 / screenPerCanvasUnit }

    /// "普通 ⌄": the eraser's kinds (not yet).
    private func openEraserKind(from source: UIView) {
        guard presentedViewController == nil else { return }
        Bubble.present(PlaceholderViewController(title: "消しゴムの種類（準備中）"), from: source, by: self, color: ChromeStyle.popover)
    }

    private func handleEraser(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        let radius = eraserRadius
        switch phase {
        case .down:
            guard let first = samples.first else { return }
            eraserSnapshot = inkView.strokes
            eraserChanged = false
            lastEraserCenter = first.location
            erase(at: first.location, radius: radius)
        case .move:
            for sample in samples {
                // Fill the gap between input samples so fast movements still erase continuously.
                let from = lastEraserCenter ?? sample.location
                let distance = hypot(sample.location.x - from.x, sample.location.y - from.y)
                let steps = max(Int((distance / max(radius / 2, 0.5)).rounded(.up)), 1)
                for k in 1...steps {
                    let t = CGFloat(k) / CGFloat(steps)
                    erase(at: CGPoint(x: from.x + (sample.location.x - from.x) * t,
                                      y: from.y + (sample.location.y - from.y) * t), radius: radius)
                }
                lastEraserCenter = sample.location
            }
        case .up, .cancel:
            if eraserChanged, let snapshot = eraserSnapshot {
                pushUndo(snapshot)
            }
            eraserSnapshot = nil
            scheduleSync()
            lastEraserCenter = nil
            eraserCursor.isHidden = true
        }
    }

    private func erase(at center: CGPoint, radius: CGFloat) {
        // Along the stroke past the circle: screen points too (the same on the screen at any zoom).
        let extra = CGFloat(eraseExtraSlider.value) / screenPerCanvasUnit
        var result: [InkStroke] = []
        var changed = false
        var widest: CGFloat = 0
        for stroke in inkView.strokes {
            // Text boxes and pictures are not erased (the eraser is for ink).
            if !stroke.isElement, let pieces = InkGeometry.erase(stroke, center: center, radius: radius, extra: extra) {
                result += pieces
                changed = true
                widest = max(widest, stroke.width)
            } else {
                result.append(stroke)
            }
        }
        if changed {
            inkView.strokes = result
            eraserChanged = true
            inkView.invalidate([center], width: 2 * (radius + extra + widest) + 2)
        }
        showEraserCursor(at: center, radius: radius)
    }

    private func showEraserCursor(at center: CGPoint, radius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        eraserCursor.isHidden = false
        eraserCursor.lineWidth = 1 / screenPerCanvasUnit
        eraserCursor.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                     width: radius * 2, height: radius * 2), transform: nil)
        CATransaction.commit()
    }

    /// Redraw the new part of the live stroke, the old prediction and the new prediction.
    private func refreshLive(_ stroke: InkStroke, from start: Int) {
        let oldPrediction = inkView.prediction
        inkView.prediction = modeler.predict()
        let tail = stroke.points.isEmpty ? [] : Array(stroke.points[min(start, stroke.points.count - 1)...])
        inkView.invalidate(tail + oldPrediction + inkView.prediction, width: stroke.width)
    }

    // MARK: - CI only

    /// `-FlowNoteDemoInk YES` draws a sample stroke through the modeler at launch;
    /// `-FlowNoteZoom <factor>` starts zoomed in on page 1's top-left corner.
    private func applyDebugOptionsIfNeeded() {
        guard !appliedDebugOptions, let layout, let page = layout.pages.first?.frame else { return }
        appliedDebugOptions = true
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "FlowNoteDemoInk") {
            let points = (0...240).map { i -> CGPoint in
                let x = CGFloat(i)
                return CGPoint(x: page.minX + 220 + x, y: page.minY + 160 + sin(x / 9) * 20)
            }
            handle(.down, [.init(location: points[0], time: 0)])
            for (i, p) in points.enumerated().dropFirst() {
                handle(.move, [.init(location: p, time: Double(i) / 240)])
            }
            handle(.up, [.init(location: points.last!, time: Double(points.count) / 240)])
        }
        if defaults.bool(forKey: "FlowNoteDemoLasso") {
            // Lasso, cut, paste as a block, scale and rotate it, place it; then a second selection
            // (a straight line under the wave) is lassoed, moved and placed. Nothing may be left at
            // the original places.
            let line = (0...200).map { CGPoint(x: page.minX + 220 + CGFloat($0), y: page.minY + 260) }
            handle(.down, [.init(location: line[0], time: 30)])
            handle(.move, line.dropFirst().enumerated().map { .init(location: $1, time: 30 + Double($0 + 1) / 240) })
            handle(.up, [.init(location: line.last!, time: 31)])

            func lasso(_ rect: CGRect) {
                selectStrokes(in: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                                   CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)])
            }
            func drag(_ handle: InkSelection.Handle, from a: CGPoint, to b: CGPoint) {
                beginManipulation(handle, at: a)
                updateManipulation(to: b)
                manipulation = nil
            }
            // 1. Lasso the wave and cut it.
            lasso(CGRect(x: page.minX + 200, y: page.minY + 125, width: 280, height: 70))
            selectionAction(.cut)
            // 2. Paste it lower down as a block, scale it up 1.5x from a corner and rotate it 20 degrees.
            paste(at: CGPoint(x: page.minX + 340, y: page.minY + 480))
            if let block = selection {
                let corners = block.frameCorners
                let anchor = corners[0], corner = corners[2]
                drag(.corner(2), from: corner,
                     to: CGPoint(x: anchor.x + (corner.x - anchor.x) * 1.5, y: anchor.y + (corner.y - anchor.y) * 1.5))
                let c = block.frameCenter
                let r = block.rotationHandle(offset: handleOffset)
                let angle = atan2(r.y - c.y, r.x - c.x) + .pi / 9
                let radius = hypot(r.x - c.x, r.y - c.y)
                drag(.rotate, from: r, to: CGPoint(x: c.x + cos(angle) * radius, y: c.y + sin(angle) * radius))
            }
            if defaults.bool(forKey: "FlowNoteDemoKeepBlock") { return }  // screenshot of the block
            commitSelection()
            // 3. A second, separate selection: lasso the line and move it down.
            lasso(CGRect(x: page.minX + 200, y: page.minY + 245, width: 260, height: 30))
            if let selection {
                drag(.move, from: selection.frameCenter,
                     to: CGPoint(x: selection.frameCenter.x, y: selection.frameCenter.y + 420))
            }
            commitSelection()
            // 4. Lasso the line again, make it red, duplicate it and move the copy to the right.
            lasso(CGRect(x: page.minX + 200, y: page.minY + 665, width: 260, height: 30))
            selectionAction(.color(InkColors.all[InkColors.red].rgb))
            selectionAction(.duplicate)
            if let selection {
                drag(.move, from: selection.frameCenter,
                     to: CGPoint(x: selection.frameCenter.x + 160, y: selection.frameCenter.y + 40))
            }
            commitSelection()
            // 5. Lasso the pasted wave and delete it.
            lasso(CGRect(x: page.minX + 150, y: page.minY + 380, width: 420, height: 230))
            selectionAction(.delete)
        }
        let scribbleDemo = defaults.bool(forKey: "FlowNoteDemoScribble")
        if scribbleDemo || defaults.bool(forKey: "FlowNoteDemoScribbleSetup") {
            // `rate` input points per second (points are about 0.5-1.5 pt apart).
            func draw(_ points: [CGPoint], at t0: Double, rate: Double = 240) {
                handle(.down, [.init(location: points[0], time: t0)])
                for (i, p) in points.enumerated().dropFirst() {
                    handle(.move, [.init(location: p, time: t0 + Double(i) / rate)])
                }
                handle(.up, [.init(location: points.last!, time: t0 + Double(points.count) / rate)])
            }
            // Setup: a line whose left end the wavy scratch-out will only graze (must stay), and a
            // small dot (must be erased by scribbling round it).
            draw((0...150).map { CGPoint(x: page.minX + 470 + CGFloat($0), y: page.minY + 160) }, at: 40)
            draw([CGPoint(x: page.minX + 330, y: page.minY + 330), CGPoint(x: page.minX + 332, y: page.minY + 332)], at: 42)
            // An x axis (must stay when a sine curve is drawn over it).
            draw((0...300).map { CGPoint(x: page.minX + 220 + CGFloat($0), y: page.minY + 480) }, at: 44)
            // A dot between two passes of the scratch-out, never touched by it (must be erased).
            draw([CGPoint(x: page.minX + 296, y: page.minY + 146), CGPoint(x: page.minX + 297.5, y: page.minY + 147.5)], at: 45)
            // A lone dot to be scribbled with tight loops that never leave it (must be erased).
            draw([CGPoint(x: page.minX + 420, y: page.minY + 330), CGPoint(x: page.minX + 421.5, y: page.minY + 331.5)], at: 45.5)
            // A long line of which a scribble paints only a small part (line and scribble stay).
            draw((0...300).map { CGPoint(x: page.minX + 220 + CGFloat($0), y: page.minY + 560) }, at: 45.7)
            // A short slanted mark to be scribbled round with three long loops (must be erased).
            draw((0...12).map { CGPoint(x: page.minX + 497 + CGFloat($0) / 2, y: page.minY + 406 - CGFloat($0)) }, at: 45.9)
            // A short stroke just above the scratch-out that it never touches (must stay).
            draw((0...23).map { CGPoint(x: page.minX + 440, y: page.minY + 95 + CGFloat($0)) }, at: 46)
            // A small character (a bar and two short inner strokes, like 「雲」) to be scribbled
            // round with loops that never touch the inner strokes (all must go), and a stroke
            // just right of it that the loops never reach (must stay).
            draw((0...32).map { CGPoint(x: page.minX + 584 + CGFloat($0), y: page.minY + 392) }, at: 48.5)
            draw((0...6).map { CGPoint(x: page.minX + 594 + CGFloat($0), y: page.minY + 402) }, at: 48.7)
            draw((0...4).map { CGPoint(x: page.minX + 602 + CGFloat($0), y: page.minY + 408) }, at: 48.9)
            draw((0...24).map { CGPoint(x: page.minX + 630, y: page.minY + 388 + CGFloat($0)) }, at: 49.1)
            // A "word" of three short strokes that will only be circled (must stay).
            for (k, x) in [640, 680, 720].enumerated() {
                draw((0...20).map { CGPoint(x: page.minX + CGFloat(x) + CGFloat($0) * 0.7,
                                            y: page.minY + 290 + CGFloat($0)) }, at: 47 + Double(k) * 0.5)
            }
            if scribbleDemo {
                // A wavy scratch-out across the demo wave: erases the wave, not the grazed line.
                draw((0...520).map { i -> CGPoint in
                    let x = CGFloat(i) / 2
                    return CGPoint(x: page.minX + 210 + x, y: page.minY + 160 + sin(x / 5) * 28)
                }, at: 50, rate: 600)
                // Small loops over the dot (each loop runs over it): erases the dot.
                draw((0...480).map { i -> CGPoint in
                    let a = CGFloat(i) / 80 * 2 * .pi
                    let drift = CGFloat(i) / 480 * 1.5
                    return CGPoint(x: page.minX + 326 + cos(a) * 6 + drift, y: page.minY + 331 + sin(a) * 6)
                }, at: 60, rate: 500)
                // Tight loops on the lone dot.
                draw((0...600).map { i -> CGPoint in
                    let a = CGFloat(i) / 100 * 2 * .pi
                    return CGPoint(x: page.minX + 421 + cos(a) * 3, y: page.minY + 331 + sin(a) * 3)
                }, at: 61, rate: 800)
                // A quick zigzag over a short part of the long line: erases nothing, so it stays.
                draw((0...240).map { i -> CGPoint in
                    let t = CGFloat(i) / 240
                    let swing = abs((t * 8).truncatingRemainder(dividingBy: 2) - 1) * 2 - 1  // -1...1, 4 times
                    return CGPoint(x: page.minX + 300 + t * 30, y: page.minY + 560 + swing * 10)
                }, at: 63, rate: 600)
                // Three long loops round the slanted mark, never touching it.
                draw((0...300).map { i -> CGPoint in
                    let t = CGFloat(i) / 300, a = t * 3 * 2 * .pi
                    let u = cos(a) * 14, v = sin(a) * 6
                    let th = atan2(-12.0, 6.0)
                    return CGPoint(x: page.minX + 500 + u * cos(th) - v * sin(th),
                                   y: page.minY + 400 + u * sin(th) + v * cos(th))
                }, at: 62.5, rate: 500)
                // Six quick loops over the small character (crossing its bar, not its inner strokes).
                draw((0...600).map { i -> CGPoint in
                    let a = CGFloat(i) / 100 * 2 * .pi
                    return CGPoint(x: page.minX + 600 + cos(a) * 16 + CGFloat(i) / 300,
                                   y: page.minY + 400 + sin(a) * 14)
                }, at: 62, rate: 800)
                // The word circled quickly (about 1.3 turns) without touching it: nothing is erased.
                draw((0...420).map { i -> CGPoint in
                    let a = CGFloat(i) / 320 * 2 * .pi
                    return CGPoint(x: page.minX + 688 + cos(a) * 75, y: page.minY + 300 + sin(a) * 30)
                }, at: 65, rate: 900)
                // A sine curve (2.5 periods) traced over the axis, drawn quickly so that only the
                // density rule keeps it from being a scribble: the axis and the curve must stay.
                draw((0...600).map { i -> CGPoint in
                    let x = CGFloat(i) / 2
                    return CGPoint(x: page.minX + 220 + x, y: page.minY + 480 - sin(x / 120 * 2 * .pi) * 30)
                }, at: 70, rate: 960)
            }
        }
        if defaults.bool(forKey: "FlowNoteDemoShapes") {
            runShapeDemo(page: page)
        }
        let factor = defaults.double(forKey: "FlowNoteZoom")
        if factor > 1 {
            scrollView.zoomScale = snappedZoom(min(CGFloat(factor), Self.maxZoomFactor))
            let z = scrollView.zoomScale
            scrollView.contentOffset = snapped(CGPoint(x: (page.minX + 180) * z, y: (page.minY + 110) * z + pagesDown))
            renderer.setNeedsRender()
        }
    }

    /// CI only (`-FlowNoteDemoShapes YES`): draws shapes with the Pencil held still, adjusts them,
    /// checks that scratch-outs are not mistaken for shapes, and writes what happened to
    /// Documents/shapes.json.
    private func runShapeDemo(page: CGRect) {
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: page.minX + x, y: page.minY + y) }
        func noise(_ i: Int) -> CGFloat { 0.8 * sin(CGFloat(i) * 1.3) + 0.5 * sin(CGFloat(i) * 0.41) }
        var clock: Double = 200
        /// Pencil down along `points`, then (optionally) held still, then moved by `edit`, then up.
        func stroke(_ name: String, _ points: [CGPoint], rate: Double = 240, hold: Bool, edit: CGPoint = .zero,
                    holdAfterEdit: Bool = false) {
            shapeLogCase = name
            handle(.down, [.init(location: points[0], time: clock)])
            for p in points.dropFirst() {
                clock += 1 / rate
                handle(.move, [.init(location: p, time: clock)])
            }
            var pen = points[points.count - 1]
            if hold {
                // Still, apart from a little hand tremor.
                let duration = Double(holdTimeSlider.value) + 0.25
                for i in 0..<Int(duration * 120) {
                    clock += 1.0 / 120
                    handle(.move, [.init(location: CGPoint(x: pen.x + 0.3 * sin(CGFloat(i)), y: pen.y + 0.3 * cos(CGFloat(i))), time: clock)])
                }
            }
            if edit != .zero {
                let start = pen
                for i in 1...30 {
                    clock += 1.0 / 120
                    pen = CGPoint(x: start.x + edit.x * CGFloat(i) / 30, y: start.y + edit.y * CGFloat(i) / 30)
                    handle(.move, [.init(location: pen, time: clock)])
                }
            }
            clock += 1.0 / 120
            handle(.up, [.init(location: pen, time: clock)])
            clock += 1
        }
        func polyline(_ vertices: [CGPoint]) -> [CGPoint] {
            InkGeometry.resample(vertices, step: 1).enumerated().map { CGPoint(x: $1.x + noise($0) * 0.6, y: $1.y + noise($0 + 7) * 0.6) }
        }
        func ellipse(_ c: CGPoint, _ a: CGFloat, _ b: CGFloat, _ angle: CGFloat, sweep: CGFloat) -> [CGPoint] {
            let n = Int(2 * CGFloat.pi * sqrt((a * a + b * b) / 2) * sweep / 360)
            return (0...n).map { i in
                let t = CGFloat(i) / CGFloat(n) * sweep * .pi / 180
                let q = InkShape.rotate(CGPoint(x: a * cos(t), y: b * sin(t)), by: angle * .pi / 180)
                return CGPoint(x: c.x + q.x + noise(i), y: c.y + q.y + noise(i + 3))
            }
        }
        func line(_ a: CGPoint, _ b: CGPoint) {
            shapeLogCase = "ink"
            stroke("ink", InkGeometry.resample([a, b], step: 1), hold: false)
        }
        func zigzag(x0: CGFloat, y: CGFloat, width: CGFloat, swings: Int, amplitude: CGFloat) -> [CGPoint] {
            polyline((0...swings).map { P(x0 + width * CGFloat($0) / CGFloat(swings), y + ($0 % 2 == 0 ? -amplitude : amplitude)) })
        }

        // Row A: a slightly bowed, slightly tilted line, adjusted until it snaps horizontal;
        // an L shape; a zigzag.
        let bowed = (0...200).map { i -> CGPoint in
            let t = CGFloat(i) / 200
            return P(220 + 200 * t, 120 + 10 * t + 4 * sin(.pi * t) + noise(i))
        }
        stroke("line", bowed, hold: true, edit: CGPoint(x: 30, y: -8))
        stroke("L", polyline([P(460, 100), P(460, 190), P(580, 190)]), hold: true)
        stroke("zigzag", polyline([P(620, 100), P(660, 170), P(700, 100), P(740, 170), P(780, 100)]), hold: true)

        // Row B: a circle (made bigger), an ellipse at 30° (turned until it snaps level), a
        // rectangle tilted 4° (snaps level when recognised; then pulled into a square).
        stroke("circle", ellipse(P(280, 320), 50, 50, 0, sweep: 340), hold: true,
               edit: CGPoint(x: 15 * cos(-20 * CGFloat.pi / 180), y: 15 * sin(-20 * CGFloat.pi / 180)))
        stroke("ellipse", ellipse(P(450, 320), 70, 30, 30, sweep: 350), hold: true, edit: CGPoint(x: 13.6, y: -33.1))
        let rect = [P(560, 270), P(700, 270), P(700, 350), P(560, 350), P(561, 273)].map { p -> CGPoint in
            let c = P(630, 310)
            let q = InkShape.rotate(CGPoint(x: p.x - c.x, y: p.y - c.y), by: 4 * .pi / 180)
            return CGPoint(x: c.x + q.x, y: c.y + q.y)
        }
        stroke("rectangle", polyline(rect), hold: true, edit: CGPoint(x: 58, y: 2))

        // Row C: triangles, adjusted until they snap equilateral / isosceles.
        stroke("equilateral", polyline([P(270, 440), P(320, 540), P(220, 540), P(269, 443)]), hold: true, edit: CGPoint(x: 0, y: 12))
        stroke("isosceles", polyline([P(430, 450), P(520, 540), P(400, 540), P(429, 453)]), hold: true, edit: CGPoint(x: 28, y: 0))

        // Row E: a narrow zigzag with rounded tips (must not grow past what was drawn); an L a few
        // degrees off (sides snap horizontal / vertical); a triangle with a nearly level base (snaps
        // level), whose apex is then moved above one end until it snaps to a right angle.
        func rounded(_ v: [CGPoint]) -> [CGPoint] {  // Chaikin corner cutting, twice
            var v = v
            for _ in 0..<2 {
                var out = [v[0]]
                for k in 1..<v.count {
                    let a = v[k - 1], b = v[k]
                    out.append(CGPoint(x: 0.75 * a.x + 0.25 * b.x, y: 0.75 * a.y + 0.25 * b.y))
                    out.append(CGPoint(x: 0.25 * a.x + 0.75 * b.x, y: 0.25 * a.y + 0.75 * b.y))
                }
                out.append(v[v.count - 1])
                v = out
            }
            return v
        }
        stroke("narrow zigzag", polyline(rounded([P(600, 722), P(615, 800), P(630, 722), P(645, 800), P(660, 722),
                                                  P(675, 800), P(690, 722)])), hold: true)
        stroke("tilted L", polyline([P(460, 722), P(463, 800), P(560, 803)]), hold: true)
        stroke("right triangle", polyline([P(300, 722), P(402, 820), P(220, 818), P(299, 725)]), hold: true,
               edit: CGPoint(x: -78, y: 0))

        // Row F: a triangle whose apex is moved to make a right isosceles triangle; a triangle
        // whose base vertex is moved until it is as far from the other base vertex as the third
        // vertex (isosceles with the held vertex on the base: must NOT snap).
        stroke("right isosceles", polyline([P(760, 750), P(820, 820), P(720, 820), P(759, 753)]), hold: true,
               edit: CGPoint(x: 9, y: 19))
        stroke("base vertex", polyline([P(420, 940), P(220, 940), P(300, 860), P(418, 938)]), hold: true,
               edit: CGPoint(x: -87, y: 1))

        // Row D: scratch-outs stay scratch-outs (held or not; a held scratch-out is never turned into
        // a shape), a shape drawn across ink leaves the ink alone, and the same zigzag drawn fast
        // without holding is a scratch-out.
        line(P(220, 650), P(260, 650))
        stroke("scribble", zigzag(x0: 215, y: 650, width: 50, swings: 10, amplitude: 12), rate: 900, hold: false)
        line(P(320, 650), P(360, 650))
        stroke("held scribble", zigzag(x0: 315, y: 650, width: 50, swings: 10, amplitude: 12), rate: 900, hold: true)
        line(P(460, 650), P(610, 650))
        stroke("zigzag over ink", zigzag(x0: 460, y: 650, width: 150, swings: 12, amplitude: 40), rate: 240, hold: true)
        line(P(660, 650), P(810, 650))
        stroke("same zigzag, not held", zigzag(x0: 660, y: 650, width: 150, swings: 12, amplitude: 40), rate: 1200, hold: false)

        shapeLogCase = ""
        if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
           let data = try? JSONSerialization.data(withJSONObject: shapeLog, options: [.prettyPrinted]) {
            try? data.write(to: documents.appendingPathComponent("shapes.json"))
        }
    }
}

// MARK: - Text boxes and pictures

extension InkNoteViewController: UIFontPickerViewControllerDelegate, PHPickerViewControllerDelegate {
    /// Canvas units per PDF point on page `page` (text sizes are kept in points in the file).
    func canvasPerPoint(page: Int) -> CGFloat {
        canvasPerInkUnit(page: page) * 1000 / CGFloat(note.toc.unitWidth)
    }

    /// Text sizes as the sub bar shows and sets them: points on the screen with the page not
    /// zoomed and as wide as this screen is in portrait. Kept to the page's width as the pen's
    /// widths are, so the same number is the same size on the screen on any page, whatever the
    /// size of its PDF. Canvas units per such point on `page`.
    func canvasPerTextPoint(page: Int) -> CGFloat {
        guard let layout, layout.pages.indices.contains(page) else { return 1 }
        return layout.pages[page].frame.width / textReferenceWidth
    }

    /// The screen's width in portrait (points).
    private var textReferenceWidth: CGFloat {
        let size = view.window?.windowScene?.screen.bounds.size ?? view.bounds.size
        return max(min(size.width, size.height), 1)
    }

    /// The topmost text box (or picture) under `p`.
    private func topElement(at p: CGPoint, text: Bool) -> InkStroke? {
        inkView.strokes.last { stroke in
            guard let e = stroke.element, e.isText == text else { return false }
            return e.contains(p, slop: text ? touchTolerance * 0.3 : 0)
        }
    }

    /// The Pencil with the text tool: a tap makes a text box there, or picks the one there.
    private func handleTextPencil(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        switch phase {
        case .down:
            textPencilStart = samples.first?.location
        case .move:
            break
        case .up:
            if let start = textPencilStart, !textTapConsumed {
                let end = samples.last?.location ?? start
                if hypot(end.x - start.x, end.y - start.y) <= touchTolerance { textTap(at: start) }
            }
            textPencilStart = nil
            textTapConsumed = false
        case .cancel:
            textPencilStart = nil
            textTapConsumed = false
        }
    }

    /// A finger tap on the page: only ends writing in a text box; or puts a selection down (with
    /// the text tool, a tap on the text box held starts writing in it). Then (with the text tool,
    /// or nothing was put down) a picture tapped is held as a block (whatever the tool); else,
    /// with the text tool, as a Pencil tap (a new box, or the box there held).
    private func fingerTap(at p: CGPoint) {
        finishResizing()
        if textEditor == nil {
            // Text selected with a finger: a tap elsewhere only ends it (as in Safari).
            if textSelection.hasSelectedText {
                textSelection.clear(.pageTap)
                return
            }
            // A web link (in a text box, or the PDF's): opened in Safari, whatever the tool.
            if let url = link(at: p) {
                openLink(url)
                return
            }
        }
        if textEditor != nil {
            // On the box being written in (its frame or handles): writing goes on.
            if let editing = editingSelection, editing.hit(p, tolerance: touchTolerance, handleOffset: handleOffset) != nil { return }
            endTextEditing()
            return
        }
        if let selection {
            if let hit = selection.hit(p, tolerance: touchTolerance, handleOffset: handleOffset) {
                if tool == .text, selection.isTextBox, hit == .move { beginEditingSelectedTextBox(at: p) }
                return
            }
            commitSelection()
            if tool != .text { return }
        }
        if let picture = topElement(at: p, text: false) {
            selectElement(picture)
            return
        }
        if tool == .text { textTap(at: p) }
    }

    /// The text tool, nothing held: a text box there is held as a block; anywhere else on a page
    /// a new one is made there and written in.
    private func textTap(at p: CGPoint) {
        if let box = topElement(at: p, text: true) {
            selectElement(box)
            return
        }
        guard let page = page(containing: p), let frame = layout?.pages[page].frame else { return }
        let unitsPerPoint = canvasPerTextPoint(page: page)
        var style = TextSettings.shared.style
        style.size = Float(CGFloat(style.size) * unitsPerPoint)
        let line = PageText.font(style).lineHeight
        // The text starts at the tap (the box's margins around it); it wraps at the page's edge.
        let origin = CGPoint(x: p.x, y: p.y - line / 2)
        let element = PageElement.textBox(at: origin, wrap: max(frame.maxX - p.x, 24 * unitsPerPoint), style: style).padded()
        startEditing(TextBoxEditor(stroke: nil, element: element, snapshot: inkView.strokes, unitsPerPoint: unitsPerPoint, base: style))
    }

    /// Holds a text box or picture as a block (frame, handles, the bar).
    private func selectElement(_ stroke: InkStroke) {
        if selection != nil { commitSelection() }
        let snapshot = inkView.strokes
        inkView.strokes.removeAll { $0 === stroke }
        selection = InkSelection(element: stroke, snapshot: snapshot, isNew: false)
        selectedElementOriginal = stroke
        updateOverlay()
    }

    /// The text box held as a block: put down and written in, the caret at `p`.
    private func beginEditingSelectedTextBox(at p: CGPoint) {
        guard let selection, selection.isTextBox else { return }
        let modified = selection.isModified
        let original = selectedElementOriginal ?? selection.strokes.first
        commitSelection()
        guard let stroke = modified ? inkView.strokes.last : original, stroke.element?.isText == true,
              inkView.strokes.contains(where: { $0 === stroke }) else { return }
        beginEditing(stroke, caretAt: p)
    }

    /// Writing in a text box on the page: its text and settings as they are; with no width of
    /// its own, it wraps at the right edge of the page where it is now.
    private func beginEditing(_ stroke: InkStroke, caretAt p: CGPoint?) {
        guard var element = stroke.element else { return }
        let page = pageIndex(of: stroke)
        let unitsPerPoint = canvasPerTextPoint(page: page)
        if element.w == nil, let frame = layout?.pages[page].frame {
            // The text wraps at the page's edge (the right margin beyond it).
            let insets = PageText.insets(element)
            element.wrap = Float(max(frame.maxX + insets.right - CGFloat(element.x), 24 * unitsPerPoint + insets.left + insets.right))
        }
        let base = element.text?.last ?? TextSettings.shared.style
        let editor = TextBoxEditor(stroke: stroke, element: element, snapshot: inkView.strokes, unitsPerPoint: unitsPerPoint, base: base)
        startEditing(editor)
        if let p { editor.placeCaret(at: p) }
    }

    private func startEditing(_ editor: TextBoxEditor) {
        if selection != nil { commitSelection() }
        textEditor = editor
        inkView.hiddenElement = editor.stroke.map { ObjectIdentifier($0) }
        view.insertSubview(editor.textView, belowSubview: overlay.view)
        editor.textView.passesThrough = { [weak self, weak editor] p in
            guard let self, let editor else { return false }
            return self.onEditingHandle(p, in: editor.textView)
        }
        editor.onChange = { [weak self] in
            self?.updateOverlay()
            self?.updateTextBar()
            // A new line, or text wrapping onto one: kept above the keyboard (once laid out).
            DispatchQueue.main.async { self?.keepCaretAboveKeyboard() }
        }
        // The keyboard closed (its own button): done writing, as a tap elsewhere. Not while a
        // picker of the sub bar (fonts, colours) is up over the editor.
        editor.onEndEditing = { [weak self, weak editor] in
            guard let self, let editor, self.textEditor === editor, self.presentedViewController == nil else { return }
            self.endTextEditing()
        }
        updateOverlay()
        editor.textView.becomeFirstResponder()
        updateTextBar()
        DispatchQueue.main.async { self.keepCaretAboveKeyboard() }
    }

    /// Escape on a keyboard ends writing (as closing the on-screen keyboard).
    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        if textEditor != nil {
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapePressed))
            escape.wantsPriorityOverSystemBehavior = true
            commands.append(escape)
        }
        return commands
    }

    @objc private func escapePressed() {
        if textEditor != nil { endTextEditing() }
    }

    /// Done writing: the text goes on the page (one undo step); an empty box goes. Returns the
    /// box on the page (nil: none).
    @discardableResult
    private func endTextEditing() -> InkStroke? {
        guard let editor = textEditor else { return nil }
        textEditor = nil
        editingSelection = nil
        manipulation = nil
        pencilManipulating = false
        editor.textView.passesThrough = nil
        let element = editor.current
        editor.onChange = nil
        editor.onEndEditing = nil
        editor.textView.delegate = nil
        editor.textView.resignFirstResponder()
        editor.textView.removeFromSuperview()
        inkView.hiddenElement = nil
        // The note stays where it was scrolled to, if it can be scrolled there; past the end of
        // the note (into the room added under the last page), it goes smoothly back to the end,
        // the room going with it.
        if caretScrollTarget != nil {
            caretScrollTarget = nil
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        releaseKeyboardInset()
        let empty = element.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let stroke = editor.stroke, let index = inkView.strokes.firstIndex(where: { $0 === stroke }) {
            if empty {
                inkView.strokes.remove(at: index)
                pushUndo(editor.snapshot)
            } else if element != editor.original {
                inkView.strokes[index] = InkStroke(element: element)
                pushUndo(editor.snapshot)
            }
        } else if !empty {
            inkView.strokes.append(InkStroke(element: element))
            pushUndo(editor.snapshot)
        }
        updateHistoryButtons()
        updateTextBar()
        updateOverlay()
        // Done writing (a tap outside, the keyboard closed, Escape, the bar; the box kept or, left
        // empty, gone): back to the pen as last used (its kind, colour and width are the pen's
        // own settings), so the next touch writes rather than making another box. Another tool
        // chosen while writing (this is called as it is set): that tool stays.
        if tool == .text, !keepToolWhenWritingEnds { setTool(.pen) }
        if empty { return nil }
        if let stroke = editor.stroke, element == editor.original, inkView.strokes.contains(where: { $0 === stroke }) { return stroke }
        return inkView.strokes.last { $0.element == element }
    }

    // MARK: Keeping the line written on above the keyboard

    @objc private func keyboardFrameChanged(_ note: Notification) {
        let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        keyboardScreenFrame = note.name == UIResponder.keyboardWillHideNotification ? nil : frame
        if textEditor != nil { DispatchQueue.main.async { self.keepCaretAboveKeyboard() } }
    }

    /// The top of the keyboard in this view (nil: none, or one floating over the page).
    private var keyboardTop: CGFloat? {
        guard let frame = keyboardScreenFrame, let window = view.window, frame.height > 0 else { return nil }
        let local = view.convert(frame, from: window.screen.coordinateSpace)
        let over = local.intersection(view.bounds)
        guard !over.isNull, over.height > 0, local.maxY >= view.bounds.maxY - 1 else { return nil }
        return over.minY
    }

    /// Writing: when the line the caret is on is under the keyboard (or less than `keyboardGap`
    /// above it), the note is scrolled up smoothly, just enough to bring it `keyboardGap` above
    /// the keyboard (as iOS's own apps lift a field over the keyboard). Near the end of the note,
    /// room is added under the last page for it. Never scrolled the other way.
    private func keepCaretAboveKeyboard() {
        guard let editor = textEditor, let top = keyboardTop else { return }
        updateOverlay()
        guard let caret = editor.caretRect(in: view) else { return }
        // A scroll for it already on its way: where the caret will be when it is done.
        let pending = (caretScrollTarget ?? scrollView.contentOffset.y) - scrollView.contentOffset.y
        let under = caret.maxY - pending - (top - Self.keyboardGap)
        guard under > 0.5 else { return }
        let target = scrollView.contentOffset.y + pending + under
        let maxY = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
        let room = max(0, ceil(target - maxY))
        if room > keyboardInset { setKeyboardInset(room) }
        let offset = snapped(CGPoint(x: scrollView.contentOffset.x, y: target))
        guard abs(offset.y - scrollView.contentOffset.y) > 0.1 else { return }
        caretScrollTarget = offset.y
        scrollView.setContentOffset(offset, animated: true)
    }

    private func setKeyboardInset(_ inset: CGFloat) {
        keyboardInset = inset
        centerContent()
    }

    /// Writing ended: scrolled past the end of the note (into the room added for the keyboard),
    /// the note goes smoothly back to its end, the room shrinking with it (`shrinkKeyboardInset`
    /// as it scrolls); within the note, it stays where it is.
    private func releaseKeyboardInset() {
        guard keyboardInset > 0 else { return }
        let maxY = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
        guard scrollView.contentOffset.y > maxY + 0.5 else {
            setKeyboardInset(0)
            return
        }
        let end = (maxY / pixel).rounded(.down) * pixel
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: end), animated: true)
    }

    /// Not writing: the room under the last page goes as far as it is not on screen (so the note
    /// does not jump).
    private func shrinkKeyboardInset() {
        guard keyboardInset > 0, textEditor == nil else { return }
        let maxY = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
        let keep = max(0, ceil(scrollView.contentOffset.y - maxY))
        if keep < keyboardInset { setKeyboardInset(keep) }
    }

    // MARK: The text sub bar

    /// A change from the text sub bar: to the text being written (the characters selected, or
    /// all of it), to the text box held as a block (all of it), or else to the next text box.
    private func applyTextStyle(_ change: TextStyleChange) {
        if let editor = textEditor {
            editor.apply(change)
            return
        }
        if let selection, selection.isTextBox, let stroke = selection.strokes.first, var element = stroke.element {
            let unitsPerPoint = canvasPerTextPoint(page: pageIndex(of: stroke))
            let first = element.text?.first ?? TextSettings.shared.style
            let on: Bool
            switch change {
            case .bold: on = !first.bold
            case .italic: on = !first.italic
            default: on = true
            }
            element.text = element.text?.map { run in
                var run = run
                change.apply(to: &run, unitsPerPoint: unitsPerPoint, on: on)
                return run
            }
            selection.replace([InkStroke(element: element)])
            inkView.selection = selection.render
            updateOverlay()
            updateTextBar()
            return
        }
        TextSettings.shared.apply(change)
        updateTextBar()
    }

    /// The sub bar shows the look the next change goes to (sizes in points).
    private func updateTextBar() {
        guard let bar = subBarView?.content as? TextBarView else { return }
        bar.show(textBarStyle)
    }

    /// The look the text sub bar shows (sizes in screen points, `canvasPerTextPoint`).
    private var textBarStyle: TextRun {
        var style: TextRun
        if let editor = textEditor {
            style = editor.currentStyle
            style.size = Float(CGFloat(style.size) / max(editor.unitsPerPoint, 0.0001))
        } else if let selection, selection.isTextBox, let stroke = selection.strokes.first,
                  let first = stroke.element?.text?.first {
            style = first
            style.size = Float(CGFloat(first.size) / max(canvasPerTextPoint(page: pageIndex(of: stroke)), 0.0001))
        } else {
            style = TextSettings.shared.style
        }
        return style
    }

    private func openFontPicker(from source: UIView) {
        guard presentedViewController == nil else { return }
        let configuration = UIFontPickerViewController.Configuration()
        configuration.includeFaces = false
        let picker = UIFontPickerViewController(configuration: configuration)
        picker.delegate = self
        picker.modalPresentationStyle = .popover
        picker.popoverPresentationController?.sourceView = source
        picker.popoverPresentationController?.sourceRect = source.bounds
        present(picker, animated: true)
    }

    func fontPickerViewControllerDidPickFont(_ viewController: UIFontPickerViewController) {
        let family = viewController.selectedFontDescriptor?.object(forKey: .family) as? String
        viewController.dismiss(animated: true)
        applyTextStyle(.font(family))
        textEditor?.textView.becomeFirstResponder()
    }

    // MARK: Pictures

    /// The image tool: the system's photo picker.
    private func pickImage() {
        guard presentedViewController == nil else { return }
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        // Back to the tool used before.
        chromeWritingTool = Self.chromeTool(for: tool)
        updateChrome()
        guard let provider = results.first?.itemProvider, provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            guard let data else { return }
            DispatchQueue.main.async { [weak self] in self?.addPicture(data) }
        }
    }

    /// A picture put in the middle of the page on screen, keeping its proportions, as big as
    /// fits in 60 % of the page's width and 60 % of its height; then held as a block.
    private func addPicture(_ data: Data) {
        guard let layout, !layout.pages.isEmpty else { return }
        let file = note.images.add(data)
        guard let pixels = note.images.pixelSize(file), pixels.width > 0, pixels.height > 0 else { return }
        if textEditor != nil { endTextEditing() }
        if selection != nil { commitSelection() }
        let t = canvasTransform()
        let middle = CGPoint(x: (metalView.bounds.midX - t.origin.x) / t.scale, y: (metalView.bounds.midY - t.origin.y) / t.scale)
        let page = self.page(containing: middle) ?? pageIndex(atY: middle.y)
        let frame = layout.pages[page].frame
        let s = min(frame.width * 0.6 / pixels.width, frame.height * 0.6 / pixels.height)
        let size = CGSize(width: pixels.width * s, height: pixels.height * s)
        let box = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
        let stroke = InkStroke(element: .picture(file, frame: box))
        selection = InkSelection(element: stroke, snapshot: inkView.strokes, isNew: true)
        updateOverlay()
        scheduleSync()
    }

    // MARK: Tests

    /// A tap at a canvas point: with the Pencil (through the pen input) or a finger.
    func tapForTesting(at p: CGPoint, pencil: Bool) {
        if pencil {
            handle(.down, [.init(location: p, time: 1)])
            handle(.up, [.init(location: p, time: 1.05)])
        } else {
            overlay.hidePaste()
            fingerTap(at: p)
        }
    }
    /// A finger drag from a to b (scrolls; never selects).
    func fingerDragForTesting(from a: CGPoint, to b: CGPoint) -> Bool {
        // A drag is not a tap: only the selection's pan could take it, and only on a selection.
        selection?.hit(a, tolerance: touchTolerance, handleOffset: handleOffset) != nil
    }
    func setToolForTesting(_ newTool: Tool) { setTool(newTool) }
    var isWritingTextForTesting: Bool { textEditor != nil }
    var textViewForTesting: UITextView? { textEditor?.textView }
    func typeForTesting(_ text: String) { textEditor?.textView.insertText(text) }
    /// The text box being written in: its size as laid out (canvas units) and where it is.
    var textEditingSizeForTesting: CGSize? { textEditor?.editingSize }
    /// The outline drawn around the box being written in, and the box's own outline, in this view.
    /// The frame round the box being written in (as a held box's), in the view.
    var textEditingOutlineForTesting: CGRect? {
        guard textEditor != nil else { return nil }
        return overlay.outlineForTesting.map { overlay.view.convert($0, to: view) }
    }
    /// The box being written in shows a held box's handles and bar.
    var textEditingHeldForTesting: Bool { textEditor != nil && editingSelection != nil && selection == nil }
    var lassoBarShownForTesting: Bool { overlay.barFrame != nil }
    func selectionActionForTesting(_ action: SelectionOverlay.Action) { selectionAction(action) }
    /// The box's corners (top-left, top-right, bottom-right, bottom-left) in this view.
    var textEditingCornersForTesting: [CGPoint]? { textEditor?.frameCorners.map { screenPointForTesting($0) } }
    /// The caret's line in this view (nil: not writing).
    var textCaretRectForTesting: CGRect? { textEditor?.caretRect(in: view) }
    /// The keyboard as iOS tells of it (a frame on the screen; nil: it goes).
    func keyboardForTesting(_ screenFrame: CGRect?) {
        let name = screenFrame == nil ? UIResponder.keyboardWillHideNotification : UIResponder.keyboardWillChangeFrameNotification
        NotificationCenter.default.post(name: name, object: nil,
                                        userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: screenFrame ?? .zero)])
    }
    var keyboardTopForTesting: CGFloat? { keyboardTop }
    var keyboardInsetForTesting: CGFloat { keyboardInset }
    /// The furthest the note scrolls down without the room added for the keyboard.
    var maxContentOffsetForTesting: CGFloat { max(scrollView.contentSize.height - scrollView.bounds.height, 0) }
    var textEditingElementForTesting: PageElement? { textEditor?.current }
    /// Writing ended, the tool kept as it was (tests going on with the text tool); a tap outside,
    /// the keyboard closed or Escape go to the pen (`endTextEditing`).
    func endTextEditingForTesting() {
        keepToolWhenWritingEnds = true
        endTextEditing()
        keepToolWhenWritingEnds = false
    }
    /// Tests: every change of the scroll offset of more than 20 points at once while nothing
    /// drags: whether it is a step of UIKit's own scroll animation (`setContentOffset(_:animated:
    /// true)`) or the offset set at once (printed with where from: "OFFSET JUMP").
    func watchOffsetJumpsForTesting(_ on: Bool) {
        offsetJumps = []
        offsetWatch = on ? scrollView.observe(\.contentOffset, options: [.old, .new]) { [weak self] scroll, change in
            guard let a = change.oldValue, let b = change.newValue, abs(b.y - a.y) > 20, !scroll.isDragging else { return }
            let stack = Thread.callStackSymbols.dropFirst().prefix(16).map {
                $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).prefix(1).joined()
            }
            let animated = stack.contains { $0.contains("UIScrollViewScrollAnimation") }
            self?.offsetJumps.append((a.y, b.y, animated))
            print("OFFSET JUMP \(a.y) -> \(b.y): " + (animated ? "a step of the scroll animation" : "set at once from " + stack.joined(separator: " <- ")))
        } : nil
    }
    /// The changes seen since `watchOffsetJumpsForTesting` (or the last reset).
    var offsetJumpsForTesting: [(from: CGFloat, to: CGFloat, animated: Bool)] {
        get { offsetJumps }
        set { offsetJumps = newValue }
    }
    var toolForTesting: Tool { tool }
    private static var offsetWatchStore: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private static var offsetJumpStore: [ObjectIdentifier: [(from: CGFloat, to: CGFloat, animated: Bool)]] = [:]
    private var offsetJumps: [(from: CGFloat, to: CGFloat, animated: Bool)] {
        get { Self.offsetJumpStore[ObjectIdentifier(self)] ?? [] }
        set { Self.offsetJumpStore[ObjectIdentifier(self)] = newValue }
    }
    private var offsetWatch: NSKeyValueObservation? {
        get { Self.offsetWatchStore[ObjectIdentifier(self)] }
        set { Self.offsetWatchStore[ObjectIdentifier(self)] = newValue }
    }
    /// Pen strokes on the canvas (not text boxes or pictures).
    var inkStrokeCountForTesting: Int { inkView.strokes.filter { $0.element == nil }.count }
    /// Escape pressed on a keyboard (the key command's action).
    func pressEscapeForTesting() -> Bool {
        guard let command = keyCommands?.first(where: { $0.input == UIKeyCommand.inputEscape }), let action = command.action else { return false }
        perform(action, with: command)
        return true
    }
    /// The side handles of the held text box (canvas units) and its text's frame.
    var heldTextFrameForTesting: CGRect? {
        guard let selection = held, selection.isTextBox, let e = selection.strokes.first?.element else { return nil }
        return selection.localFrame.inset(by: PageText.insets(e)).applying(selection.transform)
    }
    var heldSideHandlesForTesting: [CGPoint] { held?.sideHandles ?? [] }
    /// What a touch at the canvas point would grab on the selection.
    func selectionHitForTesting(_ p: CGPoint) -> String? {
        held?.hit(p, tolerance: touchTolerance, handleOffset: handleOffset).map { "\($0)" }
    }
    func applyTextStyleForTesting(_ change: TextStyleChange) { applyTextStyle(change) }
    func addPictureForTesting(_ data: Data) { addPicture(data) }
    /// The text boxes and pictures on the canvas now (canvas units), and the one held.
    var elementsForTesting: [PageElement] { inkView.strokes.compactMap(\.element) }
    var heldElementForTesting: PageElement? {
        guard let selection, selection.strokes.count == 1, let e = selection.strokes[0].element else { return nil }
        return e.transformed(selection.transform)
    }
    func canvasPerPointForTesting(page: Int) -> CGFloat { canvasPerPoint(page: page) }
    func canvasPerTextPointForTesting(page: Int) -> CGFloat { canvasPerTextPoint(page: page) }
    /// The text size the sub bar shows.
    var textBarSizeForTesting: Int { Int(CGFloat(textBarStyle.size).rounded()) }
    func pageFrameForTesting(_ page: Int) -> CGRect { layout?.pages[page].frame ?? .zero }
    /// Drags a side handle of the text box held (0 left, 1 right) to a canvas point.
    func dragTextSideForTesting(_ edge: Int, to p: CGPoint) {
        guard let selection = held else { return }
        beginManipulation(.side(edge), at: selection.sideHandles[edge])
        updateManipulation(to: p)
        manipulation = nil
        updateOverlay()
    }
    var selectionBarItemsForTesting: [LassoBarView.Item] { selection.map { SelectionOverlay.barItems(for: $0) } ?? [] }
    /// The paste menu out at a canvas point (as a long press there).
    func longPressForTesting(at p: CGPoint) {
        guard !InkClipboard.shared.isEmpty else { return }
        pasteCanvasPoint = p
        overlay.showPaste(at: view.convert(screenPointForTesting(p), to: overlay.view))
    }
    var pasteMenuShownForTesting: Bool { overlay.pasteMenuShown }
    func hidePasteForTesting() { overlay.hidePaste() }
    /// The paste menu on screen, in this view's coordinates (nil: not found).
    func pasteMenuFrameForTesting() -> CGRect? { overlay.editMenuFrameForTesting(in: view) }
    /// The held selection's turn to the page, in degrees.
    var selectionAngleForTesting: CGFloat? { selection.map { atan2($0.transform.b, $0.transform.a) * 180 / .pi } }
    var rotationSnapFeedbacksForTesting: Int { rotationSnapFeedbacks }
    /// Turns the held selection with its rotate handle in one drag, through `angles` (radians from
    /// where the handle was): its turn to the page after each, in degrees.
    func dragRotationForTesting(through angles: [CGFloat]) -> [CGFloat] {
        guard let selection else { return [] }
        let c = selection.frameCenter
        let start = selection.rotationHandle(offset: handleOffset)
        beginManipulation(.rotate, at: start)
        let v = CGPoint(x: start.x - c.x, y: start.y - c.y)
        var result: [CGFloat] = []
        for angle in angles {
            let turned = CGPoint(x: c.x + v.x * cos(angle) - v.y * sin(angle), y: c.y + v.x * sin(angle) + v.y * cos(angle))
            updateManipulation(to: turned)
            result.append(selectionAngleForTesting ?? .nan)
        }
        manipulation = nil
        updateOverlay()
        return result
    }
    /// Turns the held selection by `angle` with its rotate handle.
    func rotateSelectionForTesting(by angle: CGFloat) {
        guard let selection = held else { return }
        let c = selection.frameCenter
        let start = selection.rotationHandle(offset: handleOffset)
        beginManipulation(.rotate, at: start)
        let v = CGPoint(x: start.x - c.x, y: start.y - c.y)
        let turned = CGPoint(x: c.x + v.x * cos(angle) - v.y * sin(angle), y: c.y + v.x * sin(angle) + v.y * cos(angle))
        updateManipulation(to: turned)
        manipulation = nil
        updateOverlay()
    }
}

// MARK: - CI: what scrolls the note (`-FlowNoteScrollProbe YES`)

extension InkNoteViewController {
    /// CI: the note's scrolling written where a UI test reads it (an accessibility element
    /// "scrollProbe"): pages, the scroll offset and its end, the scroll bar's knob (window
    /// points), and, for the last drag, the scroll view's pan (state, direction) and any other
    /// gesture working, how far past the end it went and whether a page was armed.
    static let scrollProbe = UserDefaults.standard.bool(forKey: "FlowNoteScrollProbe")

    private static var probeLabel: UILabel?
    private static var probeSeen: [String] = []
    private static var probeBeyond: CGFloat = 0
    private static var probeArmed = false
    private static var probeLast: CFTimeInterval = 0

    fileprivate func recordScrollProbe() {
        let label: UILabel
        if let existing = Self.probeLabel, existing.superview === view {
            label = existing
        } else {
            label = UILabel(frame: CGRect(x: 0, y: view.bounds.maxY - 6, width: 4, height: 4))
            label.alpha = 0.05
            label.isAccessibilityElement = true
            label.accessibilityIdentifier = "scrollProbe"
            label.autoresizingMask = [.flexibleTopMargin]
            view.addSubview(label)
            Self.probeLabel = label
        }
        let now = CACurrentMediaTime()
        let knob = scrollView.subviews.first { v in
            String(describing: type(of: v)).contains("ScrollIndicator") && v.frame.height > v.frame.width
        }
        if scrollView.isDragging || scrollView.isTracking {
            if now - Self.probeLast > 1.5 {
                Self.probeSeen = []
                Self.probeBeyond = 0
                Self.probeArmed = false
            }
            Self.probeLast = now
            let pan = scrollView.panGestureRecognizer
            let states = ["possible", "began", "changed", "ended", "cancelled", "failed"]
            let ty = pan.translation(in: scrollView).y
            var others: [String] = []
            for g in (scrollView.gestureRecognizers ?? []) + (knob?.gestureRecognizers ?? []) where g !== pan {
                if g.state == .began || g.state == .changed { others.append(String(describing: type(of: g))) }
            }
            let entry = "pan \(states[min(pan.state.rawValue, 5)]) ty\(ty < 0 ? "-" : ty > 0 ? "+" : "0")"
                + " drag\(scrollView.isDragging ? 1 : 0) track\(scrollView.isTracking ? 1 : 0)"
                + (others.isEmpty ? "" : " others " + others.joined(separator: "/"))
            if !Self.probeSeen.contains(entry) { Self.probeSeen.append(entry) }
            let beyond = scrollView.contentOffset.y + scrollView.bounds.height - keyboardInset
                - max(scrollView.contentSize.height, scrollView.bounds.height)
            Self.probeBeyond = max(Self.probeBeyond, beyond)
            if pullArmed { Self.probeArmed = true }
        }
        let k = knob.map { $0.convert($0.bounds, to: nil) } ?? .zero
        let maxY = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
        label.accessibilityLabel = "pages=\(note.pageCount);offset=\(Int(scrollView.contentOffset.y));max=\(Int(maxY))"
            + ";knob=\(Int(k.minX)),\(Int(k.minY)),\(Int(k.width)),\(Int(k.height))"
            + ";beyond=\(Int(Self.probeBeyond));armed=\(Self.probeArmed ? 1 : 0);seen=\(Self.probeSeen.joined(separator: " | "))"
    }

    /// CI: the probe brought up to date (pages added since the last scroll).
    func refreshScrollProbe() {
        if Self.scrollProbe { recordScrollProbe() }
    }
}

// MARK: - Text selected with a finger, web links

extension InkNoteViewController {
    /// Reads PDF pages' text and links (each page once per layout).
    private static let pdfTextQueue = DispatchQueue(label: "FlowNote.pdfText", qos: .utility)
    /// The PDFs read there (only on `pdfTextQueue`).
    private static var pdfTextDocuments: [URL: PDFDocument] = [:]

    private static func pdfTextDocument(_ url: URL, _ data: Data?) -> PDFDocument? {
        if let kept = pdfTextDocuments[url] { return kept }
        guard let document = data.flatMap(PDFDocument.init(data:)) ?? PDFDocument(url: url) else { return nil }
        if pdfTextDocuments.count > 8 { pdfTextDocuments.removeAll() }
        pdfTextDocuments[url] = document
        return document
    }

    /// The text and links of `pages` (those with a PDF) read in the background, ready before a
    /// finger touches them (so a touch, even the Pencil's, never waits for them).
    private func requestPDFTexts(_ pages: Set<Int>) {
        guard let layout else { return }
        if pdfTextsGeneration != layoutGeneration {
            pdfTextsGeneration = layoutGeneration
            pdfTexts.removeAll()
            pdfTextsRequested.removeAll()
            textSelection.reset()
        }
        for page in pages.sorted() where layout.pages.indices.contains(page) && !pdfTextsRequested.contains(page) {
            pdfTextsRequested.insert(page)
            guard let source = note.pdfTextSource(page) else { continue }
            let p = layout.pages[page], fit = note.fitsPDF(page), generation = layoutGeneration
            Self.pdfTextQueue.async { [weak self] in
                let mark = PageReadingMark(file: source.url, page: source.page)
                let text = Self.pdfTextDocument(source.url, source.data)?.page(at: source.page).flatMap {
                    PDFText.make(page: $0, index: page, frame: p.frame, pointSize: p.pointSize, scale: p.scale, fitPDF: fit, asks: mark.asks)
                }
                mark.end()
                DispatchQueue.main.async {
                    guard let self, self.pdfTextsGeneration == generation, let text else { return }
                    self.pdfTexts[page] = text
                    self.textSelectionProbeChanged()
                }
            }
        }
    }

    private func boxText(_ stroke: InkStroke, _ e: PageElement) -> BoxText {
        let key = ObjectIdentifier(stroke)
        if let kept = boxTexts[key], kept.stroke === stroke, kept.element == e { return kept }
        let made = BoxText(stroke: stroke, element: e)
        if boxTexts.count > 300 { boxTexts.removeAll() }
        boxTexts[key] = made
        return made
    }

    /// What is on top at canvas point `c`: a text box (its text, and `c` in its own space), a
    /// picture (nil text), or nothing (nil).
    private func topBox(at c: CGPoint) -> (text: BoxText?, own: CGPoint)? {
        for stroke in inkView.strokes.reversed() {
            guard let e = stroke.element else { continue }
            if e.isImage {
                if e.contains(c) { return (nil, c) }
                continue
            }
            let box = boxText(stroke, e)
            let own = c.applying(box.toCanvas.inverted())
            if CGRect(origin: .zero, size: box.size).contains(own) { return (box, own) }
        }
        return nil
    }

    /// The text a finger at `p` (scroll view coordinates) would select: a text box's (not one
    /// being written in) or the PDF page's, with a character there; nil: none (the touch goes on
    /// to the page as before).
    private func selectableText(atScroll p: CGPoint) -> SelectableText? {
        guard textEditor == nil, let layout else { return nil }
        let c = scrollView.convert(p, to: contentView)
        let slop = 4 / max(scrollView.zoomScale, 0.01)
        if let held, held.hit(c, tolerance: touchTolerance, handleOffset: handleOffset) != nil { return nil }
        if let top = topBox(at: c) {
            guard let box = top.text else { return nil }
            return box.characterIndex(at: top.own, slop: slop) != nil ? box : nil
        }
        guard pdfTextsGeneration == layoutGeneration, let i = page(containing: c), let text = pdfTexts[i] else { return nil }
        let frame = layout.pages[i].frame
        return text.characterIndex(at: CGPoint(x: c.x - frame.minX, y: c.y - frame.minY), slop: slop) != nil ? text : nil
    }

    private func placeTextSelection(_ text: SelectableText) {
        textSelection.place(text, contentView: contentView, scrollView: scrollView, zoom: scrollView.zoomScale)
    }

    /// The selection follows the zoom; it ends when its text changes or goes, or writing begins.
    private func syncTextSelection() {
        textSelection.isUserInteractionEnabled = textEditor == nil
        guard let source = textSelection.source else { return }
        var kept = textEditor == nil
        if let box = source as? BoxText {
            kept = kept && box.stroke.element == box.element && inkView.strokes.contains { $0 === box.stroke }
        } else if let pdf = source as? PDFText {
            kept = kept && pdfTexts[pdf.index] === pdf
        }
        if kept {
            placeTextSelection(source)
        } else {
            textSelection.reset()
        }
    }

    /// The web link at canvas point `c`: in the text box on top there, or (no box there) the
    /// PDF page's.
    private func link(at c: CGPoint) -> URL? {
        if let top = topBox(at: c) {
            return top.text?.link(at: top.own, slop: 2 / max(scrollView.zoomScale, 0.01))
        }
        guard let layout, pdfTextsGeneration == layoutGeneration, let i = page(containing: c), let text = pdfTexts[i] else { return nil }
        let frame = layout.pages[i].frame
        return text.link(at: CGPoint(x: c.x - frame.minX, y: c.y - frame.minY))
    }

    /// Tests: where the scroll bar may run from, and the first page's top (window points), the
    /// scroll position.
    var scrollBarTopForTesting: CGFloat {
        let top = scrollView.contentOffset.y + scrollView.safeAreaInsets.top + scrollView.verticalScrollIndicatorInsets.top
        return scrollView.convert(CGPoint(x: 0, y: top), to: nil).y
    }
    var firstPageTopForTesting: CGFloat {
        guard let first = layout?.pages.first else { return .nan }
        return contentView.convert(CGPoint(x: 0, y: first.frame.minY), to: nil).y
    }
    var scrollOffsetForTesting: CGFloat { scrollView.contentOffset.y }

    /// CI: links are only noted, not opened (`-FlowNoteTextSelectProbe YES`, or tests).
    static var notesLinksOnly = UserDefaults.standard.bool(forKey: "FlowNoteTextSelectProbe")
    /// Tests: the library a linked note is looked for in.
    static var linkLibraryForTesting: NoteLibrary?

    /// Opens a web link in Safari (the system's browser).
    private func openLink(_ url: URL) {
        openedLinksForTesting.append(url)
        print("LINK OPENED \(url.absoluteString)")
        textSelectionProbeChanged()
        if let link = NoteLink(url: url) {
            // A note: shown over this one if it is there.
            let library = Self.linkLibraryForTesting ?? NoteLibrary.shared
            if library.url(of: link.note) == nil, !library.isFresh {
                // The library was not looked at yet in this run.
                library.refreshList { [weak self] _ in
                    if library.isFresh { self?.openLink(url) }
                }
                return
            }
            if library.url(of: link.note) == nil {
                library.inBackground({ library.isInTrash(link.note) }) { [weak self] result in
                    let inTrash = (try? result.get()) ?? false
                    self?.showNotice(inTrash ? "リンク先のノートはゴミ箱にあります" : "リンク先のノートが見つかりません")
                }
                return
            }
            onNoteLink?(link)
            return
        }
        if Self.notesLinksOnly { return }
        UIApplication.shared.open(url)
    }

    // MARK: Tests

    /// The text a finger would select at canvas point `c` (nil: none).
    /// As the bar's link button.
    func linkButtonForTesting() { selectionAction(.link) }

    func selectableTextForTesting(at c: CGPoint) -> SelectableText? {
        selectableText(atScroll: contentView.convert(c, to: scrollView))
    }
    /// As a finger's long press at canvas point `c`, then the selection widened to `range` (nil:
    /// the word there): true if text was there.
    @discardableResult
    func selectTextForTesting(at c: CGPoint, range: NSRange? = nil) -> Bool {
        guard let text = selectableTextForTesting(at: c) else { return false }
        placeTextSelection(text)
        let own = c.applying(text.toCanvas.inverted())
        guard let i = text.characterIndex(at: own, slop: 4 / max(scrollView.zoomScale, 0.01)) else { return false }
        var word = NSRange(location: i, length: 1)
        if range == nil {
            let s = text.string
            var a = i, b = i + 1
            while a > 0, !TextSelectionView.isSpace(s.character(at: a - 1)) { a -= 1 }
            while b < s.length, !TextSelectionView.isSpace(s.character(at: b)) { b += 1 }
            word = NSRange(location: a, length: b - a)
        }
        textSelection.selectRange(range ?? word)
        return true
    }
    /// The selection's lines on screen (this view's coordinates).
    var textSelectionRectsForTesting: [CGRect] {
        textSelection.selectionRectsNow.map { textSelection.convert($0, to: view) }
    }
    /// Where `range` of the selected text's characters are on screen (this view's coordinates),
    /// from the text itself (PDFKit's character boxes, or the box's layout), turned with the box.
    func textCharacterQuadsForTesting(_ range: NSRange) -> [[CGPoint]] {
        guard let source = textSelection.source else { return [] }
        return source.lineRects(range).map { r in
            [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
                .map { contentView.convert($0.applying(source.toCanvas), to: view) }
        }
    }
    /// The selection's lines as the text interaction is given them, their corners in this view's
    /// coordinates (top-left, top-right, bottom-right, bottom-left).
    var textSelectionQuadsForTesting: [[CGPoint]] {
        textSelection.selectionRectsNow.map { r in
            [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
                .map { textSelection.convert($0, to: view) }
        }
    }
    var textSelectionRangeForTesting: NSRange { textSelection.selectedRangeNow }
    var textLinkRangesForTesting: [NSRange] { textEditor?.linkRangesForTesting ?? [] }
    var pdfTextReadyForTesting: Set<Int> { Set(pdfTexts.keys) }
    func pdfTextForTesting(_ page: Int) -> PDFText? { pdfTexts[page] }
    /// The note's scroll view named (UI tests pinch it).
    func nameScrollViewForTesting() { scrollView.accessibilityIdentifier = "noteScroll" }
    /// Zoomed to `zoom` with canvas point `c` in the middle of the view.
    func zoomForTesting(_ zoom: CGFloat, around c: CGPoint) {
        setZoomForTesting(zoom)
        scrollView.contentOffset = CGPoint(x: max(c.x * zoom - scrollView.bounds.width / 2, 0),
                                           y: max(c.y * zoom + pagesDown - scrollView.bounds.height / 2, 0))
        updateOverlay()
    }
    /// The text box on top (the last made), as laid out for selecting.
    var lastBoxTextForTesting: BoxText? {
        guard let stroke = inkView.strokes.last(where: { $0.element?.isText == true }), let e = stroke.element else { return nil }
        return boxText(stroke, e)
    }
    /// Something to paste (the last text box), so a long press off text shows "paste".
    func fillClipboardForTesting() {
        guard let stroke = inkView.strokes.last(where: { $0.element != nil }) else { return }
        InkClipboard.shared.set([stroke], unitsPerPoint: 1, images: nil)
    }
    func copySelectedTextForTesting() { textSelection.copy(nil) }
    var selectedTextForTesting: String? { textSelection.selectedString }
    var textSelectionFrameForTesting: CGRect { textSelection.convert(textSelection.bounds, to: view) }
    /// The paste menu as a finger's long press at canvas point `c` asks for it (not on text).
    func fingerLongPressForTesting(at c: CGPoint) -> Bool {
        guard selectableTextForTesting(at: c) == nil else { return false }
        longPressForTesting(at: c)
        return true
    }

    /// CI (`-FlowNoteTextSelectProbe YES`): what the finger did, in an element "textSelectProbe"
    /// read by the UI test.
    private func textSelectionProbeChanged() {
        guard Self.notesLinksOnly, UserDefaults.standard.bool(forKey: "FlowNoteTextSelectProbe") else { return }
        TextSelectProbe.shared.update(self)
    }
}
