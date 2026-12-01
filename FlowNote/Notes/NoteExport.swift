import Compression
import CoreGraphics
import Foundation

/// Exporting notes: a PDF with the ink burnt in as vector paths, and `.flownotez` (the note
/// package in one zip file).
enum NoteExport {
    /// Page width of a PDF export.
    enum Width: Equatable {
        /// Every page keeps its own size.
        case original
        /// Every page scaled to the same width (keeping its proportions).
        case a4
        case widest
        case first
    }

    /// A PDF of the note (all pages, or the given ones): page backgrounds (the original PDF pages
    /// as they are, so their text stays selectable and searchable; templates drawn as vectors)
    /// with the ink on top as vector paths. Ink keeps the same thickness relative to the page
    /// as in the app, whatever the page width.
    static func pdf(_ note: NoteDocument, pages: [Int]? = nil, width: Width = .a4) -> Data {
        pdf(note.exportSource(pages: pages), width: width)
    }

    /// One page to export: everything taken from the note on the main thread, so the PDF can be
    /// made on another thread. Ink not in memory is read from `inkFile` there.
    struct Page {
        let size: CGSize
        let paper: PaperStyle?
        let pdf: CGPDFPage?
        let fitPDF: Bool
        var overlay: CGPDFPage? = nil
        let ink: [PageStroke]?
        let inkFile: String?
    }

    struct Source {
        let package: URL
        let unitWidth: Double
        let widest: CGFloat
        let first: CGFloat
        let pages: [Page]
    }

    /// Makes the PDF without the main thread waiting: on the save queue (after any save in
    /// progress, so the ink files it reads are the latest); `done` gets it on the main thread.
    static func pdf(_ note: NoteDocument, pages: [Int]?, width: Width, done: @escaping (Data) -> Void) {
        let source = note.exportSource(pages: pages)
        NoteDocument.saveQueue.async(qos: .userInitiated) {
            let data = pdf(source, width: width)
            DispatchQueue.main.async { done(data) }
        }
    }

    static func pdf(_ source: Source, width: Width) -> Data {
        let target: CGFloat?
        switch width {
        case .original: target = nil
        case .a4: target = 595.28
        case .widest: target = source.widest
        case .first: target = source.first
        }
        let data = NSMutableData()
        var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &defaultBox,
                                  [kCGPDFContextCreator as String: "FlowNote"] as CFDictionary) else { return Data() }
        let unit = CGFloat(source.unitWidth) / 1000  // page points per ink unit
        for page in source.pages {
            let size = page.size
            let s = target.map { $0 / size.width } ?? 1
            var media = CGRect(x: 0, y: 0, width: size.width * s, height: size.height * s)
            let info = [kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size)] as CFDictionary
            ctx.beginPDFPage(info)
            ctx.saveGState()
            // Page points, y down.
            ctx.translateBy(x: 0, y: media.height)
            ctx.scaleBy(x: s, y: -s)
            PageArt.draw(paper: page.paper, pdf: page.pdf, fitPDF: page.fitPDF, size: size, overlay: page.overlay, in: ctx)
            let ink = page.ink ?? page.inkFile.flatMap { try? NoteFileStore.readInk(at: source.package, file: $0) } ?? []
            InkDrawing.draw(ink, unit: unit, in: ctx)
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    /// The note package as one zip file (`<title>.flownotez` content).
    static func archive(_ package: URL) throws -> Data {
        let fm = FileManager.default
        let top = NoteFormat.archiveFolder
        var entries: [(String, Data)] = []
        guard let walker = fm.enumerator(at: package, includingPropertiesForKeys: [.isDirectoryKey]) else {
            throw NoteFileError.io("ノートを読めません")
        }
        let base = package.standardizedFileURL.path
        for case let file as URL in walker {
            let isDirectory = (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard !isDirectory, !file.lastPathComponent.contains(".tmp-") else { continue }
            let relative = String(file.standardizedFileURL.path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !relative.hasPrefix(NoteFileStore.unusedDirectory + "/") else { continue }  // set-aside PDFs stay home
            entries.append(("\(top)/\(relative)", try Data(contentsOf: file)))
        }
        entries.sort { $0.0 < $1.0 }
        return Zip.write(entries)
    }
}

/// A small zip writer / reader (no external code): deflate via Apple's Compression framework,
/// CRC-32 checked on reading, entry paths checked so nothing is written outside the target.
enum Zip {
    static func write(_ entries: [(path: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            var method: UInt16 = 0
            var body = entry.data
            if let deflated = deflate(entry.data), deflated.count < entry.data.count {
                method = 8
                body = deflated
            }
            let offset = UInt32(out.count)
            out.append(le32(0x0403_4b50))
            out.append(le16(20)); out.append(le16(0x0800)); out.append(le16(method))
            out.append(le16(0)); out.append(le16(0x21))  // time, date (1980-01-01): reproducible
            out.append(le32(crc)); out.append(le32(UInt32(body.count))); out.append(le32(UInt32(entry.data.count)))
            out.append(le16(UInt16(name.count))); out.append(le16(0))
            out.append(name)
            out.append(body)

            central.append(le32(0x0201_4b50))
            central.append(le16(20)); central.append(le16(20)); central.append(le16(0x0800)); central.append(le16(method))
            central.append(le16(0)); central.append(le16(0x21))
            central.append(le32(crc)); central.append(le32(UInt32(body.count))); central.append(le32(UInt32(entry.data.count)))
            central.append(le16(UInt16(name.count))); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le32(0))
            central.append(le32(offset))
            central.append(name)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x0605_4b50))
        out.append(le16(0)); out.append(le16(0))
        out.append(le16(UInt16(entries.count))); out.append(le16(UInt16(entries.count)))
        out.append(le32(UInt32(central.count))); out.append(le32(centralOffset))
        out.append(le16(0))
        return out
    }

    /// Unpacks into `directory`; returns the relative paths written.
    @discardableResult
    static func extract(_ data: Data, to directory: URL) throws -> [String] {
        var written: [String] = []
        for (name, content) in try entries(data) {
            let target = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: target)
            written.append(name)
        }
        return written
    }

