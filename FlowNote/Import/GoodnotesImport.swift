import CoreGraphics
import CoreText
import Foundation
import ImageIO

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
/// - What FlowNote cannot edit yet (images, sticky notes, text boxes) is pasted on the page as a
///   picture that cannot be moved: where it was, as large, in the same order over and under the
///   ink, looking the same (the page's overlay, a PDF drawn over the background, under the ink;
///   lines that were under such an element are drawn into that picture). Its original data (the
///   record, the image file, the text, font and colours) is kept inside the note
///   (`imported/goodnotes/`, listed in `elements.json`) so that it can become an editable element
///   later. The report says how many were pasted on which page; what could not be drawn at all
///   (unknown elements) is listed as skipped.
/// - The note is built in a hidden folder next to the library and only then renamed into it:
///   an import that fails leaves nothing behind.
enum GoodnotesImport {
    struct Report: Codable, Equatable {
        struct Item: Codable, Equatable {
            var page: Int        // 1-based
            var kind: String
            var detail: String?
        }
        var source: String
        var title: String
        var pages: Int
        var strokes: Int
        /// Pasted on the page as pictures (images, sticky notes, text boxes).
        var pasted: [Item]
        /// Lines under a pasted element, drawn into the page's picture with it.
        var strokesInPictures: Int
        /// Not brought in at all (kept as they were).
        var skipped: [Item]
        var seconds: Double
        /// Pages that came with Goodnotes' reading of their handwriting, and its words (all with
        /// their place on the page). Missing in reports from before.
        var handwritingPages: Int? = nil
        var handwritingWords: Int? = nil
        /// Text boxes and images brought in as FlowNote's own (editable), and the fonts this
        /// iPad did not have ("name → Helvetica Neue"). Missing in reports from before.
        var converted: [Item]? = nil
        var fonts: [String]? = nil
    }

    /// An element pasted as a picture, with what is needed to make it an editable element later.
    struct KeptElement: Codable, Equatable {
        var page: Int               // 1-based
        var z: Int                  // order among the page's elements, 0 = bottom
        var kind: String            // "image", "sticky", "textBox"
        var frame: [Double]         // x, y, width, height in page points
        var record: Int             // index of its record in page-N.pb
        var file: String?           // the image as it was (imported/goodnotes/attachments/...)
        var text: String?
        var font: String?
        var fontSize: Double?       // points
        var fill: [Float]?          // RGBA
        var textColor: [Float]?     // RGBA
        var footer: String?
        /// Lines written on it (indices of their records in page-N.pb), drawn over it.
        var strokes: [Int]? = nil
        /// Brought in as FlowNote's own element (not pasted in the picture). Missing: pasted.
        var converted: Bool? = nil
    }

    /// Tests: false builds notes as before (everything pasted in the picture).
    static var convertsElements = true

    static let reportFile = "imported/goodnotes/report.json"
    static let elementsFile = "imported/goodnotes/elements.json"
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

