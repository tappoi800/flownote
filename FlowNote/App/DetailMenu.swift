import UIKit

/// The tool bar's "その他" (…) bubble, as Goodnotes draws its "詳細" (measured on its screen):
/// 325 wide, the title "詳細" (17 pt semibold) centred 30.5 from the top, then one white card
/// (16 in, 25 round, from 80 down, 16 above the bottom): the page's number with its picture
/// (a row 67 high), then "ページをコピー" and "ページをゴミ箱に移動" (rows 53 high, the icon
/// centred 31.5 in, the title from 60, 17 pt; red for the trash); between them the note's AI
/// memos ("AIメモを作る", "AIメモを見る"). Shown as a bubble (`Bubble`,
/// the page menu's look) growing out of the button.
final class DetailMenu: UIViewController {
    static let width: CGFloat = 325
    static let side: CGFloat = 16
    static let cardTop: CGFloat = 80
    static let titleCentre: CGFloat = 30.5
    static let pageRowHeight: CGFloat = 67
    static let rowHeight: CGFloat = 53
    static let iconCentre: CGFloat = 31.5
    static let titleX: CGFloat = 60
    /// The page's picture: fitted in 36 × 50, 20 from the card's right.
    static let pictureBox = CGSize(width: 36, height: 50)
    static var lineColor: UIColor { MenuCardView.lineColor }
    static var pictureEdge: UIColor { ThemeColor.color("menu.pictureEdge", ThemeColor.hex(0xB5A89B)) }

    private let note: NoteDocument
    private let pageIndex: Int
    private let onCopy: () -> Void
    private let onTrash: () -> Void
    private let onMakeMemos: () -> Void
    private let onShowMemos: () -> Void
    /// Closed, however (a choice, a tap outside).
    var onClosed: (() -> Void)?

    private let titleLabel = UILabel()
    private let card = UIView()
    private let pageLabel = UILabel()
    private let picture = UIImageView()
    private var rows: [UIButton] = []
    private var lines: [UIView] = []
    private lazy var pictures = PagePictures(note: note)

    init(note: NoteDocument, page: Int, copy: @escaping () -> Void, trash: @escaping () -> Void,
         makeMemos: @escaping () -> Void, showMemos: @escaping () -> Void) {
        self.note = note
        pageIndex = page
        onCopy = copy
        onTrash = trash
        onMakeMemos = makeMemos
        onShowMemos = showMemos
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: Self.width, height: Self.cardTop + Self.cardHeight + Self.side)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static var cardHeight: CGFloat { pageRowHeight + 4 * rowHeight }

