import UIKit

/// The writing screen's chrome, as in Goodnotes (iPad): a dark band under the status bar
/// with the tabs, the tool bar under it (the open tab is its colour, so they join), and the
/// sub bar under that (undo and redo, then the selected tool's options), edge to edge. The
/// pages start under the sub bar.
///
/// Every size below was measured on Goodnotes screenshots (iPad, 2 pixels a point):
/// see the comments for the pixel values.
enum ChromeStyle {
    // Colours: each has a theme key ("chrome.<name>"); without a theme, the plain look.
    /// Status bar and tab strip.
    static var band: UIColor { ThemeColor.color("chrome.band", ThemeColor.hex(0x3B2F2A)) }
    /// Tool bar and the open tab.
    static var toolBar: UIColor { ThemeColor.color("chrome.toolBar", ThemeColor.hex(0x5A463C)) }
    /// Line between closed tabs.
    static var tabSeparator: UIColor { ThemeColor.color("chrome.tabSeparator", ThemeColor.hex(0x2A211D)) }
    /// A closed tab's title and close mark, and the home mark. The open tab's title is white,
    /// its close mark `openTabClose`.
    static var tabTitle: UIColor { ThemeColor.color("chrome.tabTitle", ThemeColor.hex(0xCDBFB4)) }
    static var tabClose: UIColor { tabTitle }
    static var openTabClose: UIColor { ThemeColor.color("chrome.openTabClose", ThemeColor.hex(0xD8CABF)) }
    static var home: UIColor { tabTitle }
    /// A selected left / right tool's square (search, export...), the mark white.
    static var sideSelected: UIColor { ThemeColor.color("chrome.sideSelected", ThemeColor.hex(0x4A3A32)) }
    /// The tool bar's dividing line.
    static var toolSeparator: UIColor { ThemeColor.color("chrome.toolSeparator", ThemeColor.hex(0x7D675A)) }
    /// Sub bar and the line under it.
    static var subBar: UIColor { ThemeColor.color("chrome.subBar", ThemeColor.hex(0xF3EEE8)) }
    static var subBarLine: UIColor { ThemeColor.color("chrome.subBarLine", ThemeColor.hex(0xD6CCC2)) }
    /// Undo / redo marks: black when they can be pressed, pale when not.
    static var historyMark: UIColor { ThemeColor.color("chrome.historyMark", ThemeColor.hex(0xA39689)) }
    static let historyMarkEnabled = UIColor.black
    /// The pen kind button, the round options button, the width marks and the selected
    /// width's box, the ring around the selected colour.
    static var penKind: UIColor { ThemeColor.color("chrome.penKind", ThemeColor.hex(0xE8C9A0)) }
    static var optionsButton: UIColor { ThemeColor.color("chrome.optionsButton", ThemeColor.hex(0xE3DAD0)) }
    static var widthMark: UIColor { ThemeColor.color("chrome.widthMark", ThemeColor.hex(0x4F4640)) }
    static var selectedBox: UIColor { ThemeColor.color("chrome.selectedBox", ThemeColor.hex(0xDDD2C6)) }
    static var colorRing: UIColor { ThemeColor.color("chrome.colorRing", ThemeColor.hex(0xD9CFC5)) }
    /// The sub bar's popovers (stroke settings...).
    static var popover: UIColor { ThemeColor.color("chrome.popover", ThemeColor.hex(0xF3EEE8)) }
    /// The eraser's sizes: the selected one's ring, the others'.
    static var eraserSelected: UIColor { ThemeColor.color("chrome.eraserSelected", ThemeColor.hex(0xD9771E)) }
    static var eraserRing: UIColor { ThemeColor.color("chrome.eraserRing", ThemeColor.hex(0xB5A89B)) }
    /// A sub bar note's button when it can be pressed (lasso, search).
    static var action: UIColor { ThemeColor.color("chrome.action", ThemeColor.hex(0xC2611A)) }

    // Sizes (points; the screenshot has 2 pixels a point).
    /// Tab strip under the status bar: 38 (the open tab's top 2 under it; as Goodnotes: on the
    /// same iPad its top is at 68 px, the tool bar from 140 to 228 px). A tab is 36 high and 196 wide; its top corners 8, and
    /// its bottom flares out into the tool bar with a curve of 8 on each side.
    static let tabStripHeight: CGFloat = 38
    static let tabHeight: CGFloat = 36
    static let tabWidth: CGFloat = 196
    static let tabCorner: CGFloat = 8
    static let tabFlare: CGFloat = 8
    /// Lines between closed tabs: 0.5 wide, 33 high, down to the strip's bottom.
    static let tabSeparatorHeight: CGFloat = 33
    /// The title 15, 14 in from the tab's left; the close mark's centre 20 from the right.
    static let tabFont = UIFont.systemFont(ofSize: 15, weight: .regular)
    static let tabTitleInset: CGFloat = 14
    static let tabCloseCentre: CGFloat = 20
    /// The close mark: a cross 6 x 6 (end to end), lines 0.94 with round ends (measured on
    /// Goodnotes: 12 px and 1.88 px). Its button stays 32 x 32.
    static let tabCloseSpan: CGFloat = 6
    static let tabCloseLine: CGFloat = 0.94
    /// When the tabs' part of the strip is narrower than two tabs, the tabs are this much of
    /// their width (the tuning panel's slider; 0.6 at first).
    static let narrowTabKey = TuningSlider.key("narrowTabWidth")
    static var narrowTabRatio: CGFloat {
        (UserDefaults.standard.object(forKey: narrowTabKey) as? Float).map { CGFloat($0) } ?? 0.6
    }
    static let tabWidthChanged = Notification.Name("FlowNoteTabWidthChanged")
    /// The home mark's centre 33.75 from the strip's left, the tabs from 60 (a line there).
    /// With the iPad's window controls (•••) there, the home mark's centre is 38 right of them
    /// (as Goodnotes in a window: 31.5 between them and the mark), the line 26.25 after it.
    static let homeCentre: CGFloat = 33.75
    static let tabsStart: CGFloat = 60
    static let homeAfterControls: CGFloat = 38
    /// Tool bar: 44 high; the icons are 30 x 30 (drawn at Goodnotes' size inside); the selected
    /// one on a white square 36 with corners 7.
    static let toolBarHeight: CGFloat = 44
    static let toolIcon: CGFloat = 30
    static let selectedTool: CGFloat = 36
    static let selectedToolCorner: CGFloat = 7
    /// A selected left / right tool's square: also 36, but rounder: circular corners of 12
    /// (measured on Goodnotes with search selected: 72 px, corners following a 24 px circle).
    static let sideSelectedCorner: CGFloat = 12
    /// Left and right groups: icons 44 apart, the outer ones 22 from the edge. Middle group:
    /// 50 apart; the dividing line (0.5 x 24) 27 from the icons next to it.
    static let sidePitch: CGFloat = 44
    static let sideEdge: CGFloat = 22
    static let middlePitch: CGFloat = 50
    static let middleDividerGap: CGFloat = 27
    static let toolDividerHeight: CGFloat = 24
    /// Sub bar: 43 high and a 1 point line under it.
    static let subBarHeight: CGFloat = 43
    /// Its controls: 36 high; widths and colours 44 apart; width marks 17 long, the selected
    /// one on a 37 box (the pen's sub bar: `PenBarView`).
    static let controlHeight: CGFloat = 36
    static let pitch: CGFloat = 44
    static let widthMarkLength: CGFloat = 17

    /// The bars' small downward chevron, and the one on a selected colour dot (template images:
    /// the theme's, else SF Symbols).
    static var barChevron: UIImage { Theme.shared.icon("chevron-bar") ?? UIImage() }
    static var dotChevron: UIImage { Theme.shared.icon("chevron-dot") ?? UIImage() }
    static let widthBox: CGFloat = 37
    /// The width marks' thickness: the pen's width (page units) times this (the tuning panel's
    /// slider; 1 at first).
    static let penIconRatioKey = TuningSlider.key("penIconRatio")
    static var penIconRatio: CGFloat {
        (UserDefaults.standard.object(forKey: penIconRatioKey) as? Float).map { CGFloat($0) } ?? 1
    }
    static let penIconRatioChanged = Notification.Name("FlowNotePenIconRatioChanged")

