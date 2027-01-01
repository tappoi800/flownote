import UIKit

/// クイックメモ: a memo to write in at once, on a screen of its own (`QuickMemoViewController`),
/// apart from the tabs. A memo is an ordinary note. What is remembered here (on this device, in
/// `UserDefaults`, never in a note): the settings, the memo written last, the one note of
/// 「いつもの1冊」, the memos made here that nothing was written in yet, and the windows whose
/// quick memo was open.
enum QuickMemo {
    static let name = "クイックメモ"

    // MARK: Settings

    enum Mode: String, CaseIterable {
        case new, usual
        var title: String { self == .new ? "新しいメモを作る" : "いつもの1冊を開く" }
    }

    /// How long after the last writing the same memo goes on.
    enum Span: String, CaseIterable {
        case quarter, hour, threeHours, day
        var title: String {
            switch self {
            case .quarter: return "15分"
            case .hour: return "1時間"
            case .threeHours: return "3時間"
            case .day: return "その日のうち"
            }
        }

        func goesOn(from written: Date, now: Date = Date()) -> Bool {
            switch self {
            case .quarter: return now.timeIntervalSince(written) <= 15 * 60
            case .hour: return now.timeIntervalSince(written) <= 60 * 60
            case .threeHours: return now.timeIntervalSince(written) <= 3 * 60 * 60
            case .day: return Calendar.current.isDate(written, inSameDayAs: now)
            }
        }
    }

    private static let defaults = UserDefaults.standard
    private static let modeKey = "FlowNote.quickMemo.mode"
    private static let spanKey = "FlowNote.quickMemo.span"
    private static let lastKey = "FlowNote.quickMemo.last"
    private static let usualKey = "FlowNote.quickMemo.usual"
    private static let madeKey = "FlowNote.quickMemo.made"
    private static let openLastKey = "FlowNote.quickMemo.open.last"
    private static func openKey(_ window: String) -> String { "FlowNote.quickMemo.open.\(window)" }

    static var mode: Mode {
        get { defaults.string(forKey: modeKey).flatMap(Mode.init) ?? .new }
        set { defaults.set(newValue.rawValue, forKey: modeKey) }
    }
    static var span: Span {
        get { defaults.string(forKey: spanKey).flatMap(Span.init) ?? .hour }
        set { defaults.set(newValue.rawValue, forKey: spanKey) }
    }

    // MARK: Its paper

    private static let paperKey = "FlowNote.quickMemo.paper"

    /// The paper of the memos made from now on (plain when the one chosen is gone).
    static var paper: TemplateLibrary.Item {
        get { paperID.flatMap(TemplateLibrary.shared.item) ?? TemplateLibrary.builtIn[0] }
        set { defaults.set(newValue.id.uuidString, forKey: paperKey) }
    }
    private static var paperID: UUID? { defaults.string(forKey: paperKey).flatMap(UUID.init(uuidString:)) }

    /// The paper as a new note uses it (nil: plain), once the user's own templates were read in.
    private static func withPaper(_ body: @escaping (NoteTemplate?) -> Void) {
        let library = TemplateLibrary.shared
        func chosen() -> NoteTemplate? {
            let item = paper
            guard item.id != TemplateLibrary.builtIn[0].id, item.file == nil || library.pdfData(of: item) != nil else { return nil }
            return library.noteTemplate(item)
        }
        guard let id = paperID, library.item(id) == nil, !library.isLoaded else { return body(chosen()) }
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(forName: TemplateLibrary.changed, object: library, queue: .main) { _ in
            guard library.isLoaded, let token = observer else { return }
            observer = nil
            NotificationCenter.default.removeObserver(token)
            body(chosen())
        }
    }

    // MARK: What is remembered

    struct Memo: Codable, Equatable {
        var id: UUID
        /// Its place in the library when last looked at (found by its id when it is not there).
        var place: String?
        /// 「保存」 was used: it is not gone on with by itself.
        var saved = false
    }

