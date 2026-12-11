import UIKit

/// What the move screen moves: notes and folders of the home screen (a shortcut is a note with
/// `link`), or pages of an open note.
enum MoveSubject {
    case items([HomeItem])
    case pages([Int], of: NoteDocument)

    var hasFolder: Bool {
        if case .items(let items) = self { return items.contains(where: \.isFolder) }
        return false
    }

    /// 「コピー元と同期する」 is offered: notes only (one or several, shortcuts too).
    var canSync: Bool {
        if case .items(let items) = self { return !items.isEmpty && !items.contains(where: \.isFolder) }
        return false
    }
}

/// What the move screen was told: where, and its two options.
struct MoveChoice: Equatable {
    var destination: ShareDestination
    var copy: Bool
    /// A shortcut instead of a copy (only for notes going into a folder).
    var sync: Bool
}

/// 「コピーして移動」 and, under it while that is on, 「コピー元と同期する」: rows of switches on
/// a white card, as the export screen's options are. Both start as they do each time the screen
/// opens (copy off; sync on), nothing is remembered.
final class MoveOptionsView: UIView {
    static let rowHeight: CGFloat = 44
    static let gap: CGFloat = 10
    let copySwitch = UISwitch()
    let syncSwitch = UISwitch()
    private let copyRow = UIView()
    private let syncRow = UIView()
    private let line = UIView()
    private let card = UIView()
    let offersSync: Bool
    var onChange: (() -> Void)?

    init(offersSync: Bool) {
        self.offersSync = offersSync
        super.init(frame: .zero)
        card.backgroundColor = .white
        card.layer.cornerRadius = 13
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        addSubview(card)
        copySwitch.isOn = false
        syncSwitch.isOn = true
        copySwitch.accessibilityIdentifier = "move.copy"
        syncSwitch.accessibilityIdentifier = "move.sync"
        for (row, title, toggle) in [(copyRow, "コピーして移動", copySwitch), (syncRow, "コピー元と同期する", syncSwitch)] {
            let label = UILabel()
            label.text = title
            label.font = .systemFont(ofSize: 17)
            label.tag = 1
            row.addSubview(label)
            row.addSubview(toggle)
            card.addSubview(row)
            toggle.addAction(UIAction { [weak self] _ in self?.changed() }, for: .valueChanged)
        }
        line.backgroundColor = PagePanelStyle.separator
        syncRow.addSubview(line)
        syncRow.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var copies: Bool { copySwitch.isOn }
    /// On only while it shows (copying notes) and is on.
    var syncs: Bool { showsSync && syncSwitch.isOn }
    var showsSync: Bool { offersSync && copySwitch.isOn }

    /// Its height with the gap under it (the search field follows).
    var height: CGFloat { (showsSync ? 2 : 1) * Self.rowHeight + Self.gap }

    private func changed() {
        syncRow.isHidden = !showsSync
        onChange?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let hairline = 1 / max(traitCollection.displayScale, 1)
        for (i, row) in [copyRow, syncRow].enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(i) * Self.rowHeight, width: w, height: Self.rowHeight)
            let toggle = i == 0 ? copySwitch : syncSwitch
            let size = toggle.sizeThatFits(.zero)
            toggle.frame = CGRect(x: w - 16 - size.width, y: (Self.rowHeight - size.height) / 2, width: size.width, height: size.height)
            row.viewWithTag(1)?.frame = CGRect(x: 16, y: 0, width: toggle.frame.minX - 28, height: Self.rowHeight)
        }
        line.frame = CGRect(x: 16, y: 0, width: w - 16, height: hairline)
        // The card is as tall as its rows; the gap under it is the view's own.
        card.frame = CGRect(x: 0, y: 0, width: w, height: max(0, bounds.height - Self.gap))
    }
}

/// The move screen: 「場所を選択」 (the share sheet's) in the panel in the middle, × at the top
/// left (closes, nothing done), the options under the filter band. Places that cannot be chosen
/// are grey: a folder being moved and the folders in it, the note the pages come from, the
/// notes being moved, and notes at all when a folder is among them.
enum MoveScreen {
    static func make(_ subject: MoveSubject, chose: @escaping (MoveChoice) -> Void) -> UIViewController {
        let options = MoveOptionsView(offersSync: subject.canSync)
        var use = PlacePickerViewController.Use()
        use.title = "移動先を選択"
        use.closes = true
        use.allows = allows(subject)
        use.accessory = options
        use.accessoryHeight = { options.height }
        weak var stackRef: UINavigationController?
        use.onClose = { stackRef?.dismiss(animated: true) }
        let picker = PlacePickerViewController(zip: false, chosen: .folder("\u{0}"), use: use) { destination in
            let choice = MoveChoice(destination: destination, copy: options.copies, sync: options.syncs)
            stackRef?.dismiss(animated: true) { chose(choice) }
        }
        options.onChange = { [weak picker] in
            guard let picker else { return }
            UIView.animate(withDuration: 0.25) {
                picker.view.setNeedsLayout()
                picker.view.layoutIfNeeded()
            }
        }
        let stack = MovePanelStack(rootViewController: picker)
        stackRef = stack
        stack.setNavigationBarHidden(true, animated: false)
        stack.modalPresentationStyle = .custom
        stack.transitioningDelegate = PagePanelTransition.shared
        stack.preferredContentSize = ShareImportViewController.sheet
        return stack
    }

    /// Which rows may be chosen.
    static func allows(_ subject: MoveSubject) -> (PlaceRow.Kind) -> Bool {
        switch subject {
        case .pages(_, let note):
            let source = NoteLibrary.key(note.url)
            return { kind in
                if case .note(let url) = kind { return NoteLibrary.key(url) != source }
                return true
            }
        case .items(let items):
            let folders = items.compactMap(\.folder).map(\.path)
            let notes = Set(items.compactMap(\.entry).map { NoteLibrary.key($0.url) })
            let hasFolder = !folders.isEmpty
            return { kind in
                switch kind {
                case .documents, .favorites: return true
                case .folder(let path):
                    return !folders.contains { path == $0 || path.hasPrefix($0 + "/") }
                case .note(let url):
                    return !hasFolder && !notes.contains(NoteLibrary.key(url))
                }
            }
        }
    }
}

/// The move screen's stack: a panel of the share sheet's size.
final class MovePanelStack: UINavigationController, SizedPanel {
    var panelSize: CGSize { ShareImportViewController.sheet }
}
