import UIKit
import UniformTypeIdentifiers

/// A template collection (prototype): the papers (or the covers for new notes) built in and the
/// user's own (from a PDF or an image), kept on this device. 「PDF・画像から追加」 is the first
/// row (and the bar's button). The list is read again when the collection has been read in
/// (it is read in the background the first time it is used) or changed.
final class TemplatesViewController: UITableViewController, UIDocumentPickerDelegate {
    private let library: TemplateLibrary
    private let heading: String
    private var observer: NSObjectProtocol?

    init(library: TemplateLibrary = .shared, title: String = "テンプレート") {
        self.library = library
        self.heading = title
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = heading
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "template")
        let add = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction(title: "PDF・画像から追加") { [weak self] _ in
            self?.pick()
        })
        add.accessibilityIdentifier = "templates.add.bar"
        navigationItem.rightBarButtonItem = add
        observer = NotificationCenter.default.addObserver(forName: TemplateLibrary.changed, object: library, queue: .main) { [weak self] _ in
            self?.tableView.reloadData()
        }
    }

    deinit {
        observer.map(NotificationCenter.default.removeObserver)
    }

    private func pick() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf, .image], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        present(picker, animated: true)
    }

    private var items: [TemplateLibrary.Item] { library.items }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : items.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? "PDFは1ページ目を使います。この端末の中だけに保存します。" : nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 { pick() }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "template", for: indexPath)
        var content = cell.defaultContentConfiguration()
        guard indexPath.section == 1 else {
            content.text = "PDF・画像から追加"
            content.image = UIImage(systemName: "plus.circle")
            content.textProperties.color = .systemBlue
            cell.contentConfiguration = content
            cell.accessibilityIdentifier = "templates.add"
            return cell
        }
        cell.accessibilityIdentifier = nil
        let item = items[indexPath.row]
        content.text = item.name
        content.secondaryText = item.file != nil ? "PDFテンプレート" : item.color != nil ? "単色の表紙"
            : item.paper != nil ? "設定値で描く紙" : nil
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 1 else { return nil }
        let item = items[indexPath.row]
        guard !library.isBuiltIn(item) else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            try? self?.library.delete(item.id)  // notes keep their own copy
            self?.tableView.reloadData()
            done(true)
        }
        let rename = UIContextualAction(style: .normal, title: "名前変更") { [weak self] _, _, done in
            let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
            alert.addTextField { $0.text = item.name }
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak alert] _ in
                guard let name = alert?.textFields?.first?.text, !name.isEmpty else { return }
                try? self?.library.rename(item.id, to: name)
                self?.tableView.reloadData()
            })
            self?.present(alert, animated: true)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete, rename])
    }

    /// The picked files (copies in the app's inbox) are moved to a folder of our own before this
    /// returns, then read in the background. An image is drawn as it is when it cannot be
    /// prepared for display (some pixel formats); every file that could not be added is listed
    /// in one alert.
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("templates-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = urls.map { url -> URL in
            let target = folder.appendingPathComponent(url.lastPathComponent)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if (try? FileManager.default.moveItem(at: url, to: target)) != nil || (try? FileManager.default.copyItem(at: url, to: target)) != nil {
                return target
            }
            return url
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let files = kept.map { url -> (name: String, pdf: Data?, image: UIImage?) in
                let name = url.deletingPathExtension().lastPathComponent
                if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
                    return (name, try? Data(contentsOf: url), nil)
                }
                let image = UIImage(contentsOfFile: url.path) ?? (try? Data(contentsOf: url)).flatMap(UIImage.init(data:))
                return (name, nil, image.map { $0.preparingForDisplay() ?? $0 })
            }
            try? FileManager.default.removeItem(at: folder)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var failed: [String] = []
                for file in files {
                    do {
                        if let pdf = file.pdf {
                            try self.library.importPDF(pdf, name: file.name)
                        } else if let image = file.image {
                            try self.library.importImage(image, name: file.name)
                        } else {
                            throw NoteFileError.io("読めません")
                        }
                    } catch {
                        failed.append("\(file.name)：\(error.localizedDescription)")
                    }
                }
                self.tableView.reloadData()
                guard !failed.isEmpty else { return }
                let alert = UIAlertController(title: "追加できませんでした", message: failed.joined(separator: "\n"), preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(alert, animated: true)
            }
        }
    }
}

/// Recently deleted notes (prototype): restore, or delete for good. Kept 30 days.
final class TrashViewController: UITableViewController {
    private var entries: [NoteLibrary.TrashEntry] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "最近削除した項目"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "trash")
        reload()
    }

    private func reload() {
        NoteLibrary.shared.trashed { [weak self] entries in
            self?.entries = entries
            self?.tableView.reloadData()
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "trash", for: indexPath)
        let entry = entries[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = entry.title
        let left = max(0, Int(NoteLibrary.trashDays - Date().timeIntervalSince(entry.deleted) / 86_400))
        content.secondaryText = "あと\(left)日で完全に削除"
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let entry = entries[indexPath.row]
        let restore = UIContextualAction(style: .normal, title: "元に戻す") { [weak self] _, _, done in
            NoteLibrary.shared.restore(entry) { _ in self?.reload() }
            done(true)
        }
        let delete = UIContextualAction(style: .destructive, title: "完全に削除") { [weak self] _, _, done in
            let alert = UIAlertController(title: "「\(entry.title)」を完全に削除しますか？", message: "元に戻せません。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            alert.addAction(UIAlertAction(title: "完全に削除", style: .destructive) { _ in
                NoteLibrary.shared.deleteForever(entry) { _ in self?.reload() }
            })
            self?.present(alert, animated: true)
            done(false)
        }
        return UISwipeActionsConfiguration(actions: [delete, restore])
    }
}
