import UIKit

// MARK: - The tool bar's export menu

/// The tool bar's export button opens this bubble: "このページを書き出す" and "すべてを書き出す".
/// Either opens the export screen (`ExportViewController`).
enum ExportMenu {
    static func items(page: @escaping () -> Void, all: @escaping () -> Void) -> [MenuCardView.Item] {
        [MenuCardView.Item(title: "このページを書き出す", icon: "page-export", id: "export.page", run: page),
         MenuCardView.Item(title: "すべてを書き出す", icon: "export-all", id: "export.all", run: all)]
    }

    /// Shows the menu under `button`; returns it (closing it can be watched).
    @discardableResult
    static func show(from button: UIView, by presenter: UIViewController, page: @escaping () -> Void,
                     all: @escaping () -> Void) -> UIViewController {
        PageMenu.show(items(page: page, all: all), below: button, by: presenter)
    }
}

// MARK: - A format's block

/// One of the three formats (PDF, イメージ, FlowNote): its name at the top left, its mark at the
/// bottom right; in its colour (border, name, mark, a light fill) when chosen, black when not.
final class ExportFormatBlock: UIControl {
    struct Look {
        let title: String
        let icon: String
        let color: UIColor
        let fill: UIColor
    }

    static let size = CGSize(width: 157, height: 90)
    static var looks: [ExportRequest.Format: Look] {
        [
            .pdf: Look(title: "PDF", icon: "export-pdf",
                       color: ThemeColor.color("export.pdf", ThemeColor.hex(0xB23A2E)),
                       fill: ThemeColor.color("export.pdfFill", ThemeColor.hex(0xF2DCD8))),
            .image: Look(title: "イメージ", icon: "export-image",
                         color: ThemeColor.color("export.image", ThemeColor.hex(0x5E7A3A)),
                         fill: ThemeColor.color("export.imageFill", ThemeColor.hex(0xE2EAD6))),
            .flownote: Look(title: "FlowNote", icon: "export-flownote",
                            color: ThemeColor.color("export.flownote", ThemeColor.hex(0x6B4A36)),
                            fill: ThemeColor.color("export.flownoteFill", ThemeColor.hex(0xE8DDD3))),
        ]
    }

    let format: ExportRequest.Format
    private let look: Look
    private let label = UILabel()
    private let mark = UIImageView()

    init(_ format: ExportRequest.Format) {
        self.format = format
        look = Self.looks[format]!
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        layer.cornerRadius = 15
        layer.cornerCurve = .continuous
        layer.borderWidth = 1.5
        label.text = look.title
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        mark.image = PagePanelStyle.icon(look.icon)
        mark.contentMode = .center
        addSubview(label)
        addSubview(mark)
        accessibilityIdentifier = "export.\(["pdf", "image", "flownote"][format.rawValue])"
        accessibilityLabel = look.title
        isAccessibilityElement = true
        accessibilityTraits = .button
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isSelected: Bool { didSet { update() } }
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.7 : 1 } }

    private func update() {
        let color = isSelected ? look.color : .black
        layer.borderColor = (isSelected ? look.color : PagePanelStyle.separator).cgColor
        backgroundColor = isSelected ? look.fill : PagePanelStyle.background
        label.textColor = color
        mark.tintColor = color
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 12, y: 8, width: bounds.width - 24, height: 24)
        mark.frame = CGRect(x: bounds.width - 27.5 - 15, y: bounds.height - 26.5 - 15, width: 30, height: 30)
    }
}

// MARK: - The export screen

/// The export screen, in the middle of the window (as the page list): × and ✓ at the top, the
/// three formats, the file name (the note's name at first; only the file's name changes), the
/// chosen format's options. ✓ makes the file (`ExportProgressView` meanwhile), then the share sheet opens.
/// Every export goes through it: the tool bar's menu, a page's menu, selection mode and the
/// home screen's selection (whole notes, each read in only while it is made).
final class ExportViewController: UIViewController, SizedPanel, UITextFieldDelegate {
    static let width: CGFloat = 535
    static let side: CGFloat = 15.5
    static let blocksTop: CGFloat = 90
    static let fieldTop: CGFloat = 228
    static let fieldHeight: CGFloat = 43.5
    static let rowHeight: CGFloat = 44
    static let optionsGap: CGFloat = 50
    static let bottom: CGFloat = 26.5
    static var grey: UIColor { ThemeColor.color("panel.grey", ThemeColor.hex(0x8C8279)) }

