import Foundation

/// Reading a `.flownotez` (a note package in one zip) back in: unpacked, checked and tidied so
/// that it opens like any other note. Used by the library (a new note) and by "add pages".
///
/// What is checked: the zip can be read; it holds a note (`document.json` at the top or one
/// folder down); the note's form is not newer than this app reads. Earlier page versions
/// (`history`) are names only (the files are usually long gone): they are never read here, so
/// names of files that are not in the zip do not matter. A page whose latest ink file is missing
/// or unreadable takes its newest earlier version that is there (else it is empty). A PDF the
/// note needs that is missing makes it unreadable.
enum NoteArchiveImport {
    struct Unpacked {
        /// The note package (inside the folder it was unpacked into).
        let package: URL
        let toc: NoteTOC
    }

    /// Unpacks `data` into `folder` (made if needed) and checks and tidies the note there (its
    /// `document.json` is written back when tidied). Throws a message saying why it cannot be
    /// read. Off the main thread.
    static func unpack(_ data: Data, into folder: URL) throws -> Unpacked {
        let files: [String]
        do {
            files = try Zip.extract(data, to: folder)
        } catch {
            throw NoteFileError.io("ファイルが壊れているか、FlowNoteのノート（.flownotez）ではありません")
        }
        let tocFile = NoteFormat.tocFile
        let manifests = files.filter { name in
            let parts = name.split(separator: "/")
            return parts.last.map(String.init) == tocFile && parts.count <= 2
        }
        guard let manifest = manifests.min(by: { $0.count < $1.count }) else {
            throw NoteFileError.io("ノートが入っていません（document.json がありません）")
        }
        let parts = manifest.split(separator: "/")
        let package = parts.count == 2 ? folder.appendingPathComponent(String(parts[0]), isDirectory: true) : folder
        var toc: NoteTOC
        do {
            toc = try NoteFileStore.readTOC(at: package)
        } catch let error as NoteFileError {
            throw error
        } catch {
            throw NoteFileError.io("ノートの目次（document.json）が壊れていて読めません")
        }
        if try tidy(&toc, package: package) {
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: package.appendingPathComponent(tocFile))
        }
        return Unpacked(package: package, toc: toc)
    }

    /// Makes the note's references match the files that are there. Returns whether it changed.
    @discardableResult
    static func tidy(_ toc: inout NoteTOC, package: URL) throws -> Bool {
        let before = toc
        let fm = FileManager.default
        func has(_ file: String) -> Bool {
            !file.isEmpty && !file.hasPrefix("/") && !file.contains("..")
                && fm.fileExists(atPath: package.appendingPathComponent(file).path)
        }
        /// The ink file can be read; a newer form than this app reads is an error (not tidied away).
        func readable(_ file: String) throws -> Bool {
            guard has(file) else { return false }
            do {
                _ = try NoteFileStore.readInk(at: package, file: file)
                return true
            } catch NoteFileError.unsupportedVersion(let version) {
                throw NoteFileError.unsupportedVersion(version)
            } catch {
                return false
            }
        }
        func fix(_ page: inout NotePage) throws {
            if let ink = page.ink, try !readable(ink) {
                var replacement: String?
                for earlier in page.history ?? [] where !earlier.isEmpty && earlier != ink {
                    if try readable(earlier) { replacement = earlier; break }
                }
                page.ink = replacement
            }
        }
        for index in toc.pages.indices { try fix(&toc.pages[index]) }
        for index in toc.trash.indices { try fix(&toc.trash[index].page) }

        // PDFs: one the pages or templates use must be there; an unused entry without its file goes.
        let used = usedAttachments(toc)
        var kept: [NoteAttachment] = []
        for attachment in toc.attachments {
            if has(attachment.file) {
                kept.append(attachment)
            } else if used.contains(attachment.id) {
                throw NoteFileError.io("ノートの中のPDFが入っていません（\(attachment.file)）")
            }
        }
        toc.attachments = kept
        let listed = Set(toc.attachments.map(\.id))
        if let missing = used.first(where: { !listed.contains($0) }) {
            throw NoteFileError.io("ノートの中のPDFが入っていません（\(missing.uuidString)）")
        }
        return toc != before
    }

    /// The PDF attachments the note's pages (also those in the trash), overlays and templates use.
    static func usedAttachments(_ toc: NoteTOC) -> Set<UUID> {
        var used = Set<UUID>()
        for template in toc.templates { if let id = template.attachment { used.insert(id) } }
        for page in toc.allPages {
            if let overlay = page.overlay { used.insert(overlay.attachment) }
            if let id = page.background.attachment { used.insert(id) }
        }
        return used
    }
}
