import UIKit

/// A bubble of rows with a ✓ before the chosen one (Goodnotes' place filter and 「読み込む場所」,
/// measured: rows 38 apart, the ✓ 18 in, the text 34 in, 225 wide). Groups are parted by a
/// line. A row may have an arrow after it (the sort's direction). `keepsOpen`: choosing a row
/// changes the rows in place (the filter); else the bubble closes.
final class CheckMenu: UIViewController {
    struct Row {
        var title: String
        var checked: Bool
        /// "home-sort-up" / "home-sort-down" after the title, or nil.
        var arrow: String? = nil
        var id: String
    }

    static let width: CGFloat = 225
    static let rowHeight: CGFloat = 38
    static let checkCentre: CGFloat = 22.5
    static let textLeft: CGFloat = 34
    static let padding: CGFloat = 8

    private var groups: [[Row]]
    private let keepsOpen: Bool
    /// The row chosen; returns the rows to show next (when it stays open).
    private let choose: (String) -> [[Row]]
    private var buttons: [UIButton] = []
    private var lines: [UIView] = []

    init(groups: [[Row]], keepsOpen: Bool, choose: @escaping (String) -> [[Row]]) {
        self.groups = groups
        self.keepsOpen = keepsOpen
        self.choose = choose
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: Self.width, height: Self.height(groups))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static func height(_ groups: [[Row]]) -> CGFloat {
        CGFloat(groups.reduce(0) { $0 + $1.count }) * rowHeight + CGFloat(max(groups.count - 1, 0)) * (padding * 2 + 1) + padding * 2
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "checkMenu"
        build()
    }

    private func build() {
        (buttons + lines).forEach { $0.removeFromSuperview() }
        buttons = []
        lines = []
        var y = Self.padding
        for (g, group) in groups.enumerated() {
            if g > 0 {
                let line = UIView()
                line.backgroundColor = UIColor.separator.withAlphaComponent(0.3)
                line.frame = CGRect(x: Self.textLeft, y: y + Self.padding, width: Self.width - Self.textLeft - 12, height: 1)
                view.addSubview(line)
                lines.append(line)
                y += Self.padding * 2 + 1
            }
            for row in group {
                let button = UIButton(type: .custom)
                button.frame = CGRect(x: 0, y: y, width: Self.width, height: Self.rowHeight)
                button.accessibilityIdentifier = "checkMenu.\(row.id)"
                button.accessibilityLabel = row.title
                if row.checked { button.accessibilityTraits.insert(.selected) }
                let label = UILabel(frame: CGRect(x: Self.textLeft, y: 0, width: Self.width - Self.textLeft - 34, height: Self.rowHeight))
                label.text = row.title
                label.font = .systemFont(ofSize: 15)
                label.textColor = .label
                button.addSubview(label)
                if row.checked, let check = HomeIcon.image("home-menu-check") {
                    let icon = UIImageView(image: check)
                    icon.tintColor = .label
                    icon.contentMode = .center
                    icon.frame = CGRect(x: Self.checkCentre - 10, y: 0, width: 20, height: Self.rowHeight)
                    button.addSubview(icon)
                }
                if let arrow = row.arrow, let image = HomeIcon.image(arrow) {
                    let icon = UIImageView(image: image)
                    icon.tintColor = .label
                    icon.contentMode = .center
                    icon.frame = CGRect(x: Self.width - 34, y: 0, width: 20, height: Self.rowHeight)
                    button.addSubview(icon)
                }
                let id = row.id
                button.addAction(UIAction { [weak self] _ in self?.tapped(id) }, for: .touchUpInside)
                view.addSubview(button)
                buttons.append(button)
                y += Self.rowHeight
            }
        }
    }

    private func tapped(_ id: String) {
        let next = choose(id)
        guard keepsOpen else { return dismiss(animated: true) }
        groups = next
        build()
    }
}
