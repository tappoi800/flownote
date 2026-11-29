import UIKit

protocol LibraryViewControllerDelegate: AnyObject {
    func library(_ library: LibraryViewController, open url: URL, newTab: Bool)
    func library(_ library: LibraryViewController, openInNewWindow url: URL)
    func library(_ library: LibraryViewController, willDelete url: URL)
    func library(_ library: LibraryViewController, didRename url: URL)
}

/// The notes on this iPad (prototype look): list, new note (blank or from the bundled test PDF),
/// open, rename, delete. Long-press a note for "open in a new tab / window".
final class LibraryViewController: UITableViewController {
    weak var delegate: LibraryViewControllerDelegate?
    private var entries: [NoteLibrary.Entry] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ライブラリ"
        tableView.rowHeight = 96
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "note")
        navigationItem.leftBarButtonItems = [
            UIBarButtonItem(title: "白紙ノート", primaryAction: UIAction { [weak self] _ in self?.create(blank: true) }),
            UIBarButtonItem(title: "テストPDFから", primaryAction: UIAction { [weak self] _ in self?.create(blank: false) }),
            UIBarButtonItem(title: "PencilKit版", primaryAction: UIAction { [weak self] _ in self?.showPencilKit() }),
        ]
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    func reload() {
        entries = NoteLibrary.shared.list()
        if isViewLoaded { tableView.reloadData() }
    }

    private func create(blank: Bool) {
        do {
            let url: URL
            if blank {
                url = try NoteLibrary.shared.createBlank(title: "白紙ノート")
            } else {
                guard let pdf = NoteLibrary.bundledPDF else { return }
                url = try NoteLibrary.shared.create(title: "テストPDF", pdf: pdf)
            }
            reload()
            delegate?.library(self, open: url, newTab: true)
        } catch {
            alert("作成できませんでした", error.localizedDescription)
        }
    }

    private func showPencilKit() {
        let vc = PencilKitNoteViewController()
        let nav = UINavigationController(rootViewController: vc)
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak nav] _ in
            nav?.dismiss(animated: true)
        })
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    private func alert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: - Rename / delete

    private func rename(_ entry: NoteLibrary.Entry) {
        let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = entry.title }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak self, weak alert] _ in
            guard let self, let title = alert?.textFields?.first?.text, !title.isEmpty else { return }
            do {
                let url = try NoteLibrary.shared.rename(entry.url, to: title)
                self.reload()
                self.delegate?.library(self, didRename: url)
            } catch {
                self.alert("変更できませんでした", error.localizedDescription)
            }
        })
        present(alert, animated: true)
    }

    private func delete(_ entry: NoteLibrary.Entry) {
        let alert = UIAlertController(title: "「\(entry.title)」を削除しますか？",
                                      message: "このノートは完全に削除され、元に戻せません。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.delegate?.library(self, willDelete: entry.url)
            do {
                try NoteLibrary.shared.delete(entry.url)
            } catch {
                self.alert("削除できませんでした", error.localizedDescription)
            }
            self.reload()
        })
        present(alert, animated: true)
    }

    // MARK: - Table

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        entries.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "note", for: indexPath)
        let entry = entries[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = entry.title
        let date = DateFormatter.localizedString(from: entry.modified, dateStyle: .medium, timeStyle: .short)
        content.secondaryText = "\(entry.pageCount)ページ ・ \(date)"
        content.image = UIImage(contentsOfFile: entry.thumbnailURL.path) ?? UIImage(systemName: "doc")
        content.imageProperties.maximumSize = CGSize(width: 60, height: 84)
        content.imageProperties.reservedLayoutSize = CGSize(width: 60, height: 84)
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "note-\(entry.title)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        delegate?.library(self, open: entries[indexPath.row].url, newTab: false)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let entry = entries[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.delete(entry)
            done(false)
        }
        let rename = UIContextualAction(style: .normal, title: "名前変更") { [weak self] _, _, done in
            self?.rename(entry)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete, rename])
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        let entry = entries[indexPath.row]
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            return UIMenu(children: [
                UIAction(title: "新しいタブで開く", image: UIImage(systemName: "plus.square.on.square")) { _ in
                    self.delegate?.library(self, open: entry.url, newTab: true)
                },
                UIAction(title: "新しいウインドウで開く", image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                    self.delegate?.library(self, openInNewWindow: entry.url)
                },
                UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { _ in self.rename(entry) },
                UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self.delete(entry) },
            ])
        })
    }
}
