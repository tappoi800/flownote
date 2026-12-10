import UIKit
import UniformTypeIdentifiers

/// Files' pages put into a note, one file after another, each one's pages after the previous
/// one's: a PDF's pages, the pictures (all of them together, in their order, one page each), a
/// `.goodnotes` (built into a note first), a `.flownotez` or a `.flownote`. Used by the add-page
/// panel's 読み込む (into the open note) and by files shared to FlowNote (into the open note, or
/// at the end of another one). One file that cannot be read does not stop the others.
enum PageImport {
    /// The kinds that can go into a note (a zip cannot: it holds notes and folders).
    static func canAdd(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "pdf" || ext == "goodnotes" || ext == NoteFormat.archiveExtension || ext == NoteFormat.fileExtension || isImage(url)
    }

    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    /// Reads `urls` into `note` from page `index` on. `done` (main thread) gets the lines for
    /// what could not be read ("name: why") and how many pages came in.
    static func add(_ urls: [URL], to note: NoteDocument, at index: Int, done: @escaping (_ failures: [String], _ added: Int) -> Void) {
        let start = note.pageCount
        step(groups(urls), note: note, at: index, failures: []) { [weak note] failures in
            done(failures, max(0, (note?.pageCount ?? start) - start))
        }
    }

    /// The files in order, the pictures gathered into one group where the first of them was.
    static func groups(_ urls: [URL]) -> [[URL]] {
        var groups: [[URL]] = []
        var pictures: Int?
        for url in urls {
            if isImage(url) {
                if let pictures {
                    groups[pictures].append(url)
                } else {
                    pictures = groups.count
                    groups.append([url])
                }
            } else {
                groups.append([url])
            }
        }
        return groups
    }

    private static func step(_ groups: [[URL]], note: NoteDocument, at index: Int, failures: [String],
                             done: @escaping ([String]) -> Void) {
        guard let group = groups.first else { return done(failures) }
        let rest = Array(groups.dropFirst())
        let before = note.pageCount
        let name = group.count == 1 ? group[0].lastPathComponent : "イメージ（\(group.count)枚）"
        let next: (String?) -> Void = { [weak note] failure in
            guard let note else { return done(failures) }
            let added = note.pageCount - before
            step(rest, note: note, at: index + max(added, 0), failures: failures + (failure.map { ["\(name): \($0)"] } ?? []), done: done)
        }
        let first = group[0]
        let ext = first.pathExtension.lowercased()
        if isImage(first) {
            let width = note.pageCount > 0 ? note.pageSize(min(index, note.pageCount - 1)).width : ImagePages.defaultWidth
            DispatchQueue.global(qos: .userInitiated).async {
                let pictures = group.compactMap(readImage)
                let data = pictures.isEmpty ? nil : ImagePages.pdf(pictures, width: width)
                DispatchQueue.main.async {
                    guard let data else { return next("写真を読めませんでした") }
                    note.insertPDF(data, at: min(index, note.pageCount)) { error in next(error?.localizedDescription) }
                }
            }
            return
        }
        if ext == "pdf" {
            DispatchQueue.global(qos: .userInitiated).async {
                let data = try? FileImportBatch.coordinatedRead(first)
                DispatchQueue.main.async {
                    guard let data else { return next("読めません") }
                    note.insertPDF(data, at: min(index, note.pageCount)) { error in next(error?.localizedDescription) }
                }
            }
            return
        }
        guard canAdd(first) else { return next("ノートに入れられない形式です") }
        let device = note.policy.device
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try AddPageFlow.readPages(first, extension: ext, device: device) }
            DispatchQueue.main.async { [weak note] in
                guard let note else { return done(failures) }
                switch result {
                case .success(let (clip, pdfs)):
                    let count = note.paste(clip, pdfs: pdfs, at: min(index, note.pageCount))
                    next(count > 0 ? nil : "ページがありません")
                case .failure(let error):
                    next(error.localizedDescription)
                }
            }
        }
    }

    /// A picture file (drawn as it is when it cannot be prepared for display). Off the main thread.
    static func readImage(_ url: URL) -> UIImage? {
        let image = UIImage(contentsOfFile: url.path) ?? (try? FileImportBatch.coordinatedRead(url)).flatMap(UIImage.init(data:))
        return image.map { $0.preparingForDisplay() ?? $0 }
    }
}
