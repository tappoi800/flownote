import UIKit

/// Settings (prototype): the version, and — after tapping the version 5 times — a hidden
/// developer section: the frame log switch and its export.
final class SettingsViewController: UITableViewController {
    private var versionTaps = 0
    private var showDeveloper = UserDefaults.standard.bool(forKey: FrameLog.defaultsKey)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "設定"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    override func numberOfSections(in tableView: UITableView) -> Int { showDeveloper ? 2 : 1 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : 3 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? "開発者向け" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        return "記録をオンにすると、ページ追加とスクロールのたびに、前0.5秒から後2秒までの1コマごとの時刻・長さ・止まった時間・処理と描画の時間・スクロール位置と、何が起きたかを記録します（ノートを開き直すと有効になります）。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.accessoryView = nil
        if indexPath.section == 0 {
            let info = Bundle.main.infoDictionary
            content.text = "バージョン"
            content.secondaryText = "\(info?["CFBundleShortVersionString"] ?? "") (\(info?["CFBundleVersion"] ?? ""))"
        } else if indexPath.row == 0 {
            content.text = "フレームを記録"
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
        if indexPath.section == 0 {
            guard !showDeveloper else { return }
            versionTaps += 1
            if versionTaps >= 5 {
                showDeveloper = true
                tableView.insertSections(IndexSet(integer: 1), with: .automatic)
            }
            return
        }
        switch indexPath.row {
        case 1:
            let file = FrameLog.shared.flushedFileURL()
            guard FileManager.default.fileExists(atPath: file.path) else {
                let alert = UIAlertController(title: "ログはまだありません", message: "記録をオンにして、ノートを開き直してから試してください。",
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
}
