import UIKit

/// One page in a page grid: its picture (the current page framed in blue), its number and a
/// chevron that opens the page's menu; in selection mode a circle on the picture instead of the
/// chevron; in the trash, the days left and "元に戻す".
final class PageGridCell: UICollectionViewCell {
    static let id = "page"
    let picture = UIImageView()
    private let frameLayer = CAShapeLayer()
    let number = UILabel()
    let chevron = UIButton(type: .custom)
    private let chevronMark = UIImageView()
    let check = PageCheckCircle()
    let restore = UIButton(type: .system)
    /// The page this cell shows (pictures arriving late are dropped if it changed).
    var pageID: UUID?
    /// The page's size, for the picture's frame (fitted in the cell, at its bottom).
    var pageSize = CGSize(width: 595, height: 842)

    var isCurrent = false { didSet { frameLayer.isHidden = !isCurrent } }
    /// The label under the picture as wide as the picture less the chevron (a template's name),
    /// not half the cell (a page number).
    var wideLabel = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        picture.backgroundColor = .white
        picture.contentMode = .scaleToFill
        picture.layer.borderColor = UIColor(white: 0, alpha: 0.08).cgColor
        picture.layer.borderWidth = 0.5
        picture.layer.shadowColor = UIColor.black.cgColor
        picture.layer.shadowOpacity = 0.08
        picture.layer.shadowRadius = 3
        picture.layer.shadowOffset = CGSize(width: 0, height: 1)
        contentView.addSubview(picture)
        frameLayer.fillColor = nil
        frameLayer.strokeColor = PagePanelStyle.frameBlue.cgColor
        frameLayer.lineWidth = 2
        frameLayer.isHidden = true
        contentView.layer.addSublayer(frameLayer)
        number.font = Self.numberFont
        number.textColor = .black
        contentView.addSubview(number)
        // The theme's chevron (drawn on the whole button), else an SF Symbol.
        chevronMark.image = Theme.shared.icon("chevron-page", size: Self.chevronSize)
        chevronMark.tintColor = .black
        chevronMark.contentMode = .center
        chevronMark.isUserInteractionEnabled = false
        chevronMark.frame = CGRect(origin: .zero, size: Self.chevronSize)
        chevron.addSubview(chevronMark)
        chevron.accessibilityLabel = "ページのメニュー"
        contentView.addSubview(chevron)
        contentView.addSubview(check)
        restore.setTitle("元に戻す", for: .normal)
        restore.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        restore.tintColor = PagePanelStyle.toolBlue
        restore.isHidden = true
        contentView.addSubview(restore)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Measured on Goodnotes: every page fitted in the same box (`PagePanelStyle.box`, as wide
    /// as a slide is shown and as high as a portrait page), at its bottom, in the middle; the
    /// number's baseline 21 under the box, its left edge on the picture's; the chevron (9.5 ×
    /// 5.75 as drawn) centred 17.5 under the box and 7 in from the picture's right edge; the
    /// current page's frame 2 thick, 1.5 off the picture. So numbers and chevrons line up along
    /// a row whatever the pages' shapes.
    static let numberFont = UIFont.systemFont(ofSize: 10.5, weight: .medium)
    static let numberBaseline: CGFloat = 21
    static let chevronCentre = CGPoint(x: -7, y: 17.5)
    static let chevronSize = CGSize(width: 28, height: 30)

    /// The box's height for a cell this wide.
    static func boxHeight(width: CGFloat) -> CGFloat {
        (width * PagePanelStyle.box.height / PagePanelStyle.box.width).rounded()
    }

    /// A page this size as big as it fits in `box`, its shape kept.
    static func fit(_ page: CGSize, in box: CGSize) -> CGSize {
        let aspect = page.height / max(page.width, 1)
        if box.width * aspect <= box.height { return CGSize(width: box.width, height: (box.width * aspect).rounded()) }
        return CGSize(width: (box.height / aspect).rounded(), height: box.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, box = Self.boxHeight(width: w)
        let size = Self.fit(pageSize, in: CGSize(width: w, height: box))
        let frame = CGRect(x: (w - size.width) / 2, y: box - size.height, width: size.width, height: size.height)
        picture.frame = frame
        picture.layer.shadowPath = UIBezierPath(rect: picture.bounds).cgPath
        frameLayer.path = UIBezierPath(rect: frame.insetBy(dx: -2.5, dy: -2.5)).cgPath
        let font = Self.numberFont
        let labelFont = number.font ?? font
        number.frame = CGRect(x: frame.minX, y: (box + Self.numberBaseline - labelFont.ascender).rounded(),
                              width: wideLabel ? frame.width - 24 : w / 2, height: ceil(labelFont.lineHeight))
        let mark = CGPoint(x: frame.maxX + Self.chevronCentre.x, y: box + Self.chevronCentre.y)
        chevron.frame = CGRect(x: mark.x - Self.chevronSize.width / 2, y: mark.y - Self.chevronSize.height / 2,
                               width: Self.chevronSize.width, height: Self.chevronSize.height)
        chevronMark.frame = chevron.bounds
        restore.sizeToFit()
        restore.frame = CGRect(x: frame.maxX - restore.bounds.width, y: mark.y - 14, width: restore.bounds.width, height: 28)
        check.center = CGPoint(x: frame.midX, y: frame.maxY - 18)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        picture.image = nil
        pageID = nil
        wideLabel = false
        number.font = Self.numberFont
    }
}

/// Footer of the page grid: the trash, with how many pages are in it.
final class PageTrashFooter: UICollectionReusableView {
    static let id = "trash"
    let button = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        var config = UIButton.Configuration.plain()
        config.image = PagePanelStyle.icon("page-trash")
        config.imagePadding = 6
        config.baseForegroundColor = UIColor(white: 0.35, alpha: 1)
        button.configuration = config
        button.accessibilityIdentifier = "pageTrash"
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(count: Int) {
        button.configuration?.attributedTitle = AttributedString("ゴミ箱（\(count)）", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15)]))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.sizeToFit()
        button.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

/// Draws pages' pictures off the main thread, keeps them, and hands them to the cells.
final class PagePictures {
    private let note: NoteDocument
    private var images: [UUID: UIImage] = [:]
    private var box: CGSize = .zero
    private static let queue = DispatchQueue(label: "flownote.page-pictures", qos: .userInitiated)