    /// Switching tools (as Goodnotes, measured on a screen recording): about 0.32 s, fast at
    /// first and slowing to a stop. The white square and the icons cross-fade; the sub bar's
    /// contents go up and fade out while the new ones come down from above and fade in.
    static let switchDuration: TimeInterval = 0.32
    static let subBarSwitchShift: CGFloat = 18
    static func animateSwitch(_ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        let timing = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.1, y: 0.7), controlPoint2: CGPoint(x: 0.25, y: 1))
        let animator = UIViewPropertyAnimator(duration: switchDuration, timingParameters: timing)
        animator.isUserInteractionEnabled = true
        animator.addAnimations(changes)
        if let completion { animator.addCompletion { _ in completion() } }
        animator.startAnimation()
    }

    /// Total height of the tool bar and the sub bar (the pages start under them).
    static var barsHeight: CGFloat { toolBarHeight + subBarHeight + 1 }

    /// A tab strip / tool bar icon (`chrome-<name>`: the theme's, else an SF Symbol; a template).
    static func icon(_ name: String) -> UIImage? {
        Theme.shared.icon("chrome-\(name)")
    }

    /// A selected middle tool's coloured icon (`chrome-<name>-selected`, in its own colours): only
    /// from a theme (without one, the selected tool's line icon is shown in blue).
    static func selectedIcon(_ name: String) -> UIImage? {
        Theme.shared.themed("chrome-\(name)-selected")
    }

    /// The open tab's chevron after its title (a template).
    static var tabChevron: UIImage? { Theme.shared.icon("tab-chevron") }
    /// The chevron's box (its touch area; the mark in its middle).
    static let tabChevronBox: CGFloat = 22

    /// The tab's close mark (a template: any colour).
    static let tabCloseImage: UIImage = {
        let side = tabCloseSpan + 2 * tabCloseLine
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let a = tabCloseLine, b = side - tabCloseLine
            let path = UIBezierPath()
            path.move(to: CGPoint(x: a, y: a))
            path.addLine(to: CGPoint(x: b, y: b))
            path.move(to: CGPoint(x: b, y: a))
            path.addLine(to: CGPoint(x: a, y: b))
            path.lineWidth = tabCloseLine
            path.lineCapStyle = .round
            UIColor.black.setStroke()
            path.stroke()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }()
}

// MARK: - Tab strip

/// The open tab's shape: top corners rounded, the bottom flaring out on both sides into the tool
/// bar under it (as Goodnotes). The flares reach `tabFlare` beyond the tab's bounds.
class TabShapeView: UIView {
    private let shape = CAShapeLayer()
    var fill: UIColor? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shape.fillColor = fill?.cgColor
            CATransaction.commit()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        layer.insertSublayer(shape, at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        shape.frame = bounds
        shape.path = Self.path(width: bounds.width, height: bounds.height).cgPath
    }

    static func path(width w: CGFloat, height h: CGFloat, corner r: CGFloat = ChromeStyle.tabCorner,
                     flare f: CGFloat = ChromeStyle.tabFlare) -> UIBezierPath {
        let p = UIBezierPath()
        p.move(to: CGPoint(x: -f, y: h))
        p.addArc(withCenter: CGPoint(x: -f, y: h - f), radius: f, startAngle: .pi / 2, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addArc(withCenter: CGPoint(x: r, y: r), radius: r, startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: true)
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addArc(withCenter: CGPoint(x: w - r, y: r), radius: r, startAngle: 3 * .pi / 2, endAngle: 0, clockwise: true)
        p.addLine(to: CGPoint(x: w, y: h - f))
        p.addArc(withCenter: CGPoint(x: w + f, y: h - f), radius: f, startAngle: .pi, endAngle: .pi / 2, clockwise: false)
        p.close()
        return p
    }
}

/// The home mark and the open notes' tabs (scrolling sideways when they do not fit). The open
/// tab has the tool bar's colour, so it joins the tool bar under it; while the tabs scroll, it
/// stops at the strip's edge and the others pass under it.
final class TabStripView: UIView, UIScrollViewDelegate {
    var onHome: (() -> Void)?
    /// (The tabs are told by their ids: their places change while a tab is closing.)
    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    /// The open tab's chevron (or the open tab) tapped: its menu, pointing at the chevron.
    var onMenu: ((UUID, UIView) -> Void)?
    /// A tab dragged to another place (long press, then along the strip): from, to.
    var onMove: ((Int, Int) -> Void)?
    /// The open tab's chevron now.
    private(set) weak var openChevron: UIView?
    /// A tab being dragged: which, where it would go now, where the finger holds it.
    private var drag: (index: Int, tab: UIView, target: Int, grab: CGFloat)?
    /// A tab is held by the finger.
    var isDraggingTab: Bool { drag != nil }
    /// While a tab is dragged: the finger's place in the visible strip (from its left edge),
    /// and the frame clock scrolling the strip when the finger is near an edge.
    fileprivate var dragFingerX: CGFloat = 0
    fileprivate var edgeLink: CADisplayLink?
    fileprivate var edgeLastTime: CFTimeInterval = 0

    private let homeButton = UIButton(type: .system)
    private let startLine = UIView()
    private let scroll = UIScrollView()
    /// The closed tabs, cut to where they may show: right of the line after home, and never
    /// around the open tab when it is held at an edge (they pass under it).
    private let closedTabs = CutView()
    private let closedMask = CALayer()
    private var tabs: [StripTab] = []
    private var openIndex: Int?
    private var laidOutWidth: CGFloat = 0
    /// The tabs' width now: narrower when two do not fit (`narrowTabRatio`).
    private var tabWidth = ChromeStyle.tabWidth
    /// The tabs as last set (made again when a theme changes their colours).
    private var shown: (titles: [String], ids: [UUID], selected: Int?) = ([], [], nil)
    fileprivate var shownTabs: (titles: [String], ids: [UUID], selected: Int?) { shown }
    fileprivate var tabViews: [StripTab] { tabs }
    /// The tabs closing, the newest last, and the touches meanwhile (`TabClosing.swift`).
    private var leaving: [LeavingTab] = []
    private let touches = TabTouches()
    /// The tab whose close mark was pressed (the light when it goes).
    private var pressedClose: UUID?
    /// The last of the moves under way (nil: every tab is at its place).
    private var latest: TabSlide?
    fileprivate var openTabIndex: Int? { openIndex }
    fileprivate var tabWidthNow: CGFloat { tabWidth }
    fileprivate var scrollView: UIScrollView { scroll }

