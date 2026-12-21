import Compression
import CoreGraphics
import Foundation

/// Reads a Goodnotes 6 `.goodnotes` file (a zip) into plain values. See docs/goodnotes-format.md
/// for the layout. Reading only: the file itself is never written to. Runs off the main thread.
struct GoodnotesFile {
    struct Page {
        let id: String
        /// Size in Goodnotes units (A4 is 1091.35 wide: 1.8333 per PDF point).
        let size: CGSize
        /// The PDF behind the page (templates are PDFs too), and its page number if given (1-based).
        let background: String?
        let backgroundPage: Int?
        /// Its layers' element lists, in order.
        var elements: [Element] = []
    }

    enum Element {
        case stroke(Stroke)
        case image(Image)
        case sticky(Other)
        case textBox(Other)
        case other(Other)
    }

    struct Stroke {
        enum Tool { case pen, pressure, pencil }
        var tool: Tool
        /// RGBA, 0...1.
        var color: (r: Float, g: Float, b: Float, a: Float)
        /// The centre line: points with the width there (Goodnotes units). Curves are flattened.
        var points: [(x: CGFloat, y: CGFloat, width: CGFloat)]
        /// Dash pattern: nil = solid; `dash` 0 = round dots.
        var dash: CGFloat?
        /// Written on a sticky note or text box (body `100.1`, its element id): drawn over it
        /// whatever the order of the records, at `points + offset + its top-left` (body `6`).
        var host: String? = nil
        var offset: CGPoint = .zero
        /// The record, for a line written on another element (kept with that element).
        var raw: Data? = nil
    }

    struct Image {
        let attachment: String
        let frame: CGRect
        let raw: Data
    }

    struct Other {
        let kind: String
        let frame: CGRect?
        let text: String?
        let raw: Data
        var fontName: String? = nil
        /// Goodnotes units.
        var fontSize: CGFloat? = nil
        /// Fill and text colours, RGBA 0...1 (alpha 0 = none).
        var fill: [Float]? = nil
        var textColor: [Float]? = nil
        /// Space between the frame and the text (Goodnotes units).
        var inset: CGFloat = 0
        /// Small text at the foot (a sticky note's author).
        var footer: String? = nil
        /// The element's id (lines written on it name it).
        var id: String? = nil
    }

    /// A word Goodnotes read in the handwriting (its search data, `search/<id>`): the best
    /// reading and where it is (Goodnotes units).
    struct Word {
        let text: String
        let frame: CGRect
    }

    var title: String = ""
    var pages: [Page] = []
    /// Page id (upper case) -> the words Goodnotes read in its handwriting.
    var handwriting: [String: [Word]] = [:]
    /// Attachment id -> file contents (PDFs, images).
    var attachments: [String: Data] = [:]

    // MARK: - Reading

