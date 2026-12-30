import UIKit

/// The colours of the new-note and new-folder screens: the theme's (Goodnotes' greys and blue in
/// the owner's theme), else FlowNote's own warm ones.
enum NewItemColors {
    /// The upper part of the new-note sheet (the cover and paper, the name).
    static var top: UIColor { ThemeColor.color("newnote.top", ThemeColor.hex(0xF3EEE8)) }
    /// The line between it and the template list.
    static var line: UIColor { ThemeColor.color("newnote.line", ThemeColor.hex(0xD6CCC2)) }
    /// "表紙" / "用紙" over the pictures, and the name of the one not chosen.
    static var grey: UIColor { ThemeColor.color("newnote.grey", ThemeColor.hex(0x8C8279)) }
    /// The line under the chosen one, and the ring round the chosen template.
    static var accent: UIColor { ThemeColor.color("newnote.accent", ThemeColor.tint) }
    /// "名称未設定…" in an empty name field.
    static var placeholder: UIColor { ThemeColor.color("newnote.placeholder", ThemeColor.hex(0xB8ADA3)) }
    /// The new-folder screen's name field's edge.
    static var fieldEdge: UIColor { ThemeColor.color("newfolder.border", ThemeColor.hex(0xD6CCC2)) }
}

/// The cover and paper chosen last on the new-note screen (this device only), chosen again the
/// next time it opens.
enum NewNoteChoices {
    static let paperKey = "FlowNote.newNote.paper"
    static let coverKey = "FlowNote.newNote.cover"

    static func paper(in library: TemplateLibrary = .shared, defaults: UserDefaults = .standard) -> TemplateLibrary.Item {
        item(defaults.string(forKey: paperKey), in: library) ?? library.items[0]
    }

    static func cover(in library: TemplateLibrary = .covers, defaults: UserDefaults = .standard) -> TemplateLibrary.Item {
        item(defaults.string(forKey: coverKey), in: library) ?? TemplateLibrary.noCover
    }

    static func remember(paper: TemplateLibrary.Item, cover: TemplateLibrary.Item, defaults: UserDefaults = .standard) {
        defaults.set(paper.id.uuidString, forKey: paperKey)
        defaults.set(cover.id.uuidString, forKey: coverKey)
    }

    private static func item(_ id: String?, in library: TemplateLibrary) -> TemplateLibrary.Item? {
        guard let id = id.flatMap(UUID.init(uuidString:)) else { return nil }
        return library.item(id)
    }
}

/// Pictures of templates and covers at A4 (the size a new note's pages are), drawn off the main
/// thread and kept while the screen is open.
final class TemplatePictures {
    static let pageSize = CGSize(width: 595, height: 842)
    private var cache: [String: UIImage] = [:]
    private static let queue = DispatchQueue(label: "flownote.new-note-pictures", qos: .userInitiated)

    func picture(of item: TemplateLibrary.Item, in library: TemplateLibrary, width: CGFloat, done: @escaping (UIImage?) -> Void) {
        let key = "\(item.id)|\(width)"
        if let image = cache[key] { return done(image) }
        let size = Self.pageSize
        let paper = item.paper, pdf = library.pdfPage(of: item), none = item.id == TemplateLibrary.noCover.id
        let page = NotePage(id: item.id, width: Double(size.width), height: Double(size.height), background: .template(item.id), ink: nil)
        Self.queue.async {
            let image = none ? Self.noCoverPicture(width: width)
                : NoteThumbnail.image(page: page, paper: paper, pdf: pdf, fitPDF: true, overlay: nil, ink: [],
                                      unitWidth: Double(size.width), width: width)
            DispatchQueue.main.async { [weak self] in
                self?.cache[key] = image
                done(image)
            }
        }
    }

