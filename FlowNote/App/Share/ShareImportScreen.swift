import UIKit

/// 「FlowNoteに読み込む」: the sheet for files shared to FlowNote (Goodnotes' layout, measured on
/// its screen: 580 × 640). × closes it (nothing is read in). 「読み込み先:」 is where they go (a
/// folder, or a note: its pages at the end), chosen on 「場所を選択」; 「ファイル:」 lists them,
/// each name can be changed there. With a note open, 「新規書類／現在の書類」 at the top; 現在の書類
/// has only 「読み込む場所:」 (after or before the page shown, or at the end). A zip only goes
/// into a folder. The button at the bottom reads them in, then opens what was made.
final class ShareImportViewController: UIViewController, UITextFieldDelegate {
    enum Mode: Int { case newDocument, current }
    enum Place: Int, CaseIterable {
        case after, before, end
        var title: String {
            switch self {
            case .after: return "現在のページの後"
            case .before: return "現在のページの前"
            case .end: return "書類の最後"
            }
        }
    }

    static let sheet = CGSize(width: 580, height: 640)
    static let fieldHeight: CGFloat = 44
    static let fileRow: CGFloat = 60
    static let switchShift: CGFloat = 39
    static let buttonHeight: CGFloat = 44
    static let buttonSide: CGFloat = 32
    static let buttonBottom: CGFloat = 15

    let files: SharedFiles
    private weak var editor: InkNoteViewController?
    /// After reading in: the note to open and the page to show (nil: the first), and an alert
    /// (title, text) to show when something could not be read or several came in.
    private let finished: (_ open: (URL, Int?)?, _ report: (String, String)?) -> Void
    private(set) var mode: Mode = .newDocument
    private(set) var place: Place = .after
    private(set) var destination: ShareDestination
    private var working = false

    private let closeButton = GlassButton(.close)
    private let titleLabel = UILabel()
    private(set) lazy var modeSwitch = PositionSwitch(titles: ["新規書類", "現在の書類"], selected: 0)
    private let scroll = UIScrollView()
    private let destinationHeading = UILabel()
    let destinationCard = UIControl()
    private let destinationIcon = UIImageView()
    private let destinationName = UILabel()
    private let destinationParent = UILabel()
    private let destinationChevron = UIImageView()
    private let filesHeading = UILabel()
    private let filesCard = UIView()
    private var fileRows: [(thumb: UIImageView, name: UITextField, line: UIView)] = []
    let placeCard = UIControl()
    private let placeHeading = UILabel()
    private let placeIcon = UIImageView()
    private let placeLabel = UILabel()
    private let placeValue = UILabel()
    private let placeArrows = UIImageView()
    let readButton = UIButton(type: .system)
    private let progress = UIView()
    private let progressLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var batch: FileImportBatch?
    private var observer: NSObjectProtocol?

    init(files: SharedFiles, editor: InkNoteViewController?, destination: ShareDestination = .folder(""),
         finished: @escaping (_ open: (URL, Int?)?, _ report: (String, String)?) -> Void) {
        self.files = files
        self.editor = files.canGoIntoNote ? editor : nil
        self.finished = finished
        self.destination = destination
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    /// The sheet in its own stack (「場所を選択」 is pushed on it), as a form sheet.
    /// In a panel in the middle of the window, as the page list and the export screen are
    /// (fading in and out where it is); 「場所を選択」 comes in inside it.
    func inSheet() -> UINavigationController {
        let stack = SharePanelStack(rootViewController: self)
        stack.setNavigationBarHidden(true, animated: false)
        stack.modalPresentationStyle = .custom
        stack.transitioningDelegate = PagePanelTransition.shared
        stack.preferredContentSize = Self.sheet
        // Closed with × only (a tap beside it would drop the files).
        stack.isModalInPresentation = true
        return stack
    }

    /// Whether 「新規書類／現在の書類」 shows: a note is open and every file can go into it.
    var showsSwitch: Bool { editor != nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShareColors.background
        view.accessibilityIdentifier = "share"
        closeButton.accessibilityIdentifier = "share.close"
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        titleLabel.text = "FlowNoteに読み込む"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        modeSwitch.accessibilityIdentifier = "share.mode"
        modeSwitch.isHidden = !showsSwitch
        modeSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.mode = Mode(rawValue: self.modeSwitch.chosen) ?? .newDocument
            self.update()
        }, for: .valueChanged)

