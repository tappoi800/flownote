import UIKit

/// The writing screen's chrome, as in Goodnotes (iPad): a dark blue band under the status bar
/// with the tabs, the tool bar under it (the open tab is its colour, so they join), and the
/// sub bar under that (undo and redo, then the selected tool's options), edge to edge. The
/// pages start under the sub bar.
///
/// Every size and colour below was measured on Goodnotes screenshots (iPad, 2 pixels a point):
/// see the comments for the pixel values.
enum ChromeStyle {
    // Colours (measured on a Goodnotes PNG screenshot).
    // All colours are sRGB (UIColor(red:green:blue:) is sRGB). iPad screenshots are Display P3:
    // their raw numbers differ (#2C5288 reads #355184 there).
    /// Status bar and tab strip: #294C7F.
    static let band = UIColor(red: 41 / 255, green: 76 / 255, blue: 127 / 255, alpha: 1)
    /// Tool bar and the open tab: #3462A2.
    static let toolBar = UIColor(red: 52 / 255, green: 98 / 255, blue: 162 / 255, alpha: 1)
    /// Line between closed tabs: #203B63.
    static let tabSeparator = UIColor(red: 32 / 255, green: 59 / 255, blue: 99 / 255, alpha: 1)
    /// A closed tab's title and close mark, and the home mark: #A9B7CC. The open tab's title is
    /// white, its close mark #AEC0DA.
    static let tabTitle = UIColor(red: 169 / 255, green: 183 / 255, blue: 204 / 255, alpha: 1)
    static let tabClose = tabTitle
    static let openTabClose = UIColor(red: 174 / 255, green: 192 / 255, blue: 218 / 255, alpha: 1)
    static let home = tabTitle
    /// A selected left / right tool's square (search, export...): #2C5288, the mark white.
    static let sideSelected = UIColor(red: 44 / 255, green: 82 / 255, blue: 136 / 255, alpha: 1)
    /// The tool bar's dividing line: #6084B6.
    static let toolSeparator = UIColor(red: 96 / 255, green: 132 / 255, blue: 182 / 255, alpha: 1)
    /// Sub bar (245) and the line under it (210).
    static let subBar = UIColor(white: 245 / 255, alpha: 1)
    static let subBarLine = UIColor(white: 210 / 255, alpha: 1)
    /// Undo / redo: their box (226) and marks (150).
    static let historyBox = UIColor(white: 226 / 255, alpha: 1)
    static let historyMark = UIColor(white: 150 / 255, alpha: 1)
    /// The pen kind button (179, 216, 224), the round options button (224), the width marks
    /// (74) and the selected width's box (217), the ring around the selected colour (216).
    static let penKind = UIColor(red: 179 / 255, green: 216 / 255, blue: 224 / 255, alpha: 1)
    static let optionsButton = UIColor(white: 224 / 255, alpha: 1)
    static let widthMark = UIColor(white: 74 / 255, alpha: 1)
    static let selectedBox = UIColor(white: 217 / 255, alpha: 1)
    static let colorRing = UIColor(white: 216 / 255, alpha: 1)
    /// The eraser's sizes: the selected one's ring (48, 112, 199), the others' (175).
    static let eraserSelected = UIColor(red: 48 / 255, green: 112 / 255, blue: 199 / 255, alpha: 1)
    static let eraserRing = UIColor(white: 175 / 255, alpha: 1)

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
    /// Its controls: 36 high; colour dots 18, 44 apart; the selected colour 20 inside a 30 ring;
    /// width marks 16 long, 1, 2, 3 thick, 44 apart, the selected one on a 37 box.
    static let controlHeight: CGFloat = 36
    static let pitch: CGFloat = 44
    static let dot: CGFloat = 18
    static let selectedDot: CGFloat = 20
    static let ring: CGFloat = 30
    static let widthMarkLength: CGFloat = 16
    static let widthBox: CGFloat = 37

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

    /// One of the drawn icons (Assets: ChromeIcons, 30 x 30 vector templates: any size, any colour).
    static func icon(_ name: String) -> UIImage? {
        UIImage(named: "chrome-\(name)")?.withRenderingMode(.alwaysTemplate)
    }

