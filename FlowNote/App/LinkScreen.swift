import UIKit

/// The link screen: the move screen's 「場所を選択」 titled 「リンク先を選択」, without its options.
/// Only a note can be chosen (folders open and close); its pages come next, to choose one or
/// 「ページを指定しない」. A shortcut's note is the original (the list already gives it).
enum LinkScreen {
    /// `chose`: where the link goes and the text put in for it (the note's name, and "（p.12）"
    /// for a page).
    static func make(chose: @escaping (NoteLink, String) -> Void) -> UIViewController {
        var use = PlacePickerViewController.Use()
        use.title = "リンク先を選択"
        use.closes = true
        use.notesOnly = true
        use.allows = { kind in
            if case .note = kind { return true }
            return false
        }
        weak var stackRef: UINavigationController?
        use.onClose = { stackRef?.dismiss(animated: true) }
        let picker = PlacePickerViewController(zip: false, chosen: .folder("\u{0}"), use: use) { destination in
            guard case .note(let url) = destination, let stack = stackRef else { return }
            let pages = LinkPagePickerViewController(url: url) { link, title in
                stackRef?.dismiss(animated: true) { chose(link, title) }
            }
            stack.pushViewController(pages, animated: true)
        }
        let stack = MovePanelStack(rootViewController: picker)
        stackRef = stack
        stack.setNavigationBarHidden(true, animated: false)
        stack.modalPresentationStyle = .custom
        stack.transitioningDelegate = PagePanelTransition.shared
        stack.preferredContentSize = ShareImportViewController.sheet
        return stack
    }

    /// The text put in for a link: the note's name, with the page's number when there is one.
    static func title(_ name: String, page: Int?) -> String {
        page.map { "\(name)（p.\($0 + 1)）" } ?? name
    }
}

