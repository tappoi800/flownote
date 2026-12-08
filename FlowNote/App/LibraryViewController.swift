import UIKit
import UniformTypeIdentifiers

protocol LibraryViewControllerDelegate: AnyObject {
    func library(_ library: LibraryViewController, open url: URL, newTab: Bool)
    func library(_ library: LibraryViewController, openInNewWindow url: URL)
    func library(_ library: LibraryViewController, willDelete url: URL)
    func library(_ library: LibraryViewController, didRename url: URL)
    func library(_ library: LibraryViewController, importPDFAsNewNote url: URL)
    func library(_ library: LibraryViewController, share url: URL, from view: UIView?)
    func libraryOpensSearch(_ library: LibraryViewController)
}

/// The notes on this iPad (prototype look): list, new note (blank or from the bundled test PDF),
/// open, rename, delete. Long-press a note for "open in a new tab / window".
final class LibraryViewController: UITableViewController, UIDocumentPickerDelegate {
    weak var delegate: LibraryViewControllerDelegate?
    private var entries: [NoteLibrary.Entry] = []
    private var libraryObserver: NSObjectProtocol?

    deinit {
        if let libraryObserver { NotificationCenter.default.removeObserver(libraryObserver) }
        if let storageObserver { NotificationCenter.default.removeObserver(storageObserver) }
        if let importObserver { NotificationCenter.default.removeObserver(importObserver) }
    }

    private func create(template item: TemplateLibrary.Item) {
        NoteLibrary.shared.createBlank(title: "ノート", template: TemplateLibrary.shared.noteTemplate(item)) { [weak self] result in
            self?.created(result)
        }
    }

