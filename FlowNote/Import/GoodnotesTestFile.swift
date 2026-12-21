import CoreGraphics
import Foundation
import UIKit

/// Tests and CI: writes `.goodnotes` files in the layout of docs/goodnotes-format.md, from PDFs
/// and lines generated here (no real Goodnotes file is ever used as test data).
enum GoodnotesTestFile {
    struct Line {
        var points: [CGPoint]          // Goodnotes units
        var width: CGFloat
        var color: (Float, Float, Float, Float) = (0, 0, 0, 1)
        var widths: [CGFloat]? = nil   // width changing along the line (pressure)
        var dash: Float? = nil
        /// Moved since it was written (by the lasso): kept as written plus this (body `6`).
        var offset: CGPoint? = nil
        /// A shape (drawn and held): its corners in `9`, the line's own points empty.
        var shape = false
    }

    struct Page {
        var pdf: Int?                  // index into `pdfs`
        var pdfPage: Int? = nil        // 1-based
        var size: CGSize               // Goodnotes units
        var lines: [Line] = []
        var image: Int? = nil          // index into `images`, placed at (50, 50), 100 x 80
        var sticky: String? = nil      // at (40, 300), 256 x 256, yellow
        var textBox: String? = nil     // at (300, 500), text (24 a character) x 58, insets 10
        var linesOnTop: [Line] = []    // lines written after the image, sticky and text box
        /// Lines written on the sticky note, as Goodnotes keeps them: before the sticky note's
        /// record, in page units of when the sticky note was at (100, 300), with offset (-100, -300).
        var onSticky: [Line] = []
        /// Goodnotes' reading of the handwriting (`search/<id>`): words and where they are
        /// (Goodnotes units), each with two other readings after the best one.
        var words: [(text: String, frame: CGRect)] = []
    }

