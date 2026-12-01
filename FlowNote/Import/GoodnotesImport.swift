import CoreGraphics
import Foundation

/// Turns a `.goodnotes` file into a FlowNote note. Off the main thread only; the source file is
/// only read.
///
/// - Pages keep their order and size; their PDF (lecture slides, templates, the cover) becomes
///   the page's PDF background, each PDF stored once (SHA-256).
/// - Ink: points, colour and width, converted to FlowNote's units (1000 = the note's unit width)
///   with no offset. Curves are flattened. A line whose width changes along it becomes short
///   lines of near-equal width; a dashed or dotted line becomes its dashes or dots; a highlighter
///   (and a pencil) gets the colour it has over white paper, drawn so that it never hides what is
///   under it (FlowNote's ink keeps the darker of ink and page), so it looks the same.
/// - What FlowNote has no place for yet (text boxes, sticky notes, images, unknown elements) is
///   listed in the report, page by page, and its original data is kept inside the note
///   (`imported/goodnotes/`) for later.
/// - The note is built in a hidden folder next to the library and only then renamed into it:
///   an import that fails leaves nothing behind.
enum GoodnotesImport {
    struct Report: Codable, Equatable {
        struct Skipped: Codable, Equatable {
            var page: Int        // 1-based
            var kind: String
            var detail: String?
        }
        var source: String
        var title: String
        var pages: Int
        var strokes: Int
        var skipped: [Skipped]
        var seconds: Double
    }

    static let reportFile = "imported/goodnotes/report.json"
    /// Goodnotes units per PDF point (A4: 1091.35 / 595.28) when a page has no PDF to measure.
    static let unitsPerPoint: CGFloat = 1091.35 / 595.28

    /// Builds the note's files in `folder` (made here). Returns the report.
    static func build(_ data: Data, name: String, into folder: URL, device: String = NoteFormat.deviceTag,
                      progress: ((Int, Int) -> Void)? = nil) throws -> Report {
        let started = CFAbsoluteTimeGetCurrent()
        let file = try GoodnotesFile.read(data)
        guard !file.pages.isEmpty else { throw NoteFileError.io("ページがありません") }
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent(NoteFormat.pagesDirectory), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appendingPathComponent(NoteFormat.attachmentsDirectory), withIntermediateDirectories: true)

        // PDFs: each stored once (by SHA-256); a page uses its page number or, if none, the next
        // page of that PDF in the order the pages use it.
        var stored: [String: NoteAttachment] = [:]        // sha256 -> attachment
        var byGoodnotesID: [String: (NoteAttachment, CGPDFDocument)] = [:]
        var nextPage: [String: Int] = [:]
        var attachments: [NoteAttachment] = []
        var sizes: [(size: CGSize, background: NoteBackground?, scale: CGFloat)] = []
        for page in file.pages {
            var background: NoteBackground?
            var size = CGSize(width: page.size.width / unitsPerPoint, height: page.size.height / unitsPerPoint)
            if let id = page.background, let pdfData = file.attachments[id], pdfData.starts(with: Data("%PDF".utf8)) {
                if byGoodnotesID[id] == nil, let provider = CGDataProvider(data: pdfData as CFData), let pdf = CGPDFDocument(provider) {
                    let hash = NoteDocument.sha256(pdfData)
                    let entry: NoteAttachment
                    if let existing = stored[hash] {
                        entry = existing
                    } else {
                        let uuid = UUID()
                        entry = NoteAttachment(id: uuid, file: NoteFormat.attachmentFile(uuid), sha256: hash)
                        try NoteFileStore.atomicWrite(pdfData, to: folder.appendingPathComponent(entry.file))
                        stored[hash] = entry
                        attachments.append(entry)
                    }
                    byGoodnotesID[id] = (entry, pdf)
                }
                if let found = byGoodnotesID[id], found.1.numberOfPages > 0 {
                    let (entry, pdf) = found
                    let sequential = nextPage[id, default: 0]
                    var number = sequential
                    if let given = page.backgroundPage, given >= 1, given <= pdf.numberOfPages, pdf.numberOfPages > 1 { number = given - 1 }
                    number = min(number, pdf.numberOfPages - 1)
                    nextPage[id] = number + 1
                    if let ref = pdf.page(at: number + 1) {
                        size = PageArt.pdfSize(ref)
                        background = .pdf(entry.id, page: number)
                    }
                }
            }
            // Goodnotes units -> PDF points for this page.
            let scale = page.size.width > 0 ? size.width / page.size.width : 1 / unitsPerPoint
            sizes.append((size, background, scale))
        }
        let unitWidth = Double(sizes.map(\.size.width).max() ?? 595)

