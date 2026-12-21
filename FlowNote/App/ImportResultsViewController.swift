import UIKit

/// What a Goodnotes import brought in: on which page things were pasted as pictures (images,
/// sticky notes, text boxes that cannot be moved yet), and what could not come in (prototype look).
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
        var rows = pastedRows(report.pasted)
        rows += report.skipped.map { item in
            "\(item.page)ページ：持ってこられなかった\(item.kind)" + (item.detail.map { "「\($0)」" } ?? "")
        }
        let pages = Set(report.pasted.map(\.page)).count
        var summary = "\(report.pages)ページ・\(report.strokes)本の線を取り込みました（\(String(format: "%.1f", report.seconds))秒）。"
        if !report.pasted.isEmpty {
            summary += "絵として貼った要素は\(pages)ページに\(report.pasted.count)個です（動かせませんが、見た目はGoodnotesのとおりです。"
                + "元のデータはノートの中に取ってあります）。"
        }
        if let converted = report.converted, !converted.isEmpty {
            summary += "文字ボックスと画像\(converted.count)個は、FlowNoteのもの（動かして書き直せます）にしました。"
        }
        if let fonts = report.fonts, !fonts.isEmpty {
            summary += "このiPadにない書体は置き換えました：\(fonts.joined(separator: "、"))。"
        }
        if let pages = report.handwritingPages, pages > 0 {
            summary += "Goodnotesが読んだ手書きの文字（\(pages)ページ）を検索に使います。"
        }
        if report.strokesInPictures > 0 {
            summary += "絵の下にあった線\(report.strokesInPictures)本は、絵と一緒に貼りました。"
        }
        summary += report.skipped.isEmpty ? "持ってこられなかった要素はありません。"
                                          : "持ってこられなかった要素が\(report.skipped.count)個あります（元のデータはノートの中に取ってあります）。"
        return Section(title: title, summary: summary, rows: rows)
    }

    /// "2ページ：絵として貼った要素 画像2・付箋1", one row per page.
    static func pastedRows(_ pasted: [GoodnotesImport.Report.Item]) -> [String] {
        let order = ["画像", "付箋", "文字ボックス"]
        return Dictionary(grouping: pasted, by: \.page).sorted { $0.key < $1.key }.map { page, items in
            let counts = Dictionary(grouping: items, by: \.kind).mapValues(\.count)
            let kinds = counts.keys.sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
            return "\(page)ページ：絵として貼った要素 " + kinds.map { "\($0)\(counts[$0] ?? 0)" }.joined(separator: "・")
        }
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
