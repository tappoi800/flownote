import UIKit

/// What the add-page panel and the template list need from the note being written in (the
/// editor does each of these).
protocol AddPageHost: AnyObject {
    var addPageNote: NoteDocument { get }
    var addPageCurrent: Int { get }
    /// "現在のテンプレート": the page on screen's paper only.
    func addPaperCopy(at index: Int)
    func addPage(template item: TemplateLibrary.Item, at index: Int)
    func addPastedPages(at index: Int)
    func addImages(at index: Int)
    func addFiles(at index: Int)
    func showTemplateList(at index: Int)
    func addPagePanelClosed()
}

/// The add-page panel (Goodnotes' layout, measured on its screen, 2 px per pt): a bubble 390
/// wide out of the tool bar's add-page button. From the top: the title; where the new pages go
/// (before / after the page on screen, or at the end; after at first); "最近使ったテンプレート"
/// with its note; three previews (the page on screen's own paper, then the two templates used
/// last), their names under them and the page's size under the first; then the list (the page
/// menu's card): more templates, paste (only when pages are copied), pictures, files.
final class AddPageViewController: UIViewController {
    static let width: CGFloat = 390
    static let side: CGFloat = 16
    static let rowHeight: CGFloat = 55
    static let titleCentre: CGFloat = 33
    static let switchTop: CGFloat = 66
    static let switchHeight: CGFloat = 32
    static let headingCentre: CGFloat = 122.5
    static let noteTop: CGFloat = 140
    static let previewCentre: CGFloat = 252.5
    static let previewBox = CGSize(width: 100, height: 128)
    static let previewPitch: CGFloat = 124
    static let nameCentre: CGFloat = 340.5
    static let sizeCentre: CGFloat = 368
    static let listTop: CGFloat = 379
    static let noteText = "こちらに表示されているテンプレートには、できる限り、\n現在のページ属性が引き継がれます。"
    static let grey = UIColor(red: 133 / 255, green: 134 / 255, blue: 136 / 255, alpha: 1)

    private weak var host: AddPageHost?
    private let titleLabel = UILabel()
    private let position = PositionSwitch(titles: AddPagePosition.allCases.map(\.title), selected: AddPagePosition.after.rawValue)
    private let heading = UILabel()
    private let noteLabel = UILabel()
    private var previews: [TemplatePreview] = []
    private let sizeLabel = UILabel()
    private var card: MenuCardView!
    /// The templates shown after the page's own paper.
    private let recent: [TemplateLibrary.Item]

    var chosenPosition: AddPagePosition { AddPagePosition(rawValue: position.selected) ?? .after }

    init(host: AddPageHost) {
        self.host = host
        recent = RecentTemplates.shared.shown(2, in: TemplateLibrary.shared.items)
        super.init(nibName: nil, bundle: nil)
        let rows = Self.listItems(pasteShown: PageClipboard.shared.count > 0).count
        preferredContentSize = CGSize(width: Self.width,
                                      height: Self.listTop + MenuCardView.height(rows: rows, rowHeight: Self.rowHeight) + Self.side)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The list's rows: their titles and icons (the actions are the panel's).
    static func listItems(pasteShown: Bool) -> [(id: String, title: String, icon: String)] {
        [("template", "テンプレートから", "add-template")]
            + (pasteShown ? [("paste", "ページをペースト", "add-paste")] : [])
            + [("image", "イメージ", "add-image"), ("import", "読み込む", "add-import")]
    }