    private func created(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            reload()
            delegate?.library(self, open: url, newTab: true)
        case .failure(let error):
            alert("作成できませんでした", error.localizedDescription)
        }
    }

    private func pickPDF() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let goodnotes = urls.filter { $0.pathExtension.lowercased() == "goodnotes" }
        GoodnotesImporter.shared.importFiles(goodnotes)
        let notes = urls.filter { $0.pathExtension.lowercased() == NoteFormat.archiveExtension }
        importNotes(notes, failures: [])
        for url in urls where url.pathExtension.lowercased() == "pdf" { delegate?.library(self, importPDFAsNewNote: url) }
    }

    /// FlowNote notes (`.flownotez`, several at once): each becomes a new note in the library
    /// (named as the note inside, a number after it when the name is taken), one after another.
    private func importNotes(_ urls: [URL], failures: [String]) {
        guard let url = urls.first else {
            if !failures.isEmpty { alert("読み込めませんでした", failures.joined(separator: "\n")) }
            return
        }
        NoteLibrary.shared.importFile(url) { [weak self] result in
            var failures = failures
            if case .failure(let error) = result {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            self?.reload()
            self?.importNotes(Array(urls.dropFirst()), failures: failures)
        }
    }

    /// The `.flownotez` file type (declared by the app).
    static let archiveType = UTType(NoteFormat.archiveTypeIdentifier)
        ?? UTType(filenameExtension: NoteFormat.archiveExtension) ?? .data

    private func pickNotes() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [Self.archiveType], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    /// Goodnotes notes (several at once): copied in by the picker, then imported in the background.
    private func pickGoodnotes() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [GoodnotesImporter.fileType], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ライブラリ"
        tableView.rowHeight = 96
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "note")
        let newNote = UIBarButtonItem(title: "新規ノート", menu: UIMenu(children: [UIDeferredMenuElement.uncached { completion in
            completion(TemplateLibrary.shared.items.map { item in
                UIAction(title: item.name) { [weak self] _ in self?.create(template: item) }
            })
        }]))
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .search, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.libraryOpensSearch(self)
        })
        // Viewing only (iPhone): the notes, search and settings; nothing that writes.
        let settings = UIBarButtonItem(title: "設定", primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(SettingsViewController(style: .insetGrouped), animated: true)
        })
        navigationItem.leftBarButtonItems = CloudStorage.viewingOnly ? [settings] : [
            newNote,
            UIBarButtonItem(title: "テストPDFから", primaryAction: UIAction { [weak self] _ in self?.create(blank: false) }),
            UIBarButtonItem(title: "PDFを取り込む", primaryAction: UIAction { [weak self] _ in self?.pickPDF() }),
            UIBarButtonItem(title: "Goodnotesから取り込む", primaryAction: UIAction { [weak self] _ in self?.pickGoodnotes() }),
            UIBarButtonItem(title: "FlowNoteを読み込む", primaryAction: UIAction { [weak self] _ in self?.pickNotes() }),
            UIBarButtonItem(title: "テンプレート", primaryAction: UIAction { [weak self] _ in
                self?.navigationController?.pushViewController(TemplatesViewController(style: .insetGrouped), animated: true)
            }),
            UIBarButtonItem(title: "最近削除した項目", primaryAction: UIAction { [weak self] _ in
                self?.navigationController?.pushViewController(TrashViewController(style: .insetGrouped), animated: true)
            }),
            UIBarButtonItem(title: "PencilKit版", primaryAction: UIAction { [weak self] _ in self?.showPencilKit() }),
            settings,
        ]
        // The Files app (or another window) changed the library.
        libraryObserver = NotificationCenter.default.addObserver(forName: .flowNoteLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
        storageObserver = NotificationCenter.default.addObserver(forName: .flowNoteStorageChanged, object: nil, queue: .main) { [weak self] _ in
            self?.showStorageState()
        }
        importObserver = NotificationCenter.default.addObserver(forName: .flowNoteImportChanged, object: nil, queue: .main) { [weak self] _ in
            self?.showStorageState()
            self?.showImportResultsIfDone()
        }
        showStorageState()
        reload()
    }

    private var storageObserver: NSObjectProtocol?
    private var importObserver: NSObjectProtocol?

    /// When every file is imported: what came in, and what could not (page by page). Only while
    /// the library is on screen (not over a note being written in); otherwise when it comes back.
    private func showImportResultsIfDone() {
        guard GoodnotesImporter.shared.state == nil, isViewLoaded, view.window != nil, presentedViewController == nil,
              !GoodnotesImporter.shared.outcomes.isEmpty else { return }
        let outcomes = GoodnotesImporter.shared.takeOutcomes()
        guard !outcomes.isEmpty else { return }
        reload()
        let results = ImportResultsViewController(outcomes: outcomes)
        present(UINavigationController(rootViewController: results), animated: true)
    }

    /// Where the notes are (iCloud Drive or this device), and whether they are being moved.
    private func showStorageState() {
        let storage = CloudStorage.shared
        if let state = GoodnotesImporter.shared.state {
            let pages = state.pages > 0 ? "（\(state.page)/\(state.pages)ページ）" : ""
            navigationItem.prompt = "Goodnotesから取り込み中：\(state.fileIndex)/\(state.fileCount)「\(state.file)」\(pages)"
        } else if storage.migrating {
            navigationItem.prompt = "このiPadのノートをiCloud Driveへ移しています…"
        } else if storage.location == nil {
            navigationItem.prompt = nil
        } else {
            navigationItem.prompt = storage.location?.isCloud == true ? "iCloud Drive" : "\(CloudStorage.deviceName)内（iCloud Driveはオフ）"
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showImportResultsIfDone()
    }

    /// Shows the list as last read at once, and reads it again in the background.
    func reload() {
        entries = NoteLibrary.shared.entries
        if isViewLoaded { tableView.reloadData() }
        NoteLibrary.shared.refreshList { [weak self] entries in
            guard let self else { return }
            self.entries = entries
            if self.isViewLoaded { self.tableView.reloadData() }
        }
    }

    private func create(blank: Bool) {
        if blank {
            NoteLibrary.shared.createBlank(title: "白紙ノート") { [weak self] in self?.created($0) }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let pdf = NoteLibrary.bundledPDF else { return }
            DispatchQueue.main.async {
                NoteLibrary.shared.create(title: "テストPDF", pdf: pdf) { [weak self] in self?.created($0) }
            }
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
            NoteLibrary.shared.rename(entry.url, to: title) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let url):
                    self.reload()
                    self.delegate?.library(self, didRename: url)
                case .failure(let error):
                    self.alert("変更できませんでした", error.localizedDescription)
                }
            }
        })
        present(alert, animated: true)
    }

    private func delete(_ entry: NoteLibrary.Entry) {
        let alert = UIAlertController(title: "「\(entry.title)」を削除しますか？",
                                      message: "「最近削除した項目」に移します。30日以内なら元に戻せます。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.delegate?.library(self, willDelete: entry.url)
            NoteLibrary.shared.delete(entry.url) { [weak self] result in
                if case .failure(let error) = result { self?.alert("削除できませんでした", error.localizedDescription) }
                self?.reload()
            }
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
        var detail = entry.id == nil ? "iCloudから読み込み中…" : "\(entry.pageCount)ページ ・ \(date)"
        switch CloudWatcher.shared.states[NoteLibrary.key(entry.url)] {
        case .synced?: detail += " ・ 同期済み"
        case .syncing?: detail += " ・ 同期中"
        case .cloudOnly?: detail += " ・ クラウドにだけある"
        case nil: break
        }
        content.secondaryText = detail
        content.image = entry.thumbnail ?? UIImage(systemName: "doc")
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
        guard !CloudStorage.viewingOnly else { return UISwipeActionsConfiguration(actions: []) }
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
            if CloudStorage.viewingOnly {
                return UIMenu(children: [
                    UIAction(title: "新しいタブで開く", image: UIImage(systemName: "plus.square.on.square")) { _ in
                        self.delegate?.library(self, open: entry.url, newTab: true)
                    },
                ])
            }
            return UIMenu(children: [
                UIAction(title: "新しいタブで開く", image: UIImage(systemName: "plus.square.on.square")) { _ in
                    self.delegate?.library(self, open: entry.url, newTab: true)
                },
                UIAction(title: "新しいウインドウで開く", image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                    self.delegate?.library(self, openInNewWindow: entry.url)
                },
                UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { _ in self.rename(entry) },
                UIAction(title: "取り込み結果（Goodnotes）", image: UIImage(systemName: "list.bullet.rectangle")) { _ in
                    ImportResultsViewController.loadReport(of: entry.url) { [weak self] report in
                        guard let self else { return }
                        guard let report else {
                            return self.alert("取り込み結果はありません", "このノートはGoodnotesから取り込んだものではありません。")
                        }
                        let results = ImportResultsViewController(title: entry.title, report: report)
                        self.present(UINavigationController(rootViewController: results), animated: true)
                    }
                },
                UIAction(title: "書き出し（.flownotez）", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    NoteLibrary.shared.exportArchive(entry.url) { [weak self] result in
                        guard let self else { return }
                        switch result {
                        case .success(let file):
                            self.delegate?.library(self, share: file, from: self.tableView.cellForRow(at: indexPath))
                        case .failure(let error):
                            self.alert("書き出せませんでした", error.localizedDescription)
                        }
                    }
                },
                UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self.delete(entry) },
            ])
        })
    }
}