    static func read(_ data: Data) throws -> GoodnotesFile {
        let zip = try Zip.entries(data)
        var files: [String: Data] = [:]
        for entry in zip { files[entry.name] = entry.data }
        guard let events = files["index.events.pb"] else { throw NoteFileError.io("Goodnotesのファイルではありません") }
        var file = GoodnotesFile()

        // Attachments listed in the index (their files are attachments/<id>).
        for record in try ProtoStream.records(files["index.attachments.pb"] ?? Data()) {
            if let id = record.string(1), let path = record.string(2), let contents = files[path] { file.attachments[id] = contents }
        }

        // Papers (record 2: a size, a background PDF and its page) and pages (record 54). A page
        // names its paper (`3.1`); pages added with the same paper share one paper record. A
        // page's place in the note is its key (`4.1`, compared byte by byte), not the order of
        // the records. A later record for the same id updates it.
        struct Paper { let size: CGSize; let background: String?; let number: Int? }
        var papers: [String: Paper] = [:]
        var paperOrder: [String] = []
        var pageRecords: [String: (paper: String?, key: [UInt8], first: Int)] = [:]
        for (index, record) in try ProtoStream.records(events).enumerated() {
            if let doc = record.message(30) {
                file.title = doc.message(2)?.string(1) ?? file.title
            } else if let paper = record.message(2) {
                guard let id = paper.string(2) else { continue }
                let size = paper.message(8).map { CGSize(width: CGFloat($0.float(1) ?? 0), height: CGFloat($0.float(2) ?? 0)) } ?? .zero
                if papers[id] == nil { paperOrder.append(id) }
                papers[id] = Paper(size: size, background: paper.string(4), number: paper.varint(5).map(Int.init))
            } else if let page = record.message(54) {
                guard let id = page.string(2) else { continue }
                let known = pageRecords[id]
                let key = page.message(4)?.string(1).map { Array($0.utf8) } ?? known?.key ?? []
                pageRecords[id] = (page.message(3)?.string(1) ?? known?.paper, key, known?.first ?? index)
            }
        }
        let a4 = Paper(size: CGSize(width: 1091.35, height: 1543.47), background: nil, number: nil)
        var pages: [Page]
        if pageRecords.isEmpty {
            // No page records: each paper is a page.
            pages = paperOrder.map { id in
                let paper = papers[id] ?? a4
                return Page(id: id, size: paper.size, background: paper.background, backgroundPage: paper.number)
            }
        } else {
            let ordered = pageRecords.sorted { a, b in
                a.value.key == b.value.key ? a.value.first < b.value.first : a.value.key.lexicographicallyPrecedes(b.value.key)
            }
            pages = ordered.map { entry in
                let paper = entry.value.paper.flatMap { papers[$0] } ?? a4
                return Page(id: entry.key, size: paper.size, background: paper.background, backgroundPage: paper.number)
            }
        }

        // A page's elements are in notes/<id>, its id plus one (as a 128-bit number).
        var notes: [String: Data] = [:]
        for record in try ProtoStream.records(files["index.notes.pb"] ?? Data()) {
            if let id = record.string(1), let path = record.string(2), let contents = files[path] { notes[id.uppercased()] = contents }
        }
        for index in pages.indices {
            guard let notesID = notesID(forPage: pages[index].id),
                  let contents = notes[notesID] ?? files["notes/\(notesID)"], !contents.isEmpty else { continue }
            pages[index].elements = try elements(contents)
        }
        file.pages = pages
        file.handwriting = handwritingWords(files)
        return file
    }

    /// Goodnotes' reading of the handwriting: `index.search.pb` lists `search/<id>` files; one
    /// for a page's handwriting is a message with the page's id (`5`) and its words (`6`, each
    /// `{1: {1: {1: x, 2: y}, 2: {1: w, 2: h}}, 3: best reading, 3: other readings...}`). The
    /// files of a PDF's text are streams of records, not one message with `5`: left out.
    static func handwritingWords(_ files: [String: Data]) -> [String: [Word]] {
        var out: [String: [Word]] = [:]
        for record in (try? ProtoStream.records(files["index.search.pb"] ?? Data())) ?? [] {
            guard let path = record.string(2), let contents = files[path], let message = try? ProtoMessage(contents),
                  let page = message.string(5), page.count == 36 else { continue }
            let words = message.messages(6).compactMap { word -> Word? in
                guard let text = word.string(3), !text.isEmpty, let box = word.message(1),
                      let origin = box.message(1), let size = box.message(2) else { return nil }
                let frame = CGRect(x: CGFloat(origin.float(1) ?? 0), y: CGFloat(origin.float(2) ?? 0),
                                   width: CGFloat(size.float(1) ?? 0), height: CGFloat(size.float(2) ?? 0))
                return Word(text: text, frame: frame)
            }
            if !words.isEmpty { out[page.uppercased(), default: []] += words }
        }
        return out
    }

    /// The id of a page's notes file: the page's id plus one, carrying as in a 128-bit number
    /// (`…8DF` -> `…8E0`, `…AC0F` -> `…AC10`).
    static func notesID(forPage id: String) -> String? {
        let hex = Array(id.uppercased())
        let digits = "0123456789ABCDEF"
        var out = hex
        var i = hex.count - 1
        while i >= 0 {
            if hex[i] == "-" { i -= 1; continue }
            guard let value = digits.firstIndex(of: hex[i]).map({ digits.distance(from: digits.startIndex, to: $0) }) else { return nil }
            if value < 15 {
                out[i] = digits[digits.index(digits.startIndex, offsetBy: value + 1)]
                return String(out)
            }
            out[i] = "0"
            i -= 1
        }
        return String(out)
    }

