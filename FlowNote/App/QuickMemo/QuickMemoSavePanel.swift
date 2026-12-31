import UIKit

/// 「名前をつけて保存」: where a quick memo goes. The same panel as 「FlowNoteに読み込む」
/// (`ShareImportViewController`: its size, parts and places). 新規書類: into a folder under a
/// name, or at the end of a note; 現在の書類 (only when the memo was opened over a note): beside
/// the page that was on screen, or at the end.
final class QuickMemoSavePanel: UIViewController, UITextFieldDelegate {
    enum Choice {
        case folder(String, name: String)
        case note(URL)
        case current(QuickMemo.Place)
    }

    private typealias Share = ShareImportViewController

    /// 「保存」: the panel shows that it works until it is dismissed.
    var onSave: ((Choice) -> Void)?
    /// × was pressed, and the panel is gone.
    var onClosed: (() -> Void)?

    private let note: NoteDocument
    private let hasCurrent: Bool
    private var destination: ShareDestination
    private var place: QuickMemo.Place = .after
    private var isCurrent = false
    private var working = false
    private lazy var pictures = PagePictures(note: note)

    private let closeButton = GlassButton(.close)
    private let titleLabel = UILabel()
    private let modeSwitch = PositionSwitch(titles: ["新規書類", "現在の書類"], selected: 0)
    private let scroll = UIScrollView()
    private let destinationHeading = UILabel()
    private let destinationCard = UIControl()
    private let destinationIcon = UIImageView()
    private let destinationName = UILabel()
    private let destinationParent = UILabel()
    private let destinationChevron = UIImageView()
    private let nameHeading = UILabel()
    private let nameCard = UIView()
    private let thumb = UIImageView()
    private let nameField = UITextField()
    private let placeHeading = UILabel()
    private let placeCard = UIControl()
    private let placeIcon = UIImageView()
    private let placeLabel = UILabel()
    private let placeValue = UILabel()
    private let placeArrows = UIImageView()
    private let saveButton = UIButton(type: .system)
    private let progress = UIView()
    private let progressLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(note: NoteDocument, hasCurrent: Bool) {
        self.note = note
        self.hasCurrent = hasCurrent
        destination = .folder(NoteLibrary.shared.folderPath(of: note.url.deletingLastPathComponent()) ?? "")
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// In its panel in the middle of the window, as the share sheet is.
    func inSheet() -> UINavigationController {
        let stack = SharePanelStack(rootViewController: self)
        stack.setNavigationBarHidden(true, animated: false)
        stack.modalPresentationStyle = .custom
        stack.transitioningDelegate = PagePanelTransition.shared
        stack.preferredContentSize = Share.sheet
        stack.isModalInPresentation = true
        return stack
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShareColors.background
        view.accessibilityIdentifier = "quickMemo.panel"
        closeButton.accessibilityIdentifier = "quickMemo.panel.close"
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        titleLabel.text = "名前をつけて保存"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        modeSwitch.accessibilityIdentifier = "quickMemo.panel.mode"
        modeSwitch.isHidden = !hasCurrent
        modeSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.view.endEditing(true)
            self.isCurrent = self.modeSwitch.chosen == 1
            self.update()
        }, for: .valueChanged)

        for (label, text) in [(destinationHeading, "保存先:"), (nameHeading, "名前:"), (placeHeading, "保存する場所:")] {
            label.text = text
            label.font = .systemFont(ofSize: 16, weight: .semibold)
            label.textColor = ShareColors.heading
        }
        for card in [destinationCard, nameCard, placeCard] as [UIView] {
            card.backgroundColor = ShareColors.card
            card.layer.cornerCurve = .continuous
        }
        destinationCard.accessibilityIdentifier = "quickMemo.panel.destination"
        destinationCard.addAction(UIAction { [weak self] _ in self?.chooseDestination() }, for: .touchUpInside)
        destinationIcon.contentMode = .center
        destinationName.font = .systemFont(ofSize: 17)
        destinationParent.font = .systemFont(ofSize: 13)
        destinationParent.textColor = ShareColors.secondary
        destinationChevron.image = HomeIcon.image("share-chevron-field")
        destinationChevron.tintColor = ShareColors.chevron
        destinationChevron.contentMode = .center
        for part in [destinationIcon, destinationName, destinationParent, destinationChevron] as [UIView] {
            part.isUserInteractionEnabled = false
            destinationCard.addSubview(part)
        }

