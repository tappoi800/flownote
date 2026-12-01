import UIKit

/// What a Goodnotes import brought in, and what it could not, page by page (prototype look).
/// Shown when the imports are done; for one note later from the library ("取り込み結果").
final class ImportResultsViewController: UITableViewController {
    private struct Section {
        var title: String
        var summary: String
        var rows: [String]
    }

    private var sections: [Section] = []

    convenience init(outcomes: [GoodnotesImporter.Outcome]) {
        self.init(style: .insetGrouped)
        sections = outcomes.map { outcome in
            switch outcome {
            case .imported(let url, let report):
                return Self.section(url.deletingPathExtension().lastPathComponent, report)
            case .failed(let name, let message):
                return Section(title: name, summary: "取り込めませんでした：\(message)（ライブラリには何も入っていません）", rows: [])
            }
        }
    }

    convenience init(title: String, report: GoodnotesImport.Report) {
        self.init(style: .insetGrouped)
        sections = [Self.section(title, report)]
    }

    private static func section(_ title: String, _ report: GoodnotesImport.Report) -> Section {
        let rows = report.skipped.map { item in
            "\(item.page)ページ：\(item.kind)" + (item.detail.map { "「\($0)」" } ?? "")
        }
        let summary = "\(report.pages)ページ・\(report.strokes)本の線を取り込みました（\(String(format: "%.1f", report.seconds))秒）。"
            + (rows.isEmpty ? "持ってこられなかった要素はありません。"
                            : "下の\(rows.count)個は持ってこられませんでした（元のデータはノートの中に取ってあります）。")
        return Section(title: title, summary: summary, rows: rows)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Goodnotesからの取り込み"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].summary }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = sections[indexPath.section].rows[indexPath.row]
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        return cell
    }

    /// The report kept in an imported note, read in the background (nil if it has none).
    static func loadReport(of note: URL, done: @escaping (GoodnotesImport.Report?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let report = (try? Data(contentsOf: note.appendingPathComponent(GoodnotesImport.reportFile)))
                .flatMap { try? JSONDecoder().decode(GoodnotesImport.Report.self, from: $0) }
            DispatchQueue.main.async { done(report) }
        }
    }
}