    /// The elements of one notes file: header and body records in pairs.
    static func elements(_ data: Data) throws -> [Element] {
        var out: [Element] = []
        var header: ProtoMessage?
        for record in try ProtoStream.records(data) {
            if record.has(1), record.has(2), record.has(8) {
                header = record  // element header (id, version, links)
                continue
            }
            defer { header = nil }
            if let body = record.message(7) {
                // `14` 1: erased (Goodnotes keeps the record; the header has `3` 1 too).
                if body.varint(14) == 1 { continue }
                if var stroke = try? stroke(body) {
                    // A shape (drawn and held, so Goodnotes straightened it): its corners are in
                    // `9` (`9.1.1` repeated {x, y}, `9.5.2` kind: 1 = corners joined, `9.15` width);
                    // the line's own points are empty.
                    if let shape = body.message(9) {
                        let corners = shape.message(1)?.messages(1) ?? []
                        if corners.count >= 2 {
                            let width = CGFloat(shape.float(15) ?? Float(stroke.points.first?.width ?? 2))
                            stroke.points = corners.map { c -> (x: CGFloat, y: CGFloat, width: CGFloat) in
                                let x: Float = c.float(1) ?? 0
                                let y: Float = c.float(2) ?? 0
                                return (x: CGFloat(x), y: CGFloat(y), width: width)
                            }
                            if stroke.tool == .pressure { stroke.tool = .pen }
                        }
                    }
                    // `6`: how far the line was moved since it was written (by the lasso, or with
                    // the sticky note or text box it is written on).
                    let x: Float = body.message(6)?.float(1) ?? 0
                    let y: Float = body.message(6)?.float(2) ?? 0
                    let offset = CGPoint(x: CGFloat(x), y: CGFloat(y))
                    if let host = body.message(100)?.string(1) {
                        stroke.host = host
                        stroke.offset = offset
                        stroke.raw = record.bytes
                    } else if offset != .zero {
                        stroke.points = stroke.points.map { (x: $0.x + offset.x, y: $0.y + offset.y, width: $0.width) }
                    }
                    out.append(.stroke(stroke))
                } else {
                    out.append(.other(Other(kind: "線（読めない形）", frame: nil, text: nil, raw: record.bytes)))
                }
            } else if let sticky = record.message(20) {
                // 20.1 top-left, 21.2 size, 30 colour, 31 text (31.1 runs, 31.5.1 style), 33 author.
                let style = sticky.message(31)?.message(5)?.message(1)
                let run = textRun(sticky.message(31)?.message(1))
                out.append(.sticky(Other(kind: "付箋", frame: frame(sticky, size: sticky.message(21)?.message(2)),
                                         text: run.text, raw: record.bytes,
                                         fontName: style?.string(30), fontSize: style?.float(40).map { CGFloat($0) },
                                         fill: rgba(sticky.message(30)), textColor: run.color ?? rgba(style?.message(3)),
                                         inset: 8, footer: sticky.string(33), id: sticky.string(1))))
            } else if let box = record.message(21) {
                // 20.1 top-left, 30.1.1 fill, 32 text (32.1 runs, 32.2 text size, 32.5.1 style, 32.10 insets).
                let content = box.message(32)
                let style = content?.message(5)?.message(1)
                let run = textRun(content?.message(1))
                let inset = CGFloat(content?.message(10)?.float(1) ?? 0)
                var rect = frame(box, size: content?.message(2))
                if let r = rect { rect = CGRect(x: r.minX, y: r.minY, width: r.width + inset * 2, height: r.height + inset * 2) }
                out.append(.textBox(Other(kind: "文字ボックス", frame: rect, text: run.text, raw: record.bytes,
                                          fontName: style?.string(30), fontSize: style?.float(40).map { CGFloat($0) },
                                          fill: rgba(box.message(30)?.message(1)?.message(1)),
                                          textColor: run.color ?? rgba(style?.message(3)), inset: inset, id: box.string(1))))
            } else if let image = record.message(1), let attachment = image.string(4) ?? header?.string(4) {
                let box = image.message(2)
                let origin = box?.message(1), size = box?.message(2)
                let x: Float = origin?.float(1) ?? 0
                let y: Float = origin?.float(2) ?? 0
                let w: Float = size?.float(1) ?? 0
                let h: Float = size?.float(2) ?? 0
                let rect = CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h))
                out.append(.image(Image(attachment: attachment, frame: rect, raw: record.bytes)))
            } else if !record.fields.isEmpty {
                let kinds = record.fields.map(\.number).map(String.init).joined(separator: ",")
                out.append(.other(Other(kind: "不明な要素（\(kinds)）", frame: nil, text: nil, raw: record.bytes)))
            }
        }
        return out
    }

    /// `20.1` is the top-left (Goodnotes units); `size` is `{1: width, 2: height}`.
    private static func frame(_ message: ProtoMessage, size: ProtoMessage?) -> CGRect? {
        guard let origin = message.message(20)?.message(1) else { return nil }
        let w: Float = size?.float(1) ?? 0
        let h: Float = size?.float(2) ?? 0
        let x: Float = origin.float(1) ?? 0
        let y: Float = origin.float(2) ?? 0
        return CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h))
    }

    /// Text kept as LZ4 in `{2: bv41...}`: `{1: {1: text, 2: {3: colour}}}`.
    private static func textRun(_ message: ProtoMessage?) -> (text: String?, color: [Float]?) {
        guard let blob = message?.bytes(2), let raw = try? AppleLZ4.decode(blob), let decoded = try? ProtoMessage(raw) else {
            return (nil, nil)
        }
        let run = decoded.message(1)
        let text = run?.string(1)
        return (text.flatMap { $0.isEmpty ? nil : $0 }, rgba(run?.message(2)?.message(3)))
    }

    /// `{1: r, 2: g, 3: b, 4: a}`, a missing part being 0 (protobuf's default).
    private static func rgba(_ message: ProtoMessage?) -> [Float]? {
        guard let message else { return nil }
        let r: Float = message.float(1) ?? 0
        let g: Float = message.float(2) ?? 0
        let b: Float = message.float(3) ?? 0
        let a: Float = message.float(4) ?? 0
        return [r, g, b, a]
    }

    // MARK: Strokes

    static func stroke(_ body: ProtoMessage) throws -> Stroke {
        guard let blob = body.bytes(2) else { throw NoteFileError.io("線の形がありません") }
        let layout = try Tpl(AppleLZ4.decode(blob))
        let c = body.message(4)
        let color = (r: c?.float(1) ?? 0, g: c?.float(2) ?? 0, b: c?.float(3) ?? 0, a: c?.float(4) ?? 1)
        let tool = body.varint(3)
        switch layout.signature {
        case "vuA(v)A(S(uu))A(S(uuuu))vA(f)":
            // Pen and highlighter: a width, then points and quadratic curves.
            let v = layout.values
            let width = CGFloat(v[1].float)
            let kinds = v[2].array.map(\.int)
            let points: [(CGFloat, CGFloat)] = v[3].array.map { p -> (CGFloat, CGFloat) in
                (CGFloat(p[0].float), CGFloat(p[1].float))
            }
            let curves: [(CGFloat, CGFloat, CGFloat, CGFloat)] = v[4].array.map { c -> (CGFloat, CGFloat, CGFloat, CGFloat) in
                let cx = CGFloat(c[0].float), cy = CGFloat(c[1].float)
                let x = CGFloat(c[2].float), y = CGFloat(c[3].float)
                return (cx, cy, x, y)
            }
            let dashes: [CGFloat] = v[6].array.map { d -> CGFloat in CGFloat(d.float) }
            var line: [(CGFloat, CGFloat)] = []
            var p = 0, q = 0
            for kind in kinds {
                if kind == 0, p < points.count {
                    line.append(points[p]); p += 1
                } else if q < curves.count, let last = line.last {
                    let (cx, cy, x, y) = curves[q]; q += 1
                    line += Self.quadratic(from: last, control: (cx, cy), to: (x, y), step: max(width / 2, 0.5))
                }
            }
            let withWidth: [(x: CGFloat, y: CGFloat, width: CGFloat)] = line.map { p -> (x: CGFloat, y: CGFloat, width: CGFloat) in
                (x: p.0, y: p.1, width: width)
            }
            return Stroke(tool: .pen, color: color, points: withWidth, dash: dashes.isEmpty ? nil : dashes[0])
        case let signature where signature.hasPrefix("vA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)"):
            // Width changing along the line: centre-line points (x, y, width).
            let flat: [CGFloat] = layout.values[3].array.map { f -> CGFloat in CGFloat(f.float) }
            var points: [(CGFloat, CGFloat, CGFloat)] = []
            var i = 0
            while i + 2 < flat.count {
                points.append((flat[i], flat[i + 1], flat[i + 2])); i += 3
            }
            let triples: [(x: CGFloat, y: CGFloat, width: CGFloat)] = points.map { p -> (x: CGFloat, y: CGFloat, width: CGFloat) in
                (x: p.0, y: p.1, width: p.2)
            }
            return Stroke(tool: .pressure, color: color, points: triples, dash: nil)
        case let signature where signature.hasPrefix("vuA(v)A(S(uuuuu))A(S(uuuuuuuuuuu))"):
            // Pencil: a width, a first point, then curves with (x, y, tilt, tilt, strength) at each end.
            let v = layout.values
            let width = CGFloat(v[1].float)
            var line: [(CGFloat, CGFloat, CGFloat)] = []
            if let first = v[3].array.first {
                let x = CGFloat(first[0].float), y = CGFloat(first[1].float)
                let strength = CGFloat(max(first[4].float, 0.2))
                line.append((x, y, width * strength * 2))
            }
            for curve in v[4].array where curve.array.count >= 11 {
                let c = curve.array
                guard let last = line.last else { break }
                let control: (CGFloat, CGFloat) = (CGFloat(c[1].float), CGFloat(c[2].float))
                let end: (CGFloat, CGFloat) = (CGFloat(c[6].float), CGFloat(c[7].float))
                let strength = CGFloat(max(c[10].float, 0.2))
                let w: CGFloat = width * strength * 2
                let step: CGFloat = max(width / 2, 0.5)
                for point in Self.quadratic(from: (last.0, last.1), control: control, to: end, step: step) {
                    line.append((point.0, point.1, w))
                }
            }
            let triples: [(x: CGFloat, y: CGFloat, width: CGFloat)] = line.map { p -> (x: CGFloat, y: CGFloat, width: CGFloat) in
                (x: p.0, y: p.1, width: p.2)
            }
            return Stroke(tool: tool == 5 ? .pencil : .pressure, color: color, points: triples, dash: nil)
        default:
            throw NoteFileError.io("読めない線の形: \(layout.signature)")
        }
    }

    /// Points along a quadratic Bézier curve (the start is not included), about `step` apart.
    static func quadratic(from a: (CGFloat, CGFloat), control c: (CGFloat, CGFloat), to b: (CGFloat, CGFloat),
                          step: CGFloat) -> [(CGFloat, CGFloat)] {
        let length = hypot(c.0 - a.0, c.1 - a.1) + hypot(b.0 - c.0, b.1 - c.1)
        let n = max(1, min(64, Int((length / step).rounded(.up))))
        return (1...n).map { k -> (CGFloat, CGFloat) in
            let t = CGFloat(k) / CGFloat(n)
            let u: CGFloat = 1 - t
            let wa: CGFloat = u * u, wc: CGFloat = 2 * u * t, wb: CGFloat = t * t
            let x: CGFloat = wa * a.0 + wc * c.0 + wb * b.0
            let y: CGFloat = wa * a.1 + wc * c.1 + wb * b.1
            return (x, y)
        }
    }
}

