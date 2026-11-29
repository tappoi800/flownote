import UIKit

/// Search (prototype UI): in the open note, or in every note of the library (names and
/// contents). The search runs off the main thread on the index and is refreshed as indexing
/// goes on.
final class SearchViewController: UITableViewController, UISearchBarDelegate {
    enum Scope {
        case note(NoteDocument)
        case library
    }

    private let scope: Scope
    private let searchBar = UISearchBar()
    private var hits: [NoteSearch.Hit] = []
    private var notes: [NoteSearch.NoteResult] = []
    private var generation = 0
    private static let queue = DispatchQueue(label: "flownote.search", qos: .userInitiated)
    /// A hit was chosen in the note (all hits, the chosen one).
    var onSelectHit: (([NoteSearch.Hit], Int) -> Void)?
    /// A note was chosen in the library (its hits, the chosen one; none for a name match).
    var onSelectNote: ((URL, [NoteSearch.Hit], Int?) -> Void)?

    init(scope: Scope) {
        self.scope = scope
        super.init(style: .plain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if case .note = scope { title = "ノート内を検索" } else { title = "すべてのノートを検索" }
        searchBar.placeholder = "検索"
        searchBar.delegate = self
        searchBar.sizeToFit()
        tableView.tableHeaderView = searchBar
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "hit")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        SearchIndexer.shared.onProgress = { [weak self] _ in self?.run() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchBar.becomeFirstResponder()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        run()
    }

    private func run() {
        generation += 1
        let mine = generation
        let query = searchBar.text ?? ""
        switch scope {
        case .note(let note):
            let toc = note.toc
            Self.queue.async {
                let found = NoteSearch.search(query, toc: toc)
                DispatchQueue.main.async {
                    guard mine == self.generation else { return }
                    self.hits = found
                    self.tableView.reloadData()
                }
            }
        case .library:
            Self.queue.async {
                let found = NoteSearch.searchLibrary(query, library: NoteLibrary.shared)
                DispatchQueue.main.async {
                    guard mine == self.generation else { return }
                    self.notes = found
                    self.tableView.reloadData()
                }
            }
        }
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        if case .library = scope { return notes.count }
        return 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard case .library = scope else { return hits.isEmpty ? nil : "\(hits.count)件" }
        let note = notes[section]
        return note.titleMatches ? "\(note.title)（名前に一致）" : note.title
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if case .library = scope { return max(notes[section].hits.count, 1) }
        return hits.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "hit", for: indexPath)
        var content = cell.defaultContentConfiguration()
        let hit: NoteSearch.Hit?
        if case .library = scope {
            let note = notes[indexPath.section]
            hit = note.hits.indices.contains(indexPath.row) ? note.hits[indexPath.row] : nil
        } else {
            hit = hits[indexPath.row]
        }
        if let hit {
            content.text = "\(hit.pageIndex + 1)ページ" + (hit.source == "ocr" ? "（文字認識）" : "")
            content.secondaryText = hit.snippet
        } else {
            content.text = "ノートを開く"
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        dismiss(animated: true)
        if case .library = scope {
            let note = notes[indexPath.section]
            onSelectNote?(note.url, note.hits, note.hits.indices.contains(indexPath.row) ? indexPath.row : nil)
        } else {
            onSelectHit?(hits, indexPath.row)
        }
    }
}
