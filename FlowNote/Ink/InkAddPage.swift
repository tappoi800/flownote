import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// The tool bar's add-page button: the add-page panel, and what each of its choices does (the
/// new pages always go where the panel's switch said).
extension InkNoteViewController: AddPageHost {
    /// Opens the add-page panel out of the tool bar's button (the button stays selected while it
    /// is open).
    func showAddPagePanel() {
        guard !note.policy.readOnly, let button = toolBarView.buttons[.addPage] else { return sideMenuClosed(.addPage) }
        flushEdits()
        if presentedViewController != nil { return sideMenuClosed(.addPage) }
        _ = AddPageViewController.show(from: button, host: self, by: self)
    }

    var addPageNote: NoteDocument { note }
    var addPageCurrent: Int { currentPageIndex }

    func addPagePanelClosed() {
        // The panel's choices may open another screen; the button stays selected until it is gone.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            self.sideMenuClosed(.addPage)
        }
    }

    func addPaperCopy(at index: Int) { insertPaperCopy(at: index) }

    func addPage(template item: TemplateLibrary.Item, at index: Int) { insertPage(item, at: index) }

    func addPastedPages(at index: Int) { pastePages(at: index) }

    func showTemplateList(at index: Int) {
        let list = TemplateGalleryViewController(currentSize: note.pageSize(currentPageIndex)) { [weak self] item in
            self?.insertPage(item, at: index)
        }
        AddPageFlow.closing(list) { [weak self] in self?.addPagePanelClosed() }
        present(list, animated: true)
    }

    /// "イメージ": the photo library (the system's picker); each chosen picture becomes a page as
    /// wide as the page on screen, its shape kept, in the order chosen.
    func addImages(at index: Int) {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 0
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        let flow = AddPageFlow(editor: self, index: index)
        picker.delegate = flow
        AddPageFlow.keep(flow, while: picker)
        present(picker, animated: true)
    }

    /// "読み込む": files (PDF, .goodnotes, FlowNote notes); every page of each goes in, in order.
    func addFiles(at index: Int) {
        var types: [UTType] = [.pdf, GoodnotesImporter.fileType]
        types += [NoteFormat.typeIdentifier, NoteFormat.archiveTypeIdentifier].compactMap { UTType($0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = true
        let flow = AddPageFlow(editor: self, index: index)
        picker.delegate = flow
        AddPageFlow.keep(flow, while: picker)
        present(picker, animated: true)
    }

    /// A spinner over the page while files or pictures are being read.
    func showAddingPages(_ on: Bool) {
        let tag = 0xADD
        if on {
            guard view.viewWithTag(tag) == nil else { return }
            let spinner = UIActivityIndicatorView(style: .large)
            spinner.tag = tag
            spinner.color = .gray
            spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
            view.addSubview(spinner)
            spinner.startAnimating()
        } else {
            view.viewWithTag(tag)?.removeFromSuperview()
        }
    }

    func showAddFailed(_ message: String) {
        let alert = UIAlertController(title: "ページを追加できませんでした", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

/// One "イメージ" or "読み込む": the picker's delegate, kept alive until the pages are in.
final class AddPageFlow: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    private weak var editor: InkNoteViewController?
    private var index: Int
    private static var alive: [ObjectIdentifier: AddPageFlow] = [:]

    init(editor: InkNoteViewController, index: Int) {
        self.editor = editor
        self.index = index
    }

    /// Keeps `flow` until `controller` has gone and the flow has finished.
    static func keep(_ flow: AddPageFlow, while controller: UIViewController) {
        alive[ObjectIdentifier(flow)] = flow
    }

    private func finish() {
        editor?.showAddingPages(false)
        editor?.addPagePanelClosed()
        Self.alive[ObjectIdentifier(self)] = nil
    }

    /// Calls `closed` when `controller` (a panel shown after the add-page panel) has gone.
    static func closing(_ controller: UIViewController, closed: @escaping () -> Void) {
        let watcher = DisappearWatcher(closed: closed)
        controller.addChild(watcher)
        watcher.view.isHidden = true
        controller.view.addSubview(watcher.view)
        watcher.didMove(toParent: controller)
    }

    // MARK: Pictures

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty, let editor else { return finish() }
        editor.showAddingPages(true)
        let width = editor.note.pageSize(editor.currentPageIndex).width
        var images = [UIImage?](repeating: nil, count: results.count)
        let group = DispatchGroup()
        for (i, result) in results.enumerated() where result.itemProvider.canLoadObject(ofClass: UIImage.self) {
            group.enter()
            result.itemProvider.loadObject(ofClass: UIImage.self) { object, _ in
                let image = object as? UIImage
                DispatchQueue.main.async {
                    images[i] = image
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { [self] in
            let chosen = images.compactMap { $0 }
            guard !chosen.isEmpty else {
                editor.showAddFailed("写真を読めませんでした")
                return finish()
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let data = ImagePages.pdf(chosen, width: width)
                DispatchQueue.main.async { [self] in
                    guard let editor = self.editor else { return finish() }
                    let at = min(index, editor.note.pageCount)
                    editor.note.insertPDF(data, at: at) { [weak editor] error in
                        if let error { editor?.showAddFailed(error.localizedDescription) } else { editor?.showPage(at, animated: true) }
                        self.finish()
                    }
                }
            }
        }
    }

    // MARK: Files

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish() }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let editor else { return finish() }
        editor.showAddingPages(true)
        let first = min(index, editor.note.pageCount)
        add(urls, at: first, failures: []) { [weak self] failures in
            guard let self else { return }
            if let editor = self.editor {
                if !failures.isEmpty { editor.showAddFailed(failures.joined(separator: "\n")) }
                if editor.note.pageCount > first { editor.showPage(first, animated: true) }
            }
            self.finish()
        }
    }

    /// The files one after another, each one's pages after the previous one's.
    private func add(_ urls: [URL], at index: Int, failures: [String], done: @escaping ([String]) -> Void) {
        guard let url = urls.first, let note = editor?.note else { return done(failures) }
        let rest = Array(urls.dropFirst())
        let name = url.lastPathComponent
        let before = note.pageCount
        let next: (String?) -> Void = { [weak self, weak note] failure in
            let added = (note?.pageCount ?? before) - before
            self?.add(rest, at: index + max(added, 0), failures: failures + (failure.map { ["\(name): \($0)"] } ?? []), done: done)
        }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            DispatchQueue.global(qos: .userInitiated).async {
                let data = try? Data(contentsOf: url)
                DispatchQueue.main.async {
                    guard let data else { return next("読めません") }
                    note.insertPDF(data, at: min(index, note.pageCount)) { error in next(error?.localizedDescription) }
                }
            }
            return
        }
        let device = note.policy.device
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () throws -> (clip: PageClip, pdfs: [String: Data]) in
                try Self.readPages(url, extension: ext, device: device)
            }
            DispatchQueue.main.async { [weak note] in
                guard let note else { return done(failures) }
                switch result {
                case .success(let (clip, pdfs)):
                    let count = note.paste(clip, pdfs: pdfs, at: min(index, note.pageCount))
                    next(count > 0 ? nil : "ページがありません")
                case .failure(let error):
                    next(error.localizedDescription)
                }
            }
        }
    }

    /// Every page of a `.goodnotes` (built into a note first, in a temporary folder), a
    /// `.flownotez` (unpacked) or a `.flownote` package. Off the main thread.
    static func readPages(_ url: URL, extension ext: String, device: String) throws -> (clip: PageClip, pdfs: [String: Data]) {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("add-pages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        switch ext {
        case "goodnotes":
            let package = temporary.appendingPathComponent(NoteFormat.archiveFolder)
            _ = try GoodnotesImport.build(Data(contentsOf: url, options: .mappedIfSafe), name: url.deletingPathExtension().lastPathComponent,
                                          into: package, device: device)
            return try PageClip.read(package: package)
        case NoteFormat.archiveExtension:
            let files = try Zip.extract(Data(contentsOf: url), to: temporary)
            guard let top = files.first?.split(separator: "/").first.map(String.init) else { throw NoteFileError.notANote }
            return try PageClip.read(package: temporary.appendingPathComponent(top))
        default:
            return try PageClip.read(package: url)
        }
    }
}