// MARK: - Protobuf (only what the format uses)

struct ProtoMessage {
    enum Value {
        case varint(UInt64)
        case fixed32(UInt32)
        case fixed64(UInt64)
        case bytes(Data)
    }

    let bytes: Data
    let fields: [(number: Int, value: Value)]

    init(_ data: Data) throws {
        bytes = data
        var out: [(Int, Value)] = []
        var reader = ByteReader(data)
        while !reader.atEnd {
            let key = try reader.varint()
            let number = Int(key >> 3)
            guard number > 0 else { throw NoteFileError.io("壊れたデータです") }
            switch key & 7 {
            case 0: out.append((number, .varint(try reader.varint())))
            case 1: out.append((number, .fixed64(try reader.u64())))
            case 5: out.append((number, .fixed32(try reader.u32())))
            case 2:
                let length = Int(try reader.varint())
                out.append((number, .bytes(try reader.take(length))))
            default: throw NoteFileError.io("壊れたデータです")
            }
        }
        fields = out
    }

    func has(_ number: Int) -> Bool { fields.contains { $0.number == number } }

    func bytes(_ number: Int) -> Data? {
        for field in fields where field.number == number { if case .bytes(let data) = field.value { return data } }
        return nil
    }

    func message(_ number: Int) -> ProtoMessage? { bytes(number).flatMap { try? ProtoMessage($0) } }

