import UIKit

import UniformTypeIdentifiers

/// Settings (prototype): the version, where notes are kept, the trash and templates; the theme (icons read in from a zip, or the standard
/// ones); and — after tapping the version 5 times — a hidden developer section: the frame log
/// switch and its export.
final class SettingsViewController: UITableViewController, UIDocumentPickerDelegate {
    private var versionTaps = 0
    private var showDeveloper = UserDefaults.standard.bool(forKey: FrameLog.defaultsKey)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "設定"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // (What was chosen on クイックメモ's own screen.)
        tableView.reloadData()
    }

    static let themeSection = 1
    static let aiSection = 2
    static let developerSection = 3

    override func numberOfSections(in tableView: UITableView) -> Int { showDeveloper ? 4 : 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return CloudStorage.viewingOnly ? 4 : 10
        case Self.themeSection: return 2
        case Self.aiSection: return 1
        default: return 3
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case Self.themeSection: return "テーマ（アイコン）"
        case Self.developerSection: return "開発者向け"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == Self.themeSection {
            return "アイコンのテーマ（SVGと theme.json を入れたzip）を読み込みます。読み込んだテーマはアプリの中に保存され、アプリを更新しても残ります。テーマにないアイコンは標準（SF Symbols）で表示します。"
        }
        guard section == Self.developerSection else { return nil }
        return "記録をオンにすると、ページ追加・スクロール・文字選択（つまみとルーペ）のたびに、前0.5秒から後2秒までの1コマごとの時刻・長さ・止まった時間・処理と描画の時間・スクロール位置と、何が起きたかを記録します（ノートを開き直すと有効になります）。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.accessibilityIdentifier = nil
        if indexPath.section == 0, indexPath.row == 1 {
            content.text = "ノートの保存場所"
            switch CloudStorage.shared.location?.isCloud {
            case true?: content.secondaryText = CloudStorage.viewingOnly ? "iCloud Drive（この端末では見るだけ）" : "iCloud Drive の FlowNote フォルダ"
            case false?: content.secondaryText = "\(CloudStorage.deviceName)内（iCloud Driveがオフ、またはサインインしていません）"
            case nil: content.secondaryText = "確認中…"
            }
        } else if indexPath.section == 0, indexPath.row == 2 {
            content.text = "「ダウンロードを保持」の設定方法"
            content.textProperties.color = .systemBlue
        } else if indexPath.section == 0, indexPath.row == 3 {
            content.text = "ページの横幅をそろえる"
            content.secondaryText = "オフ：PDFの元の大きさの比で並べる（真ん中ぞろえ）"
            let toggle = UISwitch()
            toggle.isOn = InkNoteViewController.equalPageWidth
            toggle.accessibilityIdentifier = "equalPageWidth"
            toggle.addAction(UIAction { action in
                UserDefaults.standard.set((action.sender as? UISwitch)?.isOn ?? true, forKey: InkNoteViewController.equalPageWidthKey)
                NotificationCenter.default.post(name: .flowNotePageLayoutChanged, object: nil)
            }, for: .valueChanged)
            cell.accessoryView = toggle
        } else if indexPath.section == 0, indexPath.row == 4 {
            content.text = "最近削除した項目"
            content.secondaryText = "ゴミ箱に入れた書類（30日で消えます）"
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "settings.trash"
        } else if indexPath.section == 0, indexPath.row == 5 {
            content.text = "テンプレート"
            cell.accessoryType = .disclosureIndicator
        } else if indexPath.section == 0, indexPath.row == 6 {
            content.text = "表紙"
            content.secondaryText = "新規ノートの表紙（PDF・画像から追加。この端末の中だけ）"
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "settings.covers"
        } else if indexPath.section == 0, indexPath.row == 7 {
            content.text = "調整用のUIを表示"
            content.secondaryText = "ノートの左下の調整ボタン（隠しても、調整した値は効いたまま）"
            let toggle = UISwitch()
            toggle.isOn = InkNoteViewController.showsTuning
            toggle.accessibilityIdentifier = "showsTuning"
            toggle.addAction(UIAction { action in
                UserDefaults.standard.set((action.sender as? UISwitch)?.isOn ?? false, forKey: InkNoteViewController.showsTuningKey)
                NotificationCenter.default.post(name: InkNoteViewController.tuningShownChanged, object: nil)
            }, for: .valueChanged)
            cell.accessoryView = toggle
        } else if indexPath.section == 0, indexPath.row == 8 {
            content.text = "ノートを開くときにフェードする"
            content.secondaryText = "オフ：すぐに切り替わる"
            let toggle = UISwitch()
            toggle.isOn = RootViewController.fadesOnOpen
            toggle.accessibilityIdentifier = "fadesOnOpen"
            toggle.addAction(UIAction { action in
                RootViewController.fadesOnOpen = (action.sender as? UISwitch)?.isOn ?? true
            }, for: .valueChanged)
            cell.accessoryView = toggle
        } else if indexPath.section == 0, indexPath.row == 9 {
            content.text = "クイックメモ"
            content.secondaryText = QuickMemo.mode == .new ? "\(QuickMemo.mode.title)・続きは\(QuickMemo.span.title)" : QuickMemo.mode.title
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "settings.quickMemo"
        } else if indexPath.section == Self.aiSection {
            content.text = "AIに聞く"
            content.secondaryText = "API キー、モデル、使った金額、記録"
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "settings.ai"
        } else if indexPath.section == Self.themeSection, indexPath.row == 0 {
            content.text = "テーマを読み込む"
            content.secondaryText = Theme.shared.name.map { "使用中：\($0)" } ?? "使用中：標準（SF Symbols）"
            content.textProperties.color = .systemBlue
            cell.accessibilityIdentifier = "theme.import"
        } else if indexPath.section == Self.themeSection {
            content.text = "標準に戻す"
            content.textProperties.color = Theme.shared.isLoaded ? .systemRed : .secondaryLabel
            cell.accessibilityIdentifier = "theme.reset"
        } else if indexPath.section == 0 {
            let info = Bundle.main.infoDictionary
            content.text = "バージョン"
            content.secondaryText = "\(info?["CFBundleShortVersionString"] ?? "") (\(info?["CFBundleVersion"] ?? ""))"
        } else if indexPath.row == 0 {
            content.text = "フレームを記録"
            content.secondaryText = "次にアプリを開いたときから、開いて20秒間も記録します"
            let toggle = UISwitch()
            toggle.isOn = UserDefaults.standard.bool(forKey: FrameLog.defaultsKey)
            toggle.addAction(UIAction { action in
                UserDefaults.standard.set((action.sender as? UISwitch)?.isOn ?? false, forKey: FrameLog.defaultsKey)
            }, for: .valueChanged)
            cell.accessoryView = toggle
        } else if indexPath.row == 1 {
            content.text = "ログを書き出す"
            content.textProperties.color = .systemBlue
        } else {
            content.text = "ログを消す"
            content.textProperties.color = .systemRed
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0, indexPath.row == 2 {
            return present(CloudStorage.keepDownloadedGuide(), animated: true)
        }
        if indexPath.section == 0, indexPath.row == 4 {
            navigationController?.pushViewController(TrashViewController(style: .insetGrouped), animated: true)
            return
        }
        if indexPath.section == 0, indexPath.row == 5 {
            navigationController?.pushViewController(TemplatesViewController(), animated: true)
            return
        }
        if indexPath.section == 0, indexPath.row == 6 {
            navigationController?.pushViewController(TemplatesViewController(library: .covers, title: "表紙"), animated: true)
            return
        }
        if indexPath.section == 0, indexPath.row == 9 {
            navigationController?.pushViewController(QuickMemoSettingsViewController(style: .insetGrouped), animated: true)
            return
        }
        if indexPath.section == 0 {
            guard indexPath.row == 0, !showDeveloper else { return }
            versionTaps += 1
            if versionTaps >= 5 {
                showDeveloper = true
                tableView.insertSections(IndexSet(integer: Self.developerSection), with: .automatic)
            }
            return
        }
        if indexPath.section == Self.aiSection {
            navigationController?.pushViewController(AISettingsViewController(style: .insetGrouped), animated: true)
            return
        }
        if indexPath.section == Self.themeSection {
            if indexPath.row == 0 {
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.zip], asCopy: true)
                picker.delegate = self
                present(picker, animated: true)
            } else if Theme.shared.isLoaded {
                Theme.shared.reset()
                tableView.reloadSections(IndexSet(integer: Self.themeSection), with: .none)
            }
            return
        }
        switch indexPath.row {
        case 1:
            let file = FrameLog.shared.flushedFileURL()
            guard FileManager.default.fileExists(atPath: file.path) else {
                let alert = UIAlertController(title: "ログはまだありません", message: "記録をオンにして、アプリを開き直し、20秒以上たってから試してください。",
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                return present(alert, animated: true)
            }
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            share.popoverPresentationController?.sourceView = tableView.cellForRow(at: indexPath)
            present(share, animated: true)
        case 2:
            FrameLog.shared.clear()
        default:
            break
        }
    }

    // MARK: Theme

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let result = Result { () throws -> Theme.Report in
            try Theme.shared.install(zip: Data(contentsOf: url))
        }
        tableView.reloadSections(IndexSet(integer: Self.themeSection), with: .none)
        let alert: UIAlertController
        switch result {
        case .success(let report):
            let skipped = report.skipped.isEmpty ? "" : "\n読めなかったアイコン（標準で表示）：\(report.skipped.joined(separator: "、"))"
            alert = UIAlertController(title: "テーマを読み込みました",
                                      message: "「\(report.name)」：\(report.icons)個のアイコン\(skipped)", preferredStyle: .alert)
        case .failure(let error):
            alert = UIAlertController(title: "テーマを読み込めませんでした", message: error.localizedDescription, preferredStyle: .alert)
        }
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
