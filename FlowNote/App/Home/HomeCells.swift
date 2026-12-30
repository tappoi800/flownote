import UIKit

/// A note's cover on the home screen: the picture kept as it is (aspect fit, never stretched),
/// with a light shadow; a plain page while there is none.
final class HomePreview: UIView {
    private let picture = UIImageView()
    /// A shortcut's mark (SF Symbol `link`, with a theme or without): at the cover's bottom left,
    /// away from the star (top right) and the selection circle (bottom middle).
    private let badge = UIImageView()
    var isShortcut = false { didSet { badge.isHidden = !isShortcut } }
    /// Where the cover is drawn (inside the box given to `place`).
    private(set) var pictureFrame: CGRect = .zero
    private(set) var image: UIImage? { didSet { picture.image = image } }
    /// The cover came (the cell lays out again: it may have another shape).
    var onImage: (() -> Void)?
    private var request: CoverStore.Request?
    private var shownNote: String?
    /// The note whose cover is asked to be drawn.
    private var wanted: String?

    /// This note's cover: at once if it is in memory, else once it is read (a plain page
    /// meanwhile, or this note's cover as it was). nil: none.
    func show(_ entry: NoteLibrary.Entry?) {
        stop()
        guard let entry, entry.cover != nil else {
            shownNote = nil
            image = nil
            // None yet: drawn soon, as it is on the screen.
            if let entry {
                CoverDrawing.shared.want(entry)
                wanted = entry.key
            }
            return
        }
        if let kept = CoverStore.shared.kept(entry) {
            image = kept
        } else {
            if shownNote != entry.key { image = nil }
            request = CoverStore.shared.load(entry) { [weak self] image in
                guard let self else { return }
                self.request = nil
                self.image = image
                self.onImage?()
            }
        }
        shownNote = entry.key
    }

