import CoreGraphics
import Foundation
import PDFKit
import UIKit
import Vision

/// Builds the search index in the background, a page at a time, at low priority.
///
/// - Never on the main thread; one page per step on a `.utility` queue.
/// - Waits while the person is writing, scrolling or zooming (`interaction`), and until 0.5 s
///   after they stop: the editor reports what it is doing, the indexer only works in the gaps.
/// - Pages with text: the PDF's own text (by line, with positions). Pages without text
///   (scans, photos): Vision text recognition, Japanese and English.
/// - Work is saved after every few pages, so stopping (the app closing) loses little.
final class SearchIndexer {
    static let shared = SearchIndexer()

    /// Seconds to wait after the last interaction before indexing again.
    static let quietTime: TimeInterval = 0.5

    private let queue = DispatchQueue(label: "flownote.search-index", qos: .utility)
    private let lock = NSLock()
    private var waiting: [(sha256: String, data: () -> Data?)] = []
    private var queued = Set<String>()
    private var running = false
    private var interacting = false
    private var lastInteraction: TimeInterval = 0
    /// Called on the main queue whenever a PDF's index grew (results can be refreshed).
    var onProgress: ((String) -> Void)?
    /// Seconds spent indexing each PDF so far (CI measurement).
    private(set) var timings: [String: Double] = [:]

    // MARK: - Interaction (called by the editor on the main thread, cheap)

    func setInteracting(_ busy: Bool) {
        lock.lock()
        if busy || interacting { lastInteraction = CACurrentMediaTime() }
        interacting = busy
        lock.unlock()
    }

    private var mayWork: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !interacting && CACurrentMediaTime() - lastInteraction >= Self.quietTime
    }

    // MARK: - Queueing

    /// Indexes a PDF (if its index is missing, out of date or incomplete).
    func enqueue(sha256: String, data: @escaping () -> Data?) {
        if let file = SearchIndex.load(sha256), file.isComplete { return }
        lock.lock()
        guard queued.insert(sha256).inserted else {
            lock.unlock()
            return
        }
        waiting.append((sha256, data))
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { self.runLoop() } }
    }

    /// Every PDF a note uses.
    func enqueue(note url: URL, toc: NoteTOC) {
        for attachment in toc.attachments {
            let file = url.appendingPathComponent(attachment.file)
            if let sha = attachment.sha256 {
                enqueue(sha256: sha) { try? Data(contentsOf: file) }
            }
        }
    }

    /// Every note in the library (lowest priority; used for searching all notes).
    func enqueueLibrary(_ library: NoteLibrary) {
        for entry in library.list() {
            if let toc = try? NoteFileStore.readTOC(at: entry.url) { enqueue(note: entry.url, toc: toc) }
        }
    }

    var isIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !running
    }

    private func runLoop() {
        while true {
            lock.lock()
            guard !waiting.isEmpty else {
                running = false
                lock.unlock()
                return
            }
            let job = waiting.removeFirst()
            lock.unlock()
            autoreleasepool { index(job.sha256, data: job.data) }
            lock.lock()
            queued.remove(job.sha256)
            lock.unlock()
        }
    }

    // MARK: - Indexing one PDF

    private func index(_ sha256: String, data load: () -> Data?) {
        guard let data = load(), let document = PDFDocument(data: data) else { return }
        var file = SearchIndex.load(sha256) ?? SearchIndex.File(version: SearchIndex.version, sha256: sha256,
                                                               pageCount: document.pageCount, pages: [])
        file.pageCount = document.pageCount
        var sinceSave = 0
        while file.pages.count < document.pageCount {
            // Only in the gaps: never while the person writes, scrolls or zooms.
            while !mayWork { Thread.sleep(forTimeInterval: 0.05) }
            let start = CACurrentMediaTime()
            let number = file.pages.count
            let page = autoreleasepool { Self.indexPage(document, number) }
            file.pages.append(page)
            timings[sha256, default: 0] += CACurrentMediaTime() - start
            sinceSave += 1
            if sinceSave >= 10 || file.pages.count == document.pageCount {
                sinceSave = 0
                SearchIndex.store(file)
                DispatchQueue.main.async { self.onProgress?(sha256) }
            }
        }
    }

    /// Tests: indexes a PDF right now on the calling thread (no waiting for quiet).
    static func indexNow(_ data: Data) -> SearchIndex.File? {
        guard let document = PDFDocument(data: data) else { return nil }
        let sha = NoteDocument.sha256(data)
        let file = SearchIndex.File(version: SearchIndex.version, sha256: sha, pageCount: document.pageCount,
                                    pages: (0..<document.pageCount).map { indexPage(document, $0) })
        SearchIndex.store(file)
        return file
    }

    static func indexPage(_ document: PDFDocument, _ number: Int) -> SearchIndex.Page {
        guard let page = document.page(at: number) else { return SearchIndex.Page(page: number, lines: []) }
        let lines = textLines(page)
        if lines.contains(where: { !$0.key.isEmpty }) { return SearchIndex.Page(page: number, lines: lines) }
        return SearchIndex.Page(page: number, lines: recognizedLines(page))
    }

    /// The PDF's own text, line by line, with each line's place on the displayed page.
    private static func textLines(_ page: PDFPage) -> [SearchIndex.Line] {
        let box = page.bounds(for: .cropBox)
        guard let all = page.selection(for: box) else { return [] }
        let toDisplay = page.transform(for: .cropBox)
        let displayed = box.applying(toDisplay)
        return all.selectionsByLine().compactMap { line -> SearchIndex.Line? in
            guard let text = line.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let r = line.bounds(for: page).applying(toDisplay)
            // Display space has its origin at the bottom left; ours at the top left.
            let rect = CGRect(x: r.minX - displayed.minX, y: displayed.maxY - r.maxY, width: r.width, height: r.height)
            return SearchIndex.Line(text: text, key: SearchIndex.normalize(text), x: Double(rect.minX), y: Double(rect.minY),
                                    w: Double(rect.width), h: Double(rect.height), source: "pdf")
        }
    }

    /// Vision text recognition for pages without text (Japanese and English).
    private static func recognizedLines(_ page: PDFPage) -> [SearchIndex.Line] {
        let size = page.bounds(for: .cropBox).applying(page.transform(for: .cropBox)).size
        guard size.width > 0, size.height > 0 else { return [] }
        let scale = min(2000 / max(size.width, size.height), 4)
        let pixels = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: pixels, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: pixels))
            let cg = context.cgContext
            cg.translateBy(x: 0, y: pixels.height)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: .cropBox, to: cg)
        }
        guard let cgImage = image.cgImage else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        } catch {
            NSLog("FlowNote: text recognition failed: %@", String(describing: error))
            return []
        }
        return (request.results ?? []).compactMap { observation -> SearchIndex.Line? in
            guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            let b = observation.boundingBox  // normalised, origin bottom left
            return SearchIndex.Line(text: text, key: SearchIndex.normalize(text),
                                    x: Double(b.minX * size.width), y: Double((1 - b.maxY) * size.height),
                                    w: Double(b.width * size.width), h: Double(b.height * size.height), source: "ocr")
        }
    }
}
