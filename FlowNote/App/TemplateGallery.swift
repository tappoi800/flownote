import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// "テンプレートから": every template as a picture, in the page list's panel and grid (the
/// built-in papers, then the user's own). A tap adds a page made from it where the add-page panel
/// said, and remembers it among the templates used last. "読み込む" at the top left makes a PDF
/// (its first page) or a picture into a template of one's own; their chevrons rename or delete
/// them. One's own templates stay on this device (`TemplateLibrary`); notes keep their own copy.
final class TemplateGalleryViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UIGestureRecognizerDelegate, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private let currentSize: CGSize
    private let onChoose: (TemplateLibrary.Item) -> Void
    private let header = UIView()
    private let importButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private var pictures: [UUID: UIImage] = [:]
    private var pictureWidth: CGFloat = 0
    private static let queue = DispatchQueue(label: "flownote.template-pictures", qos: .userInitiated)

    private var items: [TemplateLibrary.Item] { TemplateLibrary.shared.items }

    /// `currentSize`: the page on screen's size (papers are shown at it, as they would be added).
    init(currentSize: CGSize, onChoose: @escaping (TemplateLibrary.Item) -> Void) {
        self.currentSize = currentSize
        self.onChoose = onChoose
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .custom
        transitioningDelegate = PagePanelTransition.shared
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PagePanelStyle.background
        view.accessibilityIdentifier = "templateGallery"
        importButton.setImage(PagePanelStyle.icon("add-import"), for: .normal)
        importButton.tintColor = .black
        importButton.accessibilityLabel = "PDF・画像を読み込む"
        importButton.accessibilityIdentifier = "templateImport"
        importButton.menu = UIMenu(children: [
            UIAction(title: "ファイルから（PDF・画像）", image: UIImage(systemName: "folder")) { [weak self] _ in self?.pickFile() },
            UIAction(title: "写真から", image: UIImage(systemName: "photo")) { [weak self] _ in self?.pickPhoto() },
        ])
        importButton.showsMenuAsPrimaryAction = true
        titleLabel.text = "テンプレート"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
                             for: .normal)
        closeButton.tintColor = .black
        closeButton.accessibilityLabel = "閉じる"
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        for part in [importButton, titleLabel, closeButton] as [UIView] { header.addSubview(part) }
        view.addSubview(header)

        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.alwaysBounceVertical = true
        grid.register(PageGridCell.self, forCellWithReuseIdentifier: PageGridCell.id)
        grid.accessibilityIdentifier = "templateGrid"
        // Only a template's picture is pressed (as in the page list); its chevron keeps its own.
        grid.allowsSelection = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        grid.addGestureRecognizer(tap)
        view.addSubview(grid)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let side = PagePanelStyle.headerSide, mid = PagePanelStyle.headerHeight / 2
        header.frame = CGRect(x: 0, y: 0, width: w, height: PagePanelStyle.headerHeight)
        importButton.frame = CGRect(x: side - 22, y: mid - 22, width: 44, height: 44)
        closeButton.frame = CGRect(x: w - side - 22, y: mid - 22, width: 44, height: 44)
        titleLabel.frame = CGRect(x: 90, y: mid - 12, width: w - 180, height: 24)
        let gridFrame = CGRect(x: 0, y: PagePanelStyle.headerHeight, width: w, height: view.bounds.height - PagePanelStyle.headerHeight)
        if grid.frame != gridFrame {
            grid.frame = gridFrame
            grid.collectionViewLayout.invalidateLayout()
        }
    }

    /// The size a page made from `item` gets (the size its picture is drawn at).
    private func size(of item: TemplateLibrary.Item) -> CGSize {
        TemplateLibrary.shared.pageSize(of: item, current: currentSize)
    }

    // MARK: Grid

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PageGridCell.id, for: indexPath) as! PageGridCell
        let item = items[indexPath.item]
        cell.pageID = item.id
        cell.pageSize = size(of: item)
        cell.number.text = item.name
        cell.number.font = .systemFont(ofSize: 13)
        cell.wideLabel = true
        cell.check.isHidden = true
        cell.restore.isHidden = true
        let own = !TemplateLibrary.builtIn.contains { $0.id == item.id }
        cell.chevron.isHidden = !own
        cell.chevron.addAction(UIAction(identifier: .init("menu")) { [weak self, weak cell] _ in
            guard let self, let chevron = cell?.chevron else { return }
            self.showMenu(for: item, from: chevron)
        }, for: .touchUpInside)
        cell.accessibilityIdentifier = "template.\(item.name)"
        cell.setNeedsLayout()
        picture(of: item, width: PageGridCell.fit(size(of: item), in: CGSize(width: cellWidth, height: PageGridCell.boxHeight(width: cellWidth))).width) { [weak cell] image in
            guard let cell, cell.pageID == item.id else { return }
            cell.picture.image = image
        }
        return cell
    }

    private var cellWidth: CGFloat { PagePanelStyle.grid(width: grid.bounds.width).box.width }

    private func picture(of item: TemplateLibrary.Item, width: CGFloat, done: @escaping (UIImage?) -> Void) {
        if width != pictureWidth {
            pictureWidth = width
            pictures.removeAll()
        }
        if let image = pictures[item.id] { return done(image) }
        let size = size(of: item)
        let page = NotePage(id: item.id, width: Double(size.width), height: Double(size.height), background: .template(item.id), ink: nil)
        let paper = item.paper, pdf = TemplateLibrary.shared.pdfPage(of: item)
        Self.queue.async {
            let image = NoteThumbnail.image(page: page, paper: paper, pdf: pdf, fitPDF: true, overlay: nil, ink: [],
                                            unitWidth: Double(size.width), width: width)
            DispatchQueue.main.async { [weak self] in
                self?.pictures[item.id] = image
                done(image)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let grid = PagePanelStyle.grid(width: collectionView.bounds.width)
        return CGSize(width: grid.box.width, height: grid.rowPitch)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        insetForSectionAt section: Int) -> UIEdgeInsets {
        let grid = PagePanelStyle.grid(width: collectionView.bounds.width)
        return UIEdgeInsets(top: 20, left: grid.side, bottom: 30, right: grid.side)
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        PagePanelStyle.grid(width: collectionView.bounds.width).gap - 1
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat { 0 }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if let item = template(at: gesture.location(in: grid)) { choose(item) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let v = view, v !== grid {
            if v is UIControl { return false }
            view = v.superview
        }
        return true
    }

    /// Makes a page from `item` (the panel closes first).
    func choose(_ item: TemplateLibrary.Item) {
        RecentTemplates.shared.record(item.id)
        let run = onChoose
        dismiss(animated: true) { run(item) }
    }

    /// The template whose picture is at `point` in the grid (nil elsewhere: margins, gaps, names).
    func template(at point: CGPoint) -> TemplateLibrary.Item? {
        for cell in grid.visibleCells {
            guard let cell = cell as? PageGridCell, cell.picture.convert(cell.picture.bounds, to: grid).contains(point),
                  let path = grid.indexPath(for: cell), items.indices.contains(path.item) else { continue }
            return items[path.item]
        }
        return nil
    }

    // MARK: One's own templates

    private func showMenu(for item: TemplateLibrary.Item, from chevron: UIView) {
        PageMenu.show([
            PageMenu.Item(title: "名前を変更", icon: "pencil") { [weak self] in self?.rename(item) },
            PageMenu.Item(title: "削除", icon: "page-trash", destructive: true) { [weak self] in self?.delete(item) },
        ], from: chevron, by: self)
    }

    private func rename(_ item: TemplateLibrary.Item) {
        let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = item.name }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak self, weak alert] _ in
            guard let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
            try? TemplateLibrary.shared.rename(item.id, to: name)
            self?.grid.reloadData()
        })
        present(alert, animated: true)
    }

    private func delete(_ item: TemplateLibrary.Item) {
        present(ConfirmDialog(title: "「\(item.name)」を削除しますか？", message: "このテンプレートを使ったページはそのまま残ります。",
                              action: "削除") { [weak self] in
            try? TemplateLibrary.shared.delete(item.id)  // notes keep their own copy
            self?.pictures[item.id] = nil
            self?.grid.reloadData()
        }, animated: true)
    }

    private func pickFile() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf, .image], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        present(picker, animated: true)
    }

    private func pickPhoto() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
        let name = provider.suggestedName ?? "写真"
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            let image = (object as? UIImage)?.preparingForDisplay()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let image else { return self.failed("写真を読めません") }
                do { try TemplateLibrary.shared.importImage(image, name: name) } catch { self.failed(error.localizedDescription) }
                self.added()
            }
        }
    }

    /// The picked files (copies in the app's inbox) are read in the background.
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let files = urls.map { url -> (name: String, pdf: Data?, image: UIImage?) in
                let name = url.deletingPathExtension().lastPathComponent
                if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
                    return (name, try? Data(contentsOf: url), nil)
                }
                return (name, nil, UIImage(contentsOfFile: url.path)?.preparingForDisplay())
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for file in files {
                    do {
                        if let pdf = file.pdf {
                            try TemplateLibrary.shared.importPDF(pdf, name: file.name)
                        } else if let image = file.image {
                            try TemplateLibrary.shared.importImage(image, name: file.name)
                        } else {
                            throw NoteFileError.io("「\(file.name)」を読めません")
                        }
                    } catch {
                        self.failed(error.localizedDescription)
                    }
                }
                self.added()
            }
        }
    }

    /// A template was added: the list shows it (at the end), scrolled to it.
    private func added() {
        grid.reloadData()
        guard !items.isEmpty else { return }
        grid.layoutIfNeeded()
        grid.scrollToItem(at: IndexPath(item: items.count - 1, section: 0), at: .bottom, animated: true)
    }

    private func failed(_ message: String) {
        present(ConfirmDialog(title: "テンプレートを追加できませんでした", message: message, action: nil), animated: true)
    }
}
