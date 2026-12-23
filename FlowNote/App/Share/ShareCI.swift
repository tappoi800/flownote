import UIKit
import UniformTypeIdentifiers

// MARK: - CI

extension RootViewController {
    /// CI screenshots (`-FlowNoteShare <kind>`), with files made here (a PDF, pictures, a zip):
    /// - `home`: one PDF shared on the home screen; `files`: a PDF and two pictures;
    /// - `place`: 「場所を選択」 with Documents and 化学 open; `filter`: its filter bubble;
    /// - `zip`: a zip shared (only folders can be chosen) and 「場所を選択」;
    /// - `current` (with `-FlowNoteOpenDemo YES`): a PDF shared over the open note, 現在の書類
    ///   (`current-before`, `current-end`: 「読み込む場所」 現在のページの前, 書類の最後);
    ///   `position`: its 「読み込む場所」 bubble;
    /// - `covers`: 設定 → 表紙 with a cover of one's own added from a picture (as the picker
    ///   would hand it over); `new-covers`: the new-note screen's cover list after it.
    func runShareDemo(_ kind: String) {
        let library = NoteLibrary.shared
        if (try? library.existingDirectory("化学")) == nil {
            try? library.createFolder(named: "化学")
            try? library.createFolder(named: "有機", in: "化学")
            _ = try? library.createBlank(title: "演習", pages: 1, in: "化学")
        }
        if (try? library.existingDirectory("物理")) == nil { try? library.createFolder(named: "物理") }
        if kind == "covers" || kind == "new-covers" { return runCoversDemo(kind) }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ci-share-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, _ data: Data) -> URL {
            let url = folder.appendingPathComponent(name)
            try? data.write(to: url)
            return url
        }
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            context.beginPage()
            ("第1回 配布資料" as NSString).draw(at: CGPoint(x: 60, y: 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 36)])
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 60, y: 150, width: 475, height: 300))
        }
        func picture(_ color: UIColor, _ size: CGSize) -> Data {
            UIGraphicsImageRenderer(size: size).image { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }.pngData() ?? Data()
        }
        let urls: [URL]
        switch kind {
        case "files":
            urls = [write("第1回 配布資料.pdf", pdf), write("板書1.png", picture(.systemOrange, CGSize(width: 400, height: 300))),
                    write("板書2.png", picture(.systemIndigo, CGSize(width: 300, height: 400)))]
        case "zip":
            urls = [write("書類.zip", Zip.write([(path: FolderArchive.listFile, data: FolderArchive.listData(["講義"])),
                                               (path: "講義/配布.pdf", data: pdf)]))]
        default:
            urls = [write("第1回 配布資料.pdf", pdf)]
        }
        guard let received = try? SharedFiles.receive(urls) else { return }
        showShareSheet(received.files)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let sheet = self?.ciShareSheet else { return }
            switch kind {
            case "place", "filter", "zip":
                sheet.choosePlace()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    guard let picker = sheet.navigationController?.topViewController as? PlacePickerViewController else { return }
                    if let documents = picker.rows.first { picker.toggle(documents) }
                    if let chemistry = picker.rows.first(where: { $0.title == "化学" }) { picker.toggle(chemistry) }
                    if kind == "filter" { picker.showFilter() }
                }
            case "current", "current-before", "current-end", "position":
                sheet.modeSwitch.select(1, animated: false)
                if kind == "current-before" { sheet.choose(.before) }
                if kind == "current-end" { sheet.choose(.end) }
                if kind == "position" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { sheet.choosePosition() }
                }
            default:
                break
            }
        }
    }

    private static var ciKept: [AnyObject] = []

    var ciShareSheet: ShareImportViewController? {
        var top: UIViewController = self
        while let presented = top.presentedViewController { top = presented }
        return (top as? UINavigationController)?.viewControllers.first as? ShareImportViewController
    }

    private func runCoversDemo(_ kind: String) {
        let covers = TemplateLibrary.covers
        // Only once the collection has been read in (else it would be added again each run).
        guard covers.isLoaded else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.runCoversDemo(kind) }
            return
        }
        if !covers.items.contains(where: { $0.name == "CIの表紙" }) {
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 424)).image { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 424))
                ("CI" as NSString).draw(at: CGPoint(x: 100, y: 160), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 72),
                                                                                       .foregroundColor: UIColor.white])
            }
            // Through the screen's own picker path (a file handed over by the picker).
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("CIの表紙.png")
            try? picture.pngData()?.write(to: file)
            let screen = TemplatesViewController(library: covers, title: "表紙")
            screen.loadViewIfNeeded()
            Self.ciKept.append(screen)  // until the picture has been read in
            screen.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.png], asCopy: true), didPickDocumentsAt: [file])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            if kind == "covers" {
                let stack = UINavigationController(rootViewController: TemplatesViewController(library: covers, title: "表紙"))
                stack.modalPresentationStyle = .formSheet
                self.present(stack, animated: false)
            } else {
                let screen = NewNoteViewController(folder: "") { _ in }
                self.present(screen, animated: false) { screen.showCovers() }
            }
        }
    }
}
