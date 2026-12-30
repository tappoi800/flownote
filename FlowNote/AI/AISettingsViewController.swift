import UIKit

/// 設定 → AIに聞く: the key, the models, what was spent, the record.
final class AISettingsViewController: UITableViewController, UITextFieldDelegate {
    private let field = UITextField()
    private var testing = false
    private var observer: NSObjectProtocol?

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "AIに聞く"
        navigationItem.largeTitleDisplayMode = .never
        field.isSecureTextEntry = true
        field.placeholder = "API キーを入れる"
        field.textContentType = .oneTimeCode  // (else iOS offers to keep it as a password)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.delegate = self
        field.accessibilityIdentifier = "ai.key"
        observer = NotificationCenter.default.addObserver(forName: AIKey.changed, object: nil, queue: .main) { [weak self] _ in
            self?.tableView.reloadData()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    private enum Row {
        case field, save, ending, test, remove, answerModel, memoModel, spent, log
    }

    private var sections: [(title: String?, footer: String?, rows: [Row])] {
        let key: [Row] = AIKey.isSet ? [.ending, .test, .remove] : [.field, .save]
        let about = "キーはこの端末のキーチェーンに入り、iCloud キーチェーンが入なら、ほかの端末でも使えます。質問に関係するページの文字と画像が Anthropic に送られます。"
        return [
            ("API キー", about, key),
            ("モデル", nil, [.answerModel, .memoModel]),
            (nil, "この端末で使った分の、おおよその金額です。", [.spent]),
            (nil, "質問ごとの、使った道具・見たページ・時間・トークン数・エラーです。直近\(AILog.limit)件を、この端末の中だけに残します。", [.log]),
        ]
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        switch sections[indexPath.section].rows[indexPath.row] {
        case .field:
            field.frame = cell.contentView.bounds.insetBy(dx: 20, dy: 0)
            field.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cell.contentView.addSubview(field)
            cell.selectionStyle = .none
            return cell
        case .save:
            content.text = "保存"
            content.textProperties.color = .systemBlue
        case .ending:
            content.text = "保存したキー"
            content.secondaryText = AIKey.ending
            cell.selectionStyle = .none
        case .test:
            content.text = testing ? "試しています…" : "つながるか試す"
            content.textProperties.color = testing ? .secondaryLabel : .systemBlue
        case .remove:
            content.text = "キーを消す"
            content.textProperties.color = .systemRed
        case .answerModel:
            content.text = "答えるとき"
            cell.accessoryView = modelButton(AISettings.answerModel) { AISettings.answerModel = $0 }
            cell.selectionStyle = .none
        case .memoModel:
            content.text = "メモを作るとき"
            cell.accessoryView = modelButton(AISettings.memoModel) { AISettings.memoModel = $0 }
            cell.selectionStyle = .none
        case .spent:
            content.text = "今月使った金額の目安"
            content.secondaryText = AISettings.dollars(AISpend.thisMonth)
            cell.selectionStyle = .none
        case .log:
            content.text = "AIの記録"
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }

    private func modelButton(_ chosen: AIModel, choose: @escaping (AIModel) -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = chosen.title
        config.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        config.imagePlacement = .trailing
        config.imagePadding = 4
        let button = UIButton(configuration: config)
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: AIModel.allCases.map { model in
            UIAction(title: model.title, state: model == chosen ? .on : .off) { [weak self] _ in
                choose(model)
                self?.tableView.reloadData()
            }
        })
        button.sizeToFit()
        return button
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .save: save()
        case .test: test()
        case .remove:
            present(ConfirmDialog(title: "キーを消しますか？", message: "同じ iCloud キーチェーンを使うほかの端末からも消えます。", action: "消す") {
                AIKey.remove()
            }, animated: true)
        case .log: navigationController?.pushViewController(AILogViewController(style: .insetGrouped), animated: true)
        default: break
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        save()
        return true
    }

    private func save() {
        let text = field.text ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        field.resignFirstResponder()
        if AIKey.save(text) {
            field.text = ""
        } else {
            tell("保存できませんでした", "もう一度試してください。")
        }
    }

    private func test() {
        guard !testing, let key = AIKey.load() else { return }
        testing = true
        tableView.reloadData()
        Task { [weak self] in
            var problem: String?
            do {
                try await AIClient.shared.test(key, model: AISettings.answerModel)
            } catch {
                problem = error.localizedDescription
            }
            self?.testing = false
            self?.tableView.reloadData()
            self?.tell(problem == nil ? "つながりました" : "つながりませんでした", problem)
        }
    }

    private func tell(_ title: String, _ message: String?) {
        present(ConfirmDialog(title: title, message: message, action: nil), animated: true)
    }
}

/// AIの記録: the last questions and memo makings; 共有 writes them out.
final class AILogViewController: UITableViewController {
    private var entries: [AILog.Entry] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "AIの記録"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
        let share = UIBarButtonItem(systemItem: .action, primaryAction: UIAction { [weak self] _ in
            AILog.shared.export { file in
                guard let self, let file else { return }
                UIActivityViewController(activityItems: [file], applicationActivities: nil).present(inMiddleBy: self)
            }
        })
        share.accessibilityLabel = "共有"
        navigationItem.rightBarButtonItem = share
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        AILog.shared.all { [weak self] entries in
            self?.entries = entries
            self?.tableView.reloadData()
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        entries.isEmpty ? "記録はまだありません。" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath)
        let entry = entries[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = "\(entry.kind)：\(entry.title)"
        content.textProperties.numberOfLines = 1
        var parts = [HomeDate.text(entry.date), "\(Int(entry.seconds.rounded()))秒", AISettings.dollars(entry.cost)]
        parts.append("やり取り\(entry.rounds.count)回")
        if let error = entry.error { parts.append(error) }
        content.secondaryText = parts.joined(separator: "・")
        content.secondaryTextProperties.color = entry.error == nil ? .secondaryLabel : .systemRed
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let screen = UIViewController()
        screen.title = entries[indexPath.row].kind
        let text = UITextView()
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        text.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        text.text = AILog.text(of: entries[indexPath.row])
        screen.view = text
        text.backgroundColor = .systemBackground
        navigationController?.pushViewController(screen, animated: true)
    }
}