    /// What is exported: an open note (all or some pages), a whole note from the home screen, or
    /// folders and several items from it (one zip: `FolderArchive`; notes alone: a file each, or
    /// one zip).
    private enum Target {
        case note(NoteDocument)
        case entry(NoteLibrary.Entry)
        case zip([HomeItem], FolderArchive.Layout)
    }
    private let target: Target
    /// Several notes and no folder: 「ZIPにまとめる」 is offered with every format.
    private let isSeveralNotes: Bool
    /// They become a file each, named after themselves.
    private var isEach: Bool { isSeveralNotes && !request.zip }
    private(set) var request: ExportRequest
    private let allPages: Bool
    private let closeButton = GlassButton(.close)
    private let doneButton = GlassButton(.done)
    private let titleLabel = UILabel()
    private let blocks = ExportRequest.Format.allCases.map { ExportFormatBlock($0) }
    private let nameHeading = UILabel()
    private let nameField = UITextField()
    private let optionsHeading = UILabel()
    private let optionsCard = UIView()
    private var optionRows: [UIView] = []
    private let working = ExportProgressView()
    private(set) var isWorking = false
    /// The export under way, or whose files were last shared.
    private var job: ExportJob?
    private var progressTimer: Timer?
    /// When the progress came on screen (nil: not yet; a small export is over before).
    private var workingShown: CFTimeInterval?
    /// A quick export shows no progress; one that shows it shows it for a moment at least.
    private static let workingDelay: TimeInterval = 0.4
    private static let workingLeast: TimeInterval = 0.6
    /// CI and tests: the files made (instead of the share sheet) when set.
    var onMade: (([URL]) -> Void)?

    init(note: NoteDocument, pages: [Int]?) {
        target = .note(note)
        isSeveralNotes = false
        let chosen = pages.map { Array(Set($0)).sorted() }
        allPages = chosen == nil || chosen?.count == note.pageCount
        request = ExportRequest(name: note.title, pages: allPages ? nil : chosen)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .custom
        transitioningDelegate = PagePanelTransition.shared
        preferredContentSize = panelSize
    }

