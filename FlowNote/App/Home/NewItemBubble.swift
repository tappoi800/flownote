import UIKit

/// What ＋新規 can make or bring in, in the order of its blocks (left to right, then the next row).
enum NewItemKind: Int, CaseIterable {
    case note, folder, importFiles, image

    var title: String {
        switch self {
        case .note: return "ノート"
        case .folder: return "フォルダ"
        case .importFiles: return "読み込む"
        case .image: return "イメージ"
        }
    }

    /// The theme's icon id (`ThemeIcons`).
    var icon: String {
        switch self {
        case .note: return "new-note"
        case .folder: return "new-folder"
        case .importFiles: return "new-import"
        case .image: return "new-image"
        }
    }

    /// The box a theme's icon is drawn in (pt): the size each is shown at in Goodnotes' bubble
    /// (the folder and import icons are the theme's sidebar and add-page ones, a little smaller).
    var iconBox: CGFloat {
        switch self {
        case .note: return 23.0
        case .folder: return 26.8
        case .importFiles: return 23.3
        case .image: return 24.0
        }
    }
}

/// ＋新規's bubble (Goodnotes' layout, measured on its screen): four white blocks, 109.5 × 100,
/// rounded 22, two by two with 16 between them and 16 around them, in the shared bubble out of
/// the button. Each block: its icon centred 28.25 from the top, its name (15 pt) 65.5. A tap
/// closes the bubble, then makes or brings in that kind of thing.
final class NewItemBubble: UIViewController {
    static let block = CGSize(width: 109.5, height: 100)
    static let gap: CGFloat = 16
    static let padding: CGFloat = 16
    static let radius: CGFloat = 22
    static let iconCentre: CGFloat = 28.25
    static let nameCentre: CGFloat = 65.5

    static var size: CGSize {
        CGSize(width: 2 * block.width + gap + 2 * padding, height: 2 * block.height + gap + 2 * padding)
    }

    private let onChoose: (NewItemKind) -> Void
    private var blocks: [UIControl] = []

    init(onChoose: @escaping (NewItemKind) -> Void) {
        self.onChoose = onChoose
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = Self.size
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows the bubble under `button` (＋新規), its arrow pointing up at it.
    static func show(from button: UIView, by presenter: UIViewController, onChoose: @escaping (NewItemKind) -> Void) {
        Bubble.present(NewItemBubble(onChoose: onChoose), from: button, by: presenter, arrows: [.up],
                       background: PageMenuBubble.self)
    }

    /// The icon in a block: the theme's, drawn in the block's box for it; else the SF Symbol.
    static func icon(_ kind: NewItemKind) -> UIImage? {
        let box = CGSize(width: kind.iconBox, height: kind.iconBox)
        return Theme.shared.themed(kind.icon, size: box) ?? Theme.shared.icon(kind.icon)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "newItemBubble"
        for kind in NewItemKind.allCases {
            let block = UIControl()
            block.backgroundColor = .white
            block.layer.cornerRadius = Self.radius
            block.layer.cornerCurve = .continuous
            block.accessibilityLabel = kind.title
            block.accessibilityTraits = .button
            block.isAccessibilityElement = true
            block.accessibilityIdentifier = "newItem.\(kind)"
            let icon = UIImageView(image: Self.icon(kind))
            icon.tintColor = .black
            icon.contentMode = .center
            icon.isUserInteractionEnabled = false
            icon.tag = 1
            block.addSubview(icon)
            let name = UILabel()
            name.text = kind.title
            name.font = .systemFont(ofSize: 15)
            name.textColor = .black
            name.textAlignment = .center
            name.isUserInteractionEnabled = false
            name.tag = 2
            block.addSubview(name)
            block.addAction(UIAction { [weak self] _ in self?.choose(kind) }, for: .touchUpInside)
            block.addAction(UIAction { [weak block] _ in block?.alpha = 0.6 }, for: [.touchDown, .touchDragEnter])
            block.addAction(UIAction { [weak block] _ in block?.alpha = 1 },
                            for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
            view.addSubview(block)
            blocks.append(block)
        }
    }

    private func choose(_ kind: NewItemKind) {
        let run = onChoose
        dismiss(animated: true) { run(kind) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = Self.block
        // The bubble's own content area (its arrow is outside it): centred in it.
        let left = (view.bounds.width - (2 * size.width + Self.gap)) / 2
        let top = (view.bounds.height - (2 * size.height + Self.gap)) / 2
        for (i, block) in blocks.enumerated() {
            let column = CGFloat(i % 2), row = CGFloat(i / 2)
            block.frame = CGRect(x: left + column * (size.width + Self.gap), y: top + row * (size.height + Self.gap),
                                 width: size.width, height: size.height)
            block.viewWithTag(1)?.frame = CGRect(x: 0, y: Self.iconCentre - 16, width: size.width, height: 32)
            block.viewWithTag(2)?.frame = CGRect(x: 4, y: Self.nameCentre - 10, width: size.width - 8, height: 20)
        }
    }
}
