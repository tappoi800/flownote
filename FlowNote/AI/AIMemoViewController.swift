import UIKit

/// 「AIメモを見る」: a note's memos, page by page; pressing one goes to its page.
final class AIMemoViewController: UITableViewController {
    private let toc: NoteTOC
    private let onPage: (Int) -> Void
    private var rows: [(page: Int, memo: AIMemo, isOld: Bool)] = []
    private var isRead = false

    init(toc: NoteTOC, onPage: @escaping (Int) -> Void) {
        self.toc = toc
        self.onPage = onPage
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static func show(_ toc: NoteTOC, from host: UIViewController, onPage: @escaping (Int) -> Void) {
        let stack = UINavigationController(rootViewController: AIMemoViewController(toc: toc, onPage: onPage))
        stack.modalPresentationStyle = .pageSheet
        host.present(stack, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "AIメモ"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "memo")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let toc = self.toc
        AIFolder.prepare { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async {
                let file = AIMemoStore.shared.file(toc.id)
                var rows: [(page: Int, memo: AIMemo, isOld: Bool)] = []
                for (index, page) in toc.pages.enumerated() {
                    guard let kept = file?.pages[page.id.uuidString] else { continue }
                    rows.append((index, kept.memo, kept.hash != AIMemoFile.hash(page, toc)))
                }
                DispatchQueue.main.async {
                    self?.rows = rows
                    self?.isRead = true
                    self?.tableView.reloadData()
                }
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { max(rows.count, 1) }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.isEmpty ? 0 : 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard rows.indices.contains(section) else { return nil }
        return "ページ \(rows[section].page + 1)" + (rows[section].isOld ? "（メモのあとで変わっています）" : "")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        isRead && rows.isEmpty ? "メモはまだありません。「…」の「AIメモを作る」で作れます。" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "memo", for: indexPath)
        let memo = rows[indexPath.section].memo
        var content = cell.defaultContentConfiguration()
        if memo.isBlank {
            content.text = "白紙"
            content.textProperties.color = .secondaryLabel
        } else {
            content.text = memo.heading.isEmpty ? memo.content : memo.heading
            content.textProperties.font = .systemFont(ofSize: 17, weight: .semibold)
            var lines = memo.heading.isEmpty ? [] : [memo.content]
            lines.append("\(memo.kind)・\(memo.state)")
            if !memo.words.isEmpty { lines.append(memo.words.joined(separator: "、")) }
            content.secondaryText = lines.joined(separator: "\n")
            content.secondaryTextProperties.font = .systemFont(ofSize: 15)
            content.textToSecondaryTextVerticalPadding = 6
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let page = rows[indexPath.section].page, go = onPage
        dismiss(animated: true) { go(page) }
    }
}
