import Foundation

/// The FlowNote note format: one note is one package (a directory the system shows as a single
/// file), extension `.flownote`, laid out like this:
///
///     My note.flownote/
///       document.json             table of contents (`NoteTOC`): format version, pages in order,
///                                 each page's size and background, attachments
///       attachments/<id>.pdf      each imported PDF, stored once; pages refer to it
///       pages/<page id>-<rev>.json  the ink of one page (`PageInkFile`); no file for empty pages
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
    /// Bump when the format changes; `NoteTOC.decode` must keep reading every older version.
    static let currentVersion = 1
    static let tocFile = "document.json"
    static let pagesDirectory = "pages"
    static let attachmentsDirectory = "attachments"
    static let thumbnailFile = "thumbnail.png"
    static let formatName = "flownote"

    static func pageInkFile(page: UUID, revision: Int) -> String {
        "\(pagesDirectory)/\(page.uuidString)-\(revision).json"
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
    var formatVersion: Int = NoteFormat.currentVersion
    var id: UUID
    var title: String
    var created: Date
    var modified: Date
    /// PDF points spanned by 1000 ink units (fixed when the note is created).
    var unitWidth: Double
    var pages: [NotePage]
    var attachments: [NoteAttachment]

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
        // Version 1 is the first version; older versions would be migrated here.
        return try JSONDecoder().decode(NoteTOC.self, from: data)
    }
}

struct NotePage: Codable, Equatable {
    var id: UUID
    /// Size in PDF points (after the PDF page's rotation).
    var width: Double
    var height: Double
    var background: NoteBackground
    /// The file holding this page's ink, relative to the package; nil when the page is empty.
    var ink: String?
}

struct NoteBackground: Codable, Equatable {
    enum Kind: String, Codable { case blank, pdf }
    var kind: Kind
    /// For `.pdf`: the attachment and its page (0-based).
    var attachment: UUID?
    var page: Int?

    static let blank = NoteBackground(kind: .blank, attachment: nil, page: nil)
    static func pdf(_ attachment: UUID, page: Int) -> NoteBackground {
        NoteBackground(kind: .pdf, attachment: attachment, page: page)
    }
}

struct NoteAttachment: Codable, Equatable {
    var id: UUID
    var file: String
}

/// One stroke in ink units (see `NoteFormat`).
struct PageStroke: Codable, Equatable {
    /// x0, y0, x1, y1, ... relative to the page's top-left.
    var p: [Float]
    /// Width.
    var w: Float
    /// Colour: linear r, g, b in 0...1.
    var c: [Float]
}

/// `pages/<id>-<rev>.json`.
struct PageInkFile: Codable {
    var formatVersion: Int = NoteFormat.currentVersion
    var strokes: [PageStroke]
}

enum NoteFileError: Error, LocalizedError {
    case notANote
    case unsupportedVersion(Int)
    case injectedFault
    case io(String)

    var errorDescription: String? {
        switch self {
        case .notANote: return "FlowNoteのノートではありません"
        case .unsupportedVersion(let v): return "新しい形式のノートです（形式 \(v)）。アプリを更新してください"
        case .injectedFault: return "テスト用の中断"
        case .io(let message): return message
        }
    }
}

/// Where an editor was: zoom and scroll offset (relative to the content width, so it survives
/// rotation and window size changes). Tabs remember it.
struct NoteViewState: Codable, Equatable {
    var zoom: Double
    var x: Double
    var y: Double
}
