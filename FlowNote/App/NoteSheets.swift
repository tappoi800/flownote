import UIKit
import UniformTypeIdentifiers

/// Page list (prototype): thumbnails; drag to reorder, swipe to duplicate or delete, tap to go there.
final class PageListViewController: UITableViewController {
    private let note: NoteDocument
    private let onSelect: (Int) -> Void

    init(note: NoteDocument, onSelect: @escaping (Int) -> Void) {
        self.note = note
        self.onSelect = onSelect
        super.init(style: .plain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ページ"
        tableView.rowHeight = 130
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "page")
        tableView.setEditing(true, animated: false)
        tableView.allowsSelectionDuringEditing = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { note.pageCount }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "page", for: indexPath)
        let i = indexPath.row
        let page = note.toc.pages[i]
        var content = cell.defaultContentConfiguration()
        content.text = "\(i + 1)"
        content.secondaryText = "\(Int(page.width)) × \(Int(page.height))"
        // Ink not in memory is read in the background; the row is drawn again when it is in.
        let ink = note.cachedInk(i)
        if ink == nil {
            let id = page.id
            note.loadInk(i) { [weak self] in
                guard let self, let row = self.note.toc.pages.firstIndex(where: { $0.id == id }) else { return }
                self.tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
            }
        }
        content.image = NoteThumbnail.image(page: page, paper: note.paper(i), pdf: note.pdfPage(i), fitPDF: note.fitsPDF(i),
                                            overlay: note.overlayPage(i),
                                            ink: ink ?? [], unitWidth: note.toc.unitWidth, width: 80)
        content.imageProperties.maximumSize = CGSize(width: 80, height: 113)
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }
    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { true }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        note.movePage(from: source.row, to: destination.row)
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        onSelect(indexPath.row)
        dismiss(animated: true)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let i = indexPath.row
        let duplicate = UIContextualAction(style: .normal, title: "複製") { [weak self] _, _, done in
            // Its ink is read first (in the background) if it is not in memory.
            self?.note.loadInk(i) {
                self?.note.duplicatePage(i)
                self?.tableView.reloadData()
            }
            done(true)
        }
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            guard let self, self.note.pageCount > 1 else { return done(false) }
            let alert = UIAlertController(title: "\(i + 1)ページ目を削除しますか？", message: "ページの削除は取り消せません。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            alert.addAction(UIAlertAction(title: "削除", style: .destructive) { _ in
                // Its ink (kept for undo) is read first, in the background, if it is not in memory.
                self.note.loadInk(i) {
                    self.note.deletePage(i)
                    self.tableView.reloadData()
                }
            })
            self.present(alert, animated: true)
            done(false)
        }
        return UISwipeActionsConfiguration(actions: [delete, duplicate])
    }
}

/// The template collection (prototype): built-in papers and the user's own (from a PDF or an image).
final class TemplatesViewController: UITableViewController, UIDocumentPickerDelegate {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "テンプレート"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "template")
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "PDF・画像から追加", primaryAction: UIAction { [weak self] _ in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf, .image], asCopy: true)
            picker.delegate = self
            self?.present(picker, animated: true)
        })
    }

    private var items: [TemplateLibrary.Item] { TemplateLibrary.shared.items }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "template", for: indexPath)
        let item = items[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = item.name
        content.secondaryText = item.file == nil ? "設定値で描く紙" : "PDFテンプレート"
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let item = items[indexPath.row]
        guard !TemplateLibrary.builtIn.contains(where: { $0.id == item.id }) else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            try? TemplateLibrary.shared.delete(item.id)  // notes keep their own copy
            self?.tableView.reloadData()
            done(true)
        }
        let rename = UIContextualAction(style: .normal, title: "名前変更") { [weak self] _, _, done in
            let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
            alert.addTextField { $0.text = item.name }
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak alert] _ in
                guard let name = alert?.textFields?.first?.text, !name.isEmpty else { return }
                try? TemplateLibrary.shared.rename(item.id, to: name)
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
                            try TemplateLibrary.shared.importPDF(pdf, name: file.name)
                        } else if let image = file.image {
                            try TemplateLibrary.shared.importImage(image, name: file.name)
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
