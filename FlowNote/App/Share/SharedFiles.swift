import UIKit
import UniformTypeIdentifiers

/// Files shared to FlowNote (the share sheet's 「FlowNoteで開く」, the Files app): copied into a
/// folder of the app's own as soon as they arrive (the originals are only read), so they can be
/// renamed before they are read in and stay readable after the other app lets them go. The
/// copy's file name is the name the note gets.
final class SharedFiles {
    struct File: Equatable {
        /// The copy (its name is the name typed, then the extension).
        var url: URL
        /// The name without the extension (what the row shows and the note is called).
        var name: String { url.deletingPathExtension().lastPathComponent }
        var ext: String { url.pathExtension.lowercased() }
        var isZip: Bool { ext == "zip" }
    }

    let folder: URL
    private(set) var files: [File]

    init(folder: URL, files: [File]) {
        self.folder = folder
        self.files = files
    }

    /// The kinds FlowNote reads.
    static func canRead(_ url: URL) -> Bool {
        PageImport.canAdd(url) || url.pathExtension.lowercased() == "zip"
    }

    /// Copies `urls` (off the main thread; coordinated, each in its security scope). Files of
    /// kinds FlowNote does not read are left out and named in `skipped`.
    static func receive(_ urls: [URL], into parent: URL = FileManager.default.temporaryDirectory) throws -> (files: SharedFiles, skipped: [String]) {
        let folder = parent.appendingPathComponent("shared-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [File] = []
        var skipped: [String] = []
        for url in urls {
            guard canRead(url) else {
                skipped.append(url.lastPathComponent)
                continue
            }
            let target = free(url.lastPathComponent, in: folder)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var copyError: Error?
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { source in
                do { try FileManager.default.copyItem(at: source, to: target) } catch { copyError = error }
            }
            if coordinationError != nil || copyError != nil {
                skipped.append(url.lastPathComponent)
                continue
            }
            files.append(File(url: target))
        }
        return (SharedFiles(folder: folder, files: files), skipped)
    }

    /// `name` in `folder`, a number after its stem when taken.
    private static func free(_ name: String, in folder: URL) -> URL {
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Renames file `index` (an empty name keeps the old one; the copy is moved).
    func rename(_ index: Int, to typed: String) {
        guard files.indices.contains(index) else { return }
        let name = NoteLibrary.sanitized(typed, empty: files[index].name)
        guard name != files[index].name else { return }
        let ext = files[index].url.pathExtension
        let target = Self.free(ext.isEmpty ? name : "\(name).\(ext)", in: folder)
        if (try? FileManager.default.moveItem(at: files[index].url, to: target)) != nil {
            files[index].url = target
        }
    }

    var urls: [URL] { files.map(\.url) }
    /// A zip among them: only folders can be chosen, and nothing is opened afterwards.
    var hasZip: Bool { files.contains(where: \.isZip) }
    /// Every one can go into a note (no zip).
    var canGoIntoNote: Bool { !files.isEmpty && files.allSatisfy { PageImport.canAdd($0.url) } }

    /// Removes the copies (after reading them in, or when the sheet is closed).
    func discard() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A small picture of a file for its row (off the main thread): a PDF's first page, a picture,
    /// else a symbol for its kind.
    static func thumbnail(of url: URL, size: CGSize) -> UIImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf", let document = CGPDFDocument(url as CFURL), let page = document.page(at: 1) {
            let box = page.getBoxRect(.cropBox)
            let scale = min(size.width / max(box.width, 1), size.height / max(box.height, 1))
            let drawn = CGSize(width: (box.width * scale).rounded(), height: (box.height * scale).rounded())
            return UIGraphicsImageRenderer(size: drawn).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: drawn))
                let cg = context.cgContext
                cg.translateBy(x: 0, y: drawn.height)
                cg.scaleBy(x: scale, y: -scale)
                cg.translateBy(x: -box.minX, y: -box.minY)
                cg.drawPDFPage(page)
            }
        }
        if PageImport.isImage(url), let image = UIImage(contentsOfFile: url.path) {
            return image.preparingThumbnail(of: fitted(image.size, in: size)) ?? image
        }
        let symbol: String
        switch ext {
        case "zip": symbol = "doc.zipper"
        case "goodnotes", NoteFormat.archiveExtension, NoteFormat.fileExtension: symbol = "book.closed"
        default: symbol = "doc"
        }
        return UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size.height * 0.7))?
            .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
    }

    private static func fitted(_ size: CGSize, in box: CGSize) -> CGSize {
        let scale = min(box.width / max(size.width, 1), box.height / max(size.height, 1))
        return CGSize(width: max(1, (size.width * scale * 2).rounded()), height: max(1, (size.height * scale * 2).rounded()))
    }
}

/// Where shared files go: a folder ("" Documents, the top) for new notes, or a note (its pages
/// go at the end).
enum ShareDestination: Equatable {
    case folder(String)
    case note(URL)

    static let rememberedKey = "FlowNote.share.folder"

    /// The folder used last (nil: Documents), when it is still there.
    static func remembered(in library: NoteLibrary = .shared, defaults: UserDefaults = .standard) -> ShareDestination {
        guard let path = defaults.string(forKey: rememberedKey), !path.isEmpty, library.folder(path) != nil else { return .folder("") }
        return .folder(path)
    }

    func remember(defaults: UserDefaults = .standard) {
        if case .folder(let path) = self { defaults.set(path, forKey: Self.rememberedKey) }
    }

    /// The name shown, and the folder it is in (nil for Documents itself).
    func names(in library: NoteLibrary = .shared) -> (name: String, parent: String?) {
        switch self {
        case .folder(let path):
            guard !path.isEmpty else { return ("Documents", nil) }
            let parts = path.split(separator: "/").map(String.init)
            return (parts.last ?? path, parts.count > 1 ? parts[parts.count - 2] : "Documents")
        case .note(let url):
            let title = library.entries.first { NoteLibrary.key($0.url) == NoteLibrary.key(url) }?.title
                ?? url.deletingPathExtension().lastPathComponent
            let folder = library.folderPath(of: url.deletingLastPathComponent()) ?? ""
            return (title, folder.isEmpty ? "Documents" : String(folder.split(separator: "/").last ?? ""))
        }
    }
}

/// The shared files' screens' colours: FlowNote's own (a theme may give Goodnotes').
enum ShareColors {
    static var background: UIColor { ThemeColor.color("share.background", ThemeColor.hex(0xF6F1EB)) }
    static var card: UIColor { ThemeColor.color("share.card", .white) }
    /// 「読み込み先:」「ファイル:」.
    static var heading: UIColor { ThemeColor.color("share.heading", ThemeColor.hex(0x8C8279)) }
    /// The folder a destination is in; the chosen place's value.
    static var secondary: UIColor { ThemeColor.color("share.secondary", ThemeColor.hex(0x9A8F85)) }
    static var chevron: UIColor { ThemeColor.color("share.chevron", ThemeColor.hex(0xC9BFB5)) }
    static var separator: UIColor { ThemeColor.color("share.separator", ThemeColor.hex(0xE8E0D7)) }
    static var button: UIColor { ThemeColor.color("share.button", ThemeColor.tint) }
    static var buttonText: UIColor { ThemeColor.color("share.buttonText", .white) }
    static var placeholder: UIColor { ThemeColor.color("share.placeholder", ThemeColor.hex(0xA89D93)) }
    /// A folder of the list (no theme: FlowNote's folder colour).
    static var folder: UIColor { ThemeColor.color("share.folder", HomeColors.folder) }
}
