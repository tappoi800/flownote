import UIKit

/// The home screen's icons: the theme's, else SF Symbols (see `ThemeIcons`).
enum HomeIcon {
    static func image(_ id: String) -> UIImage? {
        Theme.shared.icon(id)
    }

    /// A coloured icon the theme may have ("…-selected", the grid's stars, the circles); nil
    /// without a theme (the caller draws its plain look).
    static func original(_ id: String) -> UIImage? {
        Theme.shared.themed(id)
    }
}

// MARK: - Sidebar

/// The sidebar (window wide enough): 書類 and よく使う項目, the chosen one on a capsule.
final class HomeSidebar: UIView {
    static let width: CGFloat = 249
    /// The first row's top below the safe area (Goodnotes: level with the large title).
    static let top: CGFloat = 62
    static let rowHeight: CGFloat = 46

    var onSelect: ((HomePage) -> Void)?
    var selected: HomePage = .documents { didSet { update() } }
    private var rows: [(page: HomePage, pill: UIView, icon: UIImageView, label: UILabel, button: UIButton)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        for page in HomePage.allCases {
            let pill = UIView()
            pill.layer.cornerRadius = Self.rowHeight / 2
            pill.layer.cornerCurve = .continuous
            let icon = UIImageView()
            icon.contentMode = .center
            let label = UILabel()
            label.text = page.title
            label.font = .systemFont(ofSize: 17)
            let button = UIButton(type: .custom)
            button.accessibilityLabel = page.title
            button.accessibilityIdentifier = "home.sidebar.\(page.rawValue)"
            button.addAction(UIAction { [weak self] _ in self?.onSelect?(page) }, for: .touchUpInside)
            [pill, icon, label, button].forEach(addSubview)
            rows.append((page, pill, icon, label, button))
        }
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update() {
        backgroundColor = HomeColors.sidebar
        for row in rows {
            let chosen = row.page == selected
            row.pill.backgroundColor = chosen ? HomeColors.sidebarSelected : .clear
            row.icon.image = chosen ? (HomeIcon.original("\(row.page.icon)-selected") ?? HomeIcon.image(row.page.icon))
                : HomeIcon.image(row.page.icon)
            row.icon.tintColor = chosen ? HomeColors.sidebarSelectedIcon : HomeColors.label
            row.label.textColor = HomeColors.label
            row.button.accessibilityTraits = chosen ? [.button, .selected] : .button
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, row) in rows.enumerated() {
            let y = safeAreaInsets.top + Self.top + CGFloat(index) * Self.rowHeight
            row.pill.frame = CGRect(x: 20, y: y, width: bounds.width - 36, height: Self.rowHeight)
            row.button.frame = row.pill.frame
            row.icon.frame = CGRect(x: 43.6 - 15, y: y + Self.rowHeight / 2 - 15, width: 30, height: 30)
            row.label.frame = CGRect(x: 67, y: y, width: bounds.width - 67 - 24, height: Self.rowHeight)
        }
    }
}

// MARK: - Bottom bar

/// The bottom bar (narrow window): a floating glass capsule with 書類 and よく使う.
final class HomeBottomBar: UIView {
    static let height: CGFloat = 62.5
    static let gap: CGFloat = 15
    static let pitch: CGFloat = 98.4
    static let sideToFirst: CGFloat = 62

    var onSelect: ((HomePage) -> Void)?
    var selected: HomePage = .documents { didSet { update() } }
    private let background: UIVisualEffectView
    private let pill = UIView()
    private var items: [(page: HomePage, icon: UIImageView, label: UILabel, button: UIButton)] = []

    static var width: CGFloat { 2 * sideToFirst + CGFloat(HomePage.allCases.count - 1) * pitch }

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) {
            background = UIVisualEffectView(effect: UIGlassEffect())
        } else {
            background = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        }
        super.init(frame: frame)
        background.clipsToBounds = true
        background.layer.cornerRadius = Self.height / 2
        background.layer.cornerCurve = .continuous
        addSubview(background)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)
        pill.layer.cornerRadius = 26
        pill.layer.cornerCurve = .continuous
        background.contentView.addSubview(pill)
        for page in HomePage.allCases {
            let icon = UIImageView()
            icon.contentMode = .center
            let label = UILabel()
            label.text = page.shortTitle
            label.font = .systemFont(ofSize: 10, weight: .semibold)
            label.textAlignment = .center
            let button = UIButton(type: .custom)
            button.accessibilityLabel = page.title
            button.accessibilityIdentifier = "home.tabbar.\(page.rawValue)"
            button.addAction(UIAction { [weak self] _ in self?.onSelect?(page) }, for: .touchUpInside)
            [icon, label, button].forEach(background.contentView.addSubview)
            items.append((page, icon, label, button))
        }
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update() {
        pill.backgroundColor = HomeColors.tabBarSelected
        for item in items {
            let chosen = item.page == selected
            item.icon.image = chosen ? (HomeIcon.original("\(item.page.icon)-selected") ?? HomeIcon.image(item.page.icon))
                : HomeIcon.image(item.page.icon)
            item.icon.tintColor = chosen ? HomeColors.tabBarSelectedIcon : HomeColors.label
            item.label.textColor = HomeColors.label
            item.button.accessibilityTraits = chosen ? [.button, .selected] : .button
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.height / 2).cgPath
        for (index, item) in items.enumerated() {
            let x = Self.sideToFirst + CGFloat(index) * Self.pitch
            item.icon.frame = CGRect(x: x - 15, y: 24.5 - 15, width: 30, height: 30)
            item.label.frame = CGRect(x: x - 49, y: 45.5 - 7, width: 98, height: 14)
            item.button.frame = CGRect(x: x - Self.pitch / 2, y: 0, width: Self.pitch, height: Self.height)
            if item.page == selected {
                pill.frame = CGRect(x: x - 57.25, y: (Self.height - 52) / 2, width: 114.5, height: 52)
            }
        }
    }
}