    init(note: NoteDocument) { self.note = note }

    func forget(_ ids: Set<UUID>? = nil) {
        if let ids { ids.forEach { images[$0] = nil } } else { images.removeAll() }
    }

    /// The picture of `page` as big as it is shown, fitted in `box` (now if kept, otherwise drawn
    /// and given to `done`).
    func picture(of page: NotePage, inTrash: Bool, box: CGSize, done: @escaping (UIImage?) -> Void) {
        if box != self.box {
            self.box = box
            images.removeAll()
        }
        let width = PageGridCell.fit(CGSize(width: page.width, height: page.height), in: box).width
        if let image = images[page.id] { return done(image) }
        let note = self.note
        let draw: ([PageStroke]) -> Void = { [weak self] ink in
            let paper = note.paper(of: page), pdf = note.pdfPage(of: page), overlay = note.overlayPage(of: page)
            let fit = page.background.kind == .template, unit = note.toc.unitWidth, pictures = note.images
            Self.queue.async {
                let image = NoteThumbnail.image(page: page, paper: paper, pdf: pdf, fitPDF: fit, overlay: overlay,
                                                ink: ink, unitWidth: unit, images: pictures, width: width)
                DispatchQueue.main.async {
                    guard let self, self.box == box else { return }
                    self.images[page.id] = image
                    done(image)
                }
            }
        }
        if inTrash {
            note.loadTrashedInk(page.id, done: draw)
        } else if let index = note.toc.pages.firstIndex(where: { $0.id == page.id }) {
            if let ink = note.cachedInk(index) { return draw(ink) }
            note.loadInk(index) { [weak note] in
                guard let note, let index = note.toc.pages.firstIndex(where: { $0.id == page.id }) else { return }
                draw(note.cachedInk(index) ?? [])
            }
        }
    }
}

// MARK: - The page list

/// The page list (Goodnotes' layout, measured): a panel in the middle of the window with the
/// pages three to a row (two when the window is narrow), the current one framed in blue. Tap a
/// page to go there; hold and drag to move it; its chevron opens its menu (copy, duplicate,
/// move to, export, put in the trash). The round check at the top left starts selection mode,
/// where pages are chosen and copied, exported, moved or put in the trash together. The trash
/// is at the end of the list.
final class PageListViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UIGestureRecognizerDelegate, NoteObserver {
    private let note: NoteDocument
    private let current: Int
    private let onSelect: (Int) -> Void
    /// Pages moved or copied (the move screen): where they went (the target, the note they went
    /// into, the first of them there). Unset: a message says so here.
    var onMoved: ((PageTransfer.Target, URL, Int) -> Void)?

    private let header = UIView()
    private let selectButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let selectAllButton = UIButton(type: .system)
    private let countLabel = UILabel()
    private let doneButton = GlassButton(.done)
    private let toolbar = UIView()
    private let toolbarLine = UIView()
    private var toolButtons: [UIButton] = []
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private let toast = UILabel()
    private lazy var pictures = PagePictures(note: note)

    private(set) var selecting = false
    private(set) var chosen: [UUID] = []
    /// Selection mode's sweep (`PageSweep`): the finger, what it has swept, the scrolling near the
    /// list's top and bottom.
    private let sweepPan = UIPanGestureRecognizer()
    private let hold = UILongPressGestureRecognizer()
    private var sweep: PageSweep?
    private var sweepLink: CADisplayLink?
    private var sweepTime: CFTimeInterval = 0
    /// A drag is moving a page: the list is laid out by the drag, not by the note's notice.
    private var moving = false