    /// "表紙なし": a white page with a thin grey line across it.
    static func noCoverPicture(width: CGFloat) -> UIImage {
        let size = CGSize(width: width, height: (width * pageSize.height / pageSize.width).rounded())
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let line = UIBezierPath()
            line.move(to: CGPoint(x: size.width * 0.2, y: size.height * 0.8))
            line.addLine(to: CGPoint(x: size.width * 0.8, y: size.height * 0.2))
            line.lineWidth = max(1, width / 80)
            line.lineCapStyle = .round
            UIColor(white: 0.78, alpha: 1).setStroke()
            line.stroke()
        }
    }
}

/// The new-note screen (Goodnotes' layout, measured on its screen): a sheet 711.5 × 725.5. At the
/// top × (closes, makes nothing), "新規ノート" and ✓ (makes the note and opens it; it can be
/// pressed once there is a name). Under them on the left the cover and the paper, each its
/// picture and name; the chosen one on a white card with a line under it, and the list below
/// shows its templates (the paper at first). On the right only the name. Below the line the
/// templates: "テンプレート" and one list (the built-in ones, then one's own). Pages are A4
/// portrait. The cover and paper used last are chosen when it opens again.
final class NewNoteViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UITextFieldDelegate {
    enum Part { case cover, paper }

    static let sheet = CGSize(width: 711.5, height: 725.5)
    static let buttonCentre: CGFloat = 31.75
    static let titleCentre: CGFloat = 31.5
    static let topHeight: CGFloat = 357.5
    static let columnCentres: [CGFloat] = [92, 252]
    static let card = CGSize(width: 160, height: 256)
    static let cardTop: CGFloat = 82
    static let cardRadius: CGFloat = 20
    static let headCentre: CGFloat = 101.5
    static let picture = CGSize(width: 125, height: 177.5)
    static let pictureTop: CGFloat = 122
    static let nameCentre: CGFloat = 316.5
    static let underline = CGSize(width: 63.5, height: 3)
    static let underlineTop: CGFloat = 336
    static let fieldLeft: CGFloat = 356
    static let fieldTop: CGFloat = 80
    static let fieldHeight: CGFloat = 44
    static let fieldRight: CGFloat = 16
    static let headingCentre: CGFloat = 394.25
    static let gridTop: CGFloat = 474
    static let thumb = CGSize(width: 108, height: 154)
    static let thumbLabelCentre: CGFloat = 25
    static let gridSide: CGFloat = 25
    static let gridGap: CGFloat = 34
    static let rowGap: CGFloat = 24

    private let folder: String
    private let onCreated: (Result<URL, Error>) -> Void
    private var part: Part = .paper
    private(set) var paper: TemplateLibrary.Item
    private(set) var cover: TemplateLibrary.Item
    private let pictures = TemplatePictures()

    private let topArea = UIView()
    private let line = UIView()
    private let closeButton = GlassButton(.close)
    let doneButton = GlassButton(.done)
    private let titleLabel = UILabel()
    private var columns: [Part: ChoiceColumn] = [:]
    private let nameCard = UIView()
    private let nameLabel = UILabel()
    let nameField = UITextField()
    private let heading = UILabel()
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private var creating = false
    private var observers: [NSObjectProtocol] = []
    /// The choices were made before the user's own templates (or covers) had been read in: made
    /// again once they have (the one used last may be one of them).
    private var paperGuessed: Bool
    private var coverGuessed: Bool