        for (label, text) in [(destinationHeading, "読み込み先:"), (filesHeading, "ファイル:"), (placeHeading, "読み込む場所:")] {
            label.text = text
            label.font = .systemFont(ofSize: 16, weight: .semibold)
            label.textColor = ShareColors.heading
        }
        for card in [destinationCard, filesCard, placeCard] as [UIView] {
            card.backgroundColor = ShareColors.card
            card.layer.cornerCurve = .continuous
        }
        destinationCard.accessibilityIdentifier = "share.destination"
        destinationCard.addAction(UIAction { [weak self] _ in self?.choosePlace() }, for: .touchUpInside)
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

        for (i, file) in files.files.enumerated() {
            let thumb = UIImageView()
            thumb.contentMode = .scaleAspectFit
            let name = UITextField()
            name.text = file.name
            name.font = .systemFont(ofSize: 17)
            name.returnKeyType = .done
            name.clearButtonMode = .whileEditing
            name.delegate = self
            name.tag = i
            name.accessibilityIdentifier = "share.file.\(i)"
            let line = UIView()
            line.backgroundColor = ShareColors.separator
            [thumb, name, line].forEach(filesCard.addSubview)
            fileRows.append((thumb, name, line))
            let url = file.url
            DispatchQueue.global(qos: .userInitiated).async {
                let picture = SharedFiles.thumbnail(of: url, size: CGSize(width: 30, height: 40))
                DispatchQueue.main.async { thumb.image = picture }
            }
        }

        placeCard.accessibilityIdentifier = "share.place"
        placeCard.addAction(UIAction { [weak self] _ in self?.choosePosition() }, for: .touchUpInside)
        placeIcon.image = HomeIcon.image("home-view-list")
        placeIcon.tintColor = .label
        placeIcon.contentMode = .center
        placeLabel.text = "読み込む場所:"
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
        readButton.configuration = config
        readButton.accessibilityIdentifier = "share.read"
        readButton.addAction(UIAction { [weak self] _ in self?.read() }, for: .touchUpInside)

        progress.backgroundColor = ShareColors.background.withAlphaComponent(0.92)
        progress.isHidden = true
        progressLabel.font = .systemFont(ofSize: 15)
        progressLabel.textAlignment = .center
        progressLabel.numberOfLines = 2
        progress.addSubview(spinner)
        progress.addSubview(progressLabel)

        for part in [destinationHeading, destinationCard, filesHeading, filesCard, placeHeading, placeCard] as [UIView] {
            scroll.addSubview(part)
        }
        scroll.alwaysBounceVertical = false
        scroll.keyboardDismissMode = .interactive
        for part in [scroll, closeButton, titleLabel, modeSwitch, readButton, progress] as [UIView] { view.addSubview(part) }
        update()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        update()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height, size = GlassButton.size
        closeButton.frame = CGRect(x: 32 - size / 2, y: 32 - size / 2, width: size, height: size)
        titleLabel.frame = CGRect(x: 90, y: 31.5 - 12, width: w - 180, height: 24)
        modeSwitch.frame = CGRect(x: 16, y: 80, width: w - 32, height: 32)
        let buttonTop = h - view.safeAreaInsets.bottom - Self.buttonBottom - Self.buttonHeight
        readButton.frame = CGRect(x: Self.buttonSide, y: buttonTop, width: w - 2 * Self.buttonSide, height: Self.buttonHeight)
        progress.frame = view.bounds
        spinner.center = CGPoint(x: w / 2, y: h / 2 - 20)
        progressLabel.frame = CGRect(x: 20, y: h / 2, width: w - 40, height: 44)

