import Foundation

/// The FlowNote note format: one note is one package (a directory the system shows as a single
/// file), extension `.flownote`, laid out like this:
///
///     My note.flownote/
///       document.json             table of contents (`NoteTOC`): format version, pages in order,
///                                 each page's size and background, attachments
///       attachments/<id>.pdf      each imported PDF, stored once; pages refer to it
///       pages/<page id>-<rev>-<device>.json  the ink of one page (`PageInkFile`); no file for
///                                 empty pages. `<device>` marks the install that wrote it, so
///                                 two devices syncing the note never write files of the same
///                                 name (older notes have `<page id>-<rev>.json`)
///       thumbnail.png             the cover (first page)
///
/// Saving never overwrites a file that the current table of contents refers to: changed pages
/// are written to new files (new revision number), then `document.json` is replaced atomically.
/// That replacement is the commit point, so an interrupted save leaves the previous state intact.
/// Files no longer referred to are removed afterwards (and on open).
///
/// Ink units: x and y are relative to the page's top-left corner, and 1000 units span
/// `NoteTOC.unitWidth` PDF points (the width of the widest page when the note was created), as
/// in the editor ("1000 = page width"). Stroke widths use the same unit.
enum NoteFormat {
    static let fileExtension = "flownote"
    static let typeIdentifier = "com.tappoi800.flownote.note"
    /// A note package in one zip file, for sharing.
    static let archiveExtension = "flownotez"
    static let archiveTypeIdentifier = "com.tappoi800.flownote.archive"
    /// The package's folder name inside a `.flownotez`: ASCII only, so every unzip tool (some
    /// ignore the UTF-8 name flag) unpacks it. The note's name is its title in `document.json`
    /// and the `.flownotez` file name.
    static let archiveFolder = "note.flownote"
    /// The newest version this app reads. Bump when the format changes; `NoteTOC.decode` must
    /// keep reading every older version.
    /// 1: first version (build 24). 2: templates defined once in the table of contents.
    /// 3: pages with text boxes and pictures (build 97): `PageInkFile.elements`, `NotePage.images`.
    static let currentVersion = 3
    /// The version a note is written in when no page (in the trash neither) has a text box or a
    /// picture: older apps open it as before.
    static let plainVersion = 2
    /// The version a note is written in when a page has a text box or a picture (and each such
    /// page file): older apps then say it is a newer note and do not open it, so they never save
    /// it without them.
    static let elementsVersion = 3
    static let tocFile = "document.json"
    static let pagesDirectory = "pages"
    static let attachmentsDirectory = "attachments"
    static let thumbnailFile = "thumbnail.png"
    static let formatName = "flownote"

    static func pageInkFile(page: UUID, revision: Int, device: String = deviceTag) -> String {
        "\(pagesDirectory)/\(page.uuidString)-\(revision)-\(device).json"
    }

    /// A page ink file name (`<page id>-<rev>[-<device>].json`, with or without the folder).
    static func parsePageFile(_ name: String) -> (page: UUID, revision: Int, device: String?)? {
        let base = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        let parts = base.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6 || parts.count == 7,
              let page = UUID(uuidString: parts[0..<5].joined(separator: "-")), let revision = Int(parts[5]) else { return nil }
        return (page, revision, parts.count == 7 ? parts[6] : nil)
    }

    /// This install's mark (8 hex digits, made once and kept).
    static let deviceTag: String = {
        let key = "FlowNote.deviceTag"
        if let tag = UserDefaults.standard.string(forKey: key), !tag.isEmpty { return tag }
        let tag = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        UserDefaults.standard.set(tag, forKey: key)
        return tag
    }()

    /// The real name of a file that iCloud has taken off this device and replaced with a stand-in
    /// (`.<name>.icloud`); other names are returned as they are. A file may also stay under its
    /// own name with no data on the device: either way the file is there.
    static func realName(_ name: String) -> String {
        guard name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 else { return name }
        return String(name.dropFirst().dropLast(7))
    }

    static func isStandIn(_ name: String) -> Bool {
        realName(name) != name
    }

