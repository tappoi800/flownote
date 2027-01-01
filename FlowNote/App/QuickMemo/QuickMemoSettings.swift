import UIKit

/// 設定 → クイックメモ.
final class QuickMemoSettingsViewController: UITableViewController {
    private enum Part { case mode, span, paper }
    private var parts: [Part] { QuickMemo.mode == .new ? [.mode, .span, .paper] : [.mode, .paper] }
    private let pictures = TemplatePictures()
    private var paperPicture: (id: UUID, image: UIImage)?
    private var observer: NSObjectProtocol?
    private static let pictureWidth: CGFloat = 36

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = QuickMemo.name
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        observer = NotificationCenter.default.addObserver(forName: TemplateLibrary.changed, object: TemplateLibrary.shared,
                                                          queue: .main) { [weak self] _ in self?.tableView.reloadData() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { parts.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch parts[section] {
        case .mode: return QuickMemo.Mode.allCases.count
        case .span: return QuickMemo.Span.allCases.count
        case .paper: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch parts[section] {
        case .mode: return "開き方"
        case .span: return "続きを開く時間"
        case .paper: return "用紙"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch parts[section] {
        case .mode: return nil
        case .span: return "最後に書いてからこの時間のうちは、同じメモの続きを開きます。"
        case .paper: return "次に作るメモから使います。もうあるメモの紙は変わりません。"
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        switch parts[indexPath.section] {
        case .mode:
            let mode = QuickMemo.Mode.allCases[indexPath.row]
            content.text = mode.title
            cell.accessoryType = mode == QuickMemo.mode ? .checkmark : .none
            cell.accessibilityIdentifier = "quickMemo.mode.\(mode.rawValue)"
        case .span:
            let span = QuickMemo.Span.allCases[indexPath.row]
            content.text = span.title
            cell.accessoryType = span == QuickMemo.span ? .checkmark : .none
            cell.accessibilityIdentifier = "quickMemo.span.\(span.rawValue)"
        case .paper:
            let paper = QuickMemo.paper
            content.text = paper.name
            content.imageProperties.reservedLayoutSize = CGSize(width: Self.pictureWidth, height: 52)
            if let paperPicture, paperPicture.id == paper.id {
                content.image = paperPicture.image
            } else {
                showPicture(of: paper)
            }
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "quickMemo.paper"
        }
        cell.contentConfiguration = content
        return cell
    }

    /// The paper's small picture, with an edge (it may be white all over), shown once it is drawn.
    private func showPicture(of paper: TemplateLibrary.Item) {
        pictures.picture(of: paper, in: .shared, width: Self.pictureWidth) { [weak self] image in
            guard let image else { return }
            let bounds = CGRect(origin: .zero, size: image.size)
            let framed = UIGraphicsImageRenderer(bounds: bounds).image { _ in
                image.draw(in: bounds)
                UIColor(white: 0.75, alpha: 1).setStroke()
                let edge = UIBezierPath(rect: bounds.insetBy(dx: 0.25, dy: 0.25))
                edge.lineWidth = 0.5
                edge.stroke()
            }
            DispatchQueue.main.async {
                guard let self, QuickMemo.paper.id == paper.id, self.paperPicture?.id != paper.id else { return }
                self.paperPicture = (paper.id, framed)
                self.tableView.reloadData()
            }
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        switch parts[indexPath.section] {
        case .mode: QuickMemo.mode = QuickMemo.Mode.allCases[indexPath.row]
        case .span: QuickMemo.span = QuickMemo.Span.allCases[indexPath.row]
        case .paper:
            tableView.deselectRow(at: indexPath, animated: true)
            navigationController?.pushViewController(QuickMemoPaperViewController(), animated: true)
            return
        }
        tableView.reloadData()
    }
}

/// 設定 → クイックメモ → 用紙: the new-note screen's list of papers (the built-in ones, then one's
/// own), the chosen one with its ring.
final class QuickMemoPaperViewController: UICollectionViewController, UICollectionViewDelegateFlowLayout {
    private let pictures = TemplatePictures()
    private var observer: NSObjectProtocol?
    private var items: [TemplateLibrary.Item] { TemplateLibrary.shared.items }

    init() { super.init(collectionViewLayout: UICollectionViewFlowLayout()) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "用紙"
        navigationItem.largeTitleDisplayMode = .never
        // (As on the new-note screen: the names are black.)
        overrideUserInterfaceStyle = .light
        collectionView.backgroundColor = .white
        collectionView.alwaysBounceVertical = true
        collectionView.register(TemplateCell.self, forCellWithReuseIdentifier: TemplateCell.id)
        collectionView.accessibilityIdentifier = "quickMemo.papers"
        observer = NotificationCenter.default.addObserver(forName: TemplateLibrary.changed, object: TemplateLibrary.shared,
                                                          queue: .main) { [weak self] _ in self?.collectionView.reloadData() }
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TemplateCell.id, for: indexPath) as! TemplateCell
        let item = items[indexPath.item]
        cell.itemID = item.id
        cell.label.text = item.name
        cell.chosen = item.id == QuickMemo.paper.id
        cell.accessibilityLabel = item.name
        cell.accessibilityIdentifier = "quickMemo.paper.\(item.name)"
        cell.picture.image = nil
        pictures.picture(of: item, in: .shared, width: NewNoteViewController.thumb.width) { [weak cell] image in
            guard let cell, cell.itemID == item.id else { return }
            cell.picture.image = image
        }
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        QuickMemo.paper = items[indexPath.item]
        collectionView.reloadData()
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let thumb = NewNoteViewController.thumb
        return CGSize(width: thumb.width, height: thumb.height + NewNoteViewController.thumbLabelCentre + 12)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        insetForSectionAt section: Int) -> UIEdgeInsets {
        let side = NewNoteViewController.gridSide
        return UIEdgeInsets(top: side, left: side, bottom: 30, right: side)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat { NewNoteViewController.gridGap }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat { NewNoteViewController.rowGap }
}