    /// Every message in a repeated field.
    func messages(_ number: Int) -> [ProtoMessage] {
        fields.compactMap { field -> ProtoMessage? in
            guard field.number == number, case .bytes(let data) = field.value else { return nil }
            return try? ProtoMessage(data)
        }
    }

    func string(_ number: Int) -> String? { bytes(number).flatMap { String(data: $0, encoding: .utf8) } }

    func varint(_ number: Int) -> UInt64? {
        for field in fields where field.number == number { if case .varint(let v) = field.value { return v } }
        return nil
    }

    func float(_ number: Int) -> Float? {
        for field in fields where field.number == number { if case .fixed32(let v) = field.value { return Float(bitPattern: v) } }
        return nil
    }

    /// The first readable string anywhere inside (text kept as nested messages).
    func firstString() -> String? {
        for field in fields {
            guard case .bytes(let data) = field.value else { continue }
            // Text first (readable, no control characters); otherwise a nested message.
            if let text = String(data: data, encoding: .utf8), !text.isEmpty,
               !text.unicodeScalars.contains(where: { $0.value < 0x20 && $0.value != 0x0A && $0.value != 0x09 }) {
                return text
            }
            if let inner = try? ProtoMessage(data), !inner.fields.isEmpty, let found = inner.firstString() { return found }
        }
        return nil
    }
}