    /// Every file in the zip, in memory (path, contents), in the zip's order. Nothing is written.
    static func entries(_ data: Data) throws -> [(name: String, data: Data)] {
        let bytes = [UInt8](data)
        func u16(_ at: Int) throws -> Int {
            guard at + 2 <= bytes.count else { throw NoteFileError.io("壊れたzipです") }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int {
            guard at + 4 <= bytes.count else { throw NoteFileError.io("壊れたzipです") }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
        }
        // End of central directory (searched from the end; it may be followed by a comment).
        var end = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 22 - 65_535) {
            if try u32(i) == 0x0605_4b50 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw NoteFileError.io("zipではありません") }
        let count = try u16(end + 10)
        var at = try u32(end + 16)
        var found: [(name: String, data: Data)] = []
        for _ in 0..<count {
            guard try u32(at) == 0x0201_4b50 else { throw NoteFileError.io("壊れたzipです") }
            let method = try u16(at + 10)
            let crc = try UInt32(u32(at + 16))
            let compressed = try u32(at + 20)
            let size = try u32(at + 24)
            let nameLength = try u16(at + 28), extraLength = try u16(at + 30), commentLength = try u16(at + 32)
            let local = try u32(at + 42)
            guard at + 46 + nameLength <= bytes.count else { throw NoteFileError.io("壊れたzipです") }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            at += 46 + nameLength + extraLength + commentLength
            if name.hasSuffix("/") { continue }  // directory entry
            // No absolute paths or "..": nothing may land outside the target folder.
            let parts = name.split(separator: "/")
            guard !name.hasPrefix("/"), !parts.contains(".."), !parts.isEmpty else { throw NoteFileError.io("不正なパスです: \(name)") }
            guard try u32(local) == 0x0403_4b50 else { throw NoteFileError.io("壊れたzipです") }
            let start = try local + 30 + u16(local + 26) + u16(local + 28)
            guard start + compressed <= bytes.count else { throw NoteFileError.io("壊れたzipです") }
            let body = Data(bytes[start..<(start + compressed)])
            let content: Data
            switch method {
            case 0: content = body
            case 8: content = try inflate(body, size: size)
            default: throw NoteFileError.io("対応していない圧縮方式です")
            }
            guard crc32(content) == crc else { throw NoteFileError.io("zipの中身が壊れています: \(name)") }
            found.append((name, content))
        }
        return found
    }

    // MARK: - Helpers

    private static func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xff), UInt8(v >> 8)]) }
    private static func le32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)])
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { raw in
            for byte in raw.bindMemory(to: UInt8.self) {
                c = crcTable[Int((c ^ UInt32(byte)) & 0xff)] ^ (c >> 8)
            }
        }
        return c ^ 0xFFFF_FFFF
    }

    /// Raw deflate (what zip calls method 8).
    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + 1024
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return out.prefix(written)
    }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw NoteFileError.io("zipを展開できません") }
        return out
    }
}