    static func make(pdfs: [Data], images: [Data] = [], pages: [Page], title: String = "テスト") -> Data {
        let doc = id()
        var files: [(path: String, data: Data)] = [("schema.pb", Proto().varint(1, 35).data), ("document.info.pb", Data())]
        var attachmentsIndex = Data(), events = Data(), notesIndex = Data(), searchIndex = Data()
        let pdfIDs = pdfs.map { _ in id() }, imageIDs = images.map { _ in id() }
        for (i, pdf) in pdfs.enumerated() { files.append(("attachments/\(pdfIDs[i])", pdf)) }
        for (i, image) in images.enumerated() { files.append(("attachments/\(imageIDs[i])", image)) }
        for attachment in pdfIDs + imageIDs {
            attachmentsIndex.append(Proto().string(1, attachment).string(2, "attachments/\(attachment)").record)
        }
        events.append(Proto().string(1, doc).message(30, Proto().string(1, doc).message(2, Proto().string(1, title))).record)
        for attachment in pdfIDs + imageIDs {
            events.append(Proto().string(1, attachment).message(6, Proto().string(1, attachment).string(2, attachment)).record)
        }
        // As Goodnotes keeps them: one paper record (2) for each different size and background,
        // shared by the pages that use it; one page record (54) for each page, naming its paper.
        // The page records are not in page order (odd pages first): the order is each page's
        // key (`4.1`). Every other page id ends in "FF", so its notes file's id carries.
        var papers: [String: String] = [:]
        var pageRecords: [Data] = []
        for (n, page) in pages.enumerated() {
            let paperKey = "\(page.pdf ?? -1)/\(page.pdfPage ?? 0)/\(page.size.width)x\(page.size.height)"
            let paperID: String
            if let known = papers[paperKey] {
                paperID = known
            } else {
                paperID = id()
                papers[paperKey] = paperID
                var p = Proto().string(1, doc).string(2, paperID)
                    .message(8, Proto().float(1, Float(page.size.width)).float(2, Float(page.size.height)))
                if let pdf = page.pdf { p = p.string(4, pdfIDs[pdf]) }
                if let number = page.pdfPage { p = p.varint(5, UInt64(number)) }
                events.append(Proto().string(1, paperID).message(2, p).record)
            }
            let pageID = n % 2 == 0 ? String(id().dropLast(2)) + "FF" : id()
            let stickyID = id()
            pageRecords.append(Proto().string(1, pageID).message(54, Proto().string(1, doc).string(2, pageID)
                .message(3, Proto().string(1, paperID)).message(4, Proto().string(1, orderKey(n)))).record)
            let notesID = GoodnotesFile.notesID(forPage: pageID)!
            notesIndex.append(Proto().string(1, notesID).string(2, "notes/\(notesID)").record)
            var notes = Data()
            for line in page.lines {
                let element = id()
                notes.append(header(element).record)
                notes.append(Proto().message(7, stroke(element, line)).record)
            }
            // An erased shape: Goodnotes keeps its record, marked `14` 1 (its header `3` 1).
            let erased = id()
            let gone = Line(points: [CGPoint(x: 10, y: 10), CGPoint(x: 900, y: 10)], width: 2, shape: true)
            notes.append(header(erased).varint(3, 1).record)
            notes.append(Proto().message(7, stroke(erased, gone).varint(14, 1)).record)
            for line in page.onSticky where page.sticky != nil {
                let element = id()
                var moved = line
                moved.offset = CGPoint(x: -100, y: -300)
                notes.append(header(element).record)
                notes.append(Proto().message(7, stroke(element, moved).message(100, Proto().string(1, stickyID))).record)
            }
            if let image = page.image {
                let element = id()
                notes.append(header(element).string(4, imageIDs[image]).record)
                notes.append(Proto().message(1, Proto().string(1, element)
                    .message(2, Proto().message(1, Proto().float(1, 50).float(2, 50)).message(2, Proto().float(1, 100).float(2, 80)))
                    .string(4, imageIDs[image])).record)
            }
            if let sticky = page.sticky {
                let element = stickyID
                notes.append(header(element).record)
                notes.append(Proto().message(20, Proto().string(1, element)
                    .message(20, Proto().message(1, Proto().float(1, 40).float(2, 300)).float(3, 1))
                    .message(21, Proto().message(2, Proto().float(1, 256).float(2, 256)))
                    .message(30, color(0.98, 0.906, 0.47, 1))
                    .message(31, Proto().message(1, runs(sticky, color: (0.19, 0.17, 0.01, 1))).message(5, style()))
                    .string(33, "テスト")).record)
            }
            if let text = page.textBox {
                let element = id()
                notes.append(header(element).record)
                notes.append(Proto().message(21, Proto().string(1, element)
                    .message(20, Proto().message(1, Proto().float(1, 300).float(2, 500)).float(3, 1))
                    .message(30, Proto().message(1, Proto().message(1, Proto().float(1, 1).float(2, 1).float(3, 1))))
                    .message(32, Proto().message(1, runs(text, color: (0.12, 0.11, 0.11, 1)))
                        .message(2, Proto().float(1, Float(text.count * 24)).float(2, 58)).message(5, style())
                        .message(10, Proto().float(1, 10).float(2, 10).float(3, 10).float(4, 10)))).record)
            }
            for line in page.linesOnTop {
                let element = id()
                notes.append(header(element).record)
                notes.append(Proto().message(7, stroke(element, line)).record)
            }
            files.append(("notes/\(notesID)", notes))
            if !page.words.isEmpty {
                // Named by the page's notes id; the page's own id inside (`5`).
                var search = Proto().string(5, pageID)
                for word in page.words {
                    let box = Proto().message(1, Proto().float(1, Float(word.frame.minX)).float(2, Float(word.frame.minY)))
                        .message(2, Proto().float(1, Float(word.frame.width)).float(2, Float(word.frame.height)))
                    search = search.message(6, Proto().message(1, box).string(3, word.text).string(3, word.text + "?")
                        .string(3, "?").string(11, "ja_JP"))
                }
                files.append(("search/\(notesID)", search.varint(13, 5).data))
                searchIndex.append(Proto().string(1, notesID).string(2, "search/\(notesID)").record)
            }
        }
        // A PDF's text, as Goodnotes keeps it (a stream of records, not a page's handwriting).
        if let first = pdfIDs.first {
            let text = Proto().string(1, "PDF text").varint(2, 1).record
            files.append(("search/\(first)", text))
            searchIndex.append(Proto().string(1, first).string(2, "search/\(first)").record)
        }
        for i in Array(stride(from: 1, to: pages.count, by: 2)) + Array(stride(from: 0, to: pages.count, by: 2)) {
            events.append(pageRecords[i])
        }
        files += [("index.events.pb", events), ("index.notes.pb", notesIndex), ("index.attachments.pb", attachmentsIndex),
                  ("index.search.pb", searchIndex)]
        return Zip.write(files)
    }

    private static func id() -> String { UUID().uuidString }

    /// Page `n`'s key: two characters, in byte order, from characters Goodnotes uses.
    static func orderKey(_ n: Int) -> String {
        let characters = Array("!-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz")
        return String([characters[n / characters.count % characters.count], characters[n % characters.count]])
    }

    private static func color(_ r: Float, _ g: Float, _ b: Float, _ a: Float) -> Proto {
        Proto().float(1, r).float(2, g).float(3, b).float(4, a)
    }

    /// Text as Goodnotes keeps it: LZ4 of `{1: {1: text, 2: {3: colour}}}`.
    private static func runs(_ text: String, color c: (Float, Float, Float, Float)) -> Proto {
        let run = Proto().message(1, Proto().string(1, text).message(2, Proto().message(3, color(c.0, c.1, c.2, c.3))))
        return Proto().bytes(2, AppleLZ4.stored(run.data)).varint(4, 1)
    }

    private static func style() -> Proto {
        Proto().message(1, Proto().message(3, Proto().float(4, 1)).string(30, "Helvetica Neue").float(40, 24))
    }

    private static func header(_ element: String) -> Proto {
        Proto().string(1, element).message(2, Proto().varint(1, 3).varint(2, 1)).varint(8, 1).varint(9, 1).varint(14, 5381).varint(16, 24)
    }