        thumb.contentMode = .scaleAspectFit
        nameField.text = QuickMemo.listedName(of: note)
        nameField.font = .systemFont(ofSize: 17)
        nameField.returnKeyType = .done
        nameField.clearButtonMode = .whileEditing
        nameField.delegate = self
        nameField.accessibilityIdentifier = "quickMemo.panel.name"
        nameCard.addSubview(thumb)
        nameCard.addSubview(nameField)
        if let first = note.toc.pages.first {
            pictures.picture(of: first, inTrash: false, box: CGSize(width: 30, height: 40)) { [weak self] image in self?.thumb.image = image }
        }

        placeCard.accessibilityIdentifier = "quickMemo.panel.place"
        placeCard.addAction(UIAction { [weak self] _ in self?.choosePosition() }, for: .touchUpInside)
        placeIcon.image = HomeIcon.image("home-view-list")
        placeIcon.tintColor = .label
        placeIcon.contentMode = .center
        placeLabel.text = "保存する場所:"
        placeLabel.font = .systemFont(ofSize: 17)
        placeValue.font = .systemFont(ofSize: 17)
        placeValue.textColor = ShareColors.secondary
        placeValue.textAlignment = .right
        placeArrows.image = HomeIcon.image("share-updown")
        placeArrows.tintColor = ShareColors.secondary
        placeArrows.contentMode = .center
        for part in [placeIcon, placeLabel, placeValue, placeArrows] as [UIView] {
            part.isUserInteractionEnabled = false
            placeCard.addSubview(part)
        }

        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = ShareColors.button
        config.baseForegroundColor = ShareColors.buttonText
        config.attributedTitle = AttributedString("保存", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        saveButton.configuration = config
        saveButton.accessibilityIdentifier = "quickMemo.panel.save"
        saveButton.addAction(UIAction { [weak self] _ in self?.save() }, for: .touchUpInside)

        progress.backgroundColor = ShareColors.background.withAlphaComponent(0.92)
        progress.isHidden = true
        progressLabel.text = "保存中…"
        progressLabel.font = .systemFont(ofSize: 15)
        progressLabel.textAlignment = .center
        progress.addSubview(spinner)
        progress.addSubview(progressLabel)

        for part in [destinationHeading, destinationCard, nameHeading, nameCard, placeHeading, placeCard] as [UIView] {
            scroll.addSubview(part)
        }
        scroll.alwaysBounceVertical = false
        scroll.keyboardDismissMode = .interactive
        for part in [scroll, closeButton, titleLabel, modeSwitch, saveButton, progress] as [UIView] { view.addSubview(part) }
        update()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // (The places of `ShareImportViewController`.)
        let w = view.bounds.width, h = view.bounds.height, size = GlassButton.size
        closeButton.frame = CGRect(x: 32 - size / 2, y: 32 - size / 2, width: size, height: size)
        titleLabel.frame = CGRect(x: 90, y: 31.5 - 12, width: w - 180, height: 24)
        modeSwitch.frame = CGRect(x: 16, y: 80, width: w - 32, height: 32)
        let buttonTop = h - view.safeAreaInsets.bottom - Share.buttonBottom - Share.buttonHeight
        saveButton.frame = CGRect(x: Share.buttonSide, y: buttonTop, width: w - 2 * Share.buttonSide, height: Share.buttonHeight)
        progress.frame = view.bounds
        spinner.center = CGPoint(x: w / 2, y: h / 2 - 20)
        progressLabel.frame = CGRect(x: 20, y: h / 2, width: w - 40, height: 44)

        let top: CGFloat = 64
        scroll.frame = CGRect(x: 0, y: top, width: w, height: max(buttonTop - 10 - top, 0))
        let shift = (hasCurrent ? Share.switchShift : 0) - top
        let cardWidth = w - 32
        destinationHeading.frame = CGRect(x: 36.5, y: 85.5 + shift, width: cardWidth, height: 20)
        destinationCard.frame = CGRect(x: 16, y: 112 + shift, width: cardWidth, height: Share.fieldHeight)
        destinationCard.layer.cornerRadius = Share.fieldHeight / 2
        let parentShown = destinationParent.text != nil
        destinationIcon.frame = CGRect(x: 11, y: 0, width: 30, height: Share.fieldHeight)
        destinationName.frame = CGRect(x: 48.5, y: parentShown ? 3.5 : 0, width: cardWidth - 48.5 - 36,
                                       height: parentShown ? 20 : Share.fieldHeight)
        destinationParent.frame = CGRect(x: 49, y: 24, width: cardWidth - 49 - 36, height: 16)
        destinationChevron.frame = CGRect(x: cardWidth - 34.5, y: 0, width: 20, height: Share.fieldHeight)

        nameHeading.frame = CGRect(x: 38, y: 181.5 + shift, width: cardWidth, height: 20)
        nameCard.frame = CGRect(x: 16, y: 208 + shift, width: cardWidth, height: Share.fileRow)
        nameCard.layer.cornerRadius = 26
        thumb.frame = CGRect(x: 14, y: 10, width: 30, height: Share.fileRow - 20)
        nameField.frame = CGRect(x: 56.5, y: 0, width: cardWidth - 56.5 - 16, height: Share.fileRow)

        placeHeading.frame = CGRect(x: 36.5, y: 85.5 + shift, width: cardWidth, height: 20)
        placeCard.frame = CGRect(x: 16, y: 112 + shift, width: cardWidth, height: 54)
        placeCard.layer.cornerRadius = 19
        placeIcon.frame = CGRect(x: 10, y: 0, width: 28, height: 54)
        placeLabel.frame = CGRect(x: 44.5, y: 0, width: 140, height: 54)
        placeValue.frame = CGRect(x: 190, y: 0, width: 329, height: 54)
        placeArrows.frame = CGRect(x: 523, y: 0, width: 14, height: 54)

        let last: UIView = isCurrent ? placeCard : nameCard.isHidden ? destinationCard : nameCard
        scroll.contentSize = CGSize(width: w, height: last.frame.maxY + 16)
    }

