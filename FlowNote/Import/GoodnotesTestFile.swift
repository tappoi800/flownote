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
    }

    struct Page {
        var pdf: Int?                  // index into `pdfs`
        var pdfPage: Int? = nil        // 1-based
        var size: CGSize               // Goodnotes units
        var lines: [Line] = []
        var image: Int? = nil          // index into `images`, placed at (50, 50)
        var sticky: String? = nil
        var textBox: String? = nil
    }

    static func make(pdfs: [Data], images: [Data] = [], pages: [Page], title: String = "テスト") -> Data {
        let doc = id()
        var files: [(path: String, data: Data)] = [("schema.pb", Proto().varint(1, 35).data), ("document.info.pb", Data())]
        var attachmentsIndex = Data(), events = Data(), notesIndex = Data()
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
        for page in pages {
            let pageID = id(), layer = id()
            var p = Proto().string(1, doc).string(2, pageID)
                .message(8, Proto().float(1, Float(page.size.width)).float(2, Float(page.size.height)))
            if let pdf = page.pdf { p = p.string(4, pdfIDs[pdf]) }
            if let number = page.pdfPage { p = p.varint(5, UInt64(number)) }
            events.append(Proto().string(1, pageID).message(2, p).record)
            events.append(Proto().string(1, layer).message(54, Proto().string(1, doc).string(2, layer)
                .message(3, Proto().string(1, pageID))).record)
            // The notes file: the layer's id with its last character moved on.
            let notesID = String(layer.dropLast()) + String(layer.last == "F" ? "0" : String(Int(String(layer.last!), radix: 16)! + 1, radix: 16).uppercased())
            notesIndex.append(Proto().string(1, notesID).string(2, "notes/\(notesID)").record)
            var notes = Data()
            for line in page.lines {
                let element = id()
                notes.append(header(element).record)
                notes.append(Proto().message(7, stroke(element, line)).record)
            }
            if let image = page.image {
                let element = id()
                notes.append(header(element).string(4, imageIDs[image]).record)
                notes.append(Proto().message(1, Proto().string(1, element)
                    .message(2, Proto().message(1, Proto().float(1, 50).float(2, 50)).message(2, Proto().float(1, 100).float(2, 80)))
                    .string(4, imageIDs[image])).record)
            }
            if let sticky = page.sticky {
                let element = id()
                notes.append(header(element).record)
                notes.append(Proto().message(20, Proto().string(1, element)
                    .message(20, Proto().message(1, Proto().float(1, 40).float(2, 300)))
                    .message(31, Proto().message(1, Proto().bytes(2, AppleLZ4.stored(Proto().string(1, sticky).data))))).record)
            }
            if let text = page.textBox {
                let element = id()
                notes.append(header(element).record)
                notes.append(Proto().message(21, Proto().string(1, element)
                    .message(20, Proto().message(1, Proto().float(1, 300).float(2, 500)))
                    .message(32, Proto().message(1, Proto().bytes(2, AppleLZ4.stored(Proto().string(1, text).data))))).record)
            }
            files.append(("notes/\(notesID)", notes))
        }
        files += [("index.events.pb", events), ("index.notes.pb", notesIndex), ("index.attachments.pb", attachmentsIndex)]
        return Zip.write(files)
    }

    private static func id() -> String { UUID().uuidString }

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
            // Pen: a point to start, then straight segments (kind 0), no curves.
            let kinds = line.points.map { _ in UInt16(0) }
            let points = line.points.flatMap { [Float($0.x).bitPattern, Float($0.y).bitPattern] }
            let dash = line.dash.map { [$0.bitPattern, Float(0).bitPattern] } ?? []
            tpl = Tpl.write("vuA(v)A(S(uu))A(S(uuuu))vA(f)", [
                .short(2), .word(Float(line.width).bitPattern), .shorts(kinds), .words(points, per: 2), .words([], per: 4),
                .short(1), .words(dash),
            ])
        }
        let (r, g, b, a) = line.color
        var body = Proto().string(1, element).bytes(2, AppleLZ4.stored(tpl))
            .message(4, Proto().float(1, r).float(2, g).float(3, b).float(4, a))
            .message(15, Proto().varint(1, 3).varint(2, 1)).varint(21, 24)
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