    /// The note goes into `folder` ("" the top); `onCreated` gets it (after the screen has gone).
    init(folder: String, onCreated: @escaping (Result<URL, Error>) -> Void) {
        self.folder = folder
        self.onCreated = onCreated
        paper = NewNoteChoices.paper()
        cover = NewNoteChoices.cover()
        paperGuessed = !TemplateLibrary.shared.isLoaded
        coverGuessed = !TemplateLibrary.covers.isLoaded
        super.init(nibName: nil, bundle: nil)
        for library in [TemplateLibrary.shared, TemplateLibrary.covers] {
            observers.append(NotificationCenter.default.addObserver(forName: TemplateLibrary.changed, object: library,
                                                                    queue: .main) { [weak self] _ in self?.templatesChanged() })
        }
        modalPresentationStyle = .formSheet
        preferredContentSize = Self.sheet
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var library: TemplateLibrary { part == .cover ? .covers : .shared }
    private var items: [TemplateLibrary.Item] { library.items }
    private var chosen: TemplateLibrary.Item { part == .cover ? cover : paper }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        view.accessibilityIdentifier = "newNote"
        topArea.backgroundColor = NewItemColors.top
        line.backgroundColor = NewItemColors.line
        view.addSubview(topArea)
        view.addSubview(line)

        titleLabel.text = "新規ノート"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        closeButton.accessibilityIdentifier = "newNote.close"
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        doneButton.accessibilityIdentifier = "newNote.done"
        doneButton.isEnabled = false
        doneButton.addAction(UIAction { [weak self] _ in self?.create() }, for: .touchUpInside)

        for part in [Part.cover, .paper] {
            let column = ChoiceColumn(head: part == .cover ? "表紙" : "用紙")
            column.accessibilityIdentifier = part == .cover ? "newNote.cover" : "newNote.paper"
            column.addAction(UIAction { [weak self] _ in self?.show(part) }, for: .touchUpInside)
            columns[part] = column
        }

        nameCard.backgroundColor = .white
        nameCard.layer.cornerRadius = 12
        nameCard.layer.cornerCurve = .continuous
        nameLabel.text = "名前"
        nameLabel.font = .systemFont(ofSize: 17)
        nameField.font = .systemFont(ofSize: 17)
        nameField.attributedPlaceholder = NSAttributedString(string: "名称未設定のノート",
                                                             attributes: [.foregroundColor: NewItemColors.placeholder])
        nameField.clearButtonMode = .whileEditing
        nameField.returnKeyType = .done
        nameField.delegate = self
        nameField.accessibilityIdentifier = "newNote.name"
        nameField.addAction(UIAction { [weak self] _ in self?.nameChanged() }, for: .editingChanged)
        nameCard.addSubview(nameLabel)
        nameCard.addSubview(nameField)

        heading.text = "テンプレート"
        heading.font = .systemFont(ofSize: 22, weight: .bold)

        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.alwaysBounceVertical = true
        grid.register(TemplateCell.self, forCellWithReuseIdentifier: TemplateCell.id)
        grid.accessibilityIdentifier = "newNote.templates"
        grid.addSubview(heading)
        view.addSubview(grid)
        for part in [closeButton, doneButton, titleLabel, columns[.cover]!, columns[.paper]!, nameCard] as [UIView] {
            view.addSubview(part)
        }
        updateColumns()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height
        let b = Self.buttonCentre, size = GlassButton.size
        topArea.frame = CGRect(x: 0, y: 0, width: w, height: Self.topHeight)
        line.frame = CGRect(x: 0, y: Self.topHeight, width: w, height: 0.5)
        closeButton.frame = CGRect(x: b - size / 2, y: b - size / 2, width: size, height: size)
        doneButton.frame = CGRect(x: w - b - size / 2, y: b - size / 2, width: size, height: size)
        titleLabel.frame = CGRect(x: 90, y: Self.titleCentre - 12, width: w - 180, height: 24)
        for (i, part) in [Part.cover, .paper].enumerated() {
            columns[part]?.frame = CGRect(x: Self.columnCentres[i] - Self.card.width / 2, y: Self.cardTop,
                                          width: Self.card.width, height: Self.card.height)
        }
        nameCard.frame = CGRect(x: Self.fieldLeft, y: Self.fieldTop, width: w - Self.fieldLeft - Self.fieldRight, height: Self.fieldHeight)
        nameLabel.frame = CGRect(x: 17, y: 0, width: 46, height: Self.fieldHeight)
        nameField.frame = CGRect(x: 67, y: 0, width: nameCard.bounds.width - 67 - 12, height: Self.fieldHeight)
        let gridFrame = CGRect(x: 0, y: Self.topHeight + 0.5, width: w, height: h - Self.topHeight - 0.5)
        if grid.frame != gridFrame {
            grid.frame = gridFrame
            grid.collectionViewLayout.invalidateLayout()
        }
        heading.frame = CGRect(x: 21, y: Self.headingCentre - Self.topHeight - 14, width: w - 42, height: 28)
    }