    private static func stroke(_ element: String, _ line: Line) -> Proto {
        var tpl: Data
        if let widths = line.widths {
            // Width changing along the line: (x, y, width) triples in the 4th value.
            var triples: [UInt32] = []
            for (i, p) in line.points.enumerated() {
                triples += [Float(p.x).bitPattern, Float(p.y).bitPattern, Float(widths[min(i, widths.count - 1)]).bitPattern]
            }
            tpl = Tpl.write("vA(v)A(u)A(u)A(v)A(v)A(u)A(u)A(u)A(u)A(v)", [
                .short(2), .shorts([]), .words([]), .words(triples), .shorts([]), .shorts([]),
                .words([]), .words([]), .words([]), .words([]), .shorts([]),
            ])
        } else {
            // Pen: a point to start, then straight segments (kind 0), no curves. A shape's
            // points are in `9` instead.
            let kinds = line.shape ? [] : line.points.map { _ in UInt16(0) }
            let points = line.shape ? [] : line.points.flatMap { [Float($0.x).bitPattern, Float($0.y).bitPattern] }
            let dash = line.dash.map { [$0.bitPattern, Float(0).bitPattern] } ?? []
            tpl = Tpl.write("vuA(v)A(S(uu))A(S(uuuu))vA(f)", [
                .short(2), .word(Float(line.width).bitPattern), .shorts(kinds), .words(points, per: 2), .words([], per: 4),
                .short(1), .words(dash),
            ])
        }
        let (r, g, b, a) = line.color
        // `6` is there (empty) on every line, as Goodnotes writes it.
        let offset = line.offset.map { Proto().float(1, Float($0.x)).float(2, Float($0.y)) } ?? Proto()
        var body = Proto().string(1, element).bytes(2, AppleLZ4.stored(tpl))
            .message(4, Proto().float(1, r).float(2, g).float(3, b).float(4, a))
            .message(6, offset)
        if line.shape {
            var corners = Proto()
            for p in line.points { corners = corners.message(1, Proto().float(1, Float(p.x)).float(2, Float(p.y))) }
            body = body.message(9, Proto().message(1, corners).message(5, Proto().varint(2, 1)).float(15, Float(line.width)))
        } else {
            body = body.string(9, "")
        }
        body = body.message(15, Proto().varint(1, 3).varint(2, 1)).varint(21, 24)
        if line.widths != nil { body = body.varint(3, 1) }
        return body
    }

    /// A PDF of `sizes` pages (points), each with a few marks to compare positions by.
    static func pdf(_ sizes: [CGSize]) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: sizes.first ?? CGSize(width: 595, height: 842))
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for size in sizes {
            var page = CGRect(origin: .zero, size: size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &page, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.setStrokeColor(UIColor.systemBlue.cgColor)
            ctx.stroke(CGRect(x: 20, y: 20, width: size.width - 40, height: size.height - 40))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}

// MARK: - Writing protobuf and tpl (tests)

struct Proto {
    private(set) var data = Data()

    func varint(_ field: Int, _ value: UInt64) -> Proto { var p = self; p.key(field, 0); p.raw(value); return p }
    func float(_ field: Int, _ value: Float) -> Proto {
        var p = self
        p.key(field, 5)
        var v = value.bitPattern.littleEndian
        p.data.append(Data(bytes: &v, count: 4))
        return p
    }
    func bytes(_ field: Int, _ value: Data) -> Proto { var p = self; p.key(field, 2); p.raw(UInt64(value.count)); p.data.append(value); return p }
    func string(_ field: Int, _ value: String) -> Proto { bytes(field, Data(value.utf8)) }
    func message(_ field: Int, _ value: Proto) -> Proto { bytes(field, value.data) }

    /// As a stored record: (varint length, message).
    var record: Data { var p = Proto(); p.raw(UInt64(data.count)); return p.data + data }

    private mutating func key(_ field: Int, _ wire: UInt64) { raw(UInt64(field) << 3 | wire) }
    private mutating func raw(_ value: UInt64) {
        var n = value
        repeat {
            var byte = UInt8(n & 0x7F)
            n >>= 7
            if n != 0 { byte |= 0x80 }
            data.append(byte)
        } while n != 0
    }
}

extension Tpl {
    enum Out {
        case short(UInt16)
        case word(UInt32)
        case shorts([UInt16])
        case words([UInt32], per: Int = 1)
    }

    static func write(_ signature: String, _ values: [Out]) -> Data {
        var body = Data()
        func u16(_ v: UInt16) { var x = v.littleEndian; body.append(Data(bytes: &x, count: 2)) }
        func u32(_ v: UInt32) { var x = v.littleEndian; body.append(Data(bytes: &x, count: 4)) }
        body.append(Data(signature.utf8))
        body.append(0)
        for value in values {
            switch value {
            case .short(let v): u16(v)
            case .word(let v): u32(v)
            case .shorts(let vs): u32(UInt32(vs.count)); vs.forEach(u16)
            case .words(let vs, let per): u32(UInt32(vs.count / per)); vs.forEach(u32)
            }
        }
        var out = Data("tpl\0".utf8)
        var total = UInt32(body.count + 8).littleEndian
        out.append(Data(bytes: &total, count: 4))
        out.append(body)
        return out
    }
}