    init(note: NoteDocument, current: Int, onSelect: @escaping (Int) -> Void) {
        self.note = note
        self.current = current
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { note.removeObserver(self) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PagePanelStyle.background
        note.addObserver(self)

        selectButton.setImage(PagePanelStyle.icon("page-select"), for: .normal)
        selectButton.tintColor = .black
        selectButton.accessibilityLabel = "ページを選択"
        selectButton.accessibilityIdentifier = "pageSelect"
        selectButton.addAction(UIAction { [weak self] _ in self?.setSelecting(true) }, for: .touchUpInside)
        titleLabel.text = "ページ"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
                             for: .normal)
        closeButton.tintColor = .black
        closeButton.accessibilityLabel = "閉じる"
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

        var all = UIButton.Configuration.filled()
        all.baseBackgroundColor = .white
        all.baseForegroundColor = .black
        all.cornerStyle = .capsule
        selectAllButton.configuration = all
        selectAllButton.layer.shadowColor = UIColor.black.cgColor
        selectAllButton.layer.shadowOpacity = 0.1
        selectAllButton.layer.shadowRadius = 2
        selectAllButton.layer.shadowOffset = CGSize(width: 0, height: 0.5)
        selectAllButton.addAction(UIAction { [weak self] _ in self?.selectAll() }, for: .touchUpInside)
        countLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        countLabel.textAlignment = .center
        doneButton.accessibilityLabel = "選択を終える"
        doneButton.addAction(UIAction { [weak self] _ in self?.setSelecting(false) }, for: .touchUpInside)
        for part in [selectButton, titleLabel, closeButton, selectAllButton, countLabel, doneButton] as [UIView] { header.addSubview(part) }
        view.addSubview(header)

        // Selection mode's buttons: copy, export, move, trash (the same icons as the page menu).
        let tools: [(String, String, UIColor, () -> Void)] = [
            ("コピー", "page-copy", PagePanelStyle.toolBlue, { [weak self] in self?.copyPages(self?.chosen ?? []) }),
            ("書き出す", "page-export", PagePanelStyle.toolBlue, { [weak self] in self?.exportPages(self?.chosen ?? []) }),
            ("移動", "page-move", PagePanelStyle.toolBlue, { [weak self] in self?.movePages(self?.chosen ?? []) }),
            ("ゴミ箱", "page-trash", PagePanelStyle.trashRed, { [weak self] in self?.trashPages(self?.chosen ?? []) }),
        ]
        for (title, icon, colour, run) in tools {
            var config = UIButton.Configuration.plain()
            config.image = PagePanelStyle.icon(icon)
            config.imagePlacement = .top
            config.imagePadding = 4
            config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15)]))
            let button = UIButton(configuration: config)
            button.configurationUpdateHandler = { button in
                button.configuration?.baseForegroundColor = button.isEnabled ? colour : PagePanelStyle.disabled
            }
            button.accessibilityIdentifier = "pageTool-\(icon)"
            button.addAction(UIAction { _ in run() }, for: .touchUpInside)
            toolButtons.append(button)
            toolbar.addSubview(button)
        }
        toolbarLine.backgroundColor = PagePanelStyle.separator
        toolbar.addSubview(toolbarLine)
        view.addSubview(toolbar)

        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.alwaysBounceVertical = true
        grid.register(PageGridCell.self, forCellWithReuseIdentifier: PageGridCell.id)
        grid.register(PageTrashFooter.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
                      withReuseIdentifier: PageTrashFooter.id)
        grid.accessibilityIdentifier = "pageGrid"
        // Only a page's picture is pressed (not its box's margins, the gaps or the labels; the
        // chevron is a button of its own): the list's own selection is off, a tap is ours.
        grid.allowsSelection = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        grid.addGestureRecognizer(tap)
        hold.addTarget(self, action: #selector(drag(_:)))
        hold.minimumPressDuration = 0.3
        hold.delegate = self
        grid.addGestureRecognizer(hold)
        sweepPan.addTarget(self, action: #selector(swept(_:)))
        sweepPan.maximumNumberOfTouches = 1
        sweepPan.delegate = self
        grid.addGestureRecognizer(sweepPan)
        // Sideways first: a sweep; else (it fails at once) the list scrolls.
        grid.panGestureRecognizer.require(toFail: sweepPan)
        view.addSubview(grid)

        toast.font = .systemFont(ofSize: 15, weight: .medium)
        toast.textColor = .white
        toast.backgroundColor = UIColor(white: 0.15, alpha: 0.85)
        toast.textAlignment = .center
        toast.layer.cornerRadius = 18
        toast.clipsToBounds = true
        toast.alpha = 0
        view.addSubview(toast)
        updateMode()
    }

    private var scrolledToCurrent = false

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let side = PagePanelStyle.headerSide, mid = PagePanelStyle.headerHeight / 2
        header.frame = CGRect(x: 0, y: 0, width: w, height: PagePanelStyle.headerHeight)
        selectButton.frame = CGRect(x: side - 22, y: mid - 22, width: 44, height: 44)
        closeButton.frame = CGRect(x: w - side - 22, y: mid - 22, width: 44, height: 44)
        titleLabel.frame = CGRect(x: 90, y: mid - 12, width: w - 180, height: 24)
        selectAllButton.sizeToFit()
        selectAllButton.frame = CGRect(x: 16, y: 18.5, width: max(127.5, selectAllButton.bounds.width), height: 43.5)
        countLabel.frame = CGRect(x: 150, y: mid - 12, width: w - 300, height: 24)
        doneButton.frame = CGRect(x: w - side - 22, y: mid - 22, width: 44, height: 44)
        // Selection mode: the buttons' icons 31 below the header, their names 25 under those,
        // a line 81 below the header (as Goodnotes).
        let toolHeight: CGFloat = selecting ? 81 : 0
        toolbar.frame = CGRect(x: 0, y: PagePanelStyle.headerHeight, width: w, height: toolHeight)
        let pitch = min(125, (w - 40) / CGFloat(toolButtons.count))
        for (i, button) in toolButtons.enumerated() {
            let cx = w / 2 + (CGFloat(i) - CGFloat(toolButtons.count - 1) / 2) * pitch
            button.frame = CGRect(x: cx - pitch / 2, y: 6, width: pitch, height: 62)
        }
        toolbarLine.frame = CGRect(x: 0, y: toolHeight - 0.5, width: w, height: 0.5)
        let top = PagePanelStyle.headerHeight + toolHeight
        let gridFrame = CGRect(x: 0, y: top, width: w, height: view.bounds.height - top)
        if grid.frame != gridFrame {
            grid.frame = gridFrame
            grid.collectionViewLayout.invalidateLayout()
        }
        toast.frame = CGRect(x: w / 2 - 130, y: view.bounds.height - 70, width: 260, height: 36)
        if !scrolledToCurrent, grid.bounds.width > 0, note.pageCount > 0 {
            scrolledToCurrent = true
            grid.layoutIfNeeded()
            grid.scrollToItem(at: IndexPath(item: min(current, note.pageCount - 1), section: 0), at: .centeredVertically, animated: false)
        }
    }

    // MARK: Modes

    func setSelecting(_ on: Bool) {
        selecting = on
        chosen = []
        updateMode()
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() }
        grid.reloadData()
    }

    private func updateMode() {
        selectButton.isHidden = selecting
        titleLabel.isHidden = selecting
        closeButton.isHidden = selecting
        selectAllButton.isHidden = !selecting
        countLabel.isHidden = !selecting
        doneButton.isHidden = !selecting
        toolbar.isHidden = !selecting
        sweepPan.isEnabled = selecting
        hold.isEnabled = !selecting
        updateChosen()
    }

    private func updateChosen() {
        countLabel.text = "\(chosen.count) 件選択中"
        let everything = !chosen.isEmpty && chosen.count == note.pageCount
        selectAllButton.configuration?.attributedTitle = AttributedString(everything ? "選択を解除" : "すべてを選択",
                                                                          attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .medium)]))
        for button in toolButtons { button.isEnabled = !chosen.isEmpty }
    }

    private func selectAll() {
        chosen = chosen.count == note.pageCount ? [] : note.toc.pages.map(\.id)
        updateChosen()
        updateChecks()
    }

    /// The circles of the pages on screen (nothing else is drawn again).
    private func updateChecks() {
        let now = Set(chosen)
        for case let cell as PageGridCell in grid.visibleCells {
            let isChosen = cell.pageID.map(now.contains) ?? false
            if cell.check.isChecked != isChosen { cell.check.isChecked = isChosen }
        }
    }

    // MARK: Sweeping over pages (selection mode)

    /// The page at or nearest `point` (in the grid): the gaps belong to the page beside them,
    /// everything after the last page to the last one.
    func nearestPage(to point: CGPoint) -> Int {
        let layout = PagePanelStyle.grid(width: grid.bounds.width)
        let last = max(note.pageCount - 1, 0)
        let column = Int(((point.x - layout.side + layout.gap / 2) / (layout.box.width + layout.gap)).rounded(.down))
        let row = Int(((point.y - Self.gridTop) / layout.rowPitch).rounded(.down))
        if row > last / layout.count { return last }
        return min(max(row, 0) * layout.count + min(max(column, 0), layout.count - 1), last)
    }

    /// The finger went sideways from `point` (in the grid): false when no page is there.
    @discardableResult
    func beginSweep(at point: CGPoint) -> Bool {
        guard selecting, let path = grid.indexPathForItem(at: point) else { return false }
        sweep = PageSweep(pages: note.toc.pages.map(\.id), chosen: chosen, from: path.item)
        moveSweep(to: point)
        return true
    }

    /// The finger is at `point` now: every page from the first one to there, in page order.
    func moveSweep(to point: CGPoint) {
        guard var sweep, sweep.move(to: nearestPage(to: point)) else { return }
        self.sweep = sweep
        chosen = sweep.chosen
        updateChosen()
        updateChecks()
    }

    func endSweep() {
        sweep = nil
        sweepLink?.invalidate()
        sweepLink = nil
    }

    @objc private func swept(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            let p = pan.location(in: grid), moved = pan.translation(in: grid)
            guard beginSweep(at: CGPoint(x: p.x - moved.x, y: p.y - moved.y)) else { return }
            moveSweep(to: p)
            let link = CADisplayLink(target: SweepTicker(self), selector: #selector(SweepTicker.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            sweepTime = 0
            sweepLink = link
        case .changed: moveSweep(to: pan.location(in: grid))
        case .ended, .cancelled, .failed: endSweep()
        default: break
        }
    }

    /// Near the list's top or bottom the list scrolls that way, the faster the nearer; the pages
    /// coming under the finger are swept too.
    fileprivate func sweepTick(_ link: CADisplayLink) {
        guard sweep != nil else { return endSweep() }
        let dt = sweepTime == 0 ? link.targetTimestamp - link.timestamp : link.timestamp - sweepTime
        sweepTime = link.timestamp
        let y = sweepPan.location(in: grid).y - grid.contentOffset.y
        let speed = PageSweep.scrollSpeed(fingerY: y, height: grid.bounds.height)
        guard speed != 0 else { return }
        let end = max(grid.contentSize.height - grid.bounds.height, 0)
        let to = min(max(grid.contentOffset.y + speed * CGFloat(min(dt, 0.05)), 0), end)
        guard to != grid.contentOffset.y else { return }
        grid.contentOffset.y = to
        moveSweep(to: CGPoint(x: sweepPan.location(in: grid).x, y: to + y))
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === sweepPan else { return true }
        let p = sweepPan.location(in: grid), moved = sweepPan.translation(in: grid)
        return selecting && abs(moved.x) > abs(moved.y)
            && grid.indexPathForItem(at: CGPoint(x: p.x - moved.x, y: p.y - moved.y)) != nil
    }

    private func toggle(_ id: UUID) {
        if let i = chosen.firstIndex(of: id) { chosen.remove(at: i) } else { chosen.append(id) }
        updateChosen()
    }

    /// Indices (in page order) of these pages.
    private func indices(_ ids: [UUID]) -> [Int] {
        let wanted = Set(ids)
        return note.toc.pages.indices.filter { wanted.contains(note.toc.pages[$0].id) }
    }

    // MARK: Actions

    func copyPages(_ ids: [UUID]) {
        let indices = indices(ids)
        guard !indices.isEmpty else { return }
        PageClipboard.shared.copy(note.clipSource(indices)) { [weak self] error in
            if let error {
                self?.present(ConfirmDialog(title: "コピーできませんでした", message: error.localizedDescription, action: nil), animated: true)
            } else {
                self?.showToast("\(indices.count)ページをコピーしました")
            }
        }
    }

    func duplicatePage(_ id: UUID) {
        guard let index = indices([id]).first else { return }
        note.loadInk(index) { [weak self] in
            guard let self, let index = self.indices([id]).first else { return }
            self.note.duplicatePage(index)
        }
    }

    func exportPages(_ ids: [UUID]) {
        let indices = indices(ids)
        guard !indices.isEmpty else { return }
        present(ExportViewController(note: note, pages: indices), animated: true)
    }

    /// The move screen: the pages go after the last page of another note, or into a new note
    /// (this note's name) in a folder; copied with 「コピーして移動」.
    func movePages(_ ids: [UUID]) {
        let indices = indices(ids)
        guard !indices.isEmpty, presentedViewController == nil else { return }
        let screen = MoveScreen.make(.pages(indices, of: note)) { [weak self] choice in
            guard let self else { return }
            let target: PageTransfer.Target
            switch choice.destination {
            case .folder(let path): target = .folder(path)
            case .note(let url): target = .note(url)
            }
            let now = self.indices(ids)
            var first = 0
            PageTransfer.send(now, of: self.note, to: target, copy: choice.copy, placed: { first = $0 }) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let url):
                    if !choice.copy {
                        self.chosen.removeAll { ids.contains($0) }
                        self.updateChosen()
                    }
                    if let onMoved = self.onMoved { return onMoved(target, url, first) }
                    let name = url.deletingPathExtension().lastPathComponent
                    self.showToast(choice.copy ? "「\(name)」にコピーしました" : "「\(name)」に移動しました")
                case .failure(let error):
                    self.present(ConfirmDialog(title: choice.copy ? "コピーできませんでした" : "移動できませんでした",
                                               message: error.localizedDescription, action: nil), animated: true)
                }
            }
        }
        present(screen, animated: true)
    }

    /// Asks first (the shared dialog); at least one page always stays in the note.
    func trashPages(_ ids: [UUID]) {
        let indices = indices(ids)
        guard !indices.isEmpty else { return }
        guard indices.count < note.pageCount else {
            present(ConfirmDialog(title: "すべてのページはゴミ箱に入れられません", message: "ノートには1ページ以上が必要です。", action: nil),
                    animated: true)
            return
        }
        let message = indices.count == 1 ? "このページはゴミ箱に移動します。" : "選んだ\(indices.count)ページはゴミ箱に移動します。"
        let dialog = ConfirmDialog(title: "ページをゴミ箱に移動しますか？", message: message, action: "ゴミ箱") { [weak self] in
            self?.moveToTrash(ids)
        }
        present(dialog, animated: true)
    }

    /// Their ink is read first (kept for undo), then they go.
    private func moveToTrash(_ ids: [UUID]) {
        let group = DispatchGroup()
        for index in indices(ids) {
            group.enter()
            note.loadInk(index) { group.leave() }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            if self.note.trashPages(self.indices(ids)) {
                self.chosen.removeAll { ids.contains($0) }
                self.updateChosen()
                self.showToast(ids.count == 1 ? "ゴミ箱に移動しました" : "\(ids.count)ページをゴミ箱に移動しました")
            }
        }
    }

    func openTrash() {
        let trash = PageTrashViewController(note: note)
        navigationController?.pushViewController(trash, animated: true)
    }

    private func showToast(_ text: String) {
        toast.text = text
        view.bringSubviewToFront(toast)
        UIView.animate(withDuration: 0.2) { self.toast.alpha = 1 } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 1.4) { self.toast.alpha = 0 }
        }
    }

    /// The page's menu, beside its chevron.
    private func showMenu(for id: UUID, from chevron: UIView) {
        guard presentedViewController == nil else { return }
        let items: [PageMenu.Item] = [
            PageMenu.Item(title: "コピー", icon: "page-copy") { [weak self] in self?.copyPages([id]) },
            PageMenu.Item(title: "複製", icon: "page-duplicate") { [weak self] in self?.duplicatePage(id) },
            PageMenu.Item(title: "移動先…", icon: "page-move") { [weak self] in self?.movePages([id]) },
            PageMenu.Item(title: "書き出す", icon: "page-export") { [weak self] in self?.exportPages([id]) },
            PageMenu.Item(title: "ゴミ箱に入れる", icon: "page-trash", destructive: true) { [weak self] in self?.trashPages([id]) },
        ]
        PageMenu.show(items, from: chevron, by: self)
    }

    // MARK: Grid

    func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { note.pageCount }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PageGridCell.id, for: indexPath) as! PageGridCell
        let page = note.toc.pages[indexPath.item]
        cell.pageID = page.id
        cell.pageSize = CGSize(width: page.width, height: page.height)
        cell.isCurrent = indexPath.item == current
        cell.number.text = "\(indexPath.item + 1)"
        cell.chevron.isHidden = selecting
        // Same identifier: replaces the one a reused cell had.
        cell.chevron.addAction(UIAction(identifier: UIAction.Identifier("menu")) { [weak self, weak cell] _ in
            guard let self, let cell else { return }
            self.showMenu(for: page.id, from: cell.chevron)
        }, for: .touchUpInside)
        cell.check.isHidden = !selecting
        cell.check.isChecked = chosen.contains(page.id)
        cell.restore.isHidden = true
        cell.setNeedsLayout()
        let box = PagePanelStyle.grid(width: collectionView.bounds.width).box
        pictures.picture(of: page, inTrash: false, box: box) { [weak cell] image in
            guard let cell, cell.pageID == page.id else { return }
            cell.picture.image = image
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        let footer = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: PageTrashFooter.id,
                                                                     for: indexPath) as! PageTrashFooter
        footer.set(count: note.trash.count)
        // Same identifier: replaces the one a reused footer had.
        footer.button.addAction(UIAction(identifier: UIAction.Identifier("openTrash")) { [weak self] _ in self?.openTrash() },
                                for: .touchUpInside)
        return footer
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let grid = PagePanelStyle.grid(width: collectionView.bounds.width)
        return CGSize(width: grid.box.width, height: grid.rowPitch)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        insetForSectionAt section: Int) -> UIEdgeInsets {
        let side = PagePanelStyle.grid(width: collectionView.bounds.width).side
        return UIEdgeInsets(top: Self.gridTop, left: side, bottom: 8, right: side)
    }

    private static let gridTop: CGFloat = 12

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        PagePanelStyle.grid(width: collectionView.bounds.width).gap - 1
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat { 0 }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        referenceSizeForFooterInSection section: Int) -> CGSize {
        CGSize(width: collectionView.bounds.width, height: 64)
    }

    /// The page whose picture (as shown) is at `point` in the grid; nil on a box's margins, the
    /// gaps between pages, the number and the chevron.
    func pageIndex(at point: CGPoint) -> Int? {
        for cell in grid.visibleCells {
            guard let cell = cell as? PageGridCell, !cell.picture.isHidden,
                  cell.picture.convert(cell.picture.bounds, to: grid).contains(point),
                  let path = grid.indexPath(for: cell) else { continue }
            return path.item
        }
        return nil
    }

    /// A tap at `point` in the grid: on a picture, the page is opened (or, choosing pages,
    /// chosen or let go); anywhere else, nothing.
    func tap(at point: CGPoint) {
        guard let index = pageIndex(at: point), note.toc.pages.indices.contains(index) else { return }
        let id = note.toc.pages[index].id
        if selecting {
            toggle(id)
            (grid.cellForItem(at: IndexPath(item: index, section: 0)) as? PageGridCell)?.check.isChecked = chosen.contains(id)
        } else {
            onSelect(index)
            dismiss(animated: true)
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        tap(at: gesture.location(in: grid))
    }

    /// The chevron (and any button in a page's box) keeps its own touches.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let v = view, v !== grid {
            if v is UIControl { return false }
            view = v.superview
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, canMoveItemAt indexPath: IndexPath) -> Bool { !selecting }

    func collectionView(_ collectionView: UICollectionView, moveItemAt source: IndexPath, to destination: IndexPath) {
        note.movePage(from: source.item, to: destination.item)
    }

    @objc private func drag(_ gesture: UILongPressGestureRecognizer) {
        guard !selecting else { return }
        switch gesture.state {
        case .began:
            // Only a press on a picture picks the page up.
            guard let index = pageIndex(at: gesture.location(in: grid)) else { return }
            moving = grid.beginInteractiveMovementForItem(at: IndexPath(item: index, section: 0))
        case .changed:
            guard moving else { return }
            grid.updateInteractiveMovementTargetPosition(gesture.location(in: grid))
        case .ended:
            guard moving else { return }
            grid.endInteractiveMovement()
            moving = false
            grid.reloadData()  // numbers follow the new order
        default:
            guard moving else { return }
            grid.cancelInteractiveMovement()
            moving = false
        }
    }

    // MARK: Note changes

    func note(_ note: NoteDocument, didChangePages pages: Set<Int>) {
        pictures.forget(Set(pages.compactMap { note.toc.pages.indices.contains($0) ? note.toc.pages[$0].id : nil }))
        if !moving { grid.reloadData() }
    }

    func noteHistoryDidChange(_ note: NoteDocument) {}
    func noteWillChangeStructure(_ note: NoteDocument) {}

    func noteDidChangeStructure(_ note: NoteDocument) {
        let ids = Set(note.toc.pages.map(\.id))
        endSweep()  // (the pages under the finger are others now)
        chosen.removeAll { !ids.contains($0) }
        updateChosen()
        if !moving { grid.reloadData() }
    }

    // MARK: CI

    /// CI screenshots: selection mode with pages 2 and 3 chosen, the trash question, the trash.
    func demo(_ mode: String) {
        switch mode {
        case "pages-menu", "pages-menu-opening":
            if mode == "pages-menu-opening" { view.window?.layer.speed = 0.04 }
            let item = min(1, note.pageCount - 1)
            grid.layoutIfNeeded()
            if let cell = grid.cellForItem(at: IndexPath(item: item, section: 0)) as? PageGridCell {
                showMenu(for: note.toc.pages[item].id, from: cell.chevron)
            }
            // (Opening: everything slowed down 25 times above, so screenshots catch the menu
            // growing out of the chevron; the bubbles' motion is the app's own.)
        case "pages-select", "pages-export":
            setSelecting(true)
            chosen = note.toc.pages.dropFirst().prefix(2).map(\.id)
            updateChosen()
            grid.reloadData()
            if mode == "pages-export" {
                // Selection mode's "書き出す": the export screen for the chosen pages.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self else { return }
                    self.exportPages(self.chosen)
                }
            }
        case "pages-confirm":
            trashPages([note.toc.pages[min(1, note.pageCount - 1)].id])
        case "pages-trash":
            if note.trash.isEmpty, note.pageCount > 1 {
                note.trashPages(Array(1..<min(3, note.pageCount)))
            }
            openTrash()
        default:
            break
        }
    }
}