    /// The cell is not shown any more: its cover need not be read.
    func stop() {
        request?.cancel()
        request = nil
        if let wanted { CoverDrawing.shared.letGo(wanted) }
        wanted = nil
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        picture.contentMode = .scaleToFill
        picture.layer.borderWidth = 0.5
        picture.layer.borderColor = UIColor.black.withAlphaComponent(0.08).cgColor
        picture.layer.shadowColor = UIColor.black.cgColor
        picture.layer.shadowOpacity = 0.18
        picture.layer.shadowRadius = 2.5
        picture.layer.shadowOffset = CGSize(width: 0, height: 1)
        picture.backgroundColor = .white
        addSubview(picture)
        badge.image = UIImage(systemName: "link", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        badge.tintColor = .white
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        badge.contentMode = .center
        badge.clipsToBounds = true
        badge.isHidden = true
        badge.accessibilityIdentifier = "shortcut-badge"
        addSubview(badge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The cover's rectangle in `box`: as big as fits with its own proportions (A4 portrait
    /// without a cover), centred across; at the box's bottom or centred down.
    static func fit(_ size: CGSize?, in box: CGRect, bottom: Bool) -> CGRect {
        let size = size.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? CGSize(width: 595, height: 842)
        let scale = min(box.width / size.width, box.height / size.height)
        let w = (size.width * scale).rounded(), h = (size.height * scale).rounded()
        let y = bottom ? box.maxY - h : box.midY - h / 2
        return CGRect(x: box.midX - w / 2, y: y, width: w, height: h)
    }

    func place(in box: CGRect, bottom: Bool) {
        frame = box
        pictureFrame = Self.fit(image?.size, in: CGRect(origin: .zero, size: box.size), bottom: bottom)
        picture.frame = pictureFrame
        picture.layer.shadowPath = UIBezierPath(rect: picture.bounds).cgPath
        // Smaller on a list row's small cover.
        let side: CGFloat = pictureFrame.width < 50 ? 16 : 20
        let inset: CGFloat = pictureFrame.width < 50 ? 2 : 5
        badge.frame = CGRect(x: pictureFrame.minX + inset, y: pictureFrame.maxY - inset - side, width: side, height: side)
        badge.layer.cornerRadius = side / 2
        badge.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: side * 0.5, weight: .semibold)
    }
}

/// A folder's picture: the theme's coloured one, else an SF Symbol in the folder colour.
enum HomeFolderPicture {
    /// Drawn once for each size while the theme's picture and colour are the same (a list asks
    /// for every row).
    private static var made: [(size: CGSize, themed: UIImage?, color: UIColor, image: UIImage)] = []

    static func image(size: CGSize) -> UIImage? {
        let themed = HomeIcon.original("home-folder"), color = HomeColors.folder
        if let kept = made.first(where: { $0.size == size && $0.themed === themed && $0.color == color }) { return kept.image }
        guard let image = draw(size: size) else { return nil }
        if made.count >= 8 { made.removeFirst() }
        made.append((size, themed, color, image))
        return image
    }

    private static func draw(size: CGSize) -> UIImage? {
        if let themed = HomeIcon.original("home-folder") {
            let scale = min(size.width / themed.size.width, size.height / themed.size.height)
            let fitted = CGSize(width: themed.size.width * scale, height: themed.size.height * scale)
            return UIGraphicsImageRenderer(size: fitted).image { _ in themed.draw(in: CGRect(origin: .zero, size: fitted)) }
        }
        let config = UIImage.SymbolConfiguration(pointSize: size.height * 0.8, weight: .regular)
        return UIImage(systemName: "folder.fill", withConfiguration: config)?.withTintColor(HomeColors.folder, renderingMode: .alwaysOriginal)
    }
}

/// What a cell shows and does (set by the list each time it is used).
struct HomeCellModel {
    let item: HomeItem
    let starred: Bool
    let selecting: Bool
    let checked: Bool
    let dateText: String
    let canStar: Bool
    /// How far selection mode has come in (0…1).
    var selection: CGFloat = 0
}

/// One row of the list (84 high, Goodnotes' measured places).
final class HomeListCell: UICollectionViewCell, HomeSelectingCell {
    static let id = "home.list"
    static let height: CGFloat = 84

    let preview = HomePreview()
    private let folderPicture = UIImageView()
    private let opens = UIImageView()
    private let name = UILabel()
    private let date = UILabel()
    let chevron = UIButton(type: .custom)
    let star = UIButton(type: .custom)
    private let circle = HomeSelectionCircle()
    private let line = UIView()
    private var selection: CGFloat = 0
    private var isFolder = false
    var onChevron: ((UIView) -> Void)?
    var onStar: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 16)
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.75
        name.lineBreakMode = .byTruncatingTail
        date.font = .systemFont(ofSize: 11)
        chevron.accessibilityLabel = "メニュー"
        chevron.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onChevron?(self.chevron)
        }, for: .touchUpInside)
        star.addAction(UIAction { [weak self] _ in self?.onStar?() }, for: .touchUpInside)
        folderPicture.contentMode = .bottom
        opens.contentMode = .center
        preview.onImage = { [weak self] in self?.setNeedsLayout() }
        [preview, folderPicture, opens, name, date, chevron, star, circle, line].forEach(contentView.addSubview)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        preview.stop()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ model: HomeCellModel) {
        isFolder = model.item.isFolder
        preview.isHidden = isFolder
        folderPicture.isHidden = !isFolder
        opens.isHidden = !isFolder
        if isFolder {
            folderPicture.image = HomeFolderPicture.image(size: CGSize(width: 63, height: 54.5))
            opens.image = HomeIcon.image("home-chevron-right")
            opens.tintColor = HomeColors.folderChevron
        }
        preview.show(model.item.entry)
        preview.isShortcut = model.item.isShortcut
        name.text = model.item.title
        name.textColor = HomeColors.label
        date.text = model.dateText
        date.textColor = HomeColors.secondaryLabel
        chevron.setImage(HomeIcon.image("home-chevron-down"), for: .normal)
        chevron.tintColor = HomeColors.chevron
        star.setImage(HomeIcon.image(model.starred ? "home-star-filled" : "home-star"), for: .normal)
        star.tintColor = model.starred ? HomeColors.star : HomeColors.label
        star.accessibilityLabel = model.starred ? "よく使う項目から外す" : "よく使う項目に入れる"
        star.isHidden = !model.canStar
        circle.isChecked = model.checked
        show(selection: model.selection, selecting: model.selecting)
        line.backgroundColor = HomeColors.separator
        accessibilityIdentifier = isFolder ? "folder-\(model.item.title)" : (model.item.isShortcut ? "shortcut-" : "note-") + model.item.title
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, mid = contentView.bounds.midY
        circle.center = CGPoint(x: 32, y: mid)
        preview.place(in: CGRect(x: 18, y: mid - 27.5, width: 63, height: 55), bottom: false)
        folderPicture.frame = CGRect(x: 18, y: mid - 27.25, width: 63, height: 54.5)
        opens.frame = CGRect(x: w - 20 - 15, y: mid - 15, width: 30, height: 30)
        chevron.frame = CGRect(x: w - 104 - 22, y: mid - 22, width: 44, height: 44)
        star.frame = CGRect(x: w - 60 - 22, y: mid - 22, width: 44, height: 44)
        let textRight = w - 104 - 30
        name.frame = CGRect(x: 96, y: mid - 7.5 - 11, width: max(0, textRight - 96), height: 22)
        date.frame = CGRect(x: 96, y: mid + 10 - 9, width: max(0, textRight - 96), height: 18)
        slide()
    }

    /// The picture, the name and the date 50 to the right for the circle (into the room of the
    /// chevron and the star, gone then: the name keeps its width and is not drawn again).
    private func slide() {
        let shift = 50 * selection
        for (view, x) in [(preview, 18), (folderPicture, 18), (name, 96), (date, 96)] as [(UIView, CGFloat)] {
            view.frame.origin.x = x + shift
        }
        let hair = 1 / max(1, traitCollection.displayScale)
        line.frame = CGRect(x: 18 + shift, y: contentView.bounds.height - hair,
                            width: max(0, contentView.bounds.width - 34 - shift), height: hair)
    }

    func show(selection: CGFloat, selecting: Bool) {
        self.selection = selection
        circle.alpha = selection
        for view in [chevron, star, opens] as [UIView] {
            view.alpha = 1 - selection
            view.isUserInteractionEnabled = !selecting && view !== opens
        }
        slide()
    }

    func show(checked: Bool) {
        if circle.isChecked != checked { circle.isChecked = checked }
    }
}