    /// While a tab is dragged: every closed tab shown between the line after home and the end.
    fileprivate func showAllTabs() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let offset = scroll.contentOffset.x
        closedMask.frame = CGRect(x: offset + ChromeStyle.tabFlare, y: 0, width: max(scroll.bounds.width - ChromeStyle.tabFlare, 0), height: bounds.height)
        CATransaction.commit()
        startLine.isHidden = false
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = ChromeStyle.band
        directionalLayoutMargins = .zero  // the window controls' guide below then adds only them
        homeButton.setImage(ChromeStyle.icon("home"), for: .normal)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changed, object: nil)
        homeButton.tintColor = ChromeStyle.home
        homeButton.accessibilityLabel = "ライブラリ"
        homeButton.accessibilityIdentifier = "tab-library"
        homeButton.addAction(UIAction { [weak self] _ in self?.onHome?() }, for: .touchUpInside)
        startLine.backgroundColor = ChromeStyle.tabSeparator
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.scrollsToTop = false
        scroll.delegate = self
        closedMask.backgroundColor = UIColor.black.cgColor
        closedTabs.layer.mask = closedMask
        scroll.addSubview(closedTabs)
        touches.onTap = { [weak self] tab, part in self?.tapped(tab, part) }
        scroll.insertSubview(touches, at: 0)
        [startLine, homeButton, scroll].forEach(addSubview)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0.35
        scroll.addGestureRecognizer(press)
        NotificationCenter.default.addObserver(forName: ChromeStyle.tabWidthChanged, object: nil, queue: .main) { [weak self] _ in
            self?.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The home mark's centre: right of the iPad's window controls (•••) when they are there.
    private var homeX: CGFloat {
        let safe = safeAreaInsets.left
        if #available(iOS 26.0, *) {
            // The corner-adapted margin ends at the window controls (the margins are zero).
            let controls = layoutGuide(for: .margins(cornerAdaptation: .horizontal)).layoutFrame.minX
            if controls > safe + 1 { return controls + ChromeStyle.homeAfterControls }
        }
        return safe + ChromeStyle.homeCentre
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The window's size changed while a tab closes: at its last place at once.
        if latest != nil, laidOutWidth != bounds.width { settle() }
        laidOutWidth = bounds.width
        let home = homeX, h = bounds.height
        let line = home + ChromeStyle.tabsStart - ChromeStyle.homeCentre
        let tabTop = h - ChromeStyle.tabHeight
        homeButton.frame = CGRect(x: home - 22, y: tabTop, width: 44, height: ChromeStyle.tabHeight)
        startLine.frame = CGRect(x: line - 0.5, y: h - ChromeStyle.tabSeparatorHeight,
                                 width: 0.5, height: ChromeStyle.tabSeparatorHeight)
        // The scroll view reaches a flare's width further on both sides, so the open tab's flares
        // are not cut off at the ends (the closed tabs are cut at the line: `closedMask`).
        let f = ChromeStyle.tabFlare
        scroll.frame = CGRect(x: line - f, y: 0, width: max(bounds.width - line + f, 0), height: h)
        // Narrower than two tabs: the tabs narrower (their titles cut with "…").
        let room = bounds.width - line
        tabWidth = room < 2 * ChromeStyle.tabWidth ? ChromeStyle.tabWidth * ChromeStyle.narrowTabRatio : ChromeStyle.tabWidth
        // (While a tab is dragged the tabs stay where the drag put them.)
        for (i, tab) in tabs.enumerated() where drag == nil {
            tab.transform = .identity
            tab.natural = f + CGFloat(i) * tabWidth
            tab.frame = CGRect(x: tab.natural, y: tabTop, width: tabWidth, height: ChromeStyle.tabHeight)
        }
        scroll.contentSize = CGSize(width: CGFloat(tabs.count) * tabWidth + 2 * f, height: h)
        let maxOffset = max(scroll.contentSize.width - scroll.bounds.width, 0)
        if scroll.contentOffset.x > maxOffset { scroll.contentOffset.x = maxOffset }
        closedTabs.frame = CGRect(origin: .zero, size: scroll.contentSize)
        pinOpenTab()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { pinOpenTab() }

    /// The open tab stays inside the visible part: at the left or right edge when it would
    /// scroll out (the others scroll under it).
    ///
    /// The closed tabs show only between the line after home and the strip's right end; when the
    /// open tab is held at an edge, only on its inner side (cut at its edge: none in the gap
    /// between it and the strip's end, nor around its flares). Next to the open tab, the line
    /// after home is not drawn (as Goodnotes: no line beside the open tab).
    private func pinOpenTab() {
        guard drag == nil else { return }
        let f = ChromeStyle.tabFlare, W = tabWidth
        let offset = scroll.contentOffset.x
        var from = offset + f, to = offset + scroll.bounds.width  // content x, the line at `from`
        var lineShown = true
        if let i = openIndex, tabs.indices.contains(i) {
            let tab = tabs[i]
            let natural = f + CGFloat(i) * W
            let lo = offset + f, hi = offset + scroll.bounds.width - f - W
            let x = hi < lo ? lo : min(max(natural, lo), hi)
            tab.transform = CGAffineTransform(translationX: x - natural, y: 0)
            scroll.bringSubviewToFront(tab)
            if x > natural + 0.5 { from = max(from, x + W) }  // held at the left
            if x < natural - 0.5 { to = min(to, x) }          // held at the right
            lineShown = x > lo + 0.5
        }
        // While tabs slide they are cut only at the strip's ends (the open tab lies over them).
        if latest != nil { (from, to) = (offset + f, offset + scroll.bounds.width) }
        startLine.isHidden = !lineShown
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        closedMask.frame = CGRect(x: from, y: 0, width: max(to - from, 0), height: bounds.height)
        CATransaction.commit()
    }

    /// CI: scroll the tabs to `x` (the screenshots of a held tab).
    func scrollTabs(to x: CGFloat) {
        layoutIfNeeded()
        scroll.contentOffset = CGPoint(x: min(max(x, 0), max(scroll.contentSize.width - scroll.bounds.width, 0)), y: 0)
        pinOpenTab()
    }

    /// The tabs (titles, and an id each), the open one (nil: the library is shown). One tab less
    /// than before: it closes (`close`); another one open meanwhile: the tabs go on from where
    /// they are seen; anything else is there at once.
    func setTabs(_ titles: [String], ids: [UUID], selected: Int?) {
        let old = shown
        shown = (titles, ids, selected)
        if old.ids == ids, tabs.count == ids.count, drag == nil {
            // The same tabs: not made again (and the strip stays scrolled as it is).
            if old.selected == selected { return restyle() }
            if latest != nil { return openMeanwhile() }
        }
        if let gone = Self.closed(old.ids, ids), tabs.count == old.ids.count, drag == nil, window != nil, !isHidden,
           !UIAccessibility.isReduceMotionEnabled {
            return close(gone)
        }
        rebuild()
    }

    /// The index of the one tab that is gone (nil: something else changed, or none is left).
    static func closed(_ old: [UUID], _ new: [UUID]) -> Int? {
        guard !new.isEmpty, old.count == new.count + 1 else { return nil }
        let i = zip(old, new).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? new.count
        return Array(old[(i + 1)...]) == Array(new[i...]) ? i : nil
    }

    /// Before a tab is dragged; when the theme changes.
    fileprivate func endClosing() {
        settle()
    }
    fileprivate func makeAgain() { rebuild() }

    /// Every tab made again, each at its place.
    private func rebuild() {
        clearLeaving()
        tabs.forEach { $0.removeFromSuperview() }
        tabs = shown.ids.map { id in
            let tab = StripTab(key: id)
            tab.onTap = { [weak self] tab, part in self?.tapped(tab, part) }
            return tab
        }
        restyle()
        setNeedsLayout()
        layoutIfNeeded()
        scrollToOpenTab()
    }

    private func scrollToOpenTab() {
        guard let selected = openIndex, tabs.indices.contains(selected) else { return }
        // As little as it takes to show it (and its flares) at its own place.
        let left = CGFloat(selected) * tabWidth, right = left + tabWidth + 2 * ChromeStyle.tabFlare
        var x = max(scroll.contentOffset.x, right - scroll.bounds.width)
        x = max(min(x, left, scroll.contentSize.width - scroll.bounds.width), 0)
        if scroll.contentOffset.x != x { scroll.contentOffset.x = x }
        pinOpenTab()
    }

    /// The tabs' titles and looks as `shown` says (their places stay).
    private func restyle() {
        let selected = shown.selected
        openChevron = nil
        for (i, tab) in tabs.enumerated() {
            let isOpen = i == selected
            // A thin line before a closed tab (none next to the open one).
            tab.style(shown.titles[i], index: i, open: isOpen, separated: i > 0 && !isOpen && i - 1 != selected)
            if isOpen { openChevron = tab.chevron }
            let home: UIView = isOpen ? scroll : closedTabs
            if tab.superview !== home {
                home.addSubview(tab)
                tab.moves.play(on: tab.layer)  // (a layer taken out loses them)
            }
        }
        openIndex = selected
    }

    private func tapped(_ tab: StripTab, _ part: StripTab.Part) {
        guard tabs.contains(where: { $0 === tab }) else { return }  // (closing)
        switch part {
        case .close:
            pressedClose = tab.key
            onClose?(tab.key)
        case .menu: onMenu?(tab.key, tab.chevron)
        case .select: if tab.isOpen { onMenu?(tab.key, tab.chevron) } else { onSelect?(tab.key) }
        }
    }

    // MARK: Closing a tab

    /// The tab at `index` goes: the others slide from where they are seen to their new places, it
    /// stays by its left neighbour, goes under its right one and fades. The views are at their
    /// last places at once, the strip scrolled so that the open tab is at its own; what is seen
    /// is the moves laid over them (`TabMoves`).
    private func close(_ index: Int) {
        // Those gone from sight already.
        for gone in leaving where gone.slide.isDone { gone.cut.removeFromSuperview() }
        leaving.removeAll { $0.slide.isDone }
        let slide = TabSlide()
        let gone = tabs[index]
        let held = openIndex == index && abs(gone.frame.minX - gone.natural) > 0.5
        let offset = scroll.contentOffset.x
        let before = tabs.map { ($0, $0.frame.minX - offset) }
        let goneBefore = gone.frame.minX - offset
        let left = index > 0 && !held ? tabs[index - 1] : nil
        let right = index + 1 < tabs.count && !held ? tabs[index + 1] : nil
        tabs.remove(at: index)
        openIndex = nil

        let cut = UIView()
        cut.clipsToBounds = true
        cut.isUserInteractionEnabled = false
        cut.accessibilityElementsHidden = true
        closedTabs.addSubview(cut)
        gone.transform = .identity
        cut.addSubview(gone)
        leaving.append(LeavingTab(tab: gone, left: left, right: right, slide: slide, cut: cut))

        // A strip still rolling stops where it is.
        if scroll.isDecelerating { scroll.setContentOffset(scroll.contentOffset, animated: false) }
        restyle()
        setNeedsLayout()
        latest = slide
        layoutIfNeeded()
        scrollToOpenTab()
        let now = scroll.contentOffset.x
        for (tab, x) in before where tab !== gone {
            tab.moves.add(slide, by: x - (tab.frame.minX - now))
            tab.moves.play(on: tab.layer)
        }
        // The newest first: one closed before may hang on it.
        for item in leaving.reversed() {
            let tab = item.tab
            let was = tab === gone ? goneBefore : tab.natural - offset
            let x = item.left.map { $0.natural + tabWidth } ?? (was + now)
            tab.natural = x
            tab.moves.add(slide, by: was - (x - now))
        }
        placeLeaving()
        gone.layoutIfNeeded()
        if pressedClose == gone.key { gone.addLight() }
        pressedClose = nil
        slide.fade(gone.layer)
        settleLater()
    }

    /// Another tab opened while they move: all go on from where they are seen, to where that one
    /// shows at its own place.
    private func openMeanwhile() {
        let slide = TabSlide()
        let offset = scroll.contentOffset.x
        let before = tabs.map { ($0, $0.frame.minX - offset) }
        if scroll.isDecelerating { scroll.setContentOffset(scroll.contentOffset, animated: false) }
        restyle()
        setNeedsLayout()
        latest = slide
        layoutIfNeeded()
        scrollToOpenTab()
        let now = scroll.contentOffset.x
        for (tab, x) in before {
            tab.moves.add(slide, by: x - (tab.frame.minX - now))
            tab.moves.play(on: tab.layer)
        }
        for item in leaving { item.tab.moves.add(slide, by: now - offset) }
        placeLeaving()
        slide.mark(closedTabs.layer)
        settleLater()
    }

    private func placeLeaving() {
        for item in leaving {
            let tab = item.tab
            // Its right edge is the right neighbour's left one, wherever that goes.
            let reach: CGFloat = 4000
            let edge = item.right.map { place($0) } ?? (tab.natural + reach)
            let moves = item.right?.moves ?? TabMoves()
            item.cut.frame = CGRect(x: edge - 2 * reach, y: 0, width: 2 * reach, height: bounds.height)
            tab.frame = CGRect(x: tab.natural - item.cut.frame.minX, y: bounds.height - ChromeStyle.tabHeight,
                               width: tabWidth, height: ChromeStyle.tabHeight)
            moves.play(on: item.cut.layer)
            tab.moves.relative(to: moves).play(on: tab.layer)
        }
    }

    /// Where a tab's view is, in the scrolling tabs.
    private func place(_ tab: StripTab) -> CGFloat {
        leaving.contains(where: { $0.tab === tab }) ? tab.natural : tab.frame.minX
    }

    private func settleLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + TabSlide.length + 0.1) { [weak self] in
            guard let self, let latest = self.latest else { return }
            if latest.isDone { self.settle() } else { self.settleLater() }
        }
    }

    /// Nothing moves any more: the closed tabs gone, the others at their places.
    private func settle() {
        guard latest != nil else { return }
        clearLeaving()
        pinOpenTab()
    }

    private func clearLeaving() {
        leaving.forEach { $0.cut.removeFromSuperview() }
        leaving = []
        latest = nil
        for tab in tabs {
            tab.moves = TabMoves()
            tab.moves.play(on: tab.layer)
        }
    }

    /// While tabs move: what is seen at a point of the scrolling tabs (nothing on a closing one).
    func seen(at p: CGPoint) -> (tab: StripTab, part: StripTab.Part)? {
        let offset = scroll.contentOffset.x
        guard p.x >= offset + ChromeStyle.tabFlare, p.x < offset + scroll.bounds.width else { return nil }
        func hit(_ tab: StripTab) -> (tab: StripTab, part: StripTab.Part)? {
            let x = p.x - place(tab) - tab.moves.shift
            guard x >= 0, x < tabWidth else { return nil }
            return (tab, tab.part(at: CGPoint(x: x, y: p.y - (bounds.height - ChromeStyle.tabHeight))))
        }
        if let i = openIndex, tabs.indices.contains(i), let found = hit(tabs[i]) { return found }
        for item in leaving where hit(item.tab) != nil {
            if let right = item.right, p.x >= place(right) + right.moves.shift { continue }  // under that one
            return nil
        }
        for tab in tabs {
            if let found = hit(tab) { return found }
        }
        return nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard latest != nil, drag == nil, isUserInteractionEnabled, !isHidden, alpha > 0.01, bounds.contains(point),
              scroll.frame.contains(point) else { return super.hitTest(point, with: event) }
        if event == nil || event?.type == .touches { touches.target = seen(at: convert(point, to: scroll)) }
        return touches
    }

    /// Tests: a finger tapping a point of the visible strip while tabs move.
    func tapForTesting(x: CGFloat) {
        let p = CGPoint(x: scroll.contentOffset.x + x, y: bounds.height - ChromeStyle.tabHeight / 2)
        if let found = seen(at: p) { tapped(found.tab, found.part) }
    }

    /// Tests: each tab's left edge as seen (in the visible strip), and how many are closing.
    var placesForTesting: [CGFloat] { tabs.map { place($0) + $0.moves.shift - scroll.contentOffset.x } }
    var leavingForTesting: Int { leaving.count }
    /// Tests: the same as the screen has it (the layers' presentation, moves and all).
    var seenForTesting: [CGFloat] {
        let offset = (scroll.layer.presentation() ?? scroll.layer).bounds.minX
        return tabs.map { ($0.layer.presentation() ?? $0.layer).frame.minX - offset }
    }
    var offsetForTesting: CGFloat { scroll.contentOffset.x }
}