    /// What was on the window when the quick memo was opened: where × goes back to, and
    /// 「現在の書類」.
    struct Origin: Codable, Equatable {
        /// A note, and its page on screen.
        var note: UUID?
        var page: UUID?
        /// Else the home screen: its page, the folder open, how far it was scrolled, the conversation.
        var home: String?
        var folder: String?
        var scroll: Double?
        var chat: UUID?
    }

    /// A window's quick memo, open now.
    struct Open: Codable, Equatable {
        var usual: Bool
        var origin: Origin
        var memo: Memo?
        /// When the memo had been written last as it was opened (later: written in since).
        var began: Date?
    }

    private struct LastOpen: Codable {
        var window: String
        var open: Open
    }

    private static func read<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func write<T: Encodable>(_ value: T?, _ key: String) {
        guard let value, let data = try? JSONEncoder().encode(value) else { return defaults.removeObject(forKey: key) }
        defaults.set(data, forKey: key)
    }

    static var last: Memo? {
        get { read(lastKey) }
        set { write(newValue, lastKey) }
    }
    static var usual: Memo? {
        get { read(usualKey) }
        set { write(newValue, usualKey) }
    }
    /// The memos made here with nothing written in them as far as known (and their places): only
    /// these are ever removed for being empty.
    private static var made: [String: String] {
        get { defaults.dictionary(forKey: madeKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: madeKey) }
    }

    /// The memo is one to keep, whatever is in it.
    static func keep(_ id: UUID) { made[id.uuidString] = nil }

    static func remember(_ open: Open, window: String) {
        write(open, openKey(window))
        write(LastOpen(window: window, open: open), openLastKey)
    }

    static func forget(window: String) {
        defaults.removeObject(forKey: openKey(window))
        let last: LastOpen? = read(openLastKey)
        if last?.window == window { defaults.removeObject(forKey: openLastKey) }
    }

    /// The window is gone for good: as its tabs, what the last one had stays for the next run's first.
    static func discard(window: String) { defaults.removeObject(forKey: openKey(window)) }

    /// The quick memo that was open in the window when the app ended.
    static func remembered(window: String, firstWindow: Bool) -> Open? {
        if let own: Open = read(openKey(window)) { return own }
        guard firstWindow, let last: LastOpen = read(openLastKey) else { return nil }
        defaults.removeObject(forKey: openLastKey)
        return last.open
    }

    // MARK: Opening

    private enum Found {
        case note(NoteDocument)
        case gone
        /// There, but it cannot be read now.
        case unreadable
    }

    /// The memo to write in (main thread; `close` or `letGo` it after). `again`: the one that was
    /// open when the app ended, however long ago.
    static func begin(usual isUsual: Bool, again: Memo?, done: @escaping (Result<NoteDocument, Error>) -> Void) {
        let library = NoteLibrary.shared
        if let again {
            return find(again) { found in
                if case .note(let note) = found { return done(.success(note)) }
                begin(usual: isUsual, again: nil, done: done)
            }
        }
        if isUsual {
            guard let kept = self.usual else { return create(usual: true, done: done) }
            return find(kept) { found in
                switch found {
                case .note(let note): done(.success(note))
                case .gone: create(usual: true, done: done)
                case .unreadable:
                    done(.failure(NoteFileError.io("いつものクイックメモを読めませんでした。iCloudから届いていないときは、つながってからもう一度開いてください。")))
                }
            }
        }
        guard let kept = last, !kept.saved else { return create(usual: false, done: done) }
        find(kept) { found in
            guard case .note(let note) = found else { return create(usual: false, done: done) }
            if span.goesOn(from: note.toc.modified) { return done(.success(note)) }
            library.close(note)
            create(usual: false, done: done)
        }
    }

    /// A memo closed a moment ago, for 「名前をつける」 (`close` it after).
    static func reopen(_ memo: Memo, done: @escaping (NoteDocument?) -> Void) {
        find(memo) { found in
            if case .note(let note) = found { done(note) } else { done(nil) }
        }
    }

