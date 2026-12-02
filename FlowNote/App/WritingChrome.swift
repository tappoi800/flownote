import UIKit

/// The writing screen's chrome, as in Goodnotes (iPad): a dark blue band under the status bar
/// with the tabs, the tool bar under it (the open tab is its colour, so they join), and the
/// sub bar under that (undo and redo, then the selected tool's options), edge to edge. The
/// pages start under the sub bar.
///
/// Every size and colour below was measured on Goodnotes screenshots (iPad, 2 pixels a point):
/// see the comments for the pixel values.
enum ChromeStyle {
    // Colours.
    /// Status bar and tab strip: (49, 76, 123).
    static let band = UIColor(red: 49 / 255, green: 76 / 255, blue: 123 / 255, alpha: 1)
    /// Tool bar and the open tab: (63, 97, 158).
    static let toolBar = UIColor(red: 63 / 255, green: 97 / 255, blue: 158 / 255, alpha: 1)
    /// Line between closed tabs: (35, 59, 105).
    static let tabSeparator = UIColor(red: 35 / 255, green: 59 / 255, blue: 105 / 255, alpha: 1)
    /// A closed tab's title (173, 190, 220); the open tab's is white.
    static let tabTitle = UIColor(red: 173 / 255, green: 190 / 255, blue: 220 / 255, alpha: 1)
    /// The tabs' close mark (167, 191, 227) and the home mark (168, 188, 221).
    static let tabClose = UIColor(red: 167 / 255, green: 191 / 255, blue: 227 / 255, alpha: 1)
    static let home = UIColor(red: 168 / 255, green: 188 / 255, blue: 221 / 255, alpha: 1)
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

    // Sizes (points).
    /// Tab strip under the status bar: 46 (the strip and the status bar together are 140 px);
    /// a tab is 36 high (72 px) and 196 wide (392 px apart), its top corners 8 (16 px).
    static let tabStripHeight: CGFloat = 46
    static let tabHeight: CGFloat = 36
    static let tabWidth: CGFloat = 196
    static let tabCorner: CGFloat = 8
    /// The title 15 (27 px high glyphs), 14 in from the tab's left; the close mark 6.5 (13 px),
    /// its centre 19 from the tab's right.
    static let tabFont = UIFont.systemFont(ofSize: 15, weight: .regular)
    static let tabTitleInset: CGFloat = 14
    static let tabCloseCentre: CGFloat = 19
    /// Tool bar: 43.5 high (87 px); its marks about 20 (38-44 px); the selected tool on a white
    /// square 36 (72 px) with corners 7 (14 px).
    static let toolBarHeight: CGFloat = 43.5
    static let toolSymbol: CGFloat = 19
    static let selectedTool: CGFloat = 36
    static let selectedToolCorner: CGFloat = 7
    /// Sub bar: 43 high (86 px) and a 1 point line under it.
    static let subBarHeight: CGFloat = 43
    /// Its controls: 36 high (72 px); colour dots 18 (36 px), 44 apart (88 px); the selected
    /// colour 20 inside a 30 ring (40 / 60 px); width marks 16 long (32 px), 1, 2, 3 thick, 44
    /// apart, the selected one on a 37 box (74 px).
    static let controlHeight: CGFloat = 36
    static let pitch: CGFloat = 44
    static let dot: CGFloat = 18
    static let selectedDot: CGFloat = 20
    static let ring: CGFloat = 30
    static let widthMarkLength: CGFloat = 16
    static let widthBox: CGFloat = 37

    /// Total height of the tool bar and the sub bar (the pages start under them).
    static var barsHeight: CGFloat { toolBarHeight + subBarHeight + 1 }
}

// MARK: - Tab strip

/// The home mark and the open notes' tabs (scrolling sideways when they do not fit). The open
/// tab has the tool bar's colour, so it joins the tool bar under it.
final class TabStripView: UIView {
    var onHome: (() -> Void)?
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?

    private let homeButton = UIButton(type: .system)
    private let scroll = UIScrollView()
    private let row = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = ChromeStyle.band
        homeButton.setImage(UIImage(systemName: "house", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
                            for: .normal)
        homeButton.tintColor = ChromeStyle.home
        homeButton.accessibilityLabel = "ライブラリ"
        homeButton.accessibilityIdentifier = "tab-library"
        homeButton.addAction(UIAction { [weak self] _ in self?.onHome?() }, for: .touchUpInside)
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        row.axis = .horizontal
        row.alignment = .bottom
        row.spacing = 0
        [homeButton, scroll].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        NSLayoutConstraint.activate([
            homeButton.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            homeButton.widthAnchor.constraint(equalToConstant: 44),
            homeButton.heightAnchor.constraint(equalToConstant: ChromeStyle.tabHeight),
            homeButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: homeButton.trailingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: ChromeStyle.tabHeight),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The tabs (titles), the open one (nil: the library is shown).
    func setTabs(_ titles: [String], selected: Int?) {
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, title) in titles.enumerated() {
            let isOpen = i == selected
            // A thin line between two closed tabs (none next to the open one).
            let separated = i > 0 && !isOpen && i - 1 != selected
            row.addArrangedSubview(tab(title, index: i, open: isOpen, separated: separated))
        }
        if let selected, row.arrangedSubviews.indices.contains(selected) {
            layoutIfNeeded()
            scroll.scrollRectToVisible(row.arrangedSubviews[selected].frame, animated: false)
        }
    }

    private func tab(_ title: String, index: Int, open: Bool, separated: Bool) -> UIView {
        let view = UIView()
        view.backgroundColor = open ? ChromeStyle.toolBar : .clear
        view.layer.cornerRadius = open ? ChromeStyle.tabCorner : 0
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: ChromeStyle.tabWidth).isActive = true
        view.heightAnchor.constraint(equalToConstant: ChromeStyle.tabHeight).isActive = true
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
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)),
                       for: .normal)
        close.tintColor = open ? .white.withAlphaComponent(0.8) : ChromeStyle.tabClose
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
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.widthAnchor.constraint(equalToConstant: 0.5),
            line.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            line.heightAnchor.constraint(equalToConstant: 20),
        ])
        return view
    }
}