    /// Shows the panel out of `button` (the tool bar's add-page button).
    static func show(from button: UIView, host: AddPageHost, by presenter: UIViewController) -> AddPageViewController {
        let panel = AddPageViewController(host: host)
        Bubble.present(panel, from: button, by: presenter, arrows: [.up], background: PageMenuBubble.self)
        return panel
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "addPagePanel"
        titleLabel.text = "ページを追加"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        heading.text = "最近使ったテンプレート"
        heading.font = .systemFont(ofSize: 17, weight: .bold)
        noteLabel.text = Self.noteText
        noteLabel.font = .systemFont(ofSize: 13)
        noteLabel.textColor = Self.grey
        noteLabel.numberOfLines = 0
        sizeLabel.font = .systemFont(ofSize: 10.5)
        sizeLabel.textColor = Self.grey
        sizeLabel.textAlignment = .center
        for part in [titleLabel, position, heading, noteLabel, sizeLabel] as [UIView] { view.addSubview(part) }

        guard let host else { return }
        let note = host.addPageNote
        let current = min(host.addPageCurrent, note.pageCount - 1)
        let currentSize = note.pageSize(current)
        sizeLabel.text = Self.sizeName(currentSize)
        let own = TemplatePreview(name: "現在のテンプレート")
        own.accessibilityIdentifier = "addPage.current"
        own.show(page: note.toc.pages[current], of: note)
        own.onTap = { [weak self] in self?.choose { host, index in host.addPaperCopy(at: index) } }
        previews.append(own)
        for item in recent {
            let preview = TemplatePreview(name: item.name)
            preview.accessibilityIdentifier = "addPage.recent"
            preview.show(template: item, size: TemplateLibrary.shared.pageSize(of: item, current: currentSize))
            preview.onTap = { [weak self] in
                RecentTemplates.shared.record(item.id)
                self?.choose { host, index in host.addPage(template: item, at: index) }
            }
            previews.append(preview)
        }
        previews.forEach { view.addSubview($0) }

        let rows = Self.listItems(pasteShown: PageClipboard.shared.count > 0)
        card = MenuCardView(items: rows.map { row in
            MenuCardView.Item(title: row.title, icon: row.icon, id: "addPage.\(row.id)") {}
        }, rowHeight: Self.rowHeight)
        card.onChoose = { [weak self] i in
            switch rows[i].id {
            case "template": self?.choose { host, index in host.showTemplateList(at: index) }
            case "paste": self?.choose { host, index in host.addPastedPages(at: index) }
            case "image": self?.choose { host, index in host.addImages(at: index) }
            default: self?.choose { host, index in host.addFiles(at: index) }
            }
        }
        view.addSubview(card)
    }

