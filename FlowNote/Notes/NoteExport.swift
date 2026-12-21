import Compression
import CoreGraphics
import Foundation
import PDFKit
import UIKit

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
        /// An imported PDF page: where its PDF is (for its links and bookmarks).
        var original: Original? = nil
    }

    /// An imported page's PDF file (or its data, not saved yet) and its page (from 0).
    struct Original {
        let file: URL
        let data: Data?
        let page: Int
    }

    struct Source {
        let package: URL
        let unitWidth: Double
        let widest: CGFloat
        let first: CGFloat
        let pages: [Page]
        var policy: StoragePolicy = .local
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

    /// `ink` false: the paper only (no handwriting, nor the pictures pasted over the page).
    /// The original PDFs' links and bookmarks are put back, pointing at the exported pages (and
    /// dropped where they point at pages not exported).
    static func pdf(_ source: Source, width: Width, ink withInk: Bool = true) -> Data {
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
        let images = NoteImages(package: source.package)
        // Each exported page: from its original PDF page's space to the exported page's.
        var placed: [Placed?] = []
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
            PageArt.draw(paper: page.paper, pdf: page.pdf, fitPDF: page.fitPDF, size: size,
                         overlay: withInk ? page.overlay : nil, in: ctx)
            if withInk {
                let ink = page.ink ?? page.inkFile.flatMap { try? NoteFileStore.readInk(at: source.package, file: $0) } ?? []
                InkDrawing.draw(ink, unit: unit, images: images, in: ctx)
            }
            ctx.restoreGState()
            ctx.endPDFPage()
            let toExported = CGAffineTransform(scaleX: s, y: -s).concatenating(CGAffineTransform(translationX: 0, y: media.height))
            placed.append(page.original.flatMap { original in
                page.pdf.flatMap { PageArt.pdfTransform($0, fitPDF: page.fitPDF, size: size) }
                    .map { Placed(original: original, transform: $0.concatenating(toExported)) }
            })
        }
        ctx.closePDF()
        return relink(data as Data, placed: placed, policy: source.policy)
    }

    /// An exported page made from an imported PDF page, and how that page was placed on it.
    struct Placed {
        let original: Original
        let transform: CGAffineTransform
    }

    /// Puts the original PDFs' links (on the exported pages, moved and scaled as the page was)
    /// and bookmarks (in their order and nesting) into the exported PDF. Links and bookmarks to
    /// pages not exported are left out (a bookmark stays if one inside it is kept).
    static func relink(_ data: Data, placed: [Placed?], policy: StoragePolicy) -> Data {
        guard placed.contains(where: { $0 != nil }) else { return data }
        // The original PDFs, each read once.
        var originals: [URL: PDFDocument] = [:]
        var order: [URL] = []
        for case let item? in placed where originals[item.original.file] == nil {
            let bytes = item.original.data ?? (try? NoteFileStore.read(item.original.file, policy: policy))
            guard let bytes, let document = PDFDocument(data: bytes) else { continue }
            originals[item.original.file] = document
            order.append(item.original.file)
        }
        guard !originals.isEmpty, let output = PDFDocument(data: data) else { return data }
        // Where an original page went (the first time it was exported).
        var target: [URL: [Int: Int]] = [:]
        for (index, item) in placed.enumerated() {
            guard let item, target[item.original.file]?[item.original.page] == nil else { continue }
            target[item.original.file, default: [:]][item.original.page] = index
        }
        let hasLinks = placed.contains { item in
            guard let item, let page = originals[item.original.file]?.page(at: item.original.page) else { return false }
            return page.annotations.contains { $0.type == "Link" }
        }
        let hasOutline = originals.values.contains { ($0.outlineRoot?.numberOfChildren ?? 0) > 0 }
        guard hasLinks || hasOutline else { return data }

        /// A place in an original PDF, as a place in the export (nil: that page was not exported).
        func move(_ destination: PDFDestination?, in file: URL) -> PDFDestination? {
            guard let destination, let document = originals[file], let page = destination.page else { return nil }
            let number = document.index(for: page)
            guard let index = target[file]?[number], let item = placed[index], let exported = output.page(at: index) else { return nil }
            let unspecified = CGFloat(kPDFDestinationUnspecifiedValue)
            let box = page.bounds(for: .cropBox)
            let point = destination.point
            let from = CGPoint(x: point.x == unspecified ? box.minX : point.x, y: point.y == unspecified ? box.maxY : point.y)
            let to = from.applying(item.transform)
            let moved = PDFDestination(page: exported, at: CGPoint(x: point.x == unspecified ? unspecified : to.x,
                                                                   y: point.y == unspecified ? unspecified : to.y))
            moved.zoom = destination.zoom
            return moved
        }
        func destination(of annotation: PDFAnnotation) -> PDFDestination? {
            annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination
        }

        for (index, item) in placed.enumerated() {
            guard let item, let document = originals[item.original.file], let page = document.page(at: item.original.page),
                  let exported = output.page(at: index) else { continue }
            for link in page.annotations where link.type == "Link" {
                let bounds = link.bounds.applying(item.transform).standardized
                let copy = PDFAnnotation(bounds: bounds, forType: .link, withProperties: nil)
                let border = PDFBorder()
                border.lineWidth = 0
                copy.border = border
                if let url = link.url ?? (link.action as? PDFActionURL)?.url {
                    copy.url = url
                } else if let moved = move(destination(of: link), in: item.original.file) {
                    copy.destination = moved
                } else {
                    continue  // a link to a page not exported (or one we cannot follow)
                }
                exported.addAnnotation(copy)
            }
        }

        func keep(_ item: PDFOutline, in file: URL) -> PDFOutline? {
            let copy = PDFOutline()
            copy.label = item.label
            copy.isOpen = item.isOpen
            var children: [PDFOutline] = []
            for i in 0..<item.numberOfChildren {
                if let child = item.child(at: i), let kept = keep(child, in: file) { children.append(kept) }
            }
            let to = move(item.destination ?? (item.action as? PDFActionGoTo)?.destination, in: file)
            if let to {
                copy.destination = to
            } else if let url = (item.action as? PDFActionURL)?.url {
                copy.action = PDFActionURL(url: url)
            } else if children.isEmpty {
                return nil
            }
            for (i, child) in children.enumerated() { copy.insertChild(child, at: i) }
            return copy
        }
        let root = PDFOutline()
        var count = 0
        for file in order {
            guard let outline = originals[file]?.outlineRoot else { continue }
            for i in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: i), let kept = keep(child, in: file) else { continue }
                root.insertChild(kept, at: count)
                count += 1
            }
        }
        if count > 0 { output.outlineRoot = root }
        return output.dataRepresentation() ?? data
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
    /// `compress: false` stores every file as it is (as Goodnotes' folder zips do).
    static func write(_ entries: [(path: String, data: Data)], compress: Bool = true) -> Data {
        var out = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            var method: UInt16 = 0
            var body = entry.data
            if compress, let deflated = deflate(entry.data), deflated.count < entry.data.count {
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

    /// One file (or directory, its name ending in "/") in a zip, not unpacked.
    struct Item {
        let name: String
        let method: Int
        let crc: UInt32
        let compressed: Int
        let size: Int
        /// Where its local header starts.
        let local: Int
        var isDirectory: Bool { name.hasSuffix("/") }
    }

    /// The zip's table of contents, nothing unpacked: a big zip (read mapped) is then read one
    /// file at a time (`content`). Names are as written (UTF-8); no absolute paths or "..".
    /// A zip over 4 GB (Zip64) is read too: see `directory` and `items`.
    static func index(_ data: Data) throws -> [Item] {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Item] in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = try endRecord(bytes, base: 0)
            let found = try directory(bytes, base: 0, end: end) { at, length in try piece(bytes, base: 0, at, length) }
            return try items(bytes, base: 0, at: found.at, count: found.count)
        }
    }

    /// The same, from a file read a piece at a time (a zip of several GB: only its end and its
    /// table of contents are read here).
    static func index(_ file: ZipFile) throws -> [Item] {
        let tailLength = min(file.size, 22 + 65_535)
        let tailStart = file.size - tailLength
        let tail = try file.read(tailStart, tailLength)
        let found = try tail.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> (count: Int, at: Int, stop: Int) in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = try endRecord(bytes, base: tailStart)
            return try directory(bytes, base: tailStart, end: end) { at, length in try file.read(at, length) }
        }
        guard found.at <= found.stop else { throw NoteFileError.io("壊れたzipです") }
        let central = try file.read(found.at, found.stop - found.at)
        return try central.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Item] in
            try items(raw.bindMemory(to: UInt8.self), base: found.at, at: found.at, count: found.count)
        }
    }

    // `bytes` hold the zip from the offset `base` on (all of it: 0); offsets below are the zip's.

    private static func u16(_ bytes: UnsafeBufferPointer<UInt8>, base: Int, _ at: Int) throws -> Int {
        let i = at - base
        guard i >= 0, i + 2 <= bytes.count else { throw NoteFileError.io("壊れたzipです") }
        return Int(bytes[i]) | Int(bytes[i + 1]) << 8
    }

    private static func u32(_ bytes: UnsafeBufferPointer<UInt8>, base: Int, _ at: Int) throws -> Int {
        let i = at - base
        guard i >= 0, i + 4 <= bytes.count else { throw NoteFileError.io("壊れたzipです") }
        return Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24
    }

    private static func piece(_ bytes: UnsafeBufferPointer<UInt8>, base: Int, _ at: Int, _ length: Int) throws -> Data {
        let i = at - base
        guard i >= 0, length >= 0, i + length <= bytes.count else { throw NoteFileError.io("壊れたzipです") }
        return Data(UnsafeBufferPointer(rebasing: bytes[i..<(i + length)]))
    }

    /// Little-endian number of `length` bytes at `at` in `data` (a fresh Data: indices from 0).
    private static func number(_ data: Data, _ at: Int, _ length: Int) throws -> Int {
        guard at >= 0, at + length <= data.count else { throw NoteFileError.io("壊れたzipです") }
        var value: UInt64 = 0
        for k in (0..<length).reversed() { value = value << 8 | UInt64(data[data.startIndex + at + k]) }
        guard value <= UInt64(Int.max) else { throw NoteFileError.io("壊れたzipです") }
        return Int(value)
    }

    /// End of central directory (searched from the end; it may be followed by a comment).
    private static func endRecord(_ bytes: UnsafeBufferPointer<UInt8>, base: Int) throws -> Int {
        let n = base + bytes.count
        var i = n - 22
        while i >= max(base, n - 22 - 65_535) {
            if try u32(bytes, base: base, i) == 0x0605_4b50 { return i }
            i -= 1
        }
        throw NoteFileError.io("zipではありません")
    }

    /// Where the table of contents starts (`at`), its entries, and where the end records start
    /// (`stop`). A zip within 4 GB: from the end record, as always. One beyond (its end record
    /// full: 0xffff entries or 0xffffffff for the place): from the Zip64 end record, found
    /// through the locator just before the end record.
    private static func directory(_ bytes: UnsafeBufferPointer<UInt8>, base: Int, end: Int,
                                  read: (Int, Int) throws -> Data) throws -> (count: Int, at: Int, stop: Int) {
        let count = try u16(bytes, base: base, end + 10)
        let at = try u32(bytes, base: base, end + 16)
        guard count == 0xffff || at == 0xffff_ffff else { return (count, at, end) }
        let broken = NoteFileError.io("壊れたzipです")
        // Locator: signature, disk, the Zip64 end record's offset (8 bytes), disks.
        let locator = try read(end - 20, 20)
        guard try number(locator, 0, 4) == 0x0706_4b50 else { throw broken }
        let record = try number(locator, 8, 8)
        // Zip64 end record: signature, size (8), versions (2 + 2), disks (4 + 4), entries on this
        // disk (8), entries (8), table size (8), table offset (8).
        let end64 = try read(record, 56)
        guard try number(end64, 0, 4) == 0x0606_4b50 else { throw broken }
        let entries = try number(end64, 32, 8), start = try number(end64, 48, 8)
        guard start <= record else { throw broken }
        return (entries, start, record)
    }

    /// The table's entries, from `at` on.
    private static func items(_ bytes: UnsafeBufferPointer<UInt8>, base: Int, at first: Int, count: Int) throws -> [Item] {
        let broken = NoteFileError.io("壊れたzipです")
        var at = first
        var items: [Item] = []
        for _ in 0..<count {
            guard try u32(bytes, base: base, at) == 0x0201_4b50 else { throw broken }
            let nameLength = try u16(bytes, base: base, at + 28), extraLength = try u16(bytes, base: base, at + 30)
            let commentLength = try u16(bytes, base: base, at + 32)
            guard at - base + 46 + nameLength <= bytes.count else { throw broken }
            let name = String(decoding: UnsafeBufferPointer(rebasing: bytes[(at - base + 46)..<(at - base + 46 + nameLength)]), as: UTF8.self)
            let parts = name.split(separator: "/")
            guard !name.hasPrefix("/"), !parts.contains("..") else { throw NoteFileError.io("不正なパスです: \(name)") }
            var compressed = try u32(bytes, base: base, at + 20)
            var size = try u32(bytes, base: base, at + 24)
            var local = try u32(bytes, base: base, at + 42)
            if size == 0xffff_ffff || compressed == 0xffff_ffff || local == 0xffff_ffff {
                // Zip64: the extra field 0x0001 holds, in this order, only those of size,
                // compressed size and local header offset that are 0xffffffff here.
                let extra = try piece(bytes, base: base, at + 46 + nameLength, extraLength)
                var block = 0
                var found = false
                while block + 4 <= extra.count {
                    let id = try number(extra, block, 2), length = try number(extra, block + 2, 2)
                    guard block + 4 + length <= extra.count else { throw broken }
                    if id == 0x0001 {
                        var field = block + 4
                        func next() throws -> Int {
                            guard field + 8 <= block + 4 + length else { throw broken }
                            defer { field += 8 }
                            return try number(extra, field, 8)
                        }
                        if size == 0xffff_ffff { size = try next() }
                        if compressed == 0xffff_ffff { compressed = try next() }
                        if local == 0xffff_ffff { local = try next() }
                        found = true
                        break
                    }
                    block += 4 + length
                }
                guard found else { throw broken }
            }
            items.append(Item(name: name, method: try u16(bytes, base: base, at + 10), crc: UInt32(try u32(bytes, base: base, at + 16)),
                              compressed: compressed, size: size, local: local))
            at += 46 + nameLength + extraLength + commentLength
        }
        return items
    }

    /// One file of the zip, unpacked and checked.
    static func content(_ item: Item, in data: Data) throws -> Data {
        let start = try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            let bytes = raw.bindMemory(to: UInt8.self)
            func u16(_ at: Int) throws -> Int {
                guard at >= 0, at + 2 <= bytes.count else { throw NoteFileError.io("壊れたzipです") }
                return Int(bytes[at]) | Int(bytes[at + 1]) << 8
            }
            guard item.local + 30 <= bytes.count, bytes[item.local] == 0x50, bytes[item.local + 1] == 0x4b,
                  bytes[item.local + 2] == 3, bytes[item.local + 3] == 4 else { throw NoteFileError.io("壊れたzipです") }
            return try item.local + 30 + u16(item.local + 26) + u16(item.local + 28)
        }
        guard start + item.compressed <= data.count else { throw NoteFileError.io("壊れたzipです") }
        let body = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + item.compressed))
        let content: Data
        switch item.method {
        case 0: content = body
        case 8: content = try inflate(body, size: item.size)
        default: throw NoteFileError.io("対応していない圧縮方式です")
        }
        guard crc32(content) == item.crc else { throw NoteFileError.io("zipの中身が壊れています: \(item.name)") }
        return content
    }

    /// One file of a zip read from a file: only its own bytes are read.
    static func content(_ item: Item, in file: ZipFile) throws -> Data {
        let header = try file.read(item.local, 30)
        guard header[header.startIndex] == 0x50, header[header.startIndex + 1] == 0x4b,
              header[header.startIndex + 2] == 3, header[header.startIndex + 3] == 4 else { throw NoteFileError.io("壊れたzipです") }
        let start = try item.local + 30 + number(header, 26, 2) + number(header, 28, 2)
        let body = try file.read(start, item.compressed)
        let content: Data
        switch item.method {
        case 0: content = body
        case 8: content = try inflate(body, size: item.size)
        default: throw NoteFileError.io("対応していない圧縮方式です")
        }
        guard crc32(content) == item.crc else { throw NoteFileError.io("zipの中身が壊れています: \(item.name)") }
        return content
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

/// A zip file read a piece at a time (a folder zip of several GB): never all of it in memory, and
/// not mapped either (a mapping that big may not fit the app's address space).
final class ZipFile {
    private let handle: FileHandle
    let size: Int

    init(_ url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        size = Int(try handle.seekToEnd())
    }

    deinit { try? handle.close() }

    /// `length` bytes from `offset`.
    func read(_ offset: Int, _ length: Int) throws -> Data {
        guard offset >= 0, length >= 0, offset <= size - length else { throw NoteFileError.io("壊れたzipです") }
        if length == 0 { return Data() }
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: length) ?? Data()
        guard data.count == length else { throw NoteFileError.io("zipを読み切れませんでした") }
        return data
    }
}

/// A zip in memory (or mapped), or a file read a piece at a time.
enum ZipSource {
    case data(Data)
    case file(ZipFile)

    func index() throws -> [Zip.Item] {
        switch self {
        case .data(let data): return try Zip.index(data)
        case .file(let file): return try Zip.index(file)
        }
    }

    func content(_ item: Zip.Item) throws -> Data {
        switch self {
        case .data(let data): return try Zip.content(item, in: data)
        case .file(let file): return try Zip.content(item, in: file)
        }
    }
}