    /// A selected middle tool's coloured icon (Assets: ChromeIcons, `chrome-<name>-selected`,
    /// 30 x 30 vectors in their own colours), for the tools that have one.
    static func selectedIcon(_ name: String) -> UIImage? {
        UIImage(named: "chrome-\(name)-selected")?.withRenderingMode(.alwaysOriginal)
    }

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
final class TabShapeView: UIView {
    private let shape = CAShapeLayer()
    var fill: UIColor? { didSet { shape.fillColor = fill?.cgColor } }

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
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?

    private let homeButton = UIButton(type: .system)
    private let startLine = UIView()
    private let scroll = UIScrollView()
    /// The closed tabs, cut to where they may show: right of the line after home, and never
    /// around the open tab when it is held at an edge (they pass under it).
    private let closedTabs = CutView()
    private let closedMask = CALayer()
    private var tabs: [UIView] = []
    private var openIndex: Int?
    /// The tabs' width now: narrower when two do not fit (`narrowTabRatio`).
    private var tabWidth = ChromeStyle.tabWidth

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = ChromeStyle.band
        directionalLayoutMargins = .zero  // the window controls' guide below then adds only them
        homeButton.setImage(ChromeStyle.icon("home"), for: .normal)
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
        [startLine, homeButton, scroll].forEach(addSubview)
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
        for (i, tab) in tabs.enumerated() {
            tab.transform = .identity
            tab.frame = CGRect(x: f + CGFloat(i) * tabWidth, y: tabTop, width: tabWidth, height: ChromeStyle.tabHeight)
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

    /// The tabs (titles), the open one (nil: the library is shown).
    func setTabs(_ titles: [String], selected: Int?) {
        tabs.forEach { $0.removeFromSuperview() }
        tabs = titles.enumerated().map { i, title in
            let isOpen = i == selected
            // A thin line before a closed tab (none next to the open one).
            let separated = i > 0 && !isOpen && i - 1 != selected
            return tab(title, index: i, open: isOpen, separated: separated)
        }
        for (i, tab) in tabs.enumerated() {
            (i == selected ? scroll : closedTabs).addSubview(tab)
        }
        openIndex = selected
        setNeedsLayout()
        layoutIfNeeded()
        if let selected, tabs.indices.contains(selected) {
            let r = CGRect(x: CGFloat(selected) * tabWidth, y: 0, width: tabWidth + 2 * ChromeStyle.tabFlare, height: 1)
            scroll.scrollRectToVisible(r, animated: false)
            pinOpenTab()
        }
    }

    private func tab(_ title: String, index: Int, open: Bool, separated: Bool) -> UIView {
        let view = TabShapeView()
        view.fill = open ? ChromeStyle.toolBar : nil
        view.accessibilityIdentifier = "tab-\(index)"

        let select = UIButton(type: .custom)
        select.accessibilityLabel = title
        select.accessibilityIdentifier = "tab-\(index)"
        select.addAction(UIAction { [weak self] _ in self?.onSelect?(index) }, for: .touchUpInside)
        let label = UILabel()
        label.text = title
        label.font = ChromeStyle.tabFont
        label.textColor = open ? .white : ChromeStyle.tabTitle
        label.lineBreakMode = .byTruncatingTail
        let close = UIButton(type: .system)
        close.setImage(ChromeStyle.tabCloseImage, for: .normal)
        close.tintColor = open ? ChromeStyle.openTabClose : ChromeStyle.tabClose
        close.accessibilityLabel = "タブを閉じる"
        close.addAction(UIAction { [weak self] _ in self?.onClose?(index) }, for: .touchUpInside)
        let line = UIView()
        line.backgroundColor = ChromeStyle.tabSeparator
        line.isHidden = !separated
        for v in [select, label, close, line] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            select.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            select.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            select.topAnchor.constraint(equalTo: view.topAnchor),
            select.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: ChromeStyle.tabTitleInset),
            label.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            close.centerXAnchor.constraint(equalTo: view.trailingAnchor, constant: -ChromeStyle.tabCloseCentre),
            close.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 32),
            close.heightAnchor.constraint(equalToConstant: 32),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -0.5),
            line.widthAnchor.constraint(equalToConstant: 0.5),
            line.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: ChromeStyle.tabSeparatorHeight),
        ])
        return view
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
    case addPage, export, more

    enum Group { case left, middle, right }

    var group: Group {
        switch self {
        case .pageList, .search, .readOnly: return .left
        case .addPage, .export, .more: return .right
        default: return .middle
        }
    }
    /// The drawn icon's name (Assets: ChromeIcons).
    var icon: String {
        switch self {
        case .pageList: return "pagelist"
        case .readOnly: return "readonly"
        case .textBox: return "textbox"
        case .addPage: return "addpage"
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
        case .addPage: return "ページを追加"
        case .export: return "書き出し"
        case .more: return "その他"
        }
    }
    /// One of these is always selected (the middle group, except the ruler).
    var isWritingTool: Bool { group == .middle && self != .ruler }
}