// MARK: Moving a tab (long press, then drag along the strip)

extension TabStripView {
    /// The lifted tab: a little larger, with a shadow.
    static let liftScale: CGFloat = 1.04

    private func slotCentre(_ i: Int) -> CGFloat { ChromeStyle.tabFlare + (CGFloat(i) + 0.5) * tabWidthNow }

    @objc fileprivate func pressed(_ press: UILongPressGestureRecognizer) {
        let p = press.location(in: scrollView)
        switch press.state {
        case .began:
            dragFingerX = p.x - scrollView.contentOffset.x
            beginDrag(at: p)
        case .changed:
            dragFingerX = p.x - scrollView.contentOffset.x
            moveDrag(to: p.x)
        case .ended: endDrag(commit: true)
        case .cancelled, .failed: endDrag(commit: false)
        default: break
        }
    }

    /// Lifts the tab at `p` (in the scrolling tabs): the open one first where it lies over others.
    func beginDrag(at p: CGPoint) {
        guard drag == nil, tabViews.count > 1 else { return }
        endClosing()
        let order = (openTabIndex.map { [$0] } ?? []) + tabViews.indices.filter { $0 != openTabIndex }
        guard let i = order.first(where: { tabViews[$0].frame.contains(p) }) else { return }
        let tab = tabViews[i]
        let x = tab.frame.midX  // where it shows now (held at an edge too)
        for t in tabViews { t.transform = .identity }
        scrollView.addSubview(tab)
        scrollView.bringSubviewToFront(tab)
        tab.center.x = x
        scrollView.isScrollEnabled = false
        drag = (i, tab, i, p.x - x)
        startEdgeScroll()
        showAllTabs()
        tab.layer.shadowColor = UIColor.black.cgColor
        tab.layer.shadowOpacity = 0
        tab.layer.shadowRadius = 6
        tab.layer.shadowOffset = CGSize(width: 0, height: 2)
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            tab.transform = CGAffineTransform(scaleX: Self.liftScale, y: Self.liftScale)
            tab.layer.shadowOpacity = 0.3
        }
    }

    /// The lifted tab follows the finger (within the tabs); the others make room.
    func moveDrag(to x: CGFloat) {
        guard var drag else { return }
        let n = tabViews.count
        let centre = min(max(x - drag.grab, slotCentre(0)), slotCentre(n - 1))
        drag.tab.center.x = centre
        let target = min(max(Int(((centre - slotCentre(0)) / tabWidthNow).rounded()), 0), n - 1)
        if target != drag.target {
            drag.target = target
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) {
                for (j, t) in self.tabViews.enumerated() where j != drag.index {
                    var k = j > drag.index ? j - 1 : j
                    if k >= target { k += 1 }
                    t.center.x = self.slotCentre(k)
                }
            }
        }
        self.drag = drag
    }

    /// Near the strip's left or right edge (`edgeZone`), the tabs scroll that way, the faster the
    /// nearer (up to `edgeSpeed` points a second at the very edge), every frame (120 Hz); the
    /// lifted tab stays under the finger and the others make room as it goes.
    static let edgeZone: CGFloat = 60
    static let edgeSpeed: CGFloat = 900

    private func startEdgeScroll() {
        edgeLink?.invalidate()
        let link = CADisplayLink(target: EdgeScrollTarget(self), selector: #selector(EdgeScrollTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        edgeLink = link
        edgeLastTime = 0
    }

    fileprivate func stopEdgeScroll() {
        edgeLink?.invalidate()
        edgeLink = nil
    }

    /// The scroll speed (points a second, minus to the left) for a finger `x` points from the
    /// visible strip's left edge, `width` wide.
    static func edgeScrollSpeed(fingerX x: CGFloat, width: CGFloat) -> CGFloat {
        let zone = min(edgeZone, width / 3)
        if x < zone { let f = (zone - max(x, 0)) / zone; return -edgeSpeed * f * f }
        if x > width - zone { let f = (x - (width - zone)) / zone; return edgeSpeed * min(f, 1) * min(f, 1) }
        return 0
    }

    fileprivate func edgeScrollStep(_ link: CADisplayLink) {
        guard drag != nil else { return stopEdgeScroll() }
        let dt = edgeLastTime == 0 ? link.targetTimestamp - link.timestamp : link.timestamp - edgeLastTime
        edgeLastTime = link.timestamp
        let speed = Self.edgeScrollSpeed(fingerX: dragFingerX, width: scrollView.bounds.width)
        guard speed != 0 else { return }
        let maxX = max(scrollView.contentSize.width - scrollView.bounds.width, 0)
        let x = min(max(scrollView.contentOffset.x + speed * CGFloat(min(dt, 0.05)), 0), maxX)
        guard x != scrollView.contentOffset.x else { return }
        scrollView.contentOffset.x = x
        // The finger has not moved, but the tabs under it have: the lifted tab follows.
        moveDrag(to: x + dragFingerX)
    }

    /// CI: the scrolling tabs.
    var ciScrollView: UIScrollView { scrollView }

    /// CI: the finger held still at `x` points from the visible strip's left edge (the strip
    /// scrolls by itself there when it is near an edge).
    func ciHoldDrag(atVisibleX x: CGFloat) {
        dragFingerX = x
        moveDrag(to: scrollView.contentOffset.x + x)
    }

    /// CI: the open tab's title and chevron, in the window (points), and the chevron's image size.
    var ciChevronGeometry: [String: Any]? {
        guard let chevron = openChevron, let tab = chevron.superview,
              let label = tab.subviews.compactMap({ $0 as? UILabel }).first, let window else { return nil }
        let l = label.convert(label.bounds, to: window), c = chevron.convert(chevron.bounds, to: window)
        let image = (chevron as? UIButton)?.currentImage?.size ?? .zero
        let r = { (r: CGRect) in [r.minX, r.minY, r.width, r.height].map { Double($0) } }
        return ["label": r(l), "chevron": r(c), "image": [image.width, image.height].map(Double.init),
                "title": label.text ?? "", "fontSize": Double(label.font.pointSize), "fontName": label.font.fontName,
                "scale": Double(window.screen.scale), "strip": r(convert(bounds, to: window))]
    }

    /// The finger lifted: the tab set down in its new place (`onMove`), or back.
    func endDrag(commit: Bool) {
        stopEdgeScroll()
        guard let drag else { return }
        let target = commit ? drag.target : drag.index
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
            drag.tab.transform = .identity
            drag.tab.center.x = self.slotCentre(target)
            drag.tab.layer.shadowOpacity = 0
            if !commit { for (j, t) in self.tabViews.enumerated() { t.center.x = self.slotCentre(j) } }
        } completion: { _ in
            self.drag = nil
            self.scrollView.isScrollEnabled = true
            if commit, target != drag.index {
                self.onMove?(drag.index, target)
            } else {
                self.makeAgain()
            }
        }
    }
}

