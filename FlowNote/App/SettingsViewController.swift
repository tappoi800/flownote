import UIKit

/// Settings (prototype): the version, and — after tapping the version 5 times — a hidden
/// developer section with the frame readout switch.
final class SettingsViewController: UITableViewController {
    private var versionTaps = 0
    private var showDeveloper = UserDefaults.standard.bool(forKey: FrameHUD.defaultsKey)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "設定"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    override func numberOfSections(in tableView: UITableView) -> Int { showDeveloper ? 2 : 1 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? "開発者向け" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        if indexPath.section == 0 {
            let info = Bundle.main.infoDictionary
            content.text = "バージョン"
            content.secondaryText = "\(info?["CFBundleShortVersionString"] ?? "") (\(info?["CFBundleVersion"] ?? ""))"
            cell.accessoryView = nil
        } else {
            content.text = "フレーム計測を表示"
            content.secondaryText = "ページ追加とスクロールの、落ちたコマ数・一番長いフレーム"
            let toggle = UISwitch()
            toggle.isOn = UserDefaults.standard.bool(forKey: FrameHUD.defaultsKey)
            toggle.addAction(UIAction { action in
                UserDefaults.standard.set((action.sender as? UISwitch)?.isOn ?? false, forKey: FrameHUD.defaultsKey)
            }, for: .valueChanged)
            cell.accessoryView = toggle
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 0, !showDeveloper else { return }
        versionTaps += 1
        if versionTaps >= 5 {
            showDeveloper = true
            tableView.insertSections(IndexSet(integer: 1), with: .automatic)
        }
    }
}