/// The tool bar, as Goodnotes: three groups. Left (page list, search, read only) and right (add
/// page, export, more) at the edges; the writing tools in the middle, centred, with a line after
/// the lasso.
///
/// Selection: one writing tool (lasso ... sticker) is always selected; separately, one of the
/// left / right tools can be (each opens its menu; selecting it keeps the writing tool). The
/// ruler is shown or not, on its own. Read only hides the middle group (no writing) and turns off
/// add page; it is undone by tapping it again.
///
/// Narrow: add page goes first; then the middle group is cut from its right and scrolls sideways.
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
    static let right: [ChromeTool] = [.addPage, .export, .more]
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

    /// Where everything goes for a bar `width` wide (safe area `insets`): add page shown or not,
    /// the middle group's frame and its content width.
    static func layout(width: CGFloat, left inset: CGFloat, right insetR: CGFloat)
        -> (showsAddPage: Bool, middleFrame: (x: CGFloat, width: CGFloat), contentWidth: CGFloat) {
        let m = middleLayout()
        let leftEnd = inset + ChromeStyle.sideEdge + CGFloat(left.count - 1) * ChromeStyle.sidePitch + ChromeStyle.sideEdge
        func rightStart(_ count: Int) -> CGFloat {
            width - insetR - (ChromeStyle.sideEdge + CGFloat(count - 1) * ChromeStyle.sidePitch + ChromeStyle.sideEdge)
        }
        let centred = (width - m.width) / 2
        for (count, shows) in [(right.count, true), (right.count - 1, false)] {
            let end = rightStart(count)
            if end - leftEnd >= m.width {
                let x = min(max(centred, leftEnd), end - m.width)
                return (shows, (x, m.width), m.width)
            }
        }
        let end = rightStart(right.count - 1)
        return (false, (leftEnd, max(end - leftEnd, 0)), m.width)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, cy = bounds.height / 2
        let insetL = safeAreaInsets.left, insetR = safeAreaInsets.right
        let plan = Self.layout(width: w, left: insetL, right: insetR)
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
        }
        buttons[.addPage]?.isHidden = !plan.showsAddPage
        backgrounds[.addPage]?.isHidden = !plan.showsAddPage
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

/// Under the tool bar, edge to edge: undo and redo at the left, always; then the selected
/// tool's options, scrolling sideways when they do not fit. The options are a list of views
/// (`setItems`), built per tool (`SubBarItems`), so they are easy to change.
final class SubBarView: UIView {
    private let history = UIStackView()
    private let scroll = UIScrollView()
    /// The options shown (a new row each time the tool changes; the old one leaves).
    private var row = UIStackView()
    private var rowTrailing: NSLayoutConstraint?