enum ProtoStream {
    /// Records stored as (varint length, message), one after another.
    static func records(_ data: Data) throws -> [ProtoMessage] {
        var reader = ByteReader(data)
        var out: [ProtoMessage] = []
        while !reader.atEnd {
            let length = Int(try reader.varint())
            out.append(try ProtoMessage(try reader.take(length)))
        }
        return out
    }
}

struct ByteReader {
    private let data: Data
    private var index: Int

    init(_ data: Data) {
        self.data = data
        index = data.startIndex
    }

    var atEnd: Bool { index >= data.endIndex }

    mutating func byte() throws -> UInt8 {
        guard index < data.endIndex else { throw NoteFileError.io("データが途中で切れています") }
        defer { index += 1 }
        return data[index]
    }

    mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0, shift: UInt64 = 0
        while true {
            let b = try byte()
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
            guard shift < 64 else { throw NoteFileError.io("壊れたデータです") }
        }
    }

    mutating func u16() throws -> UInt16 { UInt16(try byte()) | UInt16(try byte()) << 8 }
    mutating func u32() throws -> UInt32 { UInt32(try u16()) | UInt32(try u16()) << 16 }
    mutating func u64() throws -> UInt64 { UInt64(try u32()) | UInt64(try u32()) << 32 }

    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, index + count <= data.endIndex else { throw NoteFileError.io("データが途中で切れています") }
        defer { index += count }
        return data.subdata(in: index..<(index + count))
    }
}

// MARK: - Apple LZ4 ("bv41" blocks)