    /// Shows it out of `button` (the tool bar's … button), its arrow pointing up at it.
    static func show(from button: UIView, note: NoteDocument, page: Int, by presenter: UIViewController,
                     copy: @escaping () -> Void, trash: @escaping () -> Void,
                     makeMemos: @escaping () -> Void, showMemos: @escaping () -> Void) -> DetailMenu {
        let menu = DetailMenu(note: note, page: page, copy: copy, trash: trash, makeMemos: makeMemos, showMemos: showMemos)
        Bubble.present(menu, from: button, by: presenter, arrows: [.up], background: PageMenuBubble.self)
        return menu
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "detailMenu"
        titleLabel.text = "詳細"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        card.backgroundColor = .white
        card.layer.cornerRadius = MenuCardView.innerRadius
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        pageLabel.text = "ページ \(pageIndex + 1)"
        pageLabel.font = .systemFont(ofSize: 17, weight: .medium)
        picture.contentMode = .scaleAspectFit
        picture.layer.borderColor = Self.pictureEdge.cgColor
        picture.layer.borderWidth = 0.5
        picture.layer.cornerRadius = 2
        picture.clipsToBounds = true
        picture.backgroundColor = .white
        for part in [titleLabel, card] { view.addSubview(part) }
        for part in [pageLabel, picture] { card.addSubview(part) }
        for _ in 0..<4 {
            let line = UIView()
            line.backgroundColor = Self.lineColor
            card.addSubview(line)
            lines.append(line)
        }
        let items: [(String, String, Bool, String, () -> Void)] = [
            ("ページをコピー", "page-copy", false, "detail.copy", onCopy),
            ("AIメモを作る", "detail-ai-make", false, "detail.aiMake", onMakeMemos),
            ("AIメモを見る", "detail-ai-show", false, "detail.aiShow", onShowMemos),
            ("ページをゴミ箱に移動", "page-trash", true, "detail.trash", onTrash),
        ]
        for (title, icon, red, id, run) in items {
            let color = red ? PagePanelStyle.trashRed : UIColor.black
            let row = UIButton(type: .custom)
            row.accessibilityLabel = title
            row.accessibilityIdentifier = id
            let image = UIImageView(image: PagePanelStyle.icon(icon))
            image.tintColor = color
            image.contentMode = .center
            image.isUserInteractionEnabled = false
            image.tag = 2
            row.addSubview(image)
            let label = UILabel()
            label.text = title
            label.font = .systemFont(ofSize: 17)
            label.textColor = color
            label.isUserInteractionEnabled = false
            label.tag = 1
            row.addSubview(label)
            row.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) { run() } }, for: .touchUpInside)
            row.addAction(UIAction { [weak row] _ in row?.backgroundColor = UIColor(white: 0, alpha: 0.06) },
                          for: [.touchDown, .touchDragEnter])
            row.addAction(UIAction { [weak row] _ in row?.backgroundColor = .clear },
                          for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
            card.addSubview(row)
            rows.append(row)
        }
        if note.toc.pages.indices.contains(pageIndex) {
            pictures.picture(of: note.toc.pages[pageIndex], inTrash: false, box: Self.pictureBox) { [weak self] image in
                self?.picture.image = image
                self?.view.setNeedsLayout()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onClosed?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        titleLabel.frame = CGRect(x: Self.side, y: Self.titleCentre - 11, width: w - 2 * Self.side, height: 22)
        card.frame = CGRect(x: Self.side, y: Self.cardTop, width: w - 2 * Self.side, height: Self.cardHeight)
        let cw = card.bounds.width
        // The page's picture, its shape kept, in the 36 × 50 box at the right, centred in the row.
        var size = Self.pictureBox
        if note.toc.pages.indices.contains(pageIndex) {
            let page = note.toc.pages[pageIndex]
            size = PageGridCell.fit(CGSize(width: page.width, height: page.height), in: Self.pictureBox)
        }
        let rowMid = (Self.pageRowHeight - 1) / 2
        picture.frame = CGRect(x: cw - 20 - size.width, y: rowMid - size.height / 2, width: size.width, height: size.height)
        pageLabel.frame = CGRect(x: 20, y: 0, width: picture.frame.minX - 28, height: Self.pageRowHeight - 1)
        lines[0].frame = CGRect(x: 20, y: Self.pageRowHeight - 1, width: cw - 40, height: 1)
        for (i, row) in rows.enumerated() {
            let y = Self.pageRowHeight + CGFloat(i) * Self.rowHeight
            row.frame = CGRect(x: 0, y: y, width: cw, height: Self.rowHeight - 1)
            row.viewWithTag(2)?.frame = CGRect(x: Self.iconCentre - 12, y: (Self.rowHeight - 1) / 2 - 12, width: 24, height: 24)
            row.viewWithTag(1)?.frame = CGRect(x: Self.titleX, y: 0, width: cw - Self.titleX - 20, height: Self.rowHeight - 1)
        }
        for (i, line) in lines.dropFirst().enumerated() {
            let y = Self.pageRowHeight + CGFloat(i + 1) * Self.rowHeight - 1
            line.frame = CGRect(x: Self.titleX - 1, y: y, width: cw - Self.titleX + 1 - 20, height: 1)
        }
    }
}