    // MARK: Cover and paper

    /// CI: the cover's list (its own covers after the built-in ones).
    func showCovers() { show(.cover) }

    private func show(_ part: Part) {
        guard part != self.part else { return }
        self.part = part
        updateColumns()
        grid.reloadData()
        grid.setContentOffset(.zero, animated: false)
    }

    private func updateColumns() {
        for (part, column) in columns {
            let item = part == .cover ? cover : paper
            column.set(name: item.name, chosen: part == self.part)
            column.pictureID = item.id
            pictures.picture(of: item, in: part == .cover ? .covers : .shared, width: Self.picture.width) { [weak column] image in
                guard let column, column.pictureID == item.id else { return }
                column.picture.image = image
            }
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// A collection was read in or changed: its list again, the choice made again when it was a
    /// guess, and a chosen item that is gone replaced by the first.
    private func templatesChanged() {
        if paperGuessed, TemplateLibrary.shared.isLoaded {
            paperGuessed = false
            paper = NewNoteChoices.paper()
        }
        if coverGuessed, TemplateLibrary.covers.isLoaded {
            coverGuessed = false
            cover = NewNoteChoices.cover()
        }
        if TemplateLibrary.shared.item(paper.id) == nil { paper = TemplateLibrary.shared.items[0] }
        if TemplateLibrary.covers.item(cover.id) == nil { cover = TemplateLibrary.noCover }
        updateColumns()
        grid.reloadData()
    }

    private func choose(_ item: TemplateLibrary.Item) {
        if part == .cover { cover = item } else { paper = item }
        updateColumns()
        grid.reloadData()
    }

    // MARK: Name and making the note

    private var name: String { (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private func nameChanged() {
        doneButton.isEnabled = !name.isEmpty && !creating
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if doneButton.isEnabled { create() } else { textField.resignFirstResponder() }
        return false
    }

    private func create() {
        guard !name.isEmpty, !creating else { return }
        creating = true
        doneButton.isEnabled = false
        let paper = self.paper, cover = self.cover
        let coverTemplate = cover.id == TemplateLibrary.noCover.id ? nil : TemplateLibrary.covers.noteTemplate(cover)
        NoteLibrary.shared.createBlank(title: name, template: TemplateLibrary.shared.noteTemplate(paper), cover: coverTemplate,
                                       in: folder) { [weak self] result in
            guard let self else { return }
            if case .success(let url) = result {
                NewNoteChoices.remember(paper: paper, cover: cover)
                AIMemoAuto.shared.made([url])
            }
            let done = self.onCreated
            self.dismiss(animated: true) { done(result) }
        }
    }

    // MARK: Templates

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TemplateCell.id, for: indexPath) as! TemplateCell
        let item = items[indexPath.item]
        cell.itemID = item.id
        cell.label.text = item.name
        cell.chosen = item.id == chosen.id
        cell.accessibilityLabel = item.name
        cell.accessibilityIdentifier = "newNote.template.\(item.name)"
        cell.picture.image = nil
        pictures.picture(of: item, in: library, width: Self.thumb.width) { [weak cell] image in
            guard let cell, cell.itemID == item.id else { return }
            cell.picture.image = image
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        choose(items[indexPath.item])
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: Self.thumb.width, height: Self.thumb.height + Self.thumbLabelCentre + 12)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        insetForSectionAt section: Int) -> UIEdgeInsets {
        UIEdgeInsets(top: Self.gridTop - Self.topHeight, left: Self.gridSide, bottom: 30, right: Self.gridSide / 2)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat { Self.gridGap }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat { Self.rowGap }
}

/// The cover or the paper at the top of the new-note screen: "表紙" / "用紙", the picture and
/// the name; when chosen, a white card behind it and a line under it.
final class ChoiceColumn: UIControl {
    let picture = UIImageView()
    var pictureID: UUID?
    private let card = UIView()
    private let head = UILabel()
    private let name = UILabel()
    private let shadow = UIView()
    private let underline = UIView()

    init(head text: String) {
        super.init(frame: .zero)
        card.backgroundColor = .white
        card.layer.cornerRadius = NewNoteViewController.cardRadius
        card.layer.cornerCurve = .continuous
        head.text = text
        head.font = .systemFont(ofSize: 15)
        head.textColor = NewItemColors.grey
        head.textAlignment = .center
        name.font = .systemFont(ofSize: 16)
        name.textAlignment = .center
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.1
        shadow.layer.shadowRadius = 5
        shadow.layer.shadowOffset = CGSize(width: 0, height: 1)
        picture.backgroundColor = .white
        picture.layer.cornerRadius = 4
        picture.clipsToBounds = true
        underline.backgroundColor = NewItemColors.accent
        underline.layer.cornerRadius = NewNoteViewController.underline.height / 2
        for part in [card, head, shadow, picture, name, underline] {
            part.isUserInteractionEnabled = false
            addSubview(part)
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(name text: String, chosen: Bool) {
        name.text = text
        name.textColor = chosen ? .black : NewItemColors.grey
        card.isHidden = !chosen
        underline.isHidden = !chosen
        accessibilityValue = text
        if chosen { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        typealias S = NewNoteViewController
        let w = bounds.width, top = S.cardTop
        card.frame = bounds
        head.frame = CGRect(x: 0, y: S.headCentre - top - 10, width: w, height: 20)
        picture.frame = CGRect(x: (w - S.picture.width) / 2, y: S.pictureTop - top, width: S.picture.width, height: S.picture.height)
        shadow.frame = picture.frame
        shadow.layer.shadowPath = UIBezierPath(roundedRect: shadow.bounds, cornerRadius: 4).cgPath
        name.frame = CGRect(x: 4, y: S.nameCentre - top - 11, width: w - 8, height: 22)
        underline.frame = CGRect(x: (w - S.underline.width) / 2, y: S.underlineTop - top,
                                 width: S.underline.width, height: S.underline.height)
    }
}

/// One template in the new-note screen's list: its picture (108 × 154, a soft shadow; a ring
/// when chosen) and its name 25 under it.
final class TemplateCell: UICollectionViewCell {
    static let id = "newNote.template"
    let picture = UIImageView()
    let label = UILabel()
    var itemID: UUID?
    private let shadow = UIView()
    private let ring = UIView()
    var chosen = false { didSet { ring.isHidden = !chosen; if chosen { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.1
        shadow.layer.shadowRadius = 5
        shadow.layer.shadowOffset = CGSize(width: 0, height: 1)
        picture.backgroundColor = .white
        picture.layer.cornerRadius = 4
        picture.clipsToBounds = true
        ring.layer.borderColor = NewItemColors.accent.cgColor
        ring.layer.borderWidth = 2.5
        ring.layer.cornerRadius = 7
        ring.isHidden = true
        label.font = .systemFont(ofSize: 13)
        label.textAlignment = .center
        for part in [shadow, picture, ring, label] { contentView.addSubview(part) }
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool { didSet { contentView.alpha = isHighlighted ? 0.6 : 1 } }

    override func layoutSubviews() {
        super.layoutSubviews()
        let thumb = NewNoteViewController.thumb
        picture.frame = CGRect(x: (bounds.width - thumb.width) / 2, y: 0, width: thumb.width, height: thumb.height)
        shadow.frame = picture.frame
        shadow.layer.shadowPath = UIBezierPath(roundedRect: shadow.bounds, cornerRadius: 4).cgPath
        ring.frame = picture.frame.insetBy(dx: -3, dy: -3)
        label.frame = CGRect(x: -10, y: thumb.height + NewNoteViewController.thumbLabelCentre - 9, width: bounds.width + 20, height: 18)
    }
}