enum AppleLZ4 {
    /// Decodes Apple's LZ4 frame (`bv41` / `bv4-` blocks ending with `bv4$`).
    static func decode(_ data: Data) throws -> Data {
        // The decoded size is the sum of the blocks' sizes.
        var reader = ByteReader(data)
        var total = 0
        while !reader.atEnd {
            let magic = try reader.take(4)
            if magic == Data("bv4$".utf8) { break }
            if magic == Data("bv41".utf8) {
                total += Int(try reader.u32())
                _ = try reader.take(Int(try reader.u32()))
            } else if magic == Data("bv4-".utf8) {
                let size = Int(try reader.u32())
                total += size
                _ = try reader.take(size)
            } else {
                throw NoteFileError.io("LZ4のデータではありません")
            }
        }
        guard total > 0 else { return Data() }
        var out = Data(count: total)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, total,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_LZ4)
            }
        }
        guard written == total else { throw NoteFileError.io("LZ4を展開できません") }
        return out
    }

    /// Stores `data` as one uncompressed block (what the tests write; decoders accept it).
    static func stored(_ data: Data) -> Data {
        var out = Data("bv4-".utf8)
        var size = UInt32(data.count).littleEndian
        out.append(Data(bytes: &size, count: 4))
        out.append(data)
        out.append(Data("bv4$".utf8))
        return out
    }
}

// MARK: - "tpl" layout

/// `"tpl\0"`, total length (u32), a type signature ending in `\0`, then the values:
/// `v` = u16, `u` = 4 bytes (integer or f32), `f` = f32, `A(…)` = count (u32) and items,
/// `S(…)` = a struct.
struct Tpl {
    indirect enum Value {
        case int(UInt32)
        case items([Value])

        var int: Int { if case .int(let v) = self { return Int(v) }; return 0 }
        var float: Float { if case .int(let v) = self { return Float(bitPattern: v) }; return 0 }
        var array: [Value] { if case .items(let v) = self { return v }; return [] }
        subscript(_ i: Int) -> Value { let a = array; return i < a.count ? a[i] : .int(0) }
    }

    private indirect enum Kind {
        case short, word, list([Kind]), record([Kind])
    }

    let signature: String
    let values: [Value]

    init(_ data: Data) throws {
        var reader = ByteReader(data)
        guard try reader.take(4) == Data("tpl\0".utf8) else { throw NoteFileError.io("線の形の見出しがありません") }
        _ = try reader.u32()
        var sig: [UInt8] = []
        while true {
            let b = try reader.byte()
            if b == 0 { break }
            sig.append(b)
        }
        signature = String(decoding: sig, as: UTF8.self)
        let kinds = try Self.parse(Array(signature))
        values = try kinds.map { try Self.read($0, &reader) }
    }

    private static func parse(_ chars: [Character]) throws -> [Kind] {
        var i = 0
        func items() throws -> [Kind] {
            var out: [Kind] = []
            while i < chars.count, chars[i] != ")" {
                let c = chars[i]
                switch c {
                case "v": out.append(.short); i += 1
                case "u", "f": out.append(.word); i += 1
                case "A", "S":
                    guard i + 1 < chars.count, chars[i + 1] == "(" else { throw NoteFileError.io("線の形が読めません") }
                    i += 2
                    let inner = try items()
                    i += 1  // ")"
                    out.append(c == "A" ? .list(inner) : .record(inner))
                default: throw NoteFileError.io("線の形が読めません")
                }
            }
            return out
        }
        return try items()
    }

    private static func read(_ kind: Kind, _ reader: inout ByteReader) throws -> Value {
        switch kind {
        case .short: return .int(UInt32(try reader.u16()))
        case .word: return .int(try reader.u32())
        case .record(let inner):
            let parts = try inner.map { try read($0, &reader) }
            return parts.count == 1 ? parts[0] : .items(parts)
        case .list(let inner):
            let count = Int(try reader.u32())
            guard count <= 5_000_000 else { throw NoteFileError.io("線の形が大きすぎます") }
            return .items(try (0..<count).map { _ in
                let parts = try inner.map { try read($0, &reader) }
                return parts.count == 1 ? parts[0] : .items(parts)
            })
        }
    }
}
