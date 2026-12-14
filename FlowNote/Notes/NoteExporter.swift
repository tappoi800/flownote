import UIKit

/// What the export screen asks for: the format, the file name, the pages and the options.
struct ExportRequest: Equatable {
    enum Format: Int, CaseIterable {
        case pdf, image, flownote
    }

    var format: Format = .pdf
    /// The exported file's name (the note keeps its own).
    var name: String
    /// The pages (indices, in the note's order); nil: all of them.
    var pages: [Int]?
    /// PDF: each page at its own size (off: every page as wide as in FlowNote).
    var originalSize = false
    /// PDF: the handwriting and the pictures pasted over the pages (off: the paper only).
    var includeInk = true
    /// Images: all of them in one zip file.
    var zip = false
    /// Images: about 3000 pixels wide (off: about 1500).
    var highQuality = false
}

/// Makes the files the export screen shares: a PDF, JPEG images (or a zip of them), or a
/// `.flownotez` note (only the chosen pages, as a note of their own).
enum NoteExporter {
    static let standardWidth: CGFloat = 1500
    static let highWidth: CGFloat = 3000

    /// The name as typed, without what a file name cannot have.
    static func fileName(_ typed: String) -> String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }

    /// Makes the files in a new temporary folder; `done` gets them on the main thread. The note's
    /// editors have handed over their changes before this (main thread).
    static func make(_ request: ExportRequest, note: NoteDocument, done: @escaping (Result<[URL], Error>) -> Void) {
        let name = fileName(request.name)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        let pages = request.pages.map { Array(Set($0)).sorted() }
        let whole = pages == nil || pages?.count == note.pageCount
        switch request.format {
        case .pdf:
            let source = note.exportSource(pages: pages)
            NoteDocument.saveQueue.async(qos: .userInitiated) {
                let result = Result { () throws -> [URL] in
                    let data = NoteExport.pdf(source, width: request.originalSize ? .original : .widest, ink: request.includeInk)
                    return [try write(data, to: folder, name: "\(name).pdf")]
                }
                DispatchQueue.main.async { done(result) }
            }
        case .image:
            let source = note.exportSource(pages: pages)
            let width = request.highQuality ? highWidth : standardWidth
            NoteDocument.saveQueue.async(qos: .userInitiated) {
                let result = Result { () throws -> [URL] in
                    var files: [(String, Data)] = []
                    for (i, page) in source.pages.enumerated() {
                        let data = try autoreleasepool { () throws -> Data in
                            guard let data = NoteExport.jpeg(page, source: source, width: width) else {
                                throw NoteFileError.io("イメージを作れません")
                            }
                            return data
                        }
                        files.append(("\(name) \(i + 1).jpg", data))
                    }
                    if request.zip {
                        return [try write(Zip.write(files.map { (path: $0.0, data: $0.1) }), to: folder, name: "\(name).zip")]
                    }
                    return try files.map { try write($0.1, to: folder, name: $0.0) }
                }
                DispatchQueue.main.async { done(result) }
            }
        case .flownote:
            let file = "\(name).\(NoteFormat.archiveExtension)"
            if whole {
                NoteLibrary.shared.exportArchive(note.url) { result in
                    done(result.flatMap { made in
                        Result { () throws -> [URL] in
                            let target = folder.appendingPathComponent(file)
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            try FileManager.default.moveItem(at: made, to: target)
                            return [target]
                        }
                    })
                }
            } else {
                partialArchive(note, pages: pages ?? [], folder: folder, file: file, done: done)
            }
        }
    }

    private static func write(_ data: Data, to folder: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    /// Only some pages as a note of their own: the note (saved) is copied, the other pages are
    /// deleted from the copy, and the copy is packed. The note itself is not changed.
    private static func partialArchive(_ note: NoteDocument, pages: [Int], folder: URL, file: String,
                                       done: @escaping (Result<[URL], Error>) -> Void) {
        let keep = Set(pages.compactMap { note.toc.pages.indices.contains($0) ? note.toc.pages[$0].id : nil })
        let work = folder.appendingPathComponent("work")
        let copy = work.appendingPathComponent(note.url.lastPathComponent)
        let package = note.url
        note.save {
            DispatchQueue.global(qos: .userInitiated).async {
                let copied = Result {
                    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: package, to: copy)
                }
                DispatchQueue.main.async {
                    let trimmed = copied.flatMap { _ in
                        Result { () throws -> Void in
                            let part = try NoteDocument(url: copy)
                            let others = part.toc.pages.enumerated().filter { !keep.contains($0.element.id) }.map(\.offset)
                            if !others.isEmpty, part.trashPages(others) { part.emptyTrash() }
                            part.closeHistory()
                            defer { part.stopPresenting() }
                            try part.saveNow()
                        }
                    }
                    // After everything the copy still had to write.
                    NoteDocument.saveQueue.async(qos: .userInitiated) {
                        let result = trimmed.flatMap { _ in
                            Result { () throws -> [URL] in
                                let target = try write(NoteExport.archive(copy), to: folder, name: file)
                                try? FileManager.default.removeItem(at: work)
                                return [target]
                            }
                        }
                        DispatchQueue.main.async { done(result) }
                    }
                }
            }
        }
    }
}

extension NoteExport {
    /// One page as a JPEG `width` pixels wide: the paper, the PDF, the pasted pictures and the
    /// handwriting, on white.
    static func jpeg(_ page: Page, source: Source, width: CGFloat) -> Data? {
        let size = page.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = width / size.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let pixels = CGSize(width: width.rounded(), height: (size.height * scale).rounded())
        let renderer = UIGraphicsImageRenderer(size: pixels, format: format)
        let unit = CGFloat(source.unitWidth) / 1000
        let ink = page.ink ?? page.inkFile.flatMap { try? NoteFileStore.readInk(at: source.package, file: $0) } ?? []
        return renderer.jpegData(withCompressionQuality: 0.9) { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: pixels))
            cg.scaleBy(x: scale, y: scale)
            PageArt.draw(paper: page.paper, pdf: page.pdf, fitPDF: page.fitPDF, size: size, overlay: page.overlay, in: cg)
            InkDrawing.draw(ink, unit: unit, images: NoteImages(package: source.package), in: cg)
        }
    }
}