    /// Closes the panel, then adds pages at the chosen place.
    private func choose(_ run: @escaping (AddPageHost, Int) -> Void) {
        guard let host else { return }
        let note = host.addPageNote
        let index = chosenPosition.index(current: host.addPageCurrent, pageCount: note.pageCount)
        dismiss(animated: true) { run(host, index) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentingViewController == nil || isBeingDismissed { host?.addPagePanelClosed() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, side = Self.side
        titleLabel.frame = CGRect(x: side, y: Self.titleCentre - 12, width: w - 2 * side, height: 24)
        position.frame = CGRect(x: side, y: Self.switchTop, width: w - 2 * side, height: Self.switchHeight)
        heading.frame = CGRect(x: 24, y: Self.headingCentre - 12, width: w - 48, height: 24)
        let noteHeight = noteLabel.sizeThatFits(CGSize(width: w - 48, height: 100)).height
        noteLabel.frame = CGRect(x: 24, y: Self.noteTop, width: w - 48, height: noteHeight)
        let pitch = min(Self.previewPitch, (w - 2 * side) / 3)
        for (i, preview) in previews.enumerated() {
            let cx = w / 2 + CGFloat(i - 1) * pitch
            preview.frame = CGRect(x: cx - pitch / 2, y: Self.previewCentre - Self.previewBox.height / 2,
                                   width: pitch, height: Self.nameCentre - Self.previewCentre + Self.previewBox.height / 2 + 12)
        }
        sizeLabel.frame = CGRect(x: w / 2 - pitch * 1.5, y: Self.sizeCentre - 8, width: pitch, height: 16)
        card.frame = CGRect(x: side, y: Self.listTop, width: w - 2 * side,
                            height: MenuCardView.height(rows: card.items.count, rowHeight: Self.rowHeight))
    }

    /// A page size's usual name ("A4", "B5", "レター"), or its size in mm.
    static func sizeName(_ size: CGSize) -> String {
        let short = min(size.width, size.height), long = max(size.width, size.height)
        let names: [(String, CGFloat, CGFloat)] = [("A3", 842, 1191), ("A4", 595, 842), ("A5", 420, 595), ("B4", 729, 1032),
                                                   ("B5", 516, 729), ("レター", 612, 792)]
        for (name, s, l) in names where abs(short - s) <= 3 && abs(long - l) <= 3 { return name }
        let mm = { (v: CGFloat) in Int((v * 25.4 / 72).rounded()) }
        return "\(mm(size.width)) × \(mm(size.height)) mm"
    }
}

/// Before / after / last page: a grey pill with the chosen part in white (Goodnotes' look:
/// track 229, the white pill 2 in).
final class PositionSwitch: UIControl {
    private(set) var selected: Int
    private let knob = UIView()
    private var labels: [UILabel] = []
    static let track = UIColor(white: 229 / 255, alpha: 1)

    init(titles: [String], selected: Int) {
        self.selected = selected
        super.init(frame: .zero)
        backgroundColor = Self.track
        knob.backgroundColor = .white
        knob.isUserInteractionEnabled = false
        knob.layer.shadowColor = UIColor.black.cgColor
        knob.layer.shadowOpacity = 0.06
        knob.layer.shadowRadius = 2
        knob.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(knob)
        for (i, title) in titles.enumerated() {
            let label = UILabel()
            label.text = title
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textAlignment = .center
            label.isUserInteractionEnabled = false
            label.accessibilityIdentifier = "addPage.position.\(i)"
            addSubview(label)
            labels.append(label)
        }
        accessibilityIdentifier = "addPage.position"
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func select(_ index: Int, animated: Bool) {
        guard labels.indices.contains(index), index != selected else { return }
        selected = index
        UIView.animate(withDuration: animated ? 0.25 : 0, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
            self.layoutKnob()
        }
        sendActions(for: .valueChanged)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let part = bounds.width / CGFloat(max(labels.count, 1))
        select(min(labels.count - 1, max(0, Int(gesture.location(in: self).x / part))), animated: true)
    }

    private func layoutKnob() {
        let part = bounds.width / CGFloat(max(labels.count, 1))
        knob.frame = CGRect(x: CGFloat(selected) * part + 2, y: 2, width: part - 4, height: bounds.height - 4)
        knob.layer.cornerRadius = knob.bounds.height / 2
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let part = bounds.width / CGFloat(max(labels.count, 1))
        for (i, label) in labels.enumerated() {
            label.frame = CGRect(x: CGFloat(i) * part, y: 0, width: part, height: bounds.height)
        }
        layoutKnob()
    }
}

/// One template in the add-page panel: its picture (fitted in 100 × 128, rounded 6, a soft
/// shadow) in the middle of its box, its name under it.
final class TemplatePreview: UIControl {
    private let picture = UIImageView()
    private let label = UILabel()
    private var pageSize = CGSize(width: 595, height: 842)
    var onTap: (() -> Void)?
    private static let queue = DispatchQueue(label: "flownote.template-previews", qos: .userInitiated)

    init(name: String) {
        super.init(frame: .zero)
        picture.backgroundColor = .white
        picture.layer.cornerRadius = 6
        picture.layer.cornerCurve = .continuous
        picture.clipsToBounds = true
        picture.isUserInteractionEnabled = false
        let shadow = UIView()
        shadow.isUserInteractionEnabled = false
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.1
        shadow.layer.shadowRadius = 5
        shadow.layer.shadowOffset = CGSize(width: 0, height: 1)
        shadow.tag = 1
        addSubview(shadow)
        addSubview(picture)
        label.text = name
        label.font = .systemFont(ofSize: 11)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        addSubview(label)
        accessibilityLabel = name
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
        addAction(UIAction { [weak self] _ in self?.alpha = 0.6 }, for: [.touchDown, .touchDragEnter])
        addAction(UIAction { [weak self] _ in self?.alpha = 1 }, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A page's own background (paper, template or PDF page), without its ink or pictures.
    func show(page: NotePage, of note: NoteDocument) {
        pageSize = CGSize(width: page.width, height: page.height)
        let paper = note.paper(of: page), pdf = note.pdfPage(of: page), fit = page.background.kind != .pdf
        draw(page: page, paper: paper, pdf: pdf, fit: fit, unit: note.toc.unitWidth)
    }

    /// A template from the collection, at the size a page made from it gets.
    func show(template item: TemplateLibrary.Item, size: CGSize) {
        pageSize = size
        let page = NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                            background: .template(item.id), ink: nil)
        draw(page: page, paper: item.paper, pdf: TemplateLibrary.shared.pdfPage(of: item), fit: true, unit: Double(size.width))
    }

    private func draw(page: NotePage, paper: PaperStyle?, pdf: CGPDFPage?, fit: Bool, unit: Double) {
        setNeedsLayout()
        let width = PageGridCell.fit(pageSize, in: AddPageViewController.previewBox).width * 2
        Self.queue.async {
            let image = NoteThumbnail.image(page: page, paper: paper, pdf: pdf, fitPDF: fit, overlay: nil, ink: [],
                                            unitWidth: unit, width: width / 2)
            DispatchQueue.main.async { [weak self] in self?.picture.image = image }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let box = AddPageViewController.previewBox
        let size = PageGridCell.fit(pageSize, in: box)
        picture.frame = CGRect(x: (bounds.width - size.width) / 2, y: (box.height - size.height) / 2,
                               width: size.width, height: size.height)
        if let shadow = viewWithTag(1) {
            shadow.frame = picture.frame
            shadow.layer.shadowPath = UIBezierPath(roundedRect: shadow.bounds, cornerRadius: 6).cgPath
        }
        let nameCentre = AddPageViewController.nameCentre - (AddPageViewController.previewCentre - box.height / 2)
        label.frame = CGRect(x: 0, y: nameCentre - 8, width: bounds.width, height: 16)
    }
}
