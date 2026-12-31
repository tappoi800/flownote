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
    /// Images: all of them in one zip file. Several notes: one zip of them all.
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

    typealias Done = (Result<[URL], Error>) -> Void

    /// Makes the files in the job's folder; `done` gets them on the main thread. The note's
    /// editors have handed over their changes before this (main thread). Stopped or failed:
    /// `done` gets the error (`ExportJob.Cancelled` when stopped) once nothing of it is left.
    static func make(_ request: ExportRequest, note: NoteDocument, job: ExportJob = ExportJob(), done: @escaping Done) {
        job.begin(0, title: note.title)
        one(request, note: note, into: job.folder, job: job) { end($0, job, done) }
    }

    /// One note of the home screen: read in, made, then let go.
    static func make(_ request: ExportRequest, entry: NoteLibrary.Entry, library: NoteLibrary = .shared,
                     job: ExportJob = ExportJob(), done: @escaping Done) {
        job.begin(0, title: entry.title)
        one(request, entry: entry, library: library, into: job.folder, job: job) { end($0, job, done) }
    }

    /// The zip: each note made in turn (named after itself, in its folder of the zip), then the
    /// zip with the folders' list. A note that fails stops the export (its name in the message).
    static func makeZip(_ request: ExportRequest, layout: FolderArchive.Layout, library: NoteLibrary = .shared,
                        job: ExportJob = ExportJob(), done: @escaping Done) {
        // (A note's files are quick to pack beside drawing its pages.)
        job.plan(pages: layout.jobs.map(\.entry.pageCount), packing: request.format == .flownote ? 0.3 : 0.1)
        let notes = job.folder.appendingPathComponent("notes")
        var files: [(path: String, url: URL)] = []
        var used = Set<String>()
        makeNotes(request, layout: layout, library: library, job: job, done: done, place: { index, entry in
            (entry.title, notes.appendingPathComponent("\(index)"))
        }, made: { index, made in
            let item = layout.jobs[index]
            files += FolderArchive.paths(for: made, title: item.entry.title, directory: item.directory, used: &used)
        }, then: {
            job.beginPacking()
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { () throws -> [URL] in
                    try FileManager.default.createDirectory(at: job.folder, withIntermediateDirectories: true)
                    let target = job.folder.appendingPathComponent("\(fileName(request.name)).zip")
                    try FolderArchive.zip(files, folders: layout.folders, to: target, removing: true) { part in
                        try job.check()
                        job.advance(part)
                    }
                    try? FileManager.default.removeItem(at: notes)
                    return [target]
                }
                DispatchQueue.main.async { end(result, job, done) }
            }
        })
    }

    /// Several notes, each its own file (images: a file a page), side by side in the job's folder
    /// and named after the note: "名前", "名前 (2)" … A note that fails stops the export, as above.
    static func makeEach(_ request: ExportRequest, layout: FolderArchive.Layout, library: NoteLibrary = .shared,
                         job: ExportJob = ExportJob(), done: @escaping Done) {
        job.plan(pages: layout.jobs.map(\.entry.pageCount), packing: 0)
        var request = request
        request.zip = false
        var files: [URL] = []
        var used = Set<String>()
        makeNotes(request, layout: layout, library: library, job: job, done: done, place: { _, entry in
            let name = fileName(entry.title).precomposedStringWithCanonicalMapping, stem = name.isEmpty ? "ノート" : name
            var free = stem, n = 2
            while !used.insert(free.lowercased()).inserted {
                free = "\(stem) (\(n))"
                n += 1
            }
            return (free, job.folder)
        }, made: { _, made in files += made }, then: { end(.success(files), job, done) })
    }

    /// The notes one after another: `place` says each one's file name and folder, `made` gets its
    /// files, `then` comes after the last. All on the main thread.
    private static func makeNotes(_ request: ExportRequest, layout: FolderArchive.Layout, library: NoteLibrary, job: ExportJob,
                                  done: @escaping Done, place: @escaping (Int, NoteLibrary.Entry) -> (name: String, folder: URL),
                                  made: @escaping (Int, [URL]) -> Void, then: @escaping () -> Void) {
        func next(_ index: Int) {
            guard index < layout.jobs.count else { return then() }
            let entry = layout.jobs[index].entry
            job.begin(index, title: entry.title)
            let (name, folder) = place(index, entry)
            var named = request
            named.name = name
            one(named, entry: entry, library: library, into: folder, job: job) { result in
                switch result {
                case .failure(let error):
                    end(.failure(job.isCancelled ? error : NoteFileError.io("\(entry.title): \(ExportJob.plain(error).localizedDescription)")), job, done)
                case .success(let files):
                    made(index, files)
                    next(index + 1)
                }
            }
        }
        next(0)
    }

    /// The end of an export (main thread): whole, or nothing of it left.
    private static func end(_ result: Result<[URL], Error>, _ job: ExportJob, _ done: @escaping Done) {
        if case .success = result, !job.isCancelled {
            job.finish()
            return done(result)
        }
        var error: Error = ExportJob.Cancelled()
        if case .failure(let failure) = result, !job.isCancelled { error = ExportJob.plain(failure) }
        DispatchQueue.global(qos: .userInitiated).async {
            job.cleanUp()
            DispatchQueue.main.async { done(.failure(error)) }
        }
    }

    private static func one(_ request: ExportRequest, entry: NoteLibrary.Entry, library: NoteLibrary, into folder: URL,
                            job: ExportJob, done: @escaping Done) {
        if job.isCancelled { return done(.failure(ExportJob.Cancelled())) }
        library.open(entry.url) { opened in
            switch opened {
            case .failure(let error): done(.failure(error))
            case .success(let note):
                one(request, note: note, into: folder, job: job) { result in
                    library.close(note)
                    done(result)
                }
            }
        }
    }

    /// After the saves asked for so far; `done` on the main thread.
    private static func background(_ done: @escaping Done, _ work: @escaping () throws -> [URL]) {
        NoteDocument.saveQueue.async(qos: .userInitiated) {
            let result = Result { try work() }
            DispatchQueue.main.async { done(result) }
        }
    }

    private static func one(_ request: ExportRequest, note: NoteDocument, into folder: URL, job: ExportJob, done: @escaping Done) {
        if job.isCancelled { return done(.failure(ExportJob.Cancelled())) }
        let name = fileName(request.name)
        let pages = request.pages.map { Array(Set($0)).sorted() }
        let whole = pages == nil || pages?.count == note.pageCount
        switch request.format {
        case .pdf:
            let source = note.exportSource(pages: pages)
            background(done) {
                let count = Double(max(source.pages.count, 1))
                let data = try NoteExport.makePDF(source, width: request.originalSize ? .original : .widest, ink: request.includeInk) { page in
                    try job.check()
                    job.advance(Double(page) / count * 0.95)
                }
                try job.check()
                return [try write(data, to: folder, name: "\(name).pdf")]
            }
        case .image:
            let source = note.exportSource(pages: pages)
            let width = request.highQuality ? highWidth : standardWidth
            background(done) {
                let loose = request.zip ? folder.appendingPathComponent("images") : folder
                let count = Double(max(source.pages.count, 1)), drawing = request.zip ? 0.9 : 1
                var files: [URL] = []
                for (i, page) in source.pages.enumerated() {
                    try job.check()
                    try autoreleasepool {
                        guard let data = NoteExport.jpeg(page, source: source, width: width) else {
                            throw NoteFileError.io("イメージを作れません")
                        }
                        files.append(try write(data, to: loose, name: "\(name) \(i + 1).jpg"))
                    }
                    job.advance(Double(i + 1) / count * drawing)
                }
                guard request.zip else { return files }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = folder.appendingPathComponent("\(name).zip")
                let zip = try ZipWriter(target) { _ in try job.check() }
                for (i, file) in files.enumerated() {
                    try zip.add(contentsOf: file, path: file.lastPathComponent, compress: false)
                    try? FileManager.default.removeItem(at: file)
                    job.advance(drawing + Double(i + 1) / count * (1 - drawing))
                }
                try zip.finish()
                try? FileManager.default.removeItem(at: loose)
                return [target]
            }
        case .flownote:
            let target = folder.appendingPathComponent("\(name).\(NoteFormat.archiveExtension)")
            guard whole else { return partialArchive(note, pages: pages ?? [], folder: folder, target: target, job: job, done: done) }
            // Its editors hand over their changes, and it is saved first.
            NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
            note.save {
                let package = note.url
                background(done) {
                    try job.check()
                    try NoteExport.archive(package, to: target) { part in
                        try job.check()
                        job.advance(part)
                    }
                    return [target]
                }
            }
        }
    }

    private static func write(_ data: Data, to folder: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    /// A folder copied a file at a time (`step` before each, with how many of all are done).
    private static func copy(_ source: URL, to target: URL, step: (Double) throws -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let paths = try fm.subpathsOfDirectory(atPath: source.path)
        for (i, path) in paths.enumerated() {
            try step(Double(i) / Double(paths.count))
            let from = source.appendingPathComponent(path), to = target.appendingPathComponent(path)
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: from.path, isDirectory: &isDirectory), isDirectory.boolValue {
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
            } else {
                try fm.copyItem(at: from, to: to)
            }
        }
    }

    /// Only some pages as a note of their own: the note (saved) is copied, the other pages are
    /// deleted from the copy, and the copy is packed. The note itself is not changed.
    private static func partialArchive(_ note: NoteDocument, pages: [Int], folder: URL, target: URL,
                                       job: ExportJob, done: @escaping Done) {
        let keep = Set(pages.compactMap { note.toc.pages.indices.contains($0) ? note.toc.pages[$0].id : nil })
        let work = folder.appendingPathComponent("work")
        let copy = work.appendingPathComponent(note.url.lastPathComponent)
        let package = note.url
        note.save {
            DispatchQueue.global(qos: .userInitiated).async {
                let copied = Result {
                    try Self.copy(package, to: copy) { part in
                        try job.check()
                        job.advance(part * 0.4)
                    }
                }
                DispatchQueue.main.async {
                    let trimmed = copied.flatMap { _ in
                        Result { () throws -> Void in
                            try job.check()
                            let part = try NoteDocument(url: copy)
                            let others = part.toc.pages.enumerated().filter { !keep.contains($0.element.id) }.map(\.offset)
                            if !others.isEmpty, part.trashPages(others) { part.emptyTrash() }
                            part.closeHistory()
                            defer { part.stopPresenting() }
                            try part.saveNow()
                        }
                    }
                    // After everything the copy still had to write.
                    background(done) {
                        try trimmed.get()
                        try NoteExport.archive(copy, to: target) { part in
                            try job.check()
                            job.advance(0.4 + part * 0.6)
                        }
                        try? FileManager.default.removeItem(at: work)
                        return [target]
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
