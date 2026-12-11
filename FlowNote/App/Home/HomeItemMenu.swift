import UIKit

/// The bubble a note's or folder's chevron opens on the home screen: its name at the top (typing
/// starts only when the field is tapped; the new name is kept when typing ends; an empty name is
/// not taken), then a card of rows (the page menu's card): 複製 (notes only), 移動, 書き出す,
/// ゴミ箱に入れる. Shown in the page menu's bubble, pointing at the chevron.
final class HomeItemMenu: UIViewController, UITextFieldDelegate {
    typealias Item = MenuCardView.Item

    static let width: CGFloat = 320
    static let fieldSide: CGFloat = 20
    static let fieldTop: CGFloat = 18.5
    static let fieldHeight: CGFloat = 40.5
    static let fieldGap: CGFloat = 19
    static let cardSide: CGFloat = 16
    static let bottom: CGFloat = 20.5
    static let rowHeight: CGFloat = 54
    static let iconX: CGFloat = 31.75
    /// From the chevron's centre to the arrow's tip.
    static let reach: CGFloat = 8

    private let items: [Item]
    private var name: String
    /// A new name (not empty, changed): `done` gets the name it was given (a number may follow).
    private let rename: (String, @escaping (String) -> Void) -> Void
    private let field = UITextField()
    private let fieldBack = UIView()
    private lazy var card = MenuCardView(items: items, rowHeight: Self.rowHeight, iconX: Self.iconX,
                                         destructiveColor: HomeColors.menuDestructive)

    init(name: String, items: [Item], rename: @escaping (String, @escaping (String) -> Void) -> Void) {
        self.items = items
        self.name = name
        self.rename = rename
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: Self.width, height: Self.height(items))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static func height(_ items: [Item]) -> CGFloat {
        fieldTop + fieldHeight + fieldGap + MenuCardView.height(items: items, rowHeight: rowHeight) + bottom
    }

    /// Shows the menu beside `chevron` (to its left, or right when there is no room); `below`:
    /// under it, its arrow pointing up (a tab's chevron).
    @discardableResult
    static func show(name: String, items: [Item], from chevron: UIView, in host: UIView, by presenter: UIViewController,
                     below: Bool = false, rename: @escaping (String, @escaping (String) -> Void) -> Void) -> HomeItemMenu {
        let menu = HomeItemMenu(name: name, items: items, rename: rename)
        let centre = chevron.convert(CGPoint(x: chevron.bounds.midX, y: chevron.bounds.midY), to: host)
        if below {
            let rect = CGRect(x: centre.x - 0.5, y: centre.y, width: 1, height: reach + 4)
            Bubble.present(menu, from: host, rect: rect, by: presenter, arrows: [.up], background: PageMenuBubble.self)
        } else {
            let rect = CGRect(x: centre.x - reach, y: centre.y - 0.5, width: 2 * reach, height: 1)
            Bubble.present(menu, from: host, rect: rect, by: presenter, arrows: [.right, .left], background: PageMenuBubble.self)
        }
        return menu
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "home.itemMenu"
        fieldBack.backgroundColor = HomeColors.nameField
        fieldBack.layer.cornerRadius = Self.fieldHeight / 2
        fieldBack.layer.cornerCurve = .continuous
        view.addSubview(fieldBack)
        field.text = name
        field.font = .systemFont(ofSize: 20, weight: .medium)
        field.textColor = HomeColors.label
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.accessibilityIdentifier = "home.itemMenu.name"
        fieldBack.addSubview(field)
        view.addSubview(card)
        card.onChoose = { [weak self] i in
            guard let self else { return }
            let run = self.items[i].run
            self.field.delegate = nil
            self.dismiss(animated: true) { run() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        fieldBack.frame = CGRect(x: Self.fieldSide, y: Self.fieldTop, width: w - 2 * Self.fieldSide, height: Self.fieldHeight)
        field.frame = fieldBack.bounds.inset(by: UIEdgeInsets(top: 0, left: 16.5, bottom: 0, right: 8))
        let top = Self.fieldTop + Self.fieldHeight + Self.fieldGap
        card.frame = CGRect(x: Self.cardSide, y: top, width: w - 2 * Self.cardSide,
                            height: MenuCardView.height(items: items, rowHeight: Self.rowHeight))
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        let typed = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            textField.text = name  // an empty name is not taken
            return
        }
        guard typed != name else { return }
        name = typed
        rename(typed) { [weak self] given in
            self?.name = given
            self?.field.text = given
        }
    }
}