    static func attachmentFile(_ id: UUID) -> String {
        "\(attachmentsDirectory)/\(id.uuidString).pdf"
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

/// `document.json`.
struct NoteTOC: Codable, Equatable {
    var format: String = NoteFormat.formatName
    var formatVersion: Int = NoteFormat.plainVersion
    var id: UUID
    var title: String
    var created: Date
    var modified: Date
    /// PDF points spanned by 1000 ink units (fixed when the note is created).
    var unitWidth: Double
    var pages: [NotePage]
    var attachments: [NoteAttachment]
    /// Templates used by the pages, each defined once (pages refer to them by id).
    var templates: [NoteTemplate] = []
    /// Pages put in the note's trash (newest last): kept with their ink files until the trash is
    /// emptied or they are 30 days old (`NoteDocument.trashDays`), and can go back where they were.
    /// Missing in notes written before it existed (read as empty). Not part of the format version:
    /// an older app opens the note and simply does not see it.
    var trash: [TrashedPage] = []

    /// The pages and the pages in the trash: what the note's files must keep.
    var allPages: [NotePage] { pages + trash.map(\.page) }

    /// The version to write: with a text box or picture on any page (the trash too: a page put
    /// back must not lose them in an older app), the version older apps do not open.
    var versionToWrite: Int {
        allPages.contains { ($0.elements ?? 0) > 0 } ? NoteFormat.elementsVersion : NoteFormat.plainVersion
    }

    func template(_ id: UUID?) -> NoteTemplate? {
        guard let id else { return nil }
        return templates.first { $0.id == id }
    }

    static func decode(_ data: Data) throws -> NoteTOC {
        struct Header: Decodable { var format: String?; var formatVersion: Int }
        let header = try JSONDecoder().decode(Header.self, from: data)
        guard header.format == nil || header.format == NoteFormat.formatName else {
            throw NoteFileError.notANote
        }
        // Newer notes than this app understands are not opened (they might lose data on save).
        guard header.formatVersion <= NoteFormat.currentVersion else {
            throw NoteFileError.unsupportedVersion(header.formatVersion)
        }
        var toc = try JSONDecoder().decode(NoteTOC.self, from: data)
        if header.formatVersion < 2 { toc.migrateFromVersion1() }
        return toc
    }

    /// Version 1 kept paper settings / PDF templates inside each page's background. Version 2
    /// defines each template once and pages refer to it.
    private mutating func migrateFromVersion1() {
        for index in pages.indices {
            let background = pages[index].background
            switch background.kind {
            case .template:
                let paper = background.paper ?? .plain
                let def = templates.first(where: { $0.paper == paper && $0.attachment == nil })
                    ?? NoteTemplate(id: UUID(), name: paper.pattern.rawValue, paper: paper)
                if !templates.contains(where: { $0.id == def.id }) { templates.append(def) }
                pages[index].background = .template(def.id)
            case .pdfTemplate:
                let def = templates.first(where: { $0.attachment == background.attachment && $0.page == background.page })
                    ?? NoteTemplate(id: UUID(), name: "PDF", attachment: background.attachment, page: background.page ?? 0,
                                    source: background.template)
                if !templates.contains(where: { $0.id == def.id }) { templates.append(def) }
                pages[index].background = .template(def.id)
            case .pdf:
                break
            }
        }
        formatVersion = NoteFormat.plainVersion
    }
}

extension NoteTOC {
    private enum CodingKeys: String, CodingKey {
        case format, formatVersion, id, title, created, modified, unitWidth, pages, attachments, templates, trash
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? NoteFormat.formatName
        formatVersion = try c.decode(Int.self, forKey: .formatVersion)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        created = try c.decode(Date.self, forKey: .created)
        modified = try c.decode(Date.self, forKey: .modified)
        unitWidth = try c.decode(Double.self, forKey: .unitWidth)
        pages = try c.decode([NotePage].self, forKey: .pages)
        attachments = try c.decode([NoteAttachment].self, forKey: .attachments)
        templates = try c.decodeIfPresent([NoteTemplate].self, forKey: .templates) ?? []
        trash = try c.decodeIfPresent([TrashedPage].self, forKey: .trash) ?? []
    }
}

/// A page in the note's trash: the page as it was (its ink file stays), when it went, and the
/// page it followed then (nil: it was the first), so that it goes back to the same place.
struct TrashedPage: Codable, Equatable {
    var page: NotePage
    var trashed: Date
    var after: UUID?
}

/// A template used in this note: paper drawn from settings, or a page of an attached PDF
/// (scaled to fit the page). Copied into the note when first used, so later changes to the
/// template collection never change how the note looks.
struct NoteTemplate: Codable, Equatable {
    var id: UUID
    var name: String
    var paper: PaperStyle?
    var attachment: UUID?
    var page: Int?
    /// The template in the app's template collection it came from (nil for none).
    var source: UUID?

    init(id: UUID, name: String, paper: PaperStyle? = nil, attachment: UUID? = nil, page: Int? = nil, source: UUID? = nil) {
        self.id = id
        self.name = name
        self.paper = paper
        self.attachment = attachment
        self.page = page
        self.source = source
    }

    var isPDF: Bool { attachment != nil }
}

struct NotePage: Codable, Equatable {
    var id: UUID
    /// Size in PDF points (after the PDF page's rotation).
    var width: Double
    var height: Double
    var background: NoteBackground
    /// The file holding this page's ink, relative to the package; nil when the page is empty.
    var ink: String?
    /// A picture pasted over the background, under the ink, that cannot be moved: things brought
    /// in from another app that FlowNote cannot edit yet (text boxes, sticky notes, images), page
    /// `page` of PDF attachment `attachment`, drawn at the page's size. Nil for most pages.
    var overlay: NoteOverlay? = nil
    /// The page's earlier ink files, newest first ("" for empty), as far back as 30 saves: tells
    /// which of two versions written on different devices is the newer one (`NoteMerge`).
    /// Missing in notes written before it existed.
    var history: [String]? = nil
    /// How many text boxes and pictures the page's ink file has (nil: none), and the picture
    /// files they use (`images/...`; nil: none): the note keeps these files, and its version
    /// follows (`NoteTOC.versionToWrite`). Version 3.
    var elements: Int? = nil
    var images: [String]? = nil

    /// What `history` records for the current ink.
    var inkMark: String { ink ?? "" }
}

struct NoteOverlay: Codable, Equatable {
    var attachment: UUID
    var page: Int
}

/// What is behind a page's ink:
/// - `pdf`: page `page` (0-based) of an attached PDF, at its own size (imported documents);
/// - `template`: the note's template `template` (see `NoteTemplate`): paper drawn from settings
///   (blank, ruled, grid, dots, with spacing, colours and margins) at the page's size, or a PDF
///   template scaled to fit the page.
/// (`paper` and `pdfTemplate` are only read from version 1 notes and migrated.)
struct NoteBackground: Codable, Equatable {
    enum Kind: String, Codable { case pdf, template, pdfTemplate }
    var kind: Kind
    var attachment: UUID?
    var page: Int?
    var paper: PaperStyle?
    var template: UUID?

    static func pdf(_ attachment: UUID, page: Int) -> NoteBackground {
        NoteBackground(kind: .pdf, attachment: attachment, page: page, paper: nil, template: nil)
    }

    static func template(_ id: UUID) -> NoteBackground {
        NoteBackground(kind: .template, attachment: nil, page: nil, paper: nil, template: id)
    }
}

struct NoteAttachment: Codable, Equatable {
    var id: UUID
    var file: String
    /// SHA-256 of the file (hex), so the same PDF is stored only once.
    var sha256: String?
}

/// One stroke in ink units (see `NoteFormat`).
struct PageStroke: Codable, Equatable {
    /// x0, y0, x1, y1, ... relative to the page's top-left.
    var p: [Float]
    /// Width.
    var w: Float
    /// Colour: linear r, g, b in 0...1.
    var c: [Float]
    /// Line style (`LineStyle`: 1 dashed, 2 dotted; none: solid) and where along its pattern
    /// the line starts (ink units). Optional keys: solid strokes are saved as before, and
    /// versions without them read every stroke as solid.
    var s: Int? = nil
    var ph: Float? = nil
    /// How the stroke is drawn over the page (optional key, not part of the format version):
    /// 1 (`paintMode`): the colour painted over, whatever is under it (strokes written since
    /// build 97). Missing: darken, the darker of ink and page in each of red, green and blue —
    /// every stroke saved before (their look must not change: Goodnotes highlighter and pencil
    /// lines were turned into their colour on white paper for this) and the Goodnotes import.
    /// Older app versions ignore the key and draw every stroke darkened, as they always did.
    var m: Int? = nil
    /// In memory only (never in a page file's `strokes`): a text box or picture on the page,
    /// carried in the page's list like a stroke so that undo, saving, merging and copying pages
    /// treat it as they treat ink. Such an entry has no points (nothing draws it as a line); the
    /// page file keeps it apart, in `PageInkFile.elements`.
    var e: PageElement? = nil

    static let paintMode = 1

    /// The list entry carrying a text box or picture.
    static func element(_ element: PageElement) -> PageStroke {
        PageStroke(p: [], w: 0, c: [0, 0, 0], e: element)
    }

    var style: LineStyle { s.flatMap(LineStyle.init(rawValue:)) ?? .solid }
    var paints: Bool { m == Self.paintMode }
}

/// `pages/<id>-<rev>.json`: the page's strokes, and its text boxes and pictures (`elements`, an
/// optional key added in build 97: files without it have none). A file with elements is version
/// 3 (older apps do not read it); without, version 2 as before.
struct PageInkFile: Codable {
    var formatVersion: Int = NoteFormat.plainVersion
    var strokes: [PageStroke]
    var elements: [PageElement]?

    init(formatVersion: Int = NoteFormat.plainVersion, strokes: [PageStroke], elements: [PageElement]?) {
        self.formatVersion = formatVersion
        self.strokes = strokes
        self.elements = elements
    }

    /// The strokes alone, as a page file says it (tests: a file of another version).
    init(formatVersion: Int, strokes: [PageStroke]) {
        self.init(formatVersion: formatVersion, strokes: strokes, elements: nil)
    }

    /// From a page's list as kept in memory: strokes and elements apart.
    init(strokes list: [PageStroke]) {
        strokes = list.filter { $0.e == nil }
        let kept = list.compactMap(\.e)
        elements = kept.isEmpty ? nil : kept
        formatVersion = kept.isEmpty ? NoteFormat.plainVersion : NoteFormat.elementsVersion
    }

    /// The page's list as kept in memory: the strokes, then the elements (drawn under the ink).
    var content: [PageStroke] { strokes + (elements ?? []).map(PageStroke.element) }
}

enum NoteFileError: Error, LocalizedError {
    case notANote
    case unsupportedVersion(Int)
    case injectedFault
    case io(String)
    /// Saving: another device changed the note on storage since it was read (put together first).
    case changedOnStorage

    var errorDescription: String? {
        switch self {
        case .notANote: return "FlowNoteのノートではありません"
        case .unsupportedVersion(let v): return "新しい形式のノートです（形式 \(v)）。アプリを更新してください"
        case .injectedFault: return "テスト用の中断"
        case .io(let message): return message
        case .changedOnStorage: return "ほかの端末の変更を先に反映します"
        }
    }
}

/// Where an editor was: zoom and scroll offset (relative to the content width, so it survives
/// rotation and window size changes). Tabs remember it.
struct NoteViewState: Codable, Equatable {
    var zoom: Double
    var x: Double
    var y: Double
    /// The page at the top of the screen and how far down it the screen's top is (0 its top,
    /// 1 its bottom): the tab comes back to that page even if pages were added or removed
    /// before it meanwhile. (Remembered tabs from before have none: `y` is used.)
    var page: UUID? = nil
    var pageY: Double? = nil
}

extension Error {
    /// A save stopped because another device's version arrived first.
    var isChangedOnStorage: Bool {
        if case .changedOnStorage? = self as? NoteFileError { return true }
        return false
    }
}