    private func update() {
        guard isViewLoaded else { return }
        var intoNote = false
        if case .note = destination { intoNote = true }
        [destinationHeading, destinationCard].forEach { $0.isHidden = isCurrent }
        [nameHeading, nameCard].forEach { $0.isHidden = isCurrent || intoNote }
        [placeHeading, placeCard].forEach { $0.isHidden = !isCurrent }
        let names = destination.names()
        destinationName.text = names.name
        destinationParent.text = names.parent
        destinationIcon.image = Share.icon(for: destination)
        placeValue.text = place.title
        view.setNeedsLayout()
    }

    private func chooseDestination() {
        view.endEditing(true)
        let own = NoteLibrary.key(note.url)
        var use = PlacePickerViewController.Use()
        // (Not into itself.)
        use.allows = { kind in
            if case .note(let url) = kind { return NoteLibrary.key(url) != own }
            return true
        }
        let picker = PlacePickerViewController(zip: false, chosen: destination, use: use) { [weak self] chosen in
            self?.destination = chosen
            self?.update()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func choosePosition() {
        let groups = [QuickMemo.Place.allCases.map { CheckMenu.Row(title: $0.title, checked: $0 == place, id: "\($0.rawValue)") }]
        let menu = CheckMenu(groups: groups, keepsOpen: false) { [weak self] id in
            if let raw = Int(id), let chosen = QuickMemo.Place(rawValue: raw) {
                self?.place = chosen
                self?.update()
            }
            return []
        }
        Bubble.present(menu, from: placeCard, rect: placeArrows.frame, by: self, arrows: [.up, .down])
    }

    // MARK: The name

    func textFieldDidBeginEditing(_ textField: UITextField) {
        // Typed over at once.
        DispatchQueue.main.async { textField.selectAll(nil) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        if (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { textField.text = QuickMemo.listedName(of: note) }
    }

    // MARK: The buttons

    private func close() {
        guard !working else { return }
        view.endEditing(true)
        let closed = onClosed
        dismiss(animated: true) { closed?() }
    }

    private func save() {
        guard !working else { return }
        view.endEditing(true)
        working = true
        saveButton.isEnabled = false
        closeButton.isEnabled = false
        progress.isHidden = false
        spinner.startAnimating()
        if isCurrent { onSave?(.current(place)); return }
        switch destination {
        case .folder(let path): onSave?(.folder(path, name: nameField.text ?? ""))
        case .note(let url): onSave?(.note(url))
        }
    }
}