/// Pages swept over with a finger in selection mode (as in Photos): from the page it started on to
/// the one it is at, all in page order; the ones it goes back from are as they were before. Started
/// on a page not chosen it chooses, on a chosen one it lets go.
struct PageSweep {
    private let pages: [UUID]
    private let before: [UUID]
    private let wasChosen: Set<UUID>
    private let start: Int
    private var end: Int?
    let adds: Bool

    init(pages: [UUID], chosen: [UUID], from start: Int) {
        self.pages = pages
        before = chosen
        wasChosen = Set(chosen)
        self.start = min(max(start, 0), max(pages.count - 1, 0))
        adds = pages.indices.contains(start) ? !wasChosen.contains(pages[start]) : true
    }

    /// The finger is at page `index`: false when it was there already.
    mutating func move(to index: Int) -> Bool {
        guard pages.indices.contains(index), index != end else { return false }
        end = index
        return true
    }

    var chosen: [UUID] {
        guard let end else { return before }
        let swept = pages[min(start, end)...max(start, end)]
        if adds { return before + swept.filter { !wasChosen.contains($0) } }
        let gone = Set(swept)
        return before.filter { !gone.contains($0) }
    }

    static let edgeZone: CGFloat = 90
    static let edgeSpeed: CGFloat = 1400