/// The display link's target (it holds its target strongly: this one holds the strip weakly).
private final class EdgeScrollTarget: NSObject {
    weak var strip: TabStripView?
    init(_ strip: TabStripView) { self.strip = strip }
    @objc func tick(_ link: CADisplayLink) {
        guard let strip else { return link.invalidate() }
        strip.edgeScrollStep(link)
    }
}

/// A view whose layer is cut by its mask; touches outside the mask pass through (a hidden tab
/// cannot be tapped).
private final class CutView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let mask = layer.mask else { return super.point(inside: point, with: event) }
        return mask.frame.contains(point)
    }
}

// MARK: - Tool bar

/// A tool bar button that says when its menu (add page's) has closed, whatever closed it.
final class MenuToolButton: UIButton {
    var onMenuEnd: (() -> Void)?

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willEndFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        onMenuEnd?()
    }
}

/// The tools of the tool bar, in one list (add one here to add a button).
enum ChromeTool: String, CaseIterable {
    case pageList, search, readOnly
    case lasso, pen, eraser, textBox, image, laser, sticker, ruler
    case quickMemo, addPage, export, more

    enum Group { case left, middle, right }

    var group: Group {
        switch self {
        case .pageList, .search, .readOnly: return .left
        case .quickMemo, .addPage, .export, .more: return .right
        default: return .middle
        }
    }
    /// The icon's name (theme id "chrome-<name>", else an SF Symbol).
    var icon: String {
        switch self {
        case .pageList: return "pagelist"
        case .readOnly: return "readonly"
        case .textBox: return "textbox"
        case .addPage: return "addpage"
        case .quickMemo: return "quickmemo"
        default: return rawValue
        }
    }
    var label: String {
        switch self {
        case .pageList: return "ページ一覧"
        case .search: return "検索"
        case .readOnly: return "読む専用モード"
        case .lasso: return "投げ縄"
        case .pen: return "ペン"
        case .eraser: return "消しゴム"
        case .textBox: return "テキストボックス"
        case .image: return "画像"
        case .laser: return "レーザーポインター"
        case .sticker: return "シール"
        case .ruler: return "定規"
        case .quickMemo: return "クイックメモ"
        case .addPage: return "ページを追加"
        case .export: return "書き出し"
        case .more: return "その他"
        }
    }
    /// One of these is always selected (the middle group, except the ruler).
    var isWritingTool: Bool { group == .middle && self != .ruler }
}