    private static func find(_ memo: Memo, done: @escaping (Found) -> Void) {
        let library = NoteLibrary.shared
        func notListed() {
            // Something not read yet at its place may be it.
            if let place = memo.place {
                let url = library.url(at: place)
                if NoteFileStore.exists(url), library.entry(at: url)?.id == nil { return done(.unreadable) }
            }
            done(.gone)
        }
        func listed(_ looked: Bool) {
            guard let url = library.url(of: memo.id) else {
                if looked { return notListed() }
                return library.refreshList { _ in listed(true) }
            }
            library.open(url) { result in
                if case .success(let note) = result {
                    if note.id == memo.id, !note.isDeleted { return done(.note(note)) }
                    library.close(note)
                }
                if !looked { return library.refreshList { _ in listed(true) } }
                done(.unreadable)
            }
        }
        guard let url = library.openDocument(memo.id)?.url ?? memo.place.map(library.url(at:)) else { return listed(false) }
        library.open(url) { result in
            if case .success(let note) = result {
                if note.id == memo.id, !note.isDeleted { return done(.note(note)) }
                library.close(note)
            }
            listed(false)
        }
    }

    /// 「12月31日 18：05」 (a file name cannot have the narrow colon).
    static func title(at date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "ja_JP")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "M月d日 HH：mm"
        return format.string(from: date)
    }

    /// A new memo: one blank A4 page of the paper chosen in the settings.
    static func create(usual isUsual: Bool, done: @escaping (Result<NoteDocument, Error>) -> Void) {
        withPaper { make(usual: isUsual, $0, done: done) }
    }

    private static func make(usual isUsual: Bool, _ paper: NoteTemplate?, done: @escaping (Result<NoteDocument, Error>) -> Void) {
        let library = NoteLibrary.shared
        sweep()
        library.changing({ () throws -> (url: URL, id: UUID) in
            let url: URL
            if isUsual {
                url = try library.createBlank(title: name, template: paper, announces: false)
            } else {
                if (try? library.existingDirectory(name)) == nil { try library.createFolder(named: name) }
                url = try library.createBlank(title: title(at: Date()), template: paper, in: name, announces: false)
            }
            return (url, try NoteFileStore.readTOC(at: url).id)
        }, done: { result in
            switch result {
            case .failure(let error): done(.failure(error))
            case .success(let new):
                let memo = Memo(id: new.id, place: library.place(of: new.url))
                if isUsual {
                    usual = memo
                    library.changed(at: [new.url])
                } else {
                    made[new.id.uuidString] = memo.place ?? ""
                }
                library.open(new.url, done: done)
            }
        })
    }

    // MARK: Empty memos

    /// Nothing at all on the page but its paper (`strokes`: what is written on it; nil: not known).
    private static func isBlank(_ page: NotePage, _ strokes: [PageStroke]?, in toc: NoteTOC) -> Bool {
        guard let strokes, strokes.isEmpty, page.overlay == nil, page.background.kind == .template,
              let template = toc.template(page.background.template) else { return false }
        // (A PDF or a picture as the paper: one of the template collection.)
        return template.attachment == nil || template.source != nil
    }

    /// The note has no PDF or picture but those its papers are made of.
    private static func hasOnlyPapers(_ toc: NoteTOC) -> Bool {
        toc.attachments.allSatisfy { kept in toc.templates.contains { $0.attachment == kept.id && $0.source != nil } }
    }

    /// Nothing is in the open note. What is not known counts as something.
    static func isBlank(_ note: NoteDocument) -> Bool {
        let toc = note.toc
        return hasOnlyPapers(toc)
            && toc.pages.indices.allSatisfy { isBlank(toc.pages[$0], note.cachedInk($0), in: toc) }
            && toc.trash.allSatisfy { isBlank($0.page, $0.page.ink == nil ? [] : nil, in: toc) }
    }

    /// The same for a note on storage (in the background).
    private static func isBlank(at url: URL, _ toc: NoteTOC, policy: StoragePolicy) throws -> Bool {
        guard hasOnlyPapers(toc) else { return false }
        return try toc.allPages.allSatisfy { page in
            let strokes = try page.ink.map { try NoteFileStore.readInk(at: url, file: $0, policy: policy) } ?? []
            return isBlank(page, strokes, in: toc)
        }
    }

    /// The quick memo's screen is done with the note: saved and let go; a memo made here with
    /// nothing in it, that nothing else shows, goes (not to the trash).
    static func letGo(_ note: NoteDocument) {
        let library = NoteLibrary.shared, id = note.id
        func mayGo() -> Bool {
            made[id.uuidString] != nil && !note.isDeleted && library.openNotes[id]?.users == 1 && isBlank(note)
        }
        guard mayGo() else {
            let isNew = library.entry(id) == nil, url = note.url
            if !isBlank(note) { keep(id) }
            library.close(note)
            // (In the lists from now on.)
            if isNew, !note.isDeleted { library.changed(at: [url]) }
            return
        }
        if last?.id == id { last = nil }
        note.save {
            let goes = mayGo() && note.lastSaveError == nil
            let url = note.url
            library.close(note)
            if goes { remove(url, id) }
        }
    }

    /// Takes away the package at `url` if it is still this memo and nothing is in it on storage.
    private static func remove(_ url: URL, _ id: UUID) {
        let library = NoteLibrary.shared, policy = library.policy
        guard library.openDocument(id) == nil, !library.isOpening(url) else { return }
        library.changing({ () throws -> Bool in
            // Not sure of what is in it (not all here from iCloud, two versions, changes that did not
            // get through): it stays, and is looked at again later.
            let table = url.appendingPathComponent(NoteFormat.tocFile)
            let status = try? table.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
            guard status == nil || status == .current, (NSFileVersion.unresolvedConflictVersionsOfItem(at: table) ?? []).isEmpty,
                  UnsavedChanges.read(id, device: policy.device) == nil else { throw NoteFileError.changedOnStorage }
            let toc = try NoteFileStore.readTOC(at: url)
            guard toc.id == id, try isBlank(at: url, toc, policy: policy) else { return false }
            var coordination: NSError?
            var failure: Error?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordination) { place in
                do { try FileManager.default.removeItem(at: place) } catch { failure = error }
            }
            if let error = coordination ?? failure { throw error }
            return true
        }, done: { result in
            switch result {
            case .success(let gone):
                keep(id)  // (gone, or something is in it)
                if gone { library.changed(at: [url]) }
            case .failure:
                if !NoteFileStore.exists(url) { keep(id) }
            }
        })
    }

    /// Empty memos left over (the app ended while one was open): they go as a new one is made.
    private static func sweep() {
        let library = NoteLibrary.shared
        for (key, place) in made {
            guard let id = UUID(uuidString: key), library.openDocument(id) == nil else { continue }
            guard let url = library.url(of: id) ?? (place.isEmpty ? nil : library.url(at: place)) else { continue }
            remove(url, id)
        }
    }

    // MARK: 「保存」

    /// Its name in the lists (with its number, 「… 2」).
    static func listedName(of note: NoteDocument) -> String { note.url.deletingPathExtension().lastPathComponent }

    /// The memo named and put in a folder (moved, never copied); an empty name leaves it as it is.
    static func store(_ note: NoteDocument, in folder: String, name: String, done: @escaping (Result<Void, Error>) -> Void) {
        let library = NoteLibrary.shared
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let renames = !wanted.isEmpty && wanted != listedName(of: note)
        func rename() {
            guard renames else { return done(.success(())) }
            library.rename(note.url, to: wanted) { done($0.map { _ in () }) }
        }
        guard library.folderPath(of: note.url.deletingLastPathComponent()) != folder else { return rename() }
        library.move(note.url, into: folder) { result in
            switch result {
            case .failure(let error): done(.failure(error))
            case .success: rename()
            }
        }
    }

    typealias Place = ShareImportViewController.Place

    /// All the memo's pages put into the note at `url`, at the end or beside its page `page`.
    /// Succeeds only once that note is saved with every page in it; else what was put in is taken
    /// out again. The memo itself is not touched. (`page` of the result: the first one put in.)
    static func insert(_ note: NoteDocument, into url: URL, _ place: Place, of page: UUID?,
                       done: @escaping (Result<(url: URL, page: Int), Error>) -> Void) {
        let library = NoteLibrary.shared
        note.save {
            if let error = note.lastSaveError { return done(.failure(error)) }
            guard !note.isDeleted else { return done(.failure(NoteFileError.io("メモが見つかりません"))) }
            let written = note.toc.modified
            let pages = note.toc.pages
            let source = note.clipSource(Array(pages.indices))
            // Pages kept as empty though they have a file: read again (it may not have been readable).
            let doubtful = pages.indices.compactMap { note.cachedInk($0)?.isEmpty == true ? pages[$0].ink : nil }
            DispatchQueue.global(qos: .userInitiated).async {
                let made = Result { () throws -> (clip: PageClip, pdfs: [String: Data]) in
                    for file in doubtful {
                        let strokes = try NoteFileStore.readInk(at: source.package, file: file, policy: source.policy)
                        guard strokes.isEmpty else { throw NoteFileError.io("メモのページを読めませんでした") }
                    }
                    let made = try PageClipboard.make(source, now: Date())
                    let used = Set(made.clip.pages.flatMap { $0.strokes.compactMap(\.e?.image) })
                    guard used.isSubset(of: Set(made.clip.images ?? [])) else { throw NoteFileError.io("メモの画像を読めませんでした") }
                    return made
                }
                DispatchQueue.main.async {
                    switch made {
                    case .failure(let error): done(.failure(error))
                    case .success(let (clip, pdfs)):
                        library.open(url) { result in
                            switch result {
                            case .failure(let error): done(.failure(error))
                            case .success(let target):
                                put(clip, pdfs, into: target, place, of: page, unchanged: { !note.isDeleted && note.toc.modified == written }) { result in
                                    let now = target.url
                                    library.close(target)
                                    library.notesChanged([now])
                                    done(result.map { (url: now, page: $0) })
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func put(_ clip: PageClip, _ pdfs: [String: Data], into target: NoteDocument, _ place: Place, of page: UUID?,
                            unchanged: @escaping () -> Bool, done: @escaping (Result<Int, Error>) -> Void) {
        guard !target.isDeleted, !target.policy.readOnly else { return done(.failure(NoteFileError.io("入れ先のノートに書き込めません"))) }
        let index: Int
        if place == .end {
            index = target.pageCount
        } else {
            guard let seen = target.toc.pages.firstIndex(where: { $0.id == page }) else {
                return done(.failure(NoteFileError.io("クイックメモを開いたときのページが見つかりません")))
            }
            index = place == .after ? seen + 1 : seen
        }
        let before = Set(target.toc.pages.map(\.id))
        let count = target.paste(clip, pdfs: pdfs, at: index)
        let new = target.toc.pages.map(\.id).filter { !before.contains($0) }
        func takeOut(_ error: Error) {
            for id in new {
                if let at = target.toc.pages.firstIndex(where: { $0.id == id }) { target.deletePage(at) }
            }
            target.save { done(.failure(error)) }
        }
        guard count == clip.pages.count, new.count == count else {
            return takeOut(NoteFileError.io("入れられないページがありました"))
        }
        let withInk = Set(zip(new, clip.pages).filter { !$0.1.strokes.isEmpty }.map(\.0))
        /// Every page is in the note as it was written to storage, with its ink.
        func isSaved() -> Bool {
            let saved = Dictionary(target.savedTOC.pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return new.allSatisfy { id in
                guard let page = saved[id] else { return false }
                return page.ink != nil || !withInk.contains(id)
            }
        }
        // (Another device's version may have come first: it is put together, then saved again.)
        func check(_ left: Int) {
            target.save {
                if target.isDeleted { return done(.failure(NoteFileError.io("入れ先のノートが見つかりません"))) }
                if isSaved() {
                    guard unchanged() else { return takeOut(NoteFileError.io("入れている間に、メモが書き換えられました")) }
                    guard let first = target.toc.pages.firstIndex(where: { $0.id == new.first }) else {
                        return takeOut(NoteFileError.io("ページを入れられませんでした"))
                    }
                    return done(.success(first))
                }
                guard left > 0 else { return takeOut(target.lastSaveError ?? NoteFileError.io("入れ先のノートを保存できませんでした")) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { check(left - 1) }
            }
        }
        check(20)
    }
}