    /// The list's scroll speed (points a second, minus: up) for a finger this far from its top.
    static func scrollSpeed(fingerY y: CGFloat, height: CGFloat) -> CGFloat {
        let zone = min(edgeZone, height / 3)
        guard zone > 0 else { return 0 }
        if y < zone { let f = min((zone - y) / zone, 1); return -edgeSpeed * f * f }
        if y > height - zone { let f = min((y - (height - zone)) / zone, 1); return edgeSpeed * f * f }
        return 0
    }
}

/// The display link's target (it holds its target strongly: this one holds the list weakly).
private final class SweepTicker: NSObject {
    weak var list: PageListViewController?
    init(_ list: PageListViewController) { self.list = list }
    @objc func tick(_ link: CADisplayLink) {
        guard let list else { return link.invalidate() }
        list.sweepTick(link)
    }
}

// MARK: - The trash

/// The note's trash: pages put there, newest first, each with the days it has left and
/// "元に戻す" (back where it was); "空にする" deletes them all for good, after asking.
final class PageTrashViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, NoteObserver {
    private let note: NoteDocument
    private let header = UIView()
    private let backButton = GlassButton(.back)
    private let titleLabel = UILabel()
    private let emptyButton = UIButton(type: .system)
    private let emptyLabel = UILabel()
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private lazy var pictures = PagePictures(note: note)