/// The tool bar, as Goodnotes: three groups. Left (page list, search, read only) and right (quick
/// memo, add page, export, more) at the edges; the writing tools in the middle, centred, with a line after
/// the lasso.
///
/// Selection: one writing tool (lasso ... sticker) is always selected; separately, one of the
/// left / right tools can be (each opens its menu; selecting it keeps the writing tool). The
/// ruler is shown or not, on its own. Read only hides the middle group (no writing) and turns off
/// add page; it is undone by tapping it again.
///
/// Narrow: the quick memo goes first, then add page; then the middle group is cut from its right and scrolls sideways.
final class ToolBarView: UIView {
    var onTap: ((ChromeTool, UIButton) -> Void)?
    private(set) var buttons: [ChromeTool: UIButton] = [:]
    private var backgrounds: [ChromeTool: UIView] = [:]
    /// The coloured icons (lasso ... laser), over the white line ones: shown when selected.
    private var colouredIcons: [ChromeTool: UIImageView] = [:]
    private let middle = UIScrollView()
    private let divider = UIView()

    var writingTool: ChromeTool = .pen { didSet { updateSelection() } }

    /// A writing tool selected with the switching animation (cross-fades), or at once.
    func setWritingTool(_ tool: ChromeTool, animated: Bool) {
        // The same tool again (the chrome is updated twice in one switch): a switch under way
        // goes on.
        guard tool != writingTool else { return }
        guard animated, window != nil else {
            writingTool = tool
            return
        }
        let old = writingTool
        // Tools whose mark changes colour (no coloured icon): their mark cross-dissolves.
        for t in [old, tool] where colouredIcons[t] == nil {
            if let button = buttons[t] {
                UIView.transition(with: button, duration: ChromeStyle.switchDuration,
                                  options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState], animations: {})
            }
        }
        // The squares and the coloured icons go from what is shown now (halfway through an
        // earlier switch, say) to their new alpha.
        let views = ChromeTool.allCases.flatMap { [backgrounds[$0], colouredIcons[$0]] }.compactMap { $0 }
        let shown = views.map { CGFloat(($0.layer.presentation() ?? $0.layer).opacity) }
        writingTool = tool  // selection and the marks' colours now (under the dissolve)
        for (view, alpha) in zip(views, shown) {
            view.layer.removeAllAnimations()
            view.alpha = alpha
        }
        ChromeStyle.animateSwitch { [weak self] in
            guard let self else { return }
            for t in ChromeTool.allCases where t.group == .middle {
                let on = t == self.writingTool || (t == .ruler && self.rulerShown)
                self.backgrounds[t]?.alpha = on ? 1 : 0
                self.colouredIcons[t]?.alpha = on ? 1 : 0
            }
        }
    }

    var sideTool: ChromeTool? { didSet { updateSelection() } }
    var rulerShown = false { didSet { updateSelection() } }
    var readOnly = false {
        didSet {
            middle.isHidden = readOnly
            buttons[.addPage]?.isEnabled = !readOnly
            buttons[.addPage]?.alpha = readOnly ? 0.35 : 1
            updateSelection()
        }
    }

    static let left: [ChromeTool] = [.pageList, .search, .readOnly]
    static let right: [ChromeTool] = [.quickMemo, .addPage, .export, .more]
    /// Off on the quick memo's own screen (and on a phone, which only shows notes).
    var showsQuickMemo = !CloudStorage.viewingOnly { didSet { setNeedsLayout() } }
    static let middleTools: [ChromeTool] = [.lasso, .pen, .eraser, .textBox, .image, .laser, .sticker, .ruler]

    init() {
        super.init(frame: .zero)
        backgroundColor = ChromeStyle.toolBar
        middle.showsHorizontalScrollIndicator = false
        middle.scrollsToTop = false
        middle.clipsToBounds = true
        addSubview(middle)
        divider.backgroundColor = ChromeStyle.toolSeparator
        middle.addSubview(divider)
        for tool in ChromeTool.allCases {
            let back = UIView()
            let side = tool.group != .middle
            back.backgroundColor = side ? ChromeStyle.sideSelected : .white
            back.layer.cornerRadius = side ? ChromeStyle.sideSelectedCorner : ChromeStyle.selectedToolCorner
            back.layer.cornerCurve = side ? .circular : .continuous
            back.alpha = 0
            back.isUserInteractionEnabled = false
            let button = MenuToolButton(type: .system)
            button.setImage(ChromeStyle.icon(tool.icon), for: .normal)
            button.tintColor = .white
            button.accessibilityLabel = tool.label
            button.accessibilityIdentifier = "tool-\(tool.rawValue)"
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let button else { return }
                self?.onTap?(tool, button)
            }, for: .touchUpInside)
            let parent: UIView = tool.group == .middle ? middle : self
            parent.addSubview(back)
            parent.addSubview(button)
            buttons[tool] = button
            backgrounds[tool] = back
            if tool.group == .middle, let image = ChromeStyle.selectedIcon(tool.icon) {
                let coloured = UIImageView(image: image)
                coloured.alpha = 0
                coloured.isUserInteractionEnabled = false
                parent.addSubview(coloured)
                colouredIcons[tool] = coloured
            }
        }
        updateSelection()
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changed, object: nil)
    }

    /// A theme was read in or taken away: every icon again (the coloured ones come and go).
    @objc private func themeChanged() {
        backgroundColor = ChromeStyle.toolBar
        divider.backgroundColor = ChromeStyle.toolSeparator
        for (tool, back) in backgrounds where tool.group != .middle { back.backgroundColor = ChromeStyle.sideSelected }
        for tool in ChromeTool.allCases {
            buttons[tool]?.setImage(ChromeStyle.icon(tool.icon), for: .normal)
            guard tool.group == .middle, let button = buttons[tool] else { continue }
            let image = ChromeStyle.selectedIcon(tool.icon)
            if let image, let coloured = colouredIcons[tool] {
                coloured.image = image
                coloured.sizeToFit()
            } else if let image {
                let coloured = UIImageView(image: image)
                coloured.alpha = 0
                coloured.isUserInteractionEnabled = false
                button.superview?.insertSubview(coloured, aboveSubview: button)
                coloured.center = button.center
                colouredIcons[tool] = coloured
            } else {
                colouredIcons[tool]?.removeFromSuperview()
                colouredIcons[tool] = nil
            }
        }
        updateSelection()
        setNeedsLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func isSelected(_ tool: ChromeTool) -> Bool {
        switch tool {
        case .ruler: return rulerShown
        case .readOnly: return readOnly
        default: return tool.isWritingTool ? tool == writingTool : tool == sideTool
        }
    }

    private func updateSelection() {
        for tool in ChromeTool.allCases {
            let on = isSelected(tool)
            // Only what changes is set (at once): a switch's cross-fade, already headed to the
            // same alpha, goes on when another part (side tool, ruler) changes meanwhile.
            for view in [backgrounds[tool], colouredIcons[tool]].compactMap({ $0 }) where view.alpha != (on ? 1 : 0) {
                view.layer.removeAllAnimations()
                view.alpha = on ? 1 : 0
            }
            // Selected: a middle tool's mark in the tool bar's blue on white (its colour may
            // change later); a left / right tool's mark stays white, on a dark blue square.
            // Lasso ... laser: their coloured icon over the white one (white on white: unseen).
            let side = tool.group != .middle
            let coloured = colouredIcons[tool]
            buttons[tool]?.tintColor = on && !side && coloured == nil ? ChromeStyle.toolBar : .white
        }
    }

    /// The middle group's x positions (centres), from its first icon at 0, and the line's.
    static func middleLayout() -> (centres: [ChromeTool: CGFloat], divider: CGFloat, width: CGFloat) {
        var centres: [ChromeTool: CGFloat] = [:]
        var x: CGFloat = 0
        centres[.lasso] = 0
        let line = ChromeStyle.middleDividerGap
        x = 2 * ChromeStyle.middleDividerGap
        for tool in middleTools.dropFirst() {
            centres[tool] = x
            x += ChromeStyle.middlePitch
        }
        let last = x - ChromeStyle.middlePitch
        return (centres, line, last + ChromeStyle.sidePitch)  // half a slot (22) each side
    }

    /// Where everything goes for a bar `width` wide (safe area `insets`): how many of the right
    /// tools show (from the right end), the middle group's frame and its content width.
    static func layout(width: CGFloat, left inset: CGFloat, right insetR: CGFloat, showsQuickMemo: Bool = true)
        -> (shown: Int, middleFrame: (x: CGFloat, width: CGFloat), contentWidth: CGFloat) {
        let m = middleLayout()
        let leftEnd = inset + ChromeStyle.sideEdge + CGFloat(left.count - 1) * ChromeStyle.sidePitch + ChromeStyle.sideEdge
        func rightStart(_ count: Int) -> CGFloat {
            width - insetR - (ChromeStyle.sideEdge + CGFloat(count - 1) * ChromeStyle.sidePitch + ChromeStyle.sideEdge)
        }
        let centred = (width - m.width) / 2
        // (Export and more always show.)
        for count in stride(from: right.count - (showsQuickMemo ? 0 : 1), through: 2, by: -1) {
            let end = rightStart(count)
            if end - leftEnd >= m.width {
                let x = min(max(centred, leftEnd), end - m.width)
                return (count, (x, m.width), m.width)
            }
        }
        let end = rightStart(2)
        return (2, (leftEnd, max(end - leftEnd, 0)), m.width)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, cy = bounds.height / 2
        let insetL = safeAreaInsets.left, insetR = safeAreaInsets.right
        let plan = Self.layout(width: w, left: insetL, right: insetR, showsQuickMemo: showsQuickMemo)
        func place(_ tool: ChromeTool, x: CGFloat) {
            let s = ChromeStyle.selectedTool
            buttons[tool]?.frame = CGRect(x: x - 22, y: cy - 22, width: 44, height: 44)
            let i = ChromeStyle.toolIcon
            colouredIcons[tool]?.frame = CGRect(x: x - i / 2, y: cy - i / 2, width: i, height: i)
            backgrounds[tool]?.frame = CGRect(x: x - s / 2, y: cy - s / 2, width: s, height: s)
        }
        for (i, tool) in Self.left.enumerated() {
            place(tool, x: insetL + ChromeStyle.sideEdge + CGFloat(i) * ChromeStyle.sidePitch)
        }
        for (i, tool) in Self.right.reversed().enumerated() {
            place(tool, x: w - insetR - ChromeStyle.sideEdge - CGFloat(i) * ChromeStyle.sidePitch)
            buttons[tool]?.isHidden = i >= plan.shown
            backgrounds[tool]?.isHidden = i >= plan.shown
        }
        middle.frame = CGRect(x: plan.middleFrame.x, y: 0, width: plan.middleFrame.width, height: bounds.height)
        middle.contentSize = CGSize(width: plan.contentWidth, height: bounds.height)
        let m = Self.middleLayout()
        let start = ChromeStyle.sidePitch / 2
        for (tool, x) in m.centres { place(tool, x: start + x) }
        divider.frame = CGRect(x: start + m.divider - 0.25, y: cy - ChromeStyle.toolDividerHeight / 2,
                               width: 0.5, height: ChromeStyle.toolDividerHeight)
    }
}