    /// The home screen's chosen items: one note, whole; several notes, a file each or (ZIPにまとめる)
    /// one zip; with a folder among them always one zip (folders keep their nesting; each note is
    /// named after itself in it), named after the one folder chosen, else "書類".
    init(items: [HomeItem]) {
        allPages = true
        isSeveralNotes = items.count > 1 && !items.contains(where: \.isFolder)
        if items.count == 1, case .note(let entry) = items[0] {
            target = .entry(entry)
            request = ExportRequest(name: entry.title, pages: nil)
        } else {
            let library = NoteLibrary.shared
            let layout = FolderArchive.layout(notes: items.compactMap(\.entry), folders: items.compactMap(\.folder),
                                              allNotes: library.entries + library.shortcuts, allFolders: library.folders)
            target = .zip(items, layout)
            request = ExportRequest(name: layout.name, pages: nil)
        }
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .custom
        transitioningDelegate = PagePanelTransition.shared
        preferredContentSize = panelSize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The title: all pages, or some; the home screen's notes.
    var titleText: String {
        switch target {
        case .entry: return "書類を書き出す"
        case .zip(let items, _):
            if items.count == 1 { return "フォルダを書き出す" }
            return items.contains(where: \.isFolder) ? "\(items.count)個の項目を書き出す" : "\(items.count)個の書類を書き出す"
        case .note: break
        }
        return allPages ? "すべてを書き出す" : "選択中のページを書き出す"
    }

    /// As tall as the chosen format's options need.
    var panelSize: CGSize {
        let rows = options.count
        let fieldBottom = Self.fieldTop + Self.fieldHeight
        let height = rows == 0 ? fieldBottom + Self.bottom
            : fieldBottom + Self.optionsGap + CGFloat(rows) * Self.rowHeight + Self.bottom
        return CGSize(width: Self.width, height: height)
    }

    private enum Option: String {
        case zip = "ZIPにまとめる"
        case originalSize = "元のPDFの大きさで書き出す"
        case includeInk = "手書きを含める"
        case quality = "画質"
    }

    /// The chosen format's options, from the top.
    private var options: [Option] {
        let first: [Option] = isSeveralNotes || request.format == .image ? [.zip] : []
        switch request.format {
        case .pdf: return first + [.originalSize, .includeInk]
        case .image: return first + [.quality]
        case .flownote: return first
        }
    }

    /// ✓ can be pressed: a file name (not needed for a file each), and nothing being made.
    var canExport: Bool { (isEach || !NoteExporter.fileName(nameField.text ?? request.name).isEmpty) && !isWorking }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PagePanelStyle.background
        view.accessibilityIdentifier = "exportScreen"
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        doneButton.accessibilityLabel = "書き出す"
        doneButton.accessibilityIdentifier = "export.done"
        doneButton.addAction(UIAction { [weak self] _ in self?.export() }, for: .touchUpInside)
        titleLabel.text = titleText
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        for block in blocks {
            block.isSelected = block.format == request.format
            block.addAction(UIAction { [weak self, weak block] _ in
                guard let self, let block, !self.isWorking else { return }
                self.choose(block.format)
            }, for: .touchUpInside)
        }
        nameHeading.text = "ファイル名"
        optionsHeading.text = "オプション"
        for heading in [nameHeading, optionsHeading] {
            heading.font = .systemFont(ofSize: 15, weight: .semibold)
            heading.textColor = Self.grey
        }
        nameField.font = .systemFont(ofSize: 17)
        nameField.backgroundColor = .white
        nameField.layer.cornerRadius = Self.fieldHeight / 2
        nameField.layer.cornerCurve = .continuous
        nameField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 10))
        nameField.leftViewMode = .always
        nameField.clearButtonMode = .whileEditing
        nameField.returnKeyType = .done
        nameField.autocorrectionType = .no
        nameField.delegate = self
        nameField.accessibilityIdentifier = "export.name"
        nameField.addAction(UIAction { [weak self] _ in self?.nameChanged() }, for: .editingChanged)
        optionsCard.backgroundColor = .white
        optionsCard.layer.cornerRadius = 13
        optionsCard.layer.cornerCurve = .continuous
        optionsCard.clipsToBounds = true
        for part in [closeButton, doneButton, titleLabel, nameHeading, nameField, optionsHeading, optionsCard] as [UIView] {
            view.addSubview(part)
        }
        blocks.forEach { view.addSubview($0) }
        working.isHidden = true
        working.onStop = { [weak self] in self?.stop() }
        view.addSubview(working)
        buildOptions()
        showName()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let mid: CGFloat = 31.5, inset: CGFloat = 31
        closeButton.frame = CGRect(x: inset - 22, y: mid - 22, width: 44, height: 44)
        doneButton.frame = CGRect(x: w - inset - 22, y: mid - 22, width: 44, height: 44)
        titleLabel.frame = CGRect(x: 70, y: mid - 12, width: w - 140, height: 24)
        // The blocks fill the width: 15.5 at the sides, the rest shared between the gaps.
        let blockWidth = min(ExportFormatBlock.size.width, (w - 2 * Self.side - 2 * 12) / 3)
        let gap = (w - 2 * Self.side - 3 * blockWidth) / 2
        for (i, block) in blocks.enumerated() {
            block.frame = CGRect(x: Self.side + CGFloat(i) * (blockWidth + gap), y: Self.blocksTop,
                                 width: blockWidth, height: ExportFormatBlock.size.height)
        }
        nameHeading.frame = CGRect(x: inset, y: Self.fieldTop - 17.5 - 10, width: w - 2 * inset, height: 20)
        nameField.frame = CGRect(x: Self.side, y: Self.fieldTop, width: w - 2 * Self.side, height: Self.fieldHeight)
        let optionsTop = Self.fieldTop + Self.fieldHeight + Self.optionsGap
        optionsHeading.frame = CGRect(x: inset, y: optionsTop - 16.5 - 10, width: w - 2 * inset, height: 20)
        optionsCard.frame = CGRect(x: Self.side, y: optionsTop, width: w - 2 * Self.side,
                                   height: CGFloat(optionRows.count) * Self.rowHeight)
        layoutOptions()
        working.frame = view.bounds
    }

    /// Closed while a file is made: that stops too.
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isBeingDismissed else { return }
        if isWorking { return stop() }
        // Made, but not shared after all.
        if let job { DispatchQueue.global(qos: .utility).async { job.cleanUp() } }
    }

    // MARK: Formats and options

    private func choose(_ format: ExportRequest.Format) {
        guard format != request.format else { return }
        request.format = format
        for block in blocks { block.isSelected = block.format == format }
        buildOptions()
        view.setNeedsLayout()
        preferredContentSize = panelSize
    }

    /// Chooses a format as a tap would (CI and tests).
    func chooseForTesting(_ format: ExportRequest.Format) { choose(format) }

    private func buildOptions() {
        optionRows.forEach { $0.removeFromSuperview() }
        optionRows = []
        let options = self.options
        optionsHeading.isHidden = options.isEmpty
        optionsCard.isHidden = options.isEmpty
        for (i, option) in options.enumerated() {
            let row = UIView()
            let label = UILabel()
            label.text = option.rawValue
            label.font = .systemFont(ofSize: 17)
            label.tag = 1
            row.addSubview(label)
            let control: UIControl
            switch option {
            case .quality:
                let quality = UISegmentedControl(items: ["標準", "高画質"])
                quality.selectedSegmentIndex = request.highQuality ? 1 : 0
                quality.accessibilityIdentifier = "export.quality"
                quality.addAction(UIAction { [weak self, weak quality] _ in
                    self?.request.highQuality = quality?.selectedSegmentIndex == 1
                }, for: .valueChanged)
                control = quality
            default:
                let toggle = UISwitch()
                switch option {
                case .originalSize:
                    toggle.isOn = request.originalSize
                    toggle.accessibilityIdentifier = "export.originalSize"
                    toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.request.originalSize = toggle?.isOn ?? false },
                                     for: .valueChanged)
                case .includeInk:
                    toggle.isOn = request.includeInk
                    toggle.accessibilityIdentifier = "export.includeInk"
                    toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.request.includeInk = toggle?.isOn ?? true },
                                     for: .valueChanged)
                default:
                    toggle.isOn = request.zip
                    toggle.accessibilityIdentifier = "export.zip"
                    toggle.addAction(UIAction { [weak self, weak toggle] _ in
                        self?.request.zip = toggle?.isOn ?? false
                        self?.showName()
                    }, for: .valueChanged)
                }
                control = toggle
            }
            control.tag = 2
            row.addSubview(control)
            if i > 0 {
                let line = UIView()
                line.backgroundColor = PagePanelStyle.separator
                line.tag = 3
                row.addSubview(line)
            }
            optionsCard.addSubview(row)
            optionRows.append(row)
        }
    }

    private func layoutOptions() {
        let w = optionsCard.bounds.width
        let hairline = 1 / max(view.traitCollection.displayScale, 1)
        for (i, row) in optionRows.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(i) * Self.rowHeight, width: w, height: Self.rowHeight)
            guard let control = row.viewWithTag(2) else { continue }
            let size = control is UISegmentedControl ? CGSize(width: 170, height: 32) : control.sizeThatFits(.zero)
            control.frame = CGRect(x: w - 16 - size.width, y: (Self.rowHeight - size.height) / 2, width: size.width, height: size.height)
            row.viewWithTag(1)?.frame = CGRect(x: 16, y: 0, width: control.frame.minX - 28, height: Self.rowHeight)
            row.viewWithTag(3)?.frame = CGRect(x: 16, y: 0, width: w - 16, height: hairline)
        }
    }

    // MARK: File name

    /// The name as it is to be; for a file each, only what they will be called.
    private func showName() {
        if isEach { nameField.resignFirstResponder() }
        nameField.isEnabled = !isEach
        nameField.text = isEach ? nil : request.name
        nameField.placeholder = isEach ? "それぞれのノートの名前になります" : nil
        updateDone()
    }

    private func nameChanged() {
        request.name = nameField.text ?? ""
        updateDone()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func updateDone() {
        doneButton.isEnabled = canExport
    }

    /// Tests: the file name typed, and whether ✓ can be pressed.
    func setNameForTesting(_ name: String) {
        nameField.text = name
        nameChanged()
    }

    var doneEnabledForTesting: Bool { doneButton.isEnabled }

    // MARK: Making the file

    private func setWorking(_ on: Bool) {
        isWorking = on
        progressTimer?.invalidate()
        progressTimer = nil
        workingShown = nil
        working.isHidden = true
        for part in (blocks as [UIView]) + [nameField, optionsCard] { part.isUserInteractionEnabled = !on }
        updateDone()
        guard on, let job else { return }
        let began = CACurrentMediaTime()
        // Looked at ten times a second; the export itself does not wait for the screen.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self, weak job] timer in
            guard let self, let job, self.job === job else { return timer.invalidate() }
            if self.workingShown == nil {
                guard CACurrentMediaTime() - began >= Self.workingDelay else { return }
                self.workingShown = CACurrentMediaTime()
                self.working.show(job.state, animated: false)
                self.view.bringSubviewToFront(self.working)
                self.view.bringSubviewToFront(self.closeButton)
                self.working.isHidden = false
            }
            self.working.show(job.state, animated: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    /// The red button, or the screen closed: stopped at once here (the work ends at its next page
    /// or file and deletes what it made); everything chosen stays.
    func stop() {
        guard isWorking else { return }
        job?.cancel()
        job = nil
        setWorking(false)
    }

    /// ✓: the file is made, then shared.
    func export() {
        guard canExport else { return }
        nameField.resignFirstResponder()
        if !isEach { request.name = nameField.text ?? request.name }
        // The files last shared are not needed any more.
        if let last = job { DispatchQueue.global(qos: .utility).async { last.cleanUp() } }
        let job = ExportJob()
        self.job = job
        setWorking(true)
        let done: NoteExporter.Done = { [weak self] result in
            guard let self, self.job === job else {
                // Stopped or closed meanwhile.
                return DispatchQueue.global(qos: .utility).async { job.cleanUp() }
            }
            self.finished(job, result)
        }
        switch target {
        case .note(let note): NoteExporter.make(request, note: note, job: job, done: done)
        case .entry(let entry): NoteExporter.make(request, entry: entry, job: job, done: done)
        case .zip(_, let layout) where isEach: NoteExporter.makeEach(request, layout: layout, job: job, done: done)
        case .zip(_, let layout):
            var asked = request
            // (One zip of them all: not one a note in it as well.)
            if isSeveralNotes { asked.zip = false }
            NoteExporter.makeZip(asked, layout: layout, job: job, done: done)
        }
    }

    private func finished(_ job: ExportJob, _ result: Result<[URL], Error>) {
        // On screen: the full bar for a moment.
        if let shown = workingShown {
            progressTimer?.invalidate()
            progressTimer = nil
            working.show(job.state, animated: true)
            let wait = max(Self.workingLeast - (CACurrentMediaTime() - shown), 0.25)
            workingShown = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, self.job === job else {
                    return DispatchQueue.global(qos: .utility).async { job.cleanUp() }
                }
                self.finished(job, result)
            }
            return
        }
        setWorking(false)
        switch result {
        case .success(let files):
            if let onMade { return onMade(files) }
            share(files)
        case .failure(let error):
            self.job = nil
            if error is ExportJob.Cancelled { return }
            let alert = UIAlertController(title: "書き出せませんでした", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    private func share(_ files: [URL]) {
        guard view.window != nil else { return }
        let activity = UIActivityViewController(activityItems: files, applicationActivities: nil)
        activity.completionWithItemsHandler = { [weak self] _, completed, _, _ in
            // Shared or saved: the export is done.
            guard completed, let self else { return }
            self.job = nil
            self.dismiss(animated: true)
        }
        activity.present(inMiddleBy: self)
    }
}

// MARK: - CI

extension InkNoteViewController {
    /// CI (`-FlowNoteDemoTabs export-…`), in a window as big as an 11-inch iPad's in landscape:
    /// the tool bar's export menu (`export-menu`), and the export screen for all pages with each
    /// format chosen (`export-pdf`, `export-image`, `export-flownote`).
    func runExportDemo(_ demo: String) {
        if let window = view.window {
            let screen = window.bounds.size
            window.frame = CGRect(x: 0, y: 0, width: min(screen.width, 1210), height: min(screen.height, 834))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            switch demo {
            case "export-menu":
                self.chromeTapped(.export)
            default:
                let screen = self.showExport(pages: nil)
                let format: ExportRequest.Format = demo == "export-image" ? .image : demo == "export-flownote" ? .flownote : .pdf
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { screen?.chooseForTesting(format) }
            }
        }
    }
}