        // The fields scroll between the header and the button (many files).
        let top: CGFloat = 64
        scroll.frame = CGRect(x: 0, y: top, width: w, height: buttonTop - 10 - top)
        let shift = (showsSwitch ? Self.switchShift : 0) - top
        let cardWidth = w - 32
        destinationHeading.frame = CGRect(x: 36.5, y: 95.5 - 10 + shift, width: cardWidth, height: 20)
        destinationCard.frame = CGRect(x: 16, y: 112 + shift, width: cardWidth, height: Self.fieldHeight)
        destinationCard.layer.cornerRadius = Self.fieldHeight / 2
        let parentShown = destinationParent.text != nil
        destinationIcon.frame = CGRect(x: 26 - 15, y: 0, width: 30, height: Self.fieldHeight)
        destinationName.frame = CGRect(x: 48.5, y: parentShown ? 13.5 - 10 : 0, width: cardWidth - 48.5 - 36,
                                       height: parentShown ? 20 : Self.fieldHeight)
        destinationParent.frame = CGRect(x: 49, y: 32 - 8, width: cardWidth - 49 - 36, height: 16)
        destinationChevron.frame = CGRect(x: cardWidth - 24.5 - 10, y: 0, width: 20, height: Self.fieldHeight)

        filesHeading.frame = CGRect(x: 38, y: 191.5 - 10 + shift, width: cardWidth, height: 20)
        let filesHeight = Self.fileRow * CGFloat(max(fileRows.count, 1))
        filesCard.frame = CGRect(x: 16, y: 208 + shift, width: cardWidth, height: filesHeight)
        filesCard.layer.cornerRadius = 26
        for (i, row) in fileRows.enumerated() {
            let y = CGFloat(i) * Self.fileRow
            row.thumb.frame = CGRect(x: 14, y: y + 10, width: 30, height: Self.fileRow - 20)
            row.name.frame = CGRect(x: 56.5, y: y, width: cardWidth - 56.5 - 16, height: Self.fileRow)
            row.line.frame = CGRect(x: 20, y: y + Self.fileRow - 0.5, width: cardWidth - 40.5, height: 1)
            row.line.isHidden = i == fileRows.count - 1
        }

        placeHeading.frame = CGRect(x: 36.5, y: 95.5 - 10 + shift, width: cardWidth, height: 20)
        placeCard.frame = CGRect(x: 16, y: 112 + shift, width: cardWidth, height: 54)
        placeCard.layer.cornerRadius = 19
        placeIcon.frame = CGRect(x: 24 - 14, y: 0, width: 28, height: 54)
        placeLabel.frame = CGRect(x: 44.5, y: 0, width: 140, height: 54)
        // As measured on Goodnotes (05): the value ends at x 535 and ⌃⌄ is centred on x 546 in
        // the sheet (the card starts at 16).
        placeValue.frame = CGRect(x: 190, y: 0, width: 535 - 16 - 190, height: 54)
        placeArrows.frame = CGRect(x: 546 - 16 - 7, y: 0, width: 14, height: 54)