// MARK: - Tool bar

/// The tools of the tool bar, in one list (add one here to add a button).
enum ChromeTool: String, CaseIterable {
    case search, lasso, pen, eraser, addPage
}

struct ToolBarItem {
    enum Place {
        /// Centre this far from the bar's left (or right) edge, as in Goodnotes.
        case left(CGFloat), right(CGFloat)
    }
    let tool: ChromeTool
    let symbol: String
    let label: String
    let place: Place
    /// Selecting it keeps it selected (a writing tool); otherwise it acts once.
    let keepsSelection: Bool

    /// Measured on the Goodnotes screenshot (825 point window): search 66, lasso 199, pen 253,
    /// eraser 303 from the left; add page 110 from the right.
    static let all: [ToolBarItem] = [
        ToolBarItem(tool: .search, symbol: "magnifyingglass", label: "検索", place: .left(66), keepsSelection: false),
        ToolBarItem(tool: .lasso, symbol: "lasso", label: "投げ縄", place: .left(199), keepsSelection: true),
        ToolBarItem(tool: .pen, symbol: "pencil.tip", label: "ペン", place: .left(253), keepsSelection: true),
        ToolBarItem(tool: .eraser, symbol: "eraser", label: "消しゴム", place: .left(303), keepsSelection: true),
        ToolBarItem(tool: .addPage, symbol: "doc.badge.plus", label: "ページを追加", place: .right(110), keepsSelection: false),
    ]
}

final class ToolBarView: UIView {
    var onTap: ((ChromeTool, UIButton) -> Void)?
    private(set) var buttons: [ChromeTool: UIButton] = [:]
    private var backgrounds: [ChromeTool: UIView] = [:]

    init(items: [ToolBarItem] = ToolBarItem.all) {
        super.init(frame: .zero)
        backgroundColor = ChromeStyle.toolBar
        let symbol = UIImage.SymbolConfiguration(pointSize: ChromeStyle.toolSymbol, weight: .regular)
        for item in items {
            let back = UIView()
            back.backgroundColor = .white
            back.layer.cornerRadius = ChromeStyle.selectedToolCorner
            back.layer.cornerCurve = .continuous
            back.isHidden = true
            back.isUserInteractionEnabled = false
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: item.symbol, withConfiguration: symbol), for: .normal)
            // White; the selected one in the tool bar's blue (white on white would not show;
            // colouring it by the pen's colour comes later).
            button.tintColor = .white
            button.accessibilityLabel = item.label
            button.accessibilityIdentifier = "tool-\(item.tool.rawValue)"
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let button else { return }
                self?.onTap?(item.tool, button)
            }, for: .touchUpInside)
            for v in [back, button] {
                v.translatesAutoresizingMaskIntoConstraints = false
                addSubview(v)
            }
            let x: NSLayoutConstraint
            switch item.place {
            case .left(let c): x = button.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: c)
            case .right(let c): x = button.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -c)
            }
            NSLayoutConstraint.activate([
                x,
                button.centerYAnchor.constraint(equalTo: centerYAnchor),
                button.widthAnchor.constraint(equalToConstant: ChromeStyle.selectedTool),
                button.heightAnchor.constraint(equalToConstant: ChromeStyle.selectedTool),
                back.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                back.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                back.widthAnchor.constraint(equalToConstant: ChromeStyle.selectedTool),
                back.heightAnchor.constraint(equalToConstant: ChromeStyle.selectedTool),
            ])
            buttons[item.tool] = button
            backgrounds[item.tool] = back
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The selected tool: on a white rounded square, its mark in the tool bar's blue.
    var selected: ChromeTool? {
        didSet {
            for (tool, back) in backgrounds { back.isHidden = tool != selected }
            for (tool, button) in buttons { button.tintColor = tool == selected ? ChromeStyle.toolBar : .white }
        }
    }
}

// MARK: - Sub bar

/// Under the tool bar, edge to edge: undo and redo at the left, always; then the selected
/// tool's options, scrolling sideways when they do not fit. The options are a list of views
/// (`setItems`), built per tool (`SubBarItems`), so they are easy to change.
final class SubBarView: UIView {
    private let history = UIStackView()
    private let scroll = UIScrollView()
    private let row = UIStackView()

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
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        for v in [line, box, history, scroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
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
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The selected tool's options, left to right.
    func setItems(_ items: [UIView]) {
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        items.forEach(row.addArrangedSubview)
        scroll.contentOffset = .zero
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