// MARK: - Sub bar

/// Under the tool bar, edge to edge: undo and redo at the left (redo hidden when narrow), then
/// the selected tool's options, centred in the whole band (or, if they would then overlap undo
/// and redo, in the space after them). Options that fit themselves to a width (the pen's,
/// `SubBarFitting`) are given the space there is; others scroll sideways when they do not fit.
final class SubBarView: UIView {
    private let line = UIView()
    private let box = UIView()
    private let undo: UIButton
    private let redo: UIButton
    private let scroll = UIScrollView()
    /// The options shown (a new view each time the tool changes; the old one leaves).
    private(set) var content: UIView?
    /// Undo and redo's place (nothing drawn): 82 wide, 41 with undo only; 8 from the left, 12 before the options.
    static let boxWidth: CGFloat = 82
    /// Undo to redo, middle to middle (narrower than the 44 of the other buttons: the arrows are small).
    static let historyPitch: CGFloat = 38
    static let gap: CGFloat = 12

    init(undo: UIButton, redo: UIButton) {
        self.undo = undo
        self.redo = redo
        super.init(frame: .zero)
        backgroundColor = ChromeStyle.subBar
        line.backgroundColor = ChromeStyle.subBarLine
        // Undo and redo, the marks only (no box drawn behind them; `box` only places them).
        setHistoryIcons()
        NotificationCenter.default.addObserver(self, selector: #selector(historyThemeChanged), name: Theme.changed, object: nil)
        for b in [undo, redo] {
            b.tintColor = b.isEnabled ? ChromeStyle.historyMarkEnabled : ChromeStyle.historyMark
            // Placed here by frame (the old floating bar's width constraints do not apply).
            b.removeFromSuperview()
            b.translatesAutoresizingMaskIntoConstraints = true
            b.constraints.filter { $0.firstItem === b && $0.firstAttribute == .width && $0.secondItem == nil }
                .forEach { $0.isActive = false }
            box.addSubview(b)
        }
        scroll.showsHorizontalScrollIndicator = false
        scroll.scrollsToTop = false
        // Clips: the old options going up on a tool switch are cut at the band's top.
        scroll.clipsToBounds = true
        for v in [line, box, scroll] { addSubview(v) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Undo and redo's arrows: the theme's, or the SF Symbols (18 pt).
    private func setHistoryIcons() {
        undo.setImage(Theme.shared.icon("history-undo"), for: .normal)
        redo.setImage(Theme.shared.icon("history-redo"), for: .normal)
    }

    @objc private func historyThemeChanged() {
        setHistoryIcons()
        backgroundColor = ChromeStyle.subBar
        line.backgroundColor = ChromeStyle.subBarLine
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height - 1
        line.frame = CGRect(x: 0, y: h, width: bounds.width, height: 1)
        let left = safeAreaInsets.left, right = bounds.width - safeAreaInsets.right
        let areaRight = right - Self.gap
        func areaLeft(_ boxWidth: CGFloat) -> CGFloat { left + 8 + boxWidth + Self.gap }
        // Redo goes first when the options do not all fit.
        let needed = (content as? SubBarFitting)?.fullWidth ?? naturalWidth(content)
        let boxWidth = needed > areaRight - areaLeft(Self.boxWidth) ? Self.boxWidth / 2 : Self.boxWidth
        redo.isHidden = boxWidth < Self.boxWidth
        box.frame = CGRect(x: left + 8, y: (h - ChromeStyle.controlHeight) / 2, width: boxWidth, height: ChromeStyle.controlHeight)
        // Undo's middle 22 in (as before), redo's `historyPitch` after it.
        let side = (Self.boxWidth - 2 * Self.historyPitch) / 2
        undo.frame = CGRect(x: side, y: 0, width: Self.historyPitch, height: ChromeStyle.controlHeight)
        redo.frame = CGRect(x: side + Self.historyPitch, y: 0, width: Self.historyPitch, height: ChromeStyle.controlHeight)
        let start = areaLeft(boxWidth)
        let available = max(0, areaRight - start)
        scroll.frame = CGRect(x: start, y: 0, width: available, height: h)
        guard let content else { return }
        let width: CGFloat
        if let fitting = content as? SubBarFitting {
            width = fitting.fit(width: min(fitting.fullWidth, available))
        } else {
            width = naturalWidth(content)
        }
        // Centred in the whole band; if that overlaps undo and redo, in the space after them.
        var x = (left + right) / 2 - width / 2 - start
        x = min(x, available - width)
        if x < 0 { x = max(0, (available - width) / 2) }
        content.bounds = CGRect(x: 0, y: 0, width: width, height: h)
        content.center = CGPoint(x: x + width / 2, y: h / 2)
        content.layoutIfNeeded()
        scroll.contentSize = CGSize(width: max(available, x + width), height: h)
    }

    private func naturalWidth(_ view: UIView?) -> CGFloat {
        guard let view else { return 0 }
        return view.systemLayoutSizeFitting(CGSize(width: UIView.layoutFittingCompressedSize.width, height: ChromeStyle.subBarHeight),
                                            withHorizontalFittingPriority: .fittingSizeLevel, verticalFittingPriority: .required).width
    }

    /// The selected tool's options, left to right; with `animated`, the tool-switch animation.
    func setItems(_ items: [UIView], animated: Bool = false) {
        let row = UIStackView(arrangedSubviews: items)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        setContent(row, animated: animated)
    }

    /// The selected tool's options as one view; with `animated`, the tool-switch animation.
    func setContent(_ new: UIView, animated: Bool = false) {
        let old = content
        content = new
        new.translatesAutoresizingMaskIntoConstraints = true
        (new as? SubBarFitting)?.onFullWidthChange = { [weak self] in self?.setNeedsLayout() }
        scroll.addSubview(new)
        guard animated, window != nil, let old else {
            old?.removeFromSuperview()
            scroll.contentOffset = .zero
            setNeedsLayout()
            layoutIfNeeded()
            return
        }
        // The old options go up and fade out; the new ones come down from above and fade in.
        // Undo and redo stay where they are.
        let shown = old.layer.presentation() ?? old.layer
        let oldAlpha = CGFloat(shown.opacity), oldTransform = shown.affineTransform()
        old.layer.removeAllAnimations()
        old.alpha = oldAlpha
        old.transform = oldTransform
        old.isUserInteractionEnabled = false
        setNeedsLayout()
        layoutIfNeeded()
        scroll.contentOffset = .zero
        let shift = ChromeStyle.subBarSwitchShift
        new.alpha = 0
        new.transform = CGAffineTransform(translationX: 0, y: -shift)
        ChromeStyle.animateSwitch({
            old.alpha = 0
            old.transform = CGAffineTransform(translationX: 0, y: -shift)
            new.alpha = 1
            new.transform = .identity
        }, completion: { [weak self] in
            if self?.content !== old { old.removeFromSuperview() }
        })
    }
}

/// The eraser's kind button, as Goodnotes' (measured on its screenshot, 2 px = 1 pt): a white
/// box 133 x 36 with corners of 12.5, the eraser (the tool bar's icon, black, about 21 across,
/// its middle 40.25 from the left), "普通" (16 pt, black, its middle at 71.25) and the chevron
/// (grey, its middle at 96.25), all on the box's middle line.
final class EraserKindButton: UIControl {
    static let size = CGSize(width: 133, height: 36)
    static let corner: CGFloat = 12.5
    static let iconMiddle: CGFloat = 40.25
    static let titleMiddle: CGFloat = 71.25
    static let chevronMiddle: CGFloat = 96.25
    static let iconBox: CGFloat = 30
    static var chevronGrey: UIColor { ThemeColor.color("chrome.chevronGrey", ThemeColor.hex(0x8C8279)) }

    private let icon = UIImageView()
    let title = UILabel()
    private let chevron = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        layer.cornerRadius = Self.corner
        layer.cornerCurve = .continuous
        accessibilityLabel = "消しゴムの種類"
        accessibilityIdentifier = "eraserKind"
        isAccessibilityElement = true
        accessibilityTraits = .button
        icon.tintColor = .black
        icon.contentMode = .center
        title.text = "普通"
        title.font = .systemFont(ofSize: 16, weight: .regular)
        title.textColor = .black
        chevron.tintColor = Self.chevronGrey
        for v in [icon, title, chevron] as [UIView] {
            v.isUserInteractionEnabled = false
            addSubview(v)
        }
        setIcons()
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func themeChanged() { setIcons() }

    private func setIcons() {
        icon.image = Theme.shared.icon("chrome-eraser", size: CGSize(width: Self.iconBox, height: Self.iconBox))
        chevron.image = ChromeStyle.barChevron
        setNeedsLayout()
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let mid = bounds.midY
        icon.frame = CGRect(x: Self.iconMiddle - Self.iconBox / 2, y: mid - Self.iconBox / 2, width: Self.iconBox, height: Self.iconBox)
        title.sizeToFit()
        title.center = CGPoint(x: Self.titleMiddle, y: mid)
        chevron.sizeToFit()
        chevron.center = CGPoint(x: Self.chevronMiddle, y: mid)
    }
}

/// The sub bar's contents per tool (each a list of views, easy to reorder or extend).
enum SubBarItems {
    /// A fixed-size slot `pitch` wide (44: the Goodnotes spacing of widths and colours).
    static func slot(_ content: UIView, width: CGFloat = ChromeStyle.pitch) -> UIView {
        let slot = UIView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(content)
        NSLayoutConstraint.activate([
            slot.widthAnchor.constraint(equalToConstant: width),
            slot.heightAnchor.constraint(equalToConstant: ChromeStyle.subBarHeight),
            content.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
        ])
        return slot
    }

    static func spacer(_ width: CGFloat) -> UIView {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: width).isActive = true
        return v
    }

    /// Eraser: its kind, "普通 ⌄" (shows "準備中" for now: `onKind`), then the three sizes.
    static func eraser(sizes: Int, selected: Int, onSize: @escaping (Int) -> Void, onKind: @escaping (UIView) -> Void) -> [UIView] {
        let kind = EraserKindButton()
        kind.addAction(UIAction { [weak kind] _ in
            guard let kind else { return }
            onKind(kind)
        }, for: .touchUpInside)
        kind.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([kind.widthAnchor.constraint(equalToConstant: EraserKindButton.size.width),
                                     kind.heightAnchor.constraint(equalToConstant: EraserKindButton.size.height)])
        var items: [UIView] = [slot(kind, width: EraserKindButton.size.width + 12)]
        let diameters: [CGFloat] = [24, 30, 36]
        for i in 0..<min(sizes, diameters.count) {
            let button = UIButton(type: .custom)
            let d = diameters[i]
            button.backgroundColor = .white
            button.layer.cornerRadius = d / 2
            button.layer.borderWidth = 4
            button.layer.borderColor = (i == selected ? ChromeStyle.eraserSelected : ChromeStyle.eraserRing).cgColor
            button.accessibilityIdentifier = "eraserSize-\(i)"
            button.isSelected = i == selected
            button.addAction(UIAction { _ in onSize(i) }, for: .touchUpInside)
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: d), button.heightAnchor.constraint(equalToConstant: d)])
            items.append(slot(button, width: max(ChromeStyle.pitch, d + 12)))
        }
        return items
    }

    /// Lasso and search: a short label for now (their options come later).
    static func note(_ text: String, action: (() -> Void)? = nil) -> [UIView] {
        var config = UIButton.Configuration.plain()
        config.title = text
        config.baseForegroundColor = action == nil ? .secondaryLabel : ChromeStyle.action
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action?() })
        button.isUserInteractionEnabled = action != nil
        return [button]
    }
}

extension TabStripView {
    /// A theme was read in or taken away: the home icon again.
    @objc fileprivate func themeChanged() {
        homeButton.setImage(ChromeStyle.icon("home"), for: .normal)
        backgroundColor = ChromeStyle.band
        homeButton.tintColor = ChromeStyle.home
        startLine.backgroundColor = ChromeStyle.tabSeparator
        makeAgain()
    }
}