        // Pages and their ink; images, sticky notes and text boxes pasted in the overlay.
        var pages: [NotePage] = []
        var pasted: [Report.Item] = []
        var skipped: [Report.Item] = []
        var keptElements: [KeptElement] = []
        var converted: [Report.Item] = []
        var fonts = Set<String>()
        var pictureFiles: [String: Data] = [:]
        var strokeCount = 0
        var strokesInPictures = 0
        var kept: [String: Data] = [:]  // elements' original records, per page
        var keptCount: [String: Int] = [:]
        var keptImages = Set<String>()
        var images: [String: CGImage] = [:]
        let overlay = Overlay()
        let inkPerPoint = 1000 / CGFloat(unitWidth)
        let noteID = UUID()
        // Goodnotes' reading of the handwriting (page id -> what the search keeps), and the pages
        // with ink but none: read here later.
        var handwriting: [UUID: HandwritingIndex.Page] = [:]
        var toRead: [UUID] = []
        var handwritingWords = 0
        for (index, page) in file.pages.enumerated() {
            let (size, background, scale) = sizes[index]
            let k = scale * inkPerPoint  // Goodnotes units -> ink units
            let pageName = "page-\(index + 1)"
            func keep(_ raw: Data) -> Int {
                kept[pageName, default: Data()].append(record(raw))
                defer { keptCount[pageName, default: 0] += 1 }
                return keptCount[pageName, default: 0]
            }
            func image(_ id: String) -> CGImage? {
                if let found = images[id] { return found }
                guard let data = file.attachments[id], let made = Self.image(data) else { return nil }
                images[id] = made
                return made
            }
            // What can be pasted: its place on the page (Goodnotes units).
            let elements = page.elements
            var frames: [Int: CGRect] = [:]
            for (z, element) in elements.enumerated() {
                switch element {
                case .image(let item) where item.frame.width > 0 && item.frame.height > 0 && image(item.attachment) != nil:
                    frames[z] = item.frame
                case .sticky(let item), .textBox(let item):
                    if let frame = item.frame, frame.width > 0, frame.height > 0 { frames[z] = frame }
                default: break
                }
            }
            // Lines written on a sticky note or text box go over it, wherever their records are.
            var hosts: [String: Int] = [:]
            for (z, element) in elements.enumerated() where frames[z] != nil {
                if case .sticky(let item) = element, let id = item.id { hosts[id] = z }
                if case .textBox(let item) = element, let id = item.id { hosts[id] = z }
            }
            var attached: [Int: [(z: Int, stroke: GoodnotesFile.Stroke)]] = [:]
            for (z, element) in elements.enumerated() {
                guard case .stroke(var stroke) = element, let host = stroke.host.flatMap({ hosts[$0] }),
                      let frame = frames[host] else { continue }
                let dx: CGFloat = stroke.offset.x + frame.minX, dy: CGFloat = stroke.offset.y + frame.minY
                stroke.points = stroke.points.map { p -> (x: CGFloat, y: CGFloat, width: CGFloat) in (x: p.x + dx, y: p.y + dy, width: p.width) }
                attached[host, default: []].append((z, stroke))
            }
            let onOthers = Set(attached.values.flatMap { $0.map(\.z) })
            // Lines under something pasted go into the picture, under it.
            var baked = Set<Int>()
            for (z, element) in elements.enumerated() where !onOthers.contains(z) {
                guard case .stroke(let stroke) = element, let bounds = bounds(stroke) else { continue }
                if frames.contains(where: { $0.key > z && $0.value.intersects(bounds) }) { baked.insert(z) }
            }

            // Text boxes and images become FlowNote's own elements (in their order, under the ink
            // as FlowNote draws them); lines that were under one stay in the page's picture,
            // under it, as before. What cannot (a filled box, a sticky note) is pasted as before.
            var editable: [Int: PageElement] = [:]
            for (z, element) in elements.enumerated() where frames[z] != nil && convertsElements {
                switch element {
                case .image(let item):
                    if let data = file.attachments[item.attachment],
                       let made = GoodnotesElements.picture(frame: rect(item.frame, scale), data: data, inkPerPoint: inkPerPoint) {
                        editable[z] = made.element
                        pictureFiles[made.file] = data
                    }
                case .textBox(let item):
                    if let frame = frames[z], let text = item.text,
                       let made = GoodnotesElements.textBox(frame: rect(frame, scale), text: text, font: item.fontName,
                                                            fontSize: item.fontSize.map { $0 * scale }, textColor: item.textColor,
                                                            fill: item.fill, inset: item.inset * scale, inkPerPoint: inkPerPoint) {
                        editable[z] = made.element
                        if let substitute = made.substitute { fonts.insert("\(substitute) → \(made.element.text?.first?.font ?? "")") }
                    }
                default: break
                }
            }
            var placed: [PageElement] = []
            var strokes: [PageStroke] = []
            var overlayPage: Int?
            if !baked.isEmpty || frames.keys.contains(where: { editable[$0] == nil }) {
                overlayPage = overlay.begin(size: size, scale: scale)
            }
            for (z, element) in elements.enumerated() {
                switch element {
                case .stroke(let stroke):
                    if onOthers.contains(z) {
                        continue  // drawn with the element it is written on
                    } else if baked.contains(z) {
                        overlay.draw(stroke)
                        strokesInPictures += 1
                    } else {
                        strokes += convert(stroke, k: k)
                    }
                case .image(let item) where editable[z] != nil:
                    let record = keep(item.raw)
                    keptImages.insert(item.attachment)
                    placed.append(editable[z]!)
                    converted.append(.init(page: index + 1, kind: "画像", detail: nil))
                    keptElements.append(KeptElement(page: index + 1, z: z, kind: "image", frame: points(item.frame, scale),
                                                    record: record, file: "imported/goodnotes/attachments/\(item.attachment)",
                                                    converted: true))
                case .textBox(let item) where editable[z] != nil:
                    let record = keep(item.raw)
                    placed.append(editable[z]!)
                    // Lines written on it: ink over it (they no longer move with it).
                    var lines: [Int] = []
                    for written in attached[z] ?? [] {
                        strokes += convert(written.stroke, k: k)
                        if let raw = written.stroke.raw { lines.append(keep(raw)) }
                    }
                    converted.append(.init(page: index + 1, kind: item.kind, detail: item.text.map { String($0.prefix(40)) }))
                    keptElements.append(KeptElement(page: index + 1, z: z, kind: "textBox", frame: points(frames[z]!, scale),
                                                    record: record, file: nil, text: item.text, font: item.fontName,
                                                    fontSize: item.fontSize.map { Double($0 * scale) }, fill: item.fill,
                                                    textColor: item.textColor, footer: item.footer,
                                                    strokes: lines.isEmpty ? nil : lines, converted: true))
                case .image(let item):
                    let record = keep(item.raw)
                    keptImages.insert(item.attachment)
                    if frames[z] != nil, let picture = image(item.attachment) {
                        overlay.draw(picture, in: item.frame)
                        pasted.append(.init(page: index + 1, kind: "画像", detail: nil))
                        keptElements.append(KeptElement(page: index + 1, z: z, kind: "image", frame: points(item.frame, scale),
                                                        record: record, file: "imported/goodnotes/attachments/\(item.attachment)"))
                    } else {
                        skipped.append(.init(page: index + 1, kind: "画像", detail: "読めない画像"))
                    }
                case .sticky(let item), .textBox(let item):
                    let record = keep(item.raw)
                    let isSticky: Bool
                    if case .sticky = element { isSticky = true } else { isSticky = false }
                    if let frame = frames[z] {
                        overlay.draw(item, in: frame, sticky: isSticky)
                        var lines: [Int] = []
                        for written in attached[z] ?? [] {
                            overlay.draw(written.stroke)
                            strokesInPictures += 1
                            if let raw = written.stroke.raw { lines.append(keep(raw)) }
                        }
                        pasted.append(.init(page: index + 1, kind: item.kind, detail: item.text.map { String($0.prefix(40)) }))
                        keptElements.append(KeptElement(page: index + 1, z: z, kind: isSticky ? "sticky" : "textBox",
                                                        frame: points(frame, scale), record: record, file: nil, text: item.text,
                                                        font: item.fontName, fontSize: item.fontSize.map { Double($0 * scale) },
                                                        fill: item.fill, textColor: item.textColor, footer: item.footer,
                                                        strokes: lines.isEmpty ? nil : lines))
                    } else {
                        skipped.append(.init(page: index + 1, kind: item.kind, detail: item.text.map { String($0.prefix(40)) }))
                    }
                case .other(let item):
                    _ = keep(item.raw)
                    skipped.append(.init(page: index + 1, kind: item.kind, detail: item.text.map { String($0.prefix(40)) }))
                }
            }
            if overlayPage != nil { overlay.end() }
            strokeCount += strokes.count
            let id = UUID()
            var entry = NotePage(id: id, width: Double(size.width), height: Double(size.height),
                                 background: background ?? .template(TemplateLibrary.builtInPlain.id), ink: nil)
            if let overlayPage { entry.overlay = NoteOverlay(attachment: overlay.id, page: overlayPage) }
            if !strokes.isEmpty || !placed.isEmpty {
                let file = NoteFormat.pageInkFile(page: id, revision: 1, device: device)
                try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(PageInkFile(strokes: strokes + placed.map(PageStroke.element))),
                                              to: folder.appendingPathComponent(file))
                entry.ink = file
            }
            if !placed.isEmpty {
                entry.elements = placed.count
                let pictures = Set(placed.compactMap(\.image)).sorted()
                entry.images = pictures.isEmpty ? nil : pictures
            }
            if let words = file.handwriting[page.id.uppercased()], !words.isEmpty {
                let lines = words.map { word -> SearchIndex.Line in
                    let r = CGRect(x: word.frame.minX * scale, y: word.frame.minY * scale,
                                   width: word.frame.width * scale, height: word.frame.height * scale)
                    return SearchIndex.Line(text: word.text, key: SearchIndex.normalize(word.text), x: Double(r.minX), y: Double(r.minY),
                                            w: Double(r.width), h: Double(r.height), source: "goodnotes")
                }
                handwritingWords += lines.count
                // Its ink file: the page is read again only once something is written on it.
                handwriting[id] = HandwritingIndex.Page(ink: entry.ink, strokes: HandwritingRecognizer.hash(strokes),
                                                        source: "goodnotes", located: true, lines: lines)
            } else if entry.ink != nil {
                toRead.append(id)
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
        // The pictures brought in as elements: the note's picture files.
        for (name, data) in pictureFiles {
            let url = folder.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) { try NoteFileStore.atomicWrite(data, to: url) }
        }
        // The pictures: one PDF, a page for each note page that has some.
        if let data = overlay.finish() {
            let entry = NoteAttachment(id: overlay.id, file: NoteFormat.attachmentFile(overlay.id), sha256: NoteDocument.sha256(data))
            try NoteFileStore.atomicWrite(data, to: folder.appendingPathComponent(entry.file))
            attachments.append(entry)
        }
        let report = Report(source: name, title: file.title.isEmpty ? name : file.title, pages: pages.count,
                            strokes: strokeCount, pasted: pasted, strokesInPictures: strokesInPictures, skipped: skipped,
                            seconds: CFAbsoluteTimeGetCurrent() - started,
                            handwritingPages: handwriting.count, handwritingWords: handwritingWords,
                            converted: converted, fonts: fonts.sorted())
        try fm.createDirectory(at: keepFolder, withIntermediateDirectories: true)
        try NoteFileStore.atomicWrite(JSONEncoder().encode(report), to: folder.appendingPathComponent(reportFile))
        if !keptElements.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try NoteFileStore.atomicWrite(encoder.encode(keptElements), to: folder.appendingPathComponent(elementsFile))
        }

        // The table of contents last: the commit point of the note.
        let usesTemplate = pages.contains { $0.background.kind == .template }
        let toc = NoteTOC(id: noteID, title: name, created: Date(), modified: Date(), unitWidth: unitWidth, pages: pages,
                          attachments: attachments, templates: usesTemplate ? [TemplateLibrary.builtInPlain] : [])
        try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: folder.appendingPathComponent(NoteFormat.tocFile))
        // Kept on this device (a cache, not in the note).
        HandwritingIndex.shared.set(handwriting, note: noteID)
        HandwritingReader.shared.mark(note: noteID, pages: toRead, written: false)
        return report
    }

    private static func rect(_ rect: CGRect, _ scale: CGFloat) -> CGRect {
        CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    }

    private static func points(_ rect: CGRect, _ scale: CGFloat) -> [Double] {
        [rect.minX, rect.minY, rect.width, rect.height].map { Double($0 * scale) }
    }

    /// Where a line is drawn, with its width (Goodnotes units).
    static func bounds(_ stroke: GoodnotesFile.Stroke) -> CGRect? {
        guard let first = stroke.points.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y, width = first.width
        for point in stroke.points {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
            width = max(width, point.width)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -width / 2, dy: -width / 2)
    }

    /// An image file's first frame (a GIF's too). A JPEG stays a JPEG, so the PDF keeps it as it was.
    static func image(_ data: Data) -> CGImage? {
        if data.starts(with: [0xFF, 0xD8]), let provider = CGDataProvider(data: data as CFData),
           let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            return jpeg
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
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
            // Dashed (dash > 0) or dotted (0): one stroke of that style, the width of its start
            // (FlowNote draws its own pattern: dashes 3 widths long, dots 2 widths apart).
            var line = make(points, width: points.first?.width ?? 1)
            line.s = (dash > 0 ? LineStyle.dashed : LineStyle.dotted).rawValue
            line.ph = 0
            return [line]
        }
        // Width the same all along: one stroke.
        let widths = points.map(\.width)
        guard let low = widths.min(), let high = widths.max(), high > low * 1.025 else {
            return [make(points, width: widths.first ?? 1)]
        }
        // Width changing: runs whose widths are within 2.5% of each other, each drawn at their
        // mean width (a step between two runs is at most about 2.5% of the width: 0.1 pt on a
        // 4 pt line). Each run ends on the point where the next begins, so the line has no gap,
        // and round ends of the same width meet there, so it is not thicker. A run is at least
        // one piece of the line (its two ends' mean, as drawn with the width changing).
        func run(_ from: Int, _ to: Int) -> PageStroke {
            let slice = points[from...to]
            return make(slice, width: slice.map(\.width).reduce(0, +) / CGFloat(slice.count))
        }
        var out: [PageStroke] = []
        var start = points.startIndex
        var runLow = points[start].width, runHigh = runLow
        for i in (start + 1)..<points.endIndex {
            let w = points[i].width
            if max(runHigh, w) > min(runLow, w) * 1.025 || i - start > 24, i - 1 > start {
                out.append(run(start, i - 1))
                start = i - 1
                runLow = points[start].width
                runHigh = runLow
            }
            runLow = min(runLow, w)
            runHigh = max(runHigh, w)
        }
        out.append(run(start, points.endIndex - 1))
        return out
    }

}