// MARK: - Selection circle

/// The circle on a note in selection mode: the theme's pictures, else a plain ring / blue disc
/// with a check.
final class HomeSelectionCircle: UIView {
    static let size: CGFloat = 32
    private let picture = UIImageView()
    private let disc = CAShapeLayer()
    private let check = UIImageView()

    var isChecked = false { didSet { update() } }

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        isUserInteractionEnabled = false
        layer.addSublayer(disc)
        picture.contentMode = .center
        addSubview(picture)
        check.contentMode = .center
        check.tintColor = .white
        check.image = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
        addSubview(check)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = bounds.insetBy(dx: -1, dy: -1)
        check.frame = bounds
        disc.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5)).cgPath
    }

    func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let themed = HomeIcon.original(isChecked ? "home-select-on" : "home-select-off")
        picture.image = themed
        picture.isHidden = themed == nil
        disc.isHidden = themed != nil
        check.isHidden = themed != nil || !isChecked
        disc.fillColor = (isChecked ? HomeColors.selectionCircle : HomeColors.selectionCircleEmpty).cgColor
        disc.strokeColor = isChecked ? nil : UIColor.white.withAlphaComponent(0.9).cgColor
        disc.lineWidth = isChecked ? 0 : 1.5
        CATransaction.commit()
    }
}

// MARK: - Selection bar

/// Selection mode's bar under the navigation bar: 書き出す, 複製, 移動, AIメモ (with a key), ゴミ箱 (icons
/// over labels).
final class HomeSelectionBar: UIView {
    static let height: CGFloat = 90

    enum Action: CaseIterable {
        case export, duplicate, move, memo, trash

        var title: String {
            switch self {
            case .export: return "書き出す"
            case .duplicate: return "複製"
            case .move: return "移動"
            case .memo: return "AIメモ"
            case .trash: return "ゴミ箱"
            }
        }

        var icon: String {
            switch self {
            case .export: return "home-export"
            case .duplicate: return "home-duplicate"
            case .move: return "home-move"
            case .memo: return "detail-ai-make"
            case .trash: return "home-trash"
            }
        }
    }

    var onAction: ((Action, UIView) -> Void)?
    /// Without a key for the AI, its button is not there.
    var showsMemo = false {
        didSet {
            if showsMemo != oldValue { setNeedsLayout() }
        }
    }
    /// The icons' and names' opacity (the bar itself is always solid).
    var buttonsAlpha: CGFloat = 1 {
        didSet {
            guard buttonsAlpha != oldValue else { return }
            for item in buttons {
                item.icon.alpha = buttonsAlpha
                item.label.alpha = buttonsAlpha
            }
        }
    }
    private var buttons: [(action: Action, icon: UIImageView, label: UILabel, button: UIButton)] = []
    private let line = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for action in Action.allCases {
            let icon = UIImageView()
            icon.contentMode = .center
            let label = UILabel()
            label.text = action.title
            label.font = .systemFont(ofSize: 12)
            label.textAlignment = .center
            let button = UIButton(type: .custom)
            button.accessibilityLabel = action.title
            button.accessibilityIdentifier = "home.selection.\(action.title)"
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let button else { return }
                self?.onAction?(action, button)
            }, for: .touchUpInside)
            [icon, label, button].forEach(addSubview)
            buttons.append((action, icon, label, button))
        }
        addSubview(line)
        setEnabled([])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Which buttons can be pressed (the others are dimmed).
    func setEnabled(_ enabled: Set<Action>) {
        backgroundColor = .systemBackground
        line.backgroundColor = HomeColors.separator
        for item in buttons {
            let on = enabled.contains(item.action)
            item.button.isEnabled = on
            item.icon.image = HomeIcon.image(item.action.icon)
            item.icon.tintColor = !on ? HomeColors.toolbarDisabled
                : item.action == .trash ? HomeColors.toolbarDestructive : HomeColors.toolbarEnabled
            item.label.textColor = !on ? HomeColors.toolbarDisabledLabel
                : item.action == .trash ? HomeColors.toolbarDestructive : HomeColors.toolbarEnabled
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let shown = buttons.filter { showsMemo || $0.action != .memo }
        for item in buttons {
            let isOut = !showsMemo && item.action == .memo
            for part in [item.icon, item.label, item.button] as [UIView] { part.isHidden = isOut }
        }
        // (Closer together where five do not fit.)
        let pitch = shown.count > 4 ? min(124.4, bounds.width / CGFloat(shown.count)) : 124.4
        let first = bounds.midX - pitch * CGFloat(shown.count - 1) / 2
        for (index, item) in shown.enumerated() {
            let x = first + CGFloat(index) * pitch
            item.icon.frame = CGRect(x: x - 15, y: 40 - 15, width: 30, height: 30)
            item.label.frame = CGRect(x: x - pitch / 2, y: 65 - 8, width: pitch, height: 16)
            item.button.frame = CGRect(x: x - pitch / 2, y: 8, width: pitch, height: bounds.height - 12)
        }
        let hair = 1 / max(1, traitCollection.displayScale)
        line.frame = CGRect(x: 0, y: bounds.height - hair, width: bounds.width, height: hair)
    }
}