/// Tells when the controller it is a child of has gone (its own `viewDidDisappear`).
private final class DisappearWatcher: UIViewController {
    let closed: () -> Void
    init(closed: @escaping () -> Void) {
        self.closed = closed
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if parent?.isBeingDismissed == true || parent?.presentingViewController == nil { closed() }
    }
}

// MARK: - CI

extension InkNoteViewController {
    /// CI (`-FlowNoteDemoTabs addpage…`), in a window as big as an 11-inch iPad's in landscape
    /// (as Goodnotes was measured): the add-page panel with nothing copied (`addpage`), with a
    /// page copied (`addpage-paste`), and the template list with one template of one's own
    /// (`addpage-templates`). Only this simulator's own settings and templates are touched.
    func runAddPageDemo(_ demo: String) {
        if let window = view.window {
            let screen = window.bounds.size
            window.frame = CGRect(x: 0, y: 0, width: min(screen.width, 1210), height: min(screen.height, 834))
        }
        RecentTemplates.shared.record(TemplateLibrary.builtIn[2].id)
        switch demo {
        case "addpage-paste":
            PageClipboard.shared.copy(note.clipSource([currentPageIndex])) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.chromeTapped(.addPage) }
            }
        case "addpage-templates":
            if !TemplateLibrary.shared.userItems.contains(where: { $0.name == "CIテンプレート" }) {
                let size = CGSize(width: 595, height: 842)
                let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
                    context.beginPage()
                    UIColor(red: 0.12, green: 0.2, blue: 0.4, alpha: 1).setFill()
                    context.fill(CGRect(x: 0, y: 0, width: size.width, height: 70))
                    UIColor(red: 0.62, green: 0.71, blue: 0.82, alpha: 1).setFill()
                    for y in stride(from: 110.0, to: Double(size.height) - 30, by: 24) {
                        context.fill(CGRect(x: 40, y: y, width: Double(size.width) - 80, height: 0.7))
                    }
                }
                _ = try? TemplateLibrary.shared.importPDF(data, name: "CIテンプレート")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.showTemplateList(at: self.currentPageIndex + 1)
            }
        default:
            PageClipboard.shared.clear()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.chromeTapped(.addPage) }
        }
    }
}