        // Pages and their ink.
        var pages: [NotePage] = []
        var skipped: [Report.Skipped] = []
        var strokeCount = 0
        var kept: [String: Data] = [:]  // unsupported elements' original records, per page
        var keptImages = Set<String>()
        let inkPerPoint = 1000 / CGFloat(unitWidth)
        for (index, page) in file.pages.enumerated() {
            let (size, background, scale) = sizes[index]
            let k = scale * inkPerPoint  // Goodnotes units -> ink units
            var strokes: [PageStroke] = []
            for element in page.elements {
                switch element {
                case .stroke(let stroke):
                    strokes += convert(stroke, k: k)
                case .image(let image):
                    skipped.append(.init(page: index + 1, kind: "画像", detail: nil))
                    kept["page-\(index + 1)", default: Data()].append(record(image.raw))
                    keptImages.insert(image.attachment)
                case .sticky(let other), .textBox(let other), .other(let other):
                    skipped.append(.init(page: index + 1, kind: other.kind, detail: other.text.map { String($0.prefix(40)) }))
                    kept["page-\(index + 1)", default: Data()].append(record(other.raw))
                }
            }
            strokeCount += strokes.count
            let id = UUID()
            var entry = NotePage(id: id, width: Double(size.width), height: Double(size.height),
                                 background: background ?? .template(TemplateLibrary.builtInPlain.id), ink: nil)
            if !strokes.isEmpty {
                let file = NoteFormat.pageInkFile(page: id, revision: 1, device: device)
                try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(PageInkFile(strokes: strokes)),
                                              to: folder.appendingPathComponent(file))
                entry.ink = file
            }
            pages.append(entry)
            progress?(index + 1, file.pages.count)
        }

        // What could not come in, kept as it was.
        let keepFolder = folder.appendingPathComponent("imported/goodnotes")
        if !kept.isEmpty || !keptImages.isEmpty {
            try fm.createDirectory(at: keepFolder.appendingPathComponent("attachments"), withIntermediateDirectories: true)
            for (name, data) in kept { try NoteFileStore.atomicWrite(data, to: keepFolder.appendingPathComponent("\(name).pb")) }
            for id in keptImages {
                if let data = file.attachments[id] {
                    try NoteFileStore.atomicWrite(data, to: keepFolder.appendingPathComponent("attachments/\(id)"))
                }
            }
        }
        let report = Report(source: name, title: file.title.isEmpty ? name : file.title, pages: pages.count,
                            strokes: strokeCount, skipped: skipped, seconds: CFAbsoluteTimeGetCurrent() - started)
        try fm.createDirectory(at: keepFolder, withIntermediateDirectories: true)
        try NoteFileStore.atomicWrite(JSONEncoder().encode(report), to: folder.appendingPathComponent(reportFile))

        // The table of contents last: the commit point of the note.
        let usesTemplate = pages.contains { $0.background.kind == .template }
        let toc = NoteTOC(id: UUID(), title: name, created: Date(), modified: Date(), unitWidth: unitWidth, pages: pages,
                          attachments: attachments, templates: usesTemplate ? [TemplateLibrary.builtInPlain] : [])
        try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: folder.appendingPathComponent(NoteFormat.tocFile))
        return report
    }

    /// One record as (varint length, bytes), as Goodnotes stores them.
    private static func record(_ raw: Data) -> Data {
        var out = Data()
        var n = UInt64(raw.count)
        repeat {
            var byte = UInt8(n & 0x7F)
            n >>= 7
            if n != 0 { byte |= 0x80 }
            out.append(byte)
        } while n != 0
        out.append(raw)
        return out
    }

    // MARK: Ink

    /// One Goodnotes line as FlowNote strokes (`k`: Goodnotes units -> ink units).
    static func convert(_ stroke: GoodnotesFile.Stroke, k: CGFloat) -> [PageStroke] {
        guard !stroke.points.isEmpty else { return [] }
        // The colour as it looks over white paper (a highlighter's, a pencil's).
        let a: Float = max(0, min(1, stroke.color.a))
        func overWhite(_ c: Float) -> Float {
            let clamped: Float = max(0, min(1, c))
            return 1 - a * (1 - clamped)
        }
        let color: [Float] = [overWhite(stroke.color.r), overWhite(stroke.color.g), overWhite(stroke.color.b)]
        func make(_ points: ArraySlice<(x: CGFloat, y: CGFloat, width: CGFloat)>, width: CGFloat) -> PageStroke {
            var flat: [Float] = []
            flat.reserveCapacity(points.count * 2)
            for point in points {
                flat.append(Float(point.x * k))
                flat.append(Float(point.y * k))
            }
            return PageStroke(p: flat, w: Float(width * k), c: color)
        }
        let points = ArraySlice(stroke.points)

        if let dash = stroke.dash {
            return dashes(points, dash: dash, width: points.first?.width ?? 1).map { make($0, width: points.first?.width ?? 1) }
        }
        // Width the same all along: one stroke.
        let widths = points.map(\.width)
        guard let low = widths.min(), let high = widths.max(), high > low * 1.1 else {
            return [make(points, width: widths.first ?? 1)]
        }
        // Width changing: runs of near-equal width (each overlaps the next by one point, so the
        // line has no gap).
        var out: [PageStroke] = []
        var start = points.startIndex
        var i = start + 1
        while i < points.endIndex {
            let run = points[start...i].map(\.width)
            if let a = run.min(), let b = run.max(), b > a * 1.15 || i - start >= 24 {
                out.append(make(points[start...i], width: run.reduce(0, +) / CGFloat(run.count)))
                start = i
            }
            i += 1
        }
        if start < points.endIndex - 1 || out.isEmpty {
            let run = points[start...].map(\.width)
            out.append(make(points[start...], width: run.reduce(0, +) / CGFloat(run.count)))
        }
        return out
    }

    /// The dashes of a dashed line (`dash` long, as far apart), or its dots (`dash` 0: dots one
    /// line width across, two widths apart).
    static func dashes(_ points: ArraySlice<(x: CGFloat, y: CGFloat, width: CGFloat)>, dash: CGFloat,
                       width: CGFloat) -> [ArraySlice<(x: CGFloat, y: CGFloat, width: CGFloat)>] {
        let on = dash > 0 ? dash : 0.01
        let off = dash > 0 ? dash : width * 2
        var out: [ArraySlice<(x: CGFloat, y: CGFloat, width: CGFloat)>] = []
        var current: [(x: CGFloat, y: CGFloat, width: CGFloat)] = []
        var drawing = true
        var left = on
        guard var previous = points.first else { return [] }
        current.append(previous)
        for point in points.dropFirst() {
            var from = previous
            var length = hypot(point.x - from.x, point.y - from.y)
            while length > left {
                let t: CGFloat = left / length
                let cx: CGFloat = from.x + (point.x - from.x) * t
                let cy: CGFloat = from.y + (point.y - from.y) * t
                let cut: (x: CGFloat, y: CGFloat, width: CGFloat) = (x: cx, y: cy, width: point.width)
                if drawing {
                    current.append(cut)
                    out.append(ArraySlice(current))
                    current = []
                } else {
                    current = [cut]
                }
                drawing.toggle()
                length -= left
                left = drawing ? on : off
                from = cut
            }
            left -= length
            if drawing { current.append(point) }
            previous = point
        }
        if drawing, !current.isEmpty { out.append(ArraySlice(current)) }
        return out
    }
}