    init(note: NoteDocument) {
        self.note = note
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { note.removeObserver(self) }

    private var entries: [TrashedPage] { note.trash.reversed() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PagePanelStyle.background
        note.addObserver(self)
        backButton.addAction(UIAction { [weak self] _ in self?.navigationController?.popViewController(animated: true) }, for: .touchUpInside)
        titleLabel.text = "ゴミ箱"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        emptyButton.setTitle("空にする", for: .normal)
        emptyButton.titleLabel?.font = .systemFont(ofSize: 17)
        emptyButton.setTitleColor(.systemRed, for: .normal)
        emptyButton.setTitleColor(PagePanelStyle.disabled, for: .disabled)
        emptyButton.accessibilityIdentifier = "emptyTrash"
        emptyButton.addAction(UIAction { [weak self] _ in self?.askToEmpty() }, for: .touchUpInside)
        for part in [backButton, titleLabel, emptyButton] as [UIView] { header.addSubview(part) }
        view.addSubview(header)
        emptyLabel.text = "ゴミ箱は空です"
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.register(PageGridCell.self, forCellWithReuseIdentifier: PageGridCell.id)
        view.addSubview(grid)
        view.addSubview(emptyLabel)
        update()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, side = PagePanelStyle.headerSide, mid = PagePanelStyle.headerHeight / 2
        header.frame = CGRect(x: 0, y: 0, width: w, height: PagePanelStyle.headerHeight)
        backButton.frame = CGRect(x: side - 22, y: mid - 22, width: 44, height: 44)
        titleLabel.frame = CGRect(x: 120, y: mid - 12, width: w - 240, height: 24)
        emptyButton.sizeToFit()
        emptyButton.frame = CGRect(x: w - 24 - emptyButton.bounds.width, y: mid - 22, width: emptyButton.bounds.width, height: 44)
        let gridFrame = CGRect(x: 0, y: PagePanelStyle.headerHeight, width: w, height: view.bounds.height - PagePanelStyle.headerHeight)
        if grid.frame != gridFrame {
            grid.frame = gridFrame
            grid.collectionViewLayout.invalidateLayout()
        }
        emptyLabel.frame = CGRect(x: 0, y: view.bounds.midY - 12, width: w, height: 24)
    }

    private func update() {
        emptyButton.isEnabled = !note.trash.isEmpty
        emptyLabel.isHidden = !note.trash.isEmpty
        grid.reloadData()
    }

    private func askToEmpty() {
        let count = note.trash.count
        guard count > 0 else { return }
        let dialog = ConfirmDialog(title: "ゴミ箱を空にしますか？", message: "ゴミ箱の\(count)ページを完全に削除します。元に戻せません。",
                                   action: "空にする") { [weak self] in
            self?.note.emptyTrash()
        }
        present(dialog, animated: true)
    }

    /// Days left before a page in the trash goes for good.
    static func daysLeft(_ entry: TrashedPage, now: Date = Date()) -> Int {
        max(0, Int(ceil(NoteDocument.trashDays - now.timeIntervalSince(entry.trashed) / 86_400)))
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PageGridCell.id, for: indexPath) as! PageGridCell
        let entry = entries[indexPath.item]
        let page = entry.page
        cell.pageID = page.id
        cell.pageSize = CGSize(width: page.width, height: page.height)
        cell.isCurrent = false
        cell.number.text = "あと\(Self.daysLeft(entry))日"
        cell.chevron.isHidden = true
        cell.check.isHidden = true
        cell.restore.isHidden = false
        // Same identifier: replaces the one a reused cell had.
        cell.restore.addAction(UIAction(identifier: UIAction.Identifier("restore")) { [weak self] _ in
            self?.note.restoreTrashed([page.id])
        }, for: .touchUpInside)
        cell.setNeedsLayout()
        let box = PagePanelStyle.grid(width: collectionView.bounds.width).box
        pictures.picture(of: page, inTrash: true, box: box) { [weak cell] image in
            guard let cell, cell.pageID == page.id else { return }
            cell.picture.image = image
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let grid = PagePanelStyle.grid(width: collectionView.bounds.width)
        return CGSize(width: grid.box.width, height: grid.rowPitch)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        insetForSectionAt section: Int) -> UIEdgeInsets {
        let side = PagePanelStyle.grid(width: collectionView.bounds.width).side
        return UIEdgeInsets(top: 12, left: side, bottom: 24, right: side)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        PagePanelStyle.grid(width: collectionView.bounds.width).gap - 1
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat { 0 }

    func note(_ note: NoteDocument, didChangePages pages: Set<Int>) {}
    func noteHistoryDidChange(_ note: NoteDocument) {}
    func noteWillChangeStructure(_ note: NoteDocument) {}
    func noteDidChangeStructure(_ note: NoteDocument) { update() }
}