/// One note in the grid: the cover at the bottom of its box, the name (centred, two lines at
/// most) with a small chevron, the date; the star on the cover's corner.
final class HomeGridCell: UICollectionViewCell, HomeSelectingCell {
    static let id = "home.grid"

    let preview = HomePreview()
    private let folderPicture = UIImageView()
    private var isFolder = false
    private let name = UILabel()
    private let date = UILabel()
    let chevron = UIButton(type: .custom)
    let star = UIButton(type: .custom)
    private let circle = HomeSelectionCircle()
    var metrics = HomeGridMetrics.make(width: 576, narrow: false)
    var onChevron: ((UIView) -> Void)?
    var onStar: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        name.numberOfLines = 2
        name.textAlignment = .center
        name.lineBreakMode = .byTruncatingTail
        date.textAlignment = .center
        chevron.accessibilityLabel = "メニュー"
        chevron.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onChevron?(self.chevron)
        }, for: .touchUpInside)
        star.addAction(UIAction { [weak self] _ in self?.onStar?() }, for: .touchUpInside)
        folderPicture.contentMode = .bottom
        preview.onImage = { [weak self] in self?.setNeedsLayout() }
        [preview, folderPicture, name, date, chevron, star, circle].forEach(contentView.addSubview)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        preview.stop()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ model: HomeCellModel, metrics: HomeGridMetrics) {
        self.metrics = metrics
        isFolder = model.item.isFolder
        preview.isHidden = isFolder
        folderPicture.isHidden = !isFolder
        if isFolder {
            let width = metrics.box.width
            folderPicture.image = HomeFolderPicture.image(size: CGSize(width: width, height: width * 124 / 144))
        }
        preview.show(model.item.entry)
        preview.isShortcut = model.item.isShortcut
        name.text = model.item.title
        name.font = .systemFont(ofSize: metrics.isShrunk ? (metrics.narrow ? 13 : 14) : (metrics.narrow ? 14 : 16))
        name.textColor = HomeColors.label
        date.text = model.dateText
        date.font = .systemFont(ofSize: metrics.isShrunk ? (metrics.narrow ? 11 : 12) : (metrics.narrow ? 12 : 13))
        date.adjustsFontSizeToFitWidth = metrics.isShrunk
        date.minimumScaleFactor = metrics.isShrunk ? 0.7 : 0
        date.textColor = HomeColors.secondaryLabel
        chevron.setImage(HomeIcon.image("home-chevron-small"), for: .normal)
        chevron.tintColor = HomeColors.chevronSmall
        if let themed = HomeIcon.original(model.starred ? "home-grid-star-on" : "home-grid-star-off") {
            star.setImage(themed, for: .normal)
        } else {
            // Plain look: a filled star, in the star colour when on, else light grey with a shadow.
            let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            star.setImage(UIImage(systemName: "star.fill", withConfiguration: config), for: .normal)
            star.tintColor = model.starred ? HomeColors.star : UIColor.systemGray3
        }
        star.layer.shadowColor = UIColor.black.cgColor
        star.layer.shadowOpacity = model.starred ? 0 : 0.25
        star.layer.shadowRadius = 1.5
        star.layer.shadowOffset = .zero
        star.accessibilityLabel = model.starred ? "よく使う項目から外す" : "よく使う項目に入れる"
        star.isHidden = !model.canStar
        circle.isChecked = model.checked
        show(selection: model.selection, selecting: model.selecting)
        accessibilityIdentifier = isFolder ? "folder-\(model.item.title)" : (model.item.isShortcut ? "shortcut-" : "note-") + model.item.title
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, box = metrics.box
        preview.place(in: CGRect(x: (w - box.width) / 2, y: 10, width: box.width, height: box.height), bottom: true)
        folderPicture.frame = CGRect(x: (w - box.width) / 2, y: 10, width: box.width, height: box.height)
        let folderHeight = box.width * 124 / 144
        let cover = isFolder ? CGRect(x: (w - box.width) / 2, y: 10 + box.height - folderHeight, width: box.width, height: folderHeight)
            : preview.pictureFrame.offsetBy(dx: preview.frame.minX, dy: preview.frame.minY)
        // The star's centre: 17 in from the cover's right and 17 down; on a folder 35 down (on its
        // front, under the tab), both scaled with the folder (144 wide).
        let folderScale = cover.width / 144
        let starCentre = isFolder ? CGPoint(x: cover.maxX - 17 * folderScale, y: cover.minY + 35 * folderScale)
            : CGPoint(x: cover.maxX - 17, y: cover.minY + 17)
        star.frame = CGRect(x: starCentre.x - 18, y: starCentre.y - 18, width: 36, height: 36)
        // (On a small low cover: in its middle, not over its top.)
        let circleUp: CGFloat = metrics.narrow ? 24 : 34
        circle.center = CGPoint(x: cover.midX, y: cover.maxY - (metrics.isShrunk ? min(circleUp, cover.height / 2) : circleUp))
        // The name alone is centred; the small chevron follows it (room kept for it on both sides).
        // Small cells: less room at the sides, the chevron's button just as wide as that.
        let room: CGFloat = metrics.isShrunk ? 16 : 24
        let maxName = max(0, w - 2 * room)
        let fitted = name.sizeThatFits(CGSize(width: maxName, height: 60))
        let nameSize = CGSize(width: min(maxName, ceil(fitted.width)), height: ceil(fitted.height))
        let nameTop = 10 + box.height + (metrics.narrow ? 10 : 19)
        name.frame = CGRect(x: (w - nameSize.width) / 2, y: nameTop, width: nameSize.width, height: nameSize.height)
        let lastLine = name.font.lineHeight / 2
        chevron.frame = metrics.isShrunk ? CGRect(x: name.frame.maxX, y: name.frame.maxY - lastLine - 11, width: room, height: 22)
            : CGRect(x: name.frame.maxX + 1, y: name.frame.maxY - lastLine - 11, width: 22, height: 22)
        date.frame = CGRect(x: 4, y: name.frame.maxY + 2, width: w - 8, height: 17)
    }

    func show(selection: CGFloat, selecting: Bool) {
        circle.alpha = selection
        for button in [chevron, star] {
            button.alpha = 1 - selection
            button.isUserInteractionEnabled = !selecting
        }
    }

    func show(checked: Bool) {
        if circle.isChecked != checked { circle.isChecked = checked }
    }
}