    init(undo: UIButton, redo: UIButton) {
        super.init(frame: .zero)
        backgroundColor = ChromeStyle.subBar
        let line = UIView()
        line.backgroundColor = ChromeStyle.subBarLine
        // Undo and redo in their rounded box, as Goodnotes.
        let box = UIView()
        box.backgroundColor = ChromeStyle.historyBox
        box.layer.cornerRadius = 10
        box.layer.cornerCurve = .continuous
        let symbol = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        undo.setImage(UIImage(systemName: "arrow.uturn.backward", withConfiguration: symbol), for: .normal)
        redo.setImage(UIImage(systemName: "arrow.uturn.forward", withConfiguration: symbol), for: .normal)
        for b in [undo, redo] { b.tintColor = ChromeStyle.historyMark }
        history.axis = .horizontal
        history.distribution = .fillEqually
        history.addArrangedSubview(undo)
        history.addArrangedSubview(redo)
        scroll.showsHorizontalScrollIndicator = false
        scroll.scrollsToTop = false
        for v in [line, box, history, scroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            box.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            box.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -0.5),
            box.widthAnchor.constraint(equalToConstant: 88),
            box.heightAnchor.constraint(equalToConstant: ChromeStyle.controlHeight),
            history.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            history.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            history.topAnchor.constraint(equalTo: box.topAnchor),
            history.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: box.trailingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
        ])
        makeRow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The selected tool's options, left to right; with `animated`, the tool-switch animation.
    func setItems(_ items: [UIView], animated: Bool = false) {
        guard animated, window != nil else {
            row.arrangedSubviews.forEach { $0.removeFromSuperview() }
            items.forEach(row.addArrangedSubview)
            scroll.contentOffset = .zero
            return
        }
        // The old row goes up and fades out; the new one comes down from above and fades in
        // (cut at the band's top: the scroll view clips). Undo and redo stay where they are.
        let old = row
        let shownOld = (old.layer.presentation() ?? old.layer)
        let oldAlpha = CGFloat(shownOld.opacity), oldTransform = shownOld.affineTransform()
        old.layer.removeAllAnimations()
        old.alpha = oldAlpha
        old.transform = oldTransform
        old.isUserInteractionEnabled = false
        rowTrailing?.isActive = false  // the new row sets the scrolling width
        let new = makeRow()
        items.forEach(new.addArrangedSubview)
        scroll.layoutIfNeeded()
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
            if self?.row !== old { old.removeFromSuperview() }
        })
    }

    /// A row of options in the scroll view, setting its scrolling width.
    @discardableResult
    private func makeRow() -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        let trailing = row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -12)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            trailing,
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        self.row = row
        rowTrailing = trailing
        return row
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

    /// A rounded button `width` x 36 with a symbol (and a title) and a small chevron.
    static func pill(symbol: String, title: String?, background: UIColor, width: CGFloat, label: String) -> UIView {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular))
        config.title = title
        config.imagePadding = 4
        config.baseForegroundColor = .black
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
        let button = UIButton(configuration: config)
        button.backgroundColor = background
        button.layer.cornerRadius = 10
        button.layer.cornerCurve = .continuous
        button.accessibilityLabel = label
        let chevron = UIImageView(image: UIImage(systemName: "chevron.down",
                                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)))
        chevron.tintColor = UIColor(white: 0.35, alpha: 1)
        let stack = UIStackView(arrangedSubviews: [button])
        button.translatesAutoresizingMaskIntoConstraints = false
        chevron.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(chevron)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: ChromeStyle.controlHeight),
            chevron.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -6),
            chevron.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
        return slot(stack, width: width + 12)
    }

    /// The round options button (24, grey) with a chevron.
    static func optionsCircle() -> UIView {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
                        for: .normal)
        button.tintColor = UIColor(white: 0.35, alpha: 1)
        button.backgroundColor = ChromeStyle.optionsButton
        button.layer.cornerRadius = 12
        button.accessibilityLabel = "ペンの設定"
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 24), button.heightAnchor.constraint(equalToConstant: 24)])
        return slot(button, width: 36)
    }

    static func divider() -> UIView {
        let line = UIView()
        line.backgroundColor = ChromeStyle.subBarLine
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 1), line.heightAnchor.constraint(equalToConstant: 24)])
        return slot(line, width: 17)
    }

    /// Pen: kind (look only), options, the three widths, the colours, add colour (look only).
    static func pen(widths: [CGFloat], selectedWidth: Int, colors: [UIColor], selectedColor: Int,
                    onWidth: @escaping (Int) -> Void, onColor: @escaping (Int) -> Void) -> [UIView] {
        var items: [UIView] = [pill(symbol: "pencil.tip", title: nil, background: ChromeStyle.penKind, width: 49, label: "ペンの種類"),
                               optionsCircle(), divider()]
        for (i, thickness) in [1, 2, 3].enumerated() where i < widths.count {
            items.append(widthButton(thickness: CGFloat(thickness), selected: i == selectedWidth, index: i, action: onWidth))
        }
        for (i, color) in colors.enumerated() {
            items.append(colorButton(color, selected: i == selectedColor, index: i, action: onColor))
        }
        items.append(addColorButton())
        return items
    }

    static func widthButton(thickness: CGFloat, selected: Bool, index: Int, action: @escaping (Int) -> Void) -> UIView {
        let button = UIButton(type: .custom)
        button.backgroundColor = selected ? ChromeStyle.selectedBox : .clear
        button.layer.cornerRadius = 8
        button.layer.cornerCurve = .continuous
        button.accessibilityLabel = ["細い", "普通", "太い"][min(index, 2)]
        button.accessibilityIdentifier = "penWidth-\(index)"
        button.isSelected = selected
        let mark = UIView()
        mark.backgroundColor = ChromeStyle.widthMark
        mark.layer.cornerRadius = thickness / 2
        mark.isUserInteractionEnabled = false
        mark.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(mark)
        button.addAction(UIAction { _ in action(index) }, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: ChromeStyle.widthBox),
            button.heightAnchor.constraint(equalToConstant: ChromeStyle.widthBox),
            mark.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: ChromeStyle.widthMarkLength),
            mark.heightAnchor.constraint(equalToConstant: thickness),
        ])
        return slot(button)
    }

    static func colorButton(_ color: UIColor, selected: Bool, index: Int, action: @escaping (Int) -> Void) -> UIView {
        let button = UIButton(type: .custom)
        let size = selected ? ChromeStyle.ring : ChromeStyle.dot
        button.backgroundColor = selected ? ChromeStyle.colorRing : color
        button.layer.cornerRadius = size / 2
        button.accessibilityIdentifier = "penColor-\(index)"
        button.isSelected = selected
        button.addAction(UIAction { _ in action(index) }, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        var constraints = [button.widthAnchor.constraint(equalToConstant: size), button.heightAnchor.constraint(equalToConstant: size)]
        if selected {
            // The selected colour: a smaller dot in a grey ring, with a white chevron.
            let dot = UIView()
            dot.backgroundColor = color
            dot.layer.cornerRadius = ChromeStyle.selectedDot / 2
            dot.isUserInteractionEnabled = false
            let chevron = UIImageView(image: UIImage(systemName: "chevron.down",
                                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold)))
            chevron.tintColor = .white
            for v in [dot, chevron] {
                v.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(v)
            }
            constraints += [
                dot.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: ChromeStyle.selectedDot),
                dot.heightAnchor.constraint(equalToConstant: ChromeStyle.selectedDot),
                chevron.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                chevron.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: 0.5),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        return slot(button)
    }

    /// Add a colour (look only): a dashed circle with a plus.
    static func addColorButton() -> UIView {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
                        for: .normal)
        button.tintColor = UIColor(white: 96 / 255, alpha: 1)
        button.accessibilityLabel = "色を追加"
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 26, height: 26)).cgPath
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor(white: 96 / 255, alpha: 1).cgColor
        ring.lineWidth = 1.5
        ring.lineDashPattern = [3, 2.5]
        button.layer.addSublayer(ring)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 28), button.heightAnchor.constraint(equalToConstant: 28)])
        return slot(button)
    }

    /// Eraser: kind "普通 ▾" (look only), the two-row mark (look only), the three sizes.
    static func eraser(sizes: Int, selected: Int, onSize: @escaping (Int) -> Void) -> [UIView] {
        var items: [UIView] = [pill(symbol: "eraser", title: "普通", background: .white, width: 84, label: "消しゴムの種類")]
        let two = UIImageView(image: UIImage(systemName: "switch.2", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)))
        two.tintColor = .black
        items.append(slot(two))
        items.append(divider())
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
        config.baseForegroundColor = action == nil ? .secondaryLabel : .systemBlue
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action?() })
        button.isUserInteractionEnabled = action != nil
        return [button]
    }
}