/// A note's pages (the page list's pictures and grid) to link one of them, or none
/// (「ページを指定しない」). The note is opened for its pages, and closed when this screen goes.
final class LinkPagePickerViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private let url: URL
    private let onChoose: (NoteLink, String) -> Void
    private var note: NoteDocument?
    private let header = UIView()
    private let backButton = GlassButton(.back)
    private let titleLabel = UILabel()
    let noPageButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private var pictures: PagePictures?

    init(url: URL, onChoose: @escaping (NoteLink, String) -> Void) {
        self.url = url
        self.onChoose = onChoose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let note { NoteLibrary.shared.close(note) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PagePanelStyle.background
        view.accessibilityIdentifier = "linkPages"
        backButton.addAction(UIAction { [weak self] _ in self?.navigationController?.popViewController(animated: true) }, for: .touchUpInside)
        titleLabel.text = "ページを選択"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        noPageButton.setTitle("ページを指定しない", for: .normal)
        noPageButton.titleLabel?.font = .systemFont(ofSize: 17)
        noPageButton.accessibilityIdentifier = "linkNoPage"
        noPageButton.isEnabled = false
        noPageButton.addAction(UIAction { [weak self] _ in self?.choose(page: nil) }, for: .touchUpInside)
        for part in [backButton, titleLabel, noPageButton] as [UIView] { header.addSubview(part) }
        view.addSubview(header)
        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.accessibilityIdentifier = "linkPageGrid"
        grid.register(PageGridCell.self, forCellWithReuseIdentifier: PageGridCell.id)
        view.addSubview(grid)
        view.addSubview(spinner)
        spinner.startAnimating()
        NoteLibrary.shared.open(url) { [weak self] result in
            guard case .success(let note) = result else {
                self?.spinner.stopAnimating()
                return
            }
            guard let self else { return NoteLibrary.shared.close(note) }
            self.note = note
            self.pictures = PagePictures(note: note)
            self.titleLabel.text = note.title
            self.noPageButton.isEnabled = true
            self.spinner.stopAnimating()
            self.grid.reloadData()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, side = PagePanelStyle.headerSide, mid = PagePanelStyle.headerHeight / 2
        header.frame = CGRect(x: 0, y: 0, width: w, height: PagePanelStyle.headerHeight)
        backButton.frame = CGRect(x: side - 22, y: mid - 22, width: 44, height: 44)
        noPageButton.sizeToFit()
        noPageButton.frame = CGRect(x: w - 24 - noPageButton.bounds.width, y: mid - 22, width: noPageButton.bounds.width, height: 44)
        let titleSide = max(80, noPageButton.bounds.width + 32)
        titleLabel.frame = CGRect(x: titleSide, y: mid - 12, width: max(w - 2 * titleSide, 40), height: 24)
        let gridFrame = CGRect(x: 0, y: PagePanelStyle.headerHeight, width: w, height: view.bounds.height - PagePanelStyle.headerHeight)
        if grid.frame != gridFrame {
            grid.frame = gridFrame
            grid.collectionViewLayout.invalidateLayout()
        }
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    }

    private func choose(page: Int?) {
        guard let note else { return }
        let pageID = page.flatMap { note.toc.pages.indices.contains($0) ? note.toc.pages[$0].id : nil }
        onChoose(NoteLink(note: note.id, page: pageID), LinkScreen.title(note.title, page: pageID == nil ? nil : page))
    }

    /// Chooses page `index` (tests).
    func choosePageForTesting(_ index: Int?) { choose(page: index) }
    var isReadyForTesting: Bool { note != nil }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        note?.toc.pages.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PageGridCell.id, for: indexPath) as! PageGridCell
        guard let note else { return cell }
        let page = note.toc.pages[indexPath.item]
        cell.pageID = page.id
        cell.pageSize = CGSize(width: page.width, height: page.height)
        cell.isCurrent = false
        cell.number.text = "\(indexPath.item + 1)"
        cell.chevron.isHidden = true
        cell.check.isHidden = true
        cell.restore.isHidden = true
        cell.accessibilityIdentifier = "linkPage.\(indexPath.item)"
        cell.setNeedsLayout()
        let box = PagePanelStyle.grid(width: collectionView.bounds.width).box
        pictures?.picture(of: page, inTrash: false, box: box) { [weak cell] image in
            guard let cell, cell.pageID == page.id else { return }
            cell.picture.image = image
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        choose(page: indexPath.item)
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
}

/// The note a link goes to, only to read: over the note being written in, a little smaller than
/// the window, the note behind dimmed (the panel in the middle, as the app's other panels: it
/// fades in and out where it is; a tap outside closes it). Scrolls and zooms; writes nothing.
/// × at the top left closes it; the button at the top right opens the note in a tab, at the page
/// shown here.
final class LinkViewerViewController: UIViewController, SizedPanel {
    let note: NoteDocument
    private let page: Int
    private let size: CGSize
    let reader: InkNoteViewController
    private let closeButton = GlassButton(.close)
    let tabButton = GlassButton(.openTab)
    /// The tab button: the note, and the page shown here.
    var onOpenInTab: ((NoteDocument, Int) -> Void)?
    /// Gone (however it was closed).
    var onClosed: (() -> Void)?

    /// `window`: the window's size inside its safe area (the panel is a little smaller, so the
    /// note behind shows all round it and a tap there closes it).
    init(note: NoteDocument, page: Int, window: CGSize) {
        self.note = note
        self.page = page
        size = CGSize(width: max(window.width - 2 * Self.margin, 300), height: max(window.height - 2 * Self.margin, 300))
        reader = InkNoteViewController(note: note, state: nil, viewer: true)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .custom
        transitioningDelegate = PagePanelTransition.shared
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The space left around the panel (each side).
    static let margin: CGFloat = 40
    var panelSize: CGSize { size }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PagePanelStyle.background
        view.accessibilityIdentifier = "linkViewer"
        view.layer.cornerRadius = PagePanelStyle.cornerRadius
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        addChild(reader)
        view.addSubview(reader.view)
        reader.didMove(toParent: self)
        closeButton.accessibilityIdentifier = "linkViewerClose"
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        tabButton.accessibilityIdentifier = "linkViewerOpenTab"
        tabButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onOpenInTab?(self.note, self.reader.currentPageIndex)
        }, for: .touchUpInside)
        view.addSubview(closeButton)
        view.addSubview(tabButton)
        // The first page and the scroll bar start below the buttons (a little gap under them).
        reader.topCovered = Self.buttonsBottom + 8
        reader.whenReady { [weak self] in
            guard let self else { return }
            self.reader.showPage(self.page)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        reader.view.frame = view.bounds
        let side = PagePanelStyle.headerSide, mid = Self.buttonsMid
        closeButton.frame = CGRect(x: side - 22, y: mid - 22, width: 44, height: 44)
        tabButton.frame = CGRect(x: view.bounds.width - side - 22, y: mid - 22, width: 44, height: 44)
    }

    /// Tests: the × button in window points.
    var closeButtonFrameInWindow: CGRect { closeButton.convert(closeButton.bounds, to: nil) }

    /// The buttons' middle and bottom (from the panel's top).
    static let buttonsMid: CGFloat = 38
    static var buttonsBottom: CGFloat { buttonsMid + 22 }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onClosed?()
            onClosed = nil
        }
    }
}