        let bottom = (mode == .current ? placeCard.frame.maxY : filesCard.frame.maxY) + 16
        scroll.contentSize = CGSize(width: w, height: bottom)
    }

    /// The fields for the mode, the destination's name, the button's words.
    func update() {
        guard isViewLoaded else { return }
        let current = mode == .current
        [destinationHeading, destinationCard, filesHeading, filesCard].forEach { $0.isHidden = current }
        [placeHeading, placeCard].forEach { $0.isHidden = !current }
        let names = destination.names()
        destinationName.text = names.name
        destinationParent.text = names.parent
        destinationIcon.image = Self.icon(for: destination)
        placeValue.text = place.title
        let title = current ? "現在の書類に読み込む" : "「\(names.name)」に読み込む"
        readButton.configuration?.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        readButton.accessibilityLabel = title
        view.setNeedsLayout()
    }

    static func icon(for destination: ShareDestination) -> UIImage? {
        switch destination {
        case .folder(let path) where path.isEmpty:
            return HomeIcon.original("home-documents-selected") ?? PlacePickerViewController.symbol("folder.fill", HomeColors.folder)
        case .folder:
            return HomeIcon.original("share-folder") ?? PlacePickerViewController.symbol("folder.fill", ShareColors.folder)
        case .note(let url):
            let entry = NoteLibrary.shared.entry(at: url)
            let cover = entry.flatMap { CoverStore.shared.kept($0) ?? ($0.cover == nil ? nil : CoverStore.read($0.thumbnailURL)) }
            return cover.map { PlacePickerViewController.fitted($0, in: CGSize(width: 22, height: 22)) }
                ?? PlacePickerViewController.symbol("book.closed", .secondaryLabel)
        }
    }

    // MARK: Choosing

    func choosePlace() {
        view.endEditing(true)
        let picker = PlacePickerViewController(zip: files.hasZip, chosen: destination) { [weak self] chosen in
            self?.destination = chosen
            self?.update()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    /// 「読み込む場所」 set (as the bubble does).
    func choose(_ chosen: Place) {
        place = chosen
        update()
    }

    /// The field's value and its ⌃⌄ (for the tests).
    var placeParts: (card: UIView, value: UILabel, arrows: UIImageView) { (placeCard, placeValue, placeArrows) }

    func choosePosition() {
        let groups = [Place.allCases.map { CheckMenu.Row(title: $0.title, checked: $0 == place, id: "\($0.rawValue)") }]
        let menu = CheckMenu(groups: groups, keepsOpen: false) { [weak self] id in
            if let raw = Int(id), let chosen = Place(rawValue: raw) { self?.choose(chosen) }
            return []
        }
        Bubble.present(menu, from: placeCard, rect: placeArrows.frame, by: self, arrows: [.up, .down])
    }

    // MARK: Names

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        files.rename(textField.tag, to: textField.text ?? "")
        textField.text = files.files[textField.tag].name
    }

    // MARK: Reading in

    private func close() {
        view.endEditing(true)
        files.discard()
        dismiss(animated: true)
    }

    private func showProgress(_ text: String) {
        progress.isHidden = false
        spinner.startAnimating()
        progressLabel.text = text
    }

    func read() {
        guard !working else { return }
        view.endEditing(true)
        working = true
        readButton.isEnabled = false
        closeButton.isEnabled = false
        if mode == .current, let editor {
            let note = editor.note
            let current = editor.currentPageIndex
            let index: Int
            switch place {
            case .after: index = min(current + 1, note.pageCount)
            case .before: index = current
            case .end: index = note.pageCount
            }
            showProgress("読み込み中…")
            PageImport.add(files.urls, to: note, at: index) { [weak self, weak editor] failures, added in
                if added > 0 { editor?.showPage(index, animated: true) }
                self?.done(open: nil, failures: failures, total: nil)
            }
            return
        }
        switch destination {
        case .note(let url):
            showProgress("読み込み中…")
            NoteLibrary.shared.open(url) { [weak self] result in
                guard let self else { return }
                switch result {
                case .failure(let error):
                    self.done(open: nil, failures: ["\(url.deletingPathExtension().lastPathComponent): \(error.localizedDescription)"], total: nil)
                case .success(let note):
                    let first = note.pageCount
                    PageImport.add(self.files.urls, to: note, at: first) { failures, added in
                        NoteLibrary.shared.close(note)
                        self.done(open: added > 0 ? (url, first) : nil, failures: failures, total: nil)
                    }
                }
            }
        case .folder(let folder):
            let batch = FileImportBatch(library: .shared)
            self.batch = batch
            showProgress("読み込み中…")
            observer = NotificationCenter.default.addObserver(forName: .flowNoteImportChanged, object: nil, queue: .main) { [weak self, weak batch] _ in
                guard let self, let state = batch?.state else { return }
                let part = state.part.map { "（\($0.done)/\($0.all)）" } ?? ""
                self.showProgress("\(state.count)件中\(state.index)件目を読み込み中\n「\(state.file)」\(part)")
            }
            batch.finished = { [weak self] outcome in
                guard let self else { return }
                let report: (String, String)? = outcome.total > 1 || outcome.imported < outcome.total
                    ? (outcome.imported == outcome.total ? "読み込みました" : "読み込めなかったものがあります", FileImportBatch.describe(outcome))
                    : nil
                // A zip's notes are not opened; else the (first) note made.
                let open = outcome.notes.first.map { ($0, Optional<Int>.none) }
                self.files.discard()
                self.dismiss(animated: true) { self.finished(open, report) }
            }
            batch.run(files.urls, into: folder)
        }
    }

    /// Pages went into a note: the sheet goes, the note opens (when it was not the open one), and
    /// what could not be read is said.
    private func done(open: (URL, Int?)?, failures: [String], total: Int?) {
        files.discard()
        let report = failures.isEmpty ? nil : ("読み込めなかったものがあります", failures.joined(separator: "\n"))
        dismiss(animated: true) { self.finished(open, report) }
    }
}

/// The share sheet's stack: a panel of the sheet's size.
final class SharePanelStack: UINavigationController, SizedPanel {
    var panelSize: CGSize { ShareImportViewController.sheet }
}
