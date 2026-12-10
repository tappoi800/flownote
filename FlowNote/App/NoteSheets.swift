import UIKit
import UniformTypeIdentifiers

/// A template collection (prototype): the papers (or the covers for new notes) built in and the
/// user's own (from a PDF or an image), kept on this device.
final class TemplatesViewController: UITableViewController, UIDocumentPickerDelegate {
    private let library: TemplateLibrary
    private let heading: String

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
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "PDF・画像から追加", primaryAction: UIAction { [weak self] _ in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf, .image], asCopy: true)
            picker.delegate = self
            self?.present(picker, animated: true)
        })
    }

    private var items: [TemplateLibrary.Item] { library.items }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "template", for: indexPath)
        let item = items[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = item.name
        content.secondaryText = item.file != nil ? "PDFテンプレート" : item.color != nil ? "単色の表紙"
            : item.paper != nil ? "設定値で描く紙" : nil
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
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
                            try self.library.importPDF(pdf, name: file.name)
                        } else if let image = file.image {
                            try self.library.importImage(image, name: file.name)
                        } else {
                            throw NoteFileError.io("読めません")
                        }
                    } catch {
                        let alert = UIAlertController(title: "追加できませんでした", message: error.localizedDescription, preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "OK", style: .default))
                        self.present(alert, animated: true)
                    }
                }
                self.tableView.reloadData()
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
