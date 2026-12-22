import Foundation

/// Moving or copying pages of an open note to another note or into a folder (the move screen).
/// The pages (ink, PDFs and templates) are read in the background, then pasted:
///
/// - Into a note: after its last page.
/// - Into a folder: as a new note there with the source note's name (a number after it when
///   that name is taken there).
///
/// Moving takes them out of the source note afterwards (into its page trash, as one undo step);
/// copying leaves it as it is.
enum PageTransfer {
    enum Target: Equatable {
        case note(URL)
        case folder(String)
    }

    /// Pastes the pages of `source` (`indices`) into `target`; `done` on the main thread with the
    /// note they went into. `placed`: just before, where the first of them is in that note.
    static func send(_ indices: [Int], of source: NoteDocument, to target: Target, copy: Bool, library: NoteLibrary = .shared,
                     placed: ((Int) -> Void)? = nil, done: @escaping (Result<URL, Error>) -> Void) {
        let indices = indices.filter { source.toc.pages.indices.contains($0) }.sorted()
        guard !indices.isEmpty else { return done(.failure(NoteFileError.io("ページがありません"))) }
        guard copy || indices.count < source.pageCount else {
            return done(.failure(NoteFileError.io("ノートには1ページ以上が必要です。すべてのページは移動できません")))
        }
        let ids = indices.map { source.toc.pages[$0].id }
        let group = DispatchGroup()
        for index in indices {
            group.enter()
            source.loadInk(index) { group.leave() }
        }
        group.notify(queue: .main) {
            let sourceInfo = source.clipSource(indices)
            let title = source.url.deletingPathExtension().lastPathComponent
            DispatchQueue.global(qos: .userInitiated).async {
                let made = Result { try PageClipboard.make(sourceInfo, now: Date()) }
                DispatchQueue.main.async {
                    switch made {
                    case .failure(let error): done(.failure(error))
                    case .success(let (clip, pdfs)):
                        place(clip, pdfs: pdfs, to: target, title: title, library: library, placed: placed) { result in
                            if case .success = result, !copy {
                                let left = source.toc.pages.indices.filter { ids.contains(source.toc.pages[$0].id) }
                                source.trashPages(left)
                            }
                            done(result)
                        }
                    }
                }
            }
        }
    }

    /// Pastes the pages into the target note (opened for this), or a new note in the folder.
    private static func place(_ clip: PageClip, pdfs: [String: Data], to target: Target, title: String, library: NoteLibrary,
                              placed: ((Int) -> Void)?, done: @escaping (Result<URL, Error>) -> Void) {
        func paste(into url: URL, replacingBlank: Bool) {
            library.open(url) { result in
                switch result {
                case .failure(let error): done(.failure(error))
                case .success(let document):
                    let blank = document.pageCount
                    let first = replacingBlank ? 0 : document.pageCount
                    let count = document.paste(clip, pdfs: pdfs, at: first)
                    if replacingBlank, count > 0 {
                        // The new note's one blank page (it was made with one) goes.
                        for index in stride(from: document.pageCount - 1, through: count, by: -1) where blank > 0 {
                            document.deletePage(index)
                        }
                    }
                    document.save {
                        library.close(document)
                        library.notesChanged([url])
                        if count > 0 { placed?(first) }
                        done(count > 0 ? .success(url) : .failure(NoteFileError.io("ページを入れられませんでした")))
                    }
                }
            }
        }
        switch target {
        case .note(let url):
            paste(into: url, replacingBlank: false)
        case .folder(let folder):
            library.createBlank(title: title, pages: 1, in: folder) { result in
                switch result {
                case .failure(let error): done(.failure(error))
                case .success(let url): paste(into: url, replacingBlank: true)
                }
            }
        }
    }
}
