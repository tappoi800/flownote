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
/// chosen format's options. ✓ makes the file ("作成中" meanwhile), then the share sheet opens.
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
    /// folders and several items from it (one zip: `FolderArchive`).
    private enum Target {
        case note(NoteDocument)
        case entry(NoteLibrary.Entry)
        case zip([HomeItem], FolderArchive.Layout)
    }
    private let target: Target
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
    private let working = UIView()
    private(set) var isWorking = false
    /// CI and tests: the files made (instead of the share sheet) when set.
    var onMade: (([URL]) -> Void)?

    init(note: NoteDocument, pages: [Int]?) {
        target = .note(note)
        let chosen = pages.map { Array(Set($0)).sorted() }
        allPages = chosen == nil || chosen?.count == note.pageCount
        request = ExportRequest(name: note.title, pages: allPages ? nil : chosen)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .custom
        transitioningDelegate = PagePanelTransition.shared
        preferredContentSize = panelSize
    }

    /// The home screen's chosen items: one note, whole; else one zip of them (folders keep
    /// their nesting; each note is named after itself in it), named after the one folder chosen,
    /// else "書類".
    init(items: [HomeItem]) {
        allPages = true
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
        let rows = Self.optionTitles(request.format).count
        let fieldBottom = Self.fieldTop + Self.fieldHeight
        let height = rows == 0 ? fieldBottom + Self.bottom
            : fieldBottom + Self.optionsGap + CGFloat(rows) * Self.rowHeight + Self.bottom
        return CGSize(width: Self.width, height: height)
    }

    static func optionTitles(_ format: ExportRequest.Format) -> [String] {
        switch format {
        case .pdf: return ["元のPDFの大きさで書き出す", "手書きを含める"]
        case .image: return ["ZIPにまとめる", "画質"]
        case .flownote: return []
        }
    }

    /// ✓ can be pressed: a file name, and nothing being made.
    var canExport: Bool { !NoteExporter.fileName(nameField.text ?? request.name).isEmpty && !isWorking }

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
        nameField.text = request.name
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
        makeWorkingView()
        buildOptions()
        updateDone()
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
        working.center = CGPoint(x: w / 2, y: view.bounds.height / 2 + 10)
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
        let titles = Self.optionTitles(request.format)
        optionsHeading.isHidden = titles.isEmpty
        optionsCard.isHidden = titles.isEmpty
        for (i, title) in titles.enumerated() {
            let row = UIView()
            let label = UILabel()
            label.text = title
            label.font = .systemFont(ofSize: 17)
            label.tag = 1
            row.addSubview(label)
            let control: UIControl
            switch (request.format, i) {
            case (.image, 1):
                let quality = UISegmentedControl(items: ["標準", "高画質"])
                quality.selectedSegmentIndex = request.highQuality ? 1 : 0
                quality.accessibilityIdentifier = "export.quality"
                quality.addAction(UIAction { [weak self, weak quality] _ in
                    self?.request.highQuality = quality?.selectedSegmentIndex == 1
                }, for: .valueChanged)
                control = quality
            default:
                let toggle = UISwitch()
                switch (request.format, i) {
                case (.pdf, 0):
                    toggle.isOn = request.originalSize
                    toggle.accessibilityIdentifier = "export.originalSize"
                    toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.request.originalSize = toggle?.isOn ?? false },
                                     for: .valueChanged)
                case (.pdf, _):
                    toggle.isOn = request.includeInk
                    toggle.accessibilityIdentifier = "export.includeInk"
                    toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.request.includeInk = toggle?.isOn ?? true },
                                     for: .valueChanged)
                default:
                    toggle.isOn = request.zip
                    toggle.accessibilityIdentifier = "export.zip"
                    toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.request.zip = toggle?.isOn ?? false },
                                     for: .valueChanged)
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

    private func makeWorkingView() {
        working.bounds = CGRect(x: 0, y: 0, width: 128, height: 104)
        working.backgroundColor = UIColor(white: 0, alpha: 0.72)
        working.layer.cornerRadius = 18
        working.layer.cornerCurve = .continuous
        working.isHidden = true
        working.accessibilityIdentifier = "export.working"
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = .white
        spinner.startAnimating()
        spinner.center = CGPoint(x: 64, y: 42)
        let label = UILabel(frame: CGRect(x: 0, y: 68, width: 128, height: 22))
        label.text = "作成中"
        label.textColor = .white
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textAlignment = .center
        working.addSubview(spinner)
        working.addSubview(label)
        view.addSubview(working)
    }

    private func setWorking(_ on: Bool) {
        isWorking = on
        working.isHidden = !on
        view.bringSubviewToFront(working)
        for part in (blocks as [UIView]) + [nameField, optionsCard] { part.isUserInteractionEnabled = !on }
        updateDone()
    }

    /// ✓: the file is made, then shared.
    func export() {
        guard canExport else { return }
        nameField.resignFirstResponder()
        request.name = nameField.text ?? request.name
        setWorking(true)
        let request = self.request
        let make: (@escaping (Result<[URL], Error>) -> Void) -> Void
        switch target {
        case .note(let note): make = { done in NoteExporter.make(request, note: note, done: done) }
        case .entry(let entry): make = { done in Self.make(request, entry: entry, done: done) }
        case .zip(_, let layout): make = { done in Self.makeZip(request, layout: layout, done: done) }
        }
        make { [weak self] result in
            guard let self else { return }
            self.setWorking(false)
            switch result {
            case .success(let files):
                if let onMade = self.onMade { return onMade(files) }
                self.share(files)
            case .failure(let error):
                let alert = UIAlertController(title: "書き出せませんでした", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(alert, animated: true)
            }
        }
    }

    /// One note of the home screen: read in, made, then let go.
    private static func make(_ request: ExportRequest, entry: NoteLibrary.Entry, done: @escaping (Result<[URL], Error>) -> Void) {
        NoteLibrary.shared.open(entry.url) { opened in
            switch opened {
            case .failure(let error): done(.failure(error))
            case .success(let note):
                NoteExporter.make(request, note: note) { result in
                    NoteLibrary.shared.close(note)
                    done(result)
                }
            }
        }
    }

    /// The zip: each note made in turn (named after itself, in its folder of the zip), then the
    /// zip with the folders' list. A note that fails stops the export (its name in the message).
    private static func makeZip(_ request: ExportRequest, layout: FolderArchive.Layout,
                                done: @escaping (Result<[URL], Error>) -> Void) {
        var files: [(path: String, url: URL)] = []
        var used = Set<String>()
        func finish() {
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { () throws -> [URL] in
                    let data = try FolderArchive.zip(files, folders: layout.folders)
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let file = folder.appendingPathComponent("\(NoteExporter.fileName(request.name)).zip")
                    try data.write(to: file)
                    return [file]
                }
                DispatchQueue.main.async { done(result) }
            }
        }
        func next(_ rest: ArraySlice<FolderArchive.Job>) {
            guard let job = rest.first else { return finish() }
            var one = request
            one.name = job.entry.title
            make(one, entry: job.entry) { result in
                switch result {
                case .failure(let error):
                    done(.failure(NoteFileError.io("\(job.entry.title): \(error.localizedDescription)")))
                case .success(let made):
                    files += FolderArchive.paths(for: made, title: job.entry.title, directory: job.directory, used: &used)
                    next(rest.dropFirst())
                }
            }
        }
        next(layout.jobs[...])
    }

    private func share(_ files: [URL]) {
        guard view.window != nil else { return }
        let activity = UIActivityViewController(activityItems: files, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = doneButton
        activity.popoverPresentationController?.sourceRect = doneButton.bounds
        activity.completionWithItemsHandler = { [weak self] _, completed, _, _ in
            // Shared or saved: the export is done.
            if completed { self?.dismiss(animated: true) }
        }
        present(activity, animated: true)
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
