import CoreGraphics
import Foundation
import UIKit

extension Notification.Name {
    /// The library was read again and something in it is different (`NoteLibrary.entries`,
    /// `folders`, `shortcuts` have it): lists show it. Main thread.
    static let flowNoteLibraryChanged = Notification.Name("FlowNoteLibraryChanged")
    /// Only covers came or changed (userInfo "notes": the notes' `NoteLibrary.key`s, a Set).
    static let flowNoteCoversChanged = Notification.Name("FlowNoteCoversChanged")
    /// The whole library was looked over once in this run (whether anything was different or not).
    static let flowNoteLibraryChecked = Notification.Name("FlowNoteLibraryChecked")
}

/// The notes on this iPad (local first): every `.flownote` package directly in the app's
/// Documents folder, which the Files app shows under "On My iPad > FlowNote". A note's name is
/// its file name, so renaming, moving, adding or deleting notes in the Files app shows here at
/// once (the folder is watched). Moving `root` to an iCloud container later is enough to sync
/// (all file access is coordinated).
///
/// - Registry of open notes: `open` hands out one shared `NoteDocument` per note, so two tabs
///   or windows showing the same note share its ink, undo history and saving.
/// - Deleting in the app moves the note to "Recently Deleted" (kept 30 days, can be restored).
/// - Saving right away: when the app goes to the background or is closed, editors hand over
///   their unfinished changes and every open note is written at once (no autosave delay).
final class NoteLibrary {
    static let shared = NoteLibrary(root: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
                                    trash: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                                        .appendingPathComponent("Recently Deleted"), keepsListingIn: { policy in
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(policy.shared ? "LibraryListing-iCloud.json" : "LibraryListing-iPad.json")
    })
    static let trashDays: Double = 30

    struct Entry: Equatable {
        let url: URL
        /// nil while the note's table of contents is not on this device yet (only in the cloud).
        let id: UUID?
        let title: String
        /// When the note was made (`.distantPast` while only in the cloud).
        var created: Date = .distantPast
        let modified: Date
        let pageCount: Int
        /// The cover file's date (nanoseconds; nil: no cover yet). `CoverStore` reads the cover.
        var cover: Int64? = nil
        var thumbnailURL: URL { url.appendingPathComponent(NoteFormat.thumbnailFile) }
        /// The folder the note is in ("" at the top; else its path from the top, "化学/有機").
        /// For a shortcut, the folder the shortcut is in.
        var folder: String = ""
        /// A shortcut: the link file that places this note in `folder` too (`url` and the rest
        /// are the original note's: opening, writing, renaming act on it). nil for the note itself.
        var link: URL? = nil
        var isShortcut: Bool { link != nil }
        /// Its name's place among all names in order (`NoteListing`; -1: not known).
        var namePlace = -1
        /// `NoteLibrary.key` of `url`, worked out when the library was read (it is slow).
        var knownKey: String? = nil
        var key: String { knownKey ?? NoteLibrary.key(url) }
        /// The same of `link`.
        var knownLinkKey: String? = nil

        /// The same in every list.
        static func == (a: Entry, b: Entry) -> Bool {
            a.key == b.key && a.id == b.id && a.title == b.title && a.modified == b.modified && a.created == b.created
                && a.pageCount == b.pageCount && a.cover == b.cover && a.folder == b.folder
                && a.link?.lastPathComponent == b.link?.lastPathComponent
        }
    }

    /// A folder of the library: a plain directory in it (the Files app shows the same ones).
    /// Folders hold notes and folders.
    struct Folder: Equatable {
        let url: URL
        /// Its path from the top ("化学/有機").
        let path: String
        let name: String
        /// The folder it is in ("" at the top).
        let parent: String
        let created: Date
        let modified: Date
        /// As `Entry.namePlace` and `Entry.knownKey`.
        var namePlace = -1
        var knownKey: String? = nil
        var key: String { knownKey ?? NoteLibrary.key(url) }

        static func == (a: Folder, b: Folder) -> Bool {
            a.key == b.key && a.path == b.path && a.created == b.created && a.modified == b.modified
        }
    }

    struct TrashEntry {
        let folder: URL
        /// The note package, or the deleted folder itself (`isFolder`).
        let note: URL
        let title: String
        let deleted: Date
        /// A folder deleted with what was in it.
        var isFolder = false
        /// Where it was ("" at the top; nil when it was deleted before folders were kept).
        var parent: String? = nil
    }

    private(set) var root: URL
    private(set) var trash: URL
    /// How the note folders may be read and changed (shared with other devices; viewing only).
    private(set) var policy: StoragePolicy
    private(set) var openNotes: [UUID: (document: NoteDocument, users: Int)] = [:]
    private var watcher: DispatchSourceFileSystemObject?
    private var folderWatchers: [String: DispatchSourceFileSystemObject] = [:]
    private var observers: [NSObjectProtocol] = []

    init(root: URL, trash: URL? = nil, policy: StoragePolicy = .local, keepsListingIn: ((StoragePolicy) -> URL)? = nil) {
        self.root = root
        self.keepsListingIn = keepsListingIn
        self.trash = trash ?? root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-Recently Deleted")
        self.policy = policy
        if !policy.readOnly {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: self.trash, withIntermediateDirectories: true)
            tidy(root)
        }
        watch()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.saveAll()
        })
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.saveAllAndWait()
        })
    }

    deinit {
        watcher?.cancel()
        folderWatchers.values.forEach { $0.cancel() }
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Old deleted notes and half-made imports go, once the start of the app is over.
    private func tidy(_ root: URL) {
        DispatchQueue.main.async {
            BackgroundWork.shared.add(.tidying, also: true, .init(quiet: { 2 }, run: { [weak self] _, done in
                Self.housekeeping.async {
                    self?.purgeTrash()
                    Self.removeStaging(in: root, keeping: self)
                    DispatchQueue.main.async { done(true) }
                }
            }))
        }
    }
    private static let housekeeping = DispatchQueue(label: "flownote.library-tidying", qos: .utility)

    /// Moves the library to another place (iCloud Drive once it is known to be there): only
    /// before any note is open. Directories are made (in the background) unless viewing only.
    func use(root: URL, trash: URL, policy: StoragePolicy) {
        precondition(openNotes.isEmpty && opening.isEmpty, "the library moves before any note is open")
        awaitsPlace = false
        let same = root == self.root && isFresh
        self.root = root
        self.trash = trash
        self.policy = policy
        if !same {
            listing = .empty
            isFresh = false
            hasKept = false
            check = nil
        }
        showKept()
        watcher?.cancel()
        watcher = nil
        Self.listQueue.async {
            self.folderWatchers.values.forEach { $0.cancel() }
            self.folderWatchers = [:]
        }
        if !policy.readOnly {
            NoteDocument.saveQueue.async {
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            }
            tidy(root)
        }
        NoteDocument.saveQueue.async { DispatchQueue.main.async { self.watch() } }
    }

    /// Reloads lists when the folder changes (the Files app adds, renames or deletes notes).
    private func watch() {
        let fd = Darwin.open(root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in self?.changed(in: "") }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    /// Connects to the file coordination service in the background, so opening the first note
    /// of an app run does not wait for it.
    func warmUp() {
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            OpenTimings.measure("0 warm-up: file coordination") {
                var error: NSError?
                NSFileCoordinator().coordinate(readingItemAt: root, options: [], error: &error) { _ in }
            }
        }
    }

    // MARK: - Listing

    /// Reads the list now, on the calling thread: background work and tests only (the main
    /// thread uses `entries`).
    func list() -> [Entry] {
        assert(!Thread.isMainThread || Self.allowsListOnMain, "reads every note: never on the main thread")
        return Self.list(root: root, open: openTOCs(), thumbnails: false)
    }
    /// Reading every note never holds up the main thread (tests and CI runs do it there to wait for it).
    static let allowsListOnMain = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-FlowNote") }

    /// The tables of contents of the open notes (their latest state, saved or not).
    private func openTOCs() -> [String: NoteTOC] {
        Dictionary(openNotes.values.map { (Self.key($0.document.url), $0.document.toc) }, uniquingKeysWith: { a, _ in a })
    }

    /// A note whose files are only in the cloud is listed too (from its name; its table of
    /// contents is not read here, which would wait for it), and asked to come to this device.
    private static func list(root: URL, open: [String: NoteTOC], thumbnails: Bool) -> [Entry] {
        scan(root: root, open: open, thumbnails: thumbnails).entries
    }

    /// Every note and folder of the library, the folders' contents too (a folder is any
    /// directory whose name does not end in `.flownote`; hidden ones and iOS's "Inbox" at the
    /// top are not folders).
    static func scan(root: URL, open: [String: NoteTOC], thumbnails: Bool) -> (entries: [Entry], folders: [Folder]) {
        let all = scanAll(root: root, open: open, thumbnails: thumbnails)
        return (all.entries, all.folders)
    }

    /// `scan`, with the shortcuts too (each resolved to its note; one whose note is not in the
    /// library, deleted or not on this device yet, is left out).
    static func scanAll(root: URL, open: [String: NoteTOC], thumbnails: Bool)
        -> (entries: [Entry], folders: [Folder], shortcuts: [Entry]) {
        let all = listingNow(root: root, open: open, covers: thumbnails, after: nil)
        return (all.entries, all.folders, all.shortcuts)
    }

    private static func listingNow(root: URL, open: [String: NoteTOC], covers: Bool, after last: NoteListing?) -> NoteListing {
        var found = LibraryLooker.Found()
        LibraryLooker(root: root, open: open, covers: covers).look(in: "", into: &found, known: { _ in false })
        return NoteListing(entries: found.folders.values.flatMap(\.notes), folders: found.folders.values.compactMap(\.record),
                           links: found.folders.values.flatMap(\.links), after: last)
    }

    /// A directory with this name is a folder of the library.
    static func isFolderName(_ name: String, atTop: Bool) -> Bool {
        !name.hasPrefix(".") && !name.hasSuffix(".\(NoteFormat.fileExtension)") && !(atTop && name == "Inbox")
    }

    /// The same note whatever form its URL has (a package URL may end with "/" or not).
    static func key(_ url: URL) -> String {
        // (iCloud's folder is given with "/private" in front or without; the system takes it away
        // only for files that are there.)
        let path = url.standardizedFileURL.path
        return path.hasPrefix("/private/var/") ? String(path.dropFirst(8)) : path
    }

    /// The library as it is known (main thread): kept from the last run at first, then as looks at
    /// its files find it. Only what is told to have changed is looked at; everything is looked
    /// over once in a run, when nobody uses the iPad for a moment (`LibraryCheck`).
    private(set) var listing = NoteListing.empty
    /// Everything was looked at in this run (`listing` is not only what was kept).
    private(set) var isFresh = false
    /// How often the whole library was read at once, and parts of it (tests, the launch's record).
    private(set) var looksForTesting = (whole: 0, parts: 0)
    /// Where the listing is kept between runs (nil: not kept). The app's library: in
    /// Library/Caches, apart for iCloud Drive and this iPad; never in the notes' folder.
    var keepsListingIn: ((StoragePolicy) -> URL)?
    private var keepAsked = false
    /// The kept listing is being read; it is there.
    private var readingKept = false
    private var hasKept = false
    /// Where the notes are is being found out (`use` says it): nothing is read before.
    var awaitsPlace = false

    /// The listing of the last run: the home screen is there at once. One that is missing, damaged
    /// or of another form is as none.
    private func showKept() {
        guard let file = keepsListingIn?(policy), !isFresh else {
            if shown { lookWhenShown() }
            return
        }
        let root = self.root
        readingKept = true
        let log = LaunchLog.begin("保存した一覧を読む")
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let kept = NoteListing(kept: file, root: root)
            LaunchLog.end(log)
            DispatchQueue.main.async {
                guard let self, self.root == root else { return }
                self.readingKept = false
                if let kept, !self.isFresh, self.listing.entries.isEmpty {
                    self.hasKept = true
                    self.listing = kept
                    LaunchLog.section("一覧を画面に出す") { NotificationCenter.default.post(name: .flowNoteLibraryChanged, object: nil) }
                }
                self.askForCheck()
                if self.shown, !self.hasKept, !self.isFresh { self.refreshList() } else { self.lookSoon() }
            }
        }
    }

    /// The listing as it is now goes to its file, a little later (changes in a row: once).
    private func keepListing() {
        guard keepsListingIn != nil, !keepAsked else { return }
        keepAsked = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            self.keepAsked = false
            guard self.isFresh || self.hasKept, let file = self.keepsListingIn?(self.policy) else { return }
            let now = self.listing, root = self.root
            Self.housekeeping.async { now.keep(in: file, root: root) }
        }
    }

    /// A note's place in the library ("化学/講義.flownote"; nil: not in it), and back.
    func place(of url: URL) -> String? {
        folderPath(of: url).flatMap { $0.isEmpty ? nil : $0 }
    }
    func url(at place: String) -> URL { root.appendingPathComponent(place, isDirectory: true) }

    /// The notes as known, in every folder.
    var entries: [Entry] { listing.entries }
    /// The folders as known, with `entries`.
    var folders: [Folder] { listing.folders }
    /// The shortcuts as known, with `entries`: each is its note's entry placed in the shortcut's
    /// folder (`link` set).
    var shortcuts: [Entry] { listing.shortcuts }

    /// What is to be looked at.
    private struct Wanted {
        var folders = Set<String>()
        /// Notes, by their place.
        var notes = Set<String>()
        /// Covers drawn (`key`: the file's date): nothing to look at.
        var covers: [String: Int64] = [:]
        var isEmpty: Bool { folders.isEmpty && notes.isEmpty && covers.isEmpty }
    }
    private var wanted = Wanted()
    /// A look (or a part of the check) is under way: the listing changes only when it ends.
    private var looking = false
    private var check: LibraryCheck?
    private var checkTurn: BackgroundWork.Turn?
    private var waitingLook: DispatchWorkItem?
    private var lastLook: CFTimeInterval = -.greatestFiniteMagnitude
    /// Someone shows the library: it is kept up to date.
    private var followed = false
    /// The home screen (or another list) shows it.
    private var shown = false
    private var listWaiters: [([Entry]) -> Void] = []
    private static let listQueue = DispatchQueue(label: "flownote.library-list", qos: .utility)

    /// A list is shown: what is known is there at once. The notes open now are looked at again
    /// (their dates and pages change as they are written in); with nothing known yet, everything.
    func lookWhenShown() {
        shown = true
        followed = true
        guard !readingKept, !awaitsPlace else { return }  // (`showKept` goes on)
        guard isFresh || hasKept else { return refreshList() }
        want { wanted in for open in self.openNotes.values { if let place = self.place(of: open.document.url) { wanted.notes.insert(place) } } }
    }

    /// Things in the library that came, went or changed (here, in the Files app): where they are
    /// (or were) is looked at again, and the lists are told if anything is different. Any thread.
    func changed(at urls: [URL]) {
        want { wanted in
            for url in urls {
                if let folder = self.folderPath(of: url.deletingLastPathComponent()) { wanted.folders.insert(folder) }
            }
        }
    }

    /// This folder's contents changed. Any thread.
    func changed(in folder: String) { want { $0.folders.insert(folder) } }

    /// Notes whose files changed, came or went, each by itself (iCloud's news; a note closed).
    /// Any thread.
    func notesChanged(_ urls: [URL]) { notesChanged(keys: Set(urls.map(Self.key))) }

    /// The same, by `NoteLibrary.key`.
    func notesChanged(keys: Set<String>) {
        let top = Self.key(root) + "/"
        let places = keys.compactMap { $0.hasPrefix(top) ? String($0.dropFirst(top.count)) : nil }
        want { $0.notes.formUnion(places) }
    }

    /// A cover was drawn: only that note's picture changes in the lists. Any thread.
    func coverDrawn(_ url: URL) {
        guard let stamp = NoteSummaries.stamp(url.appendingPathComponent(NoteFormat.thumbnailFile))?.written else { return }
        let key = Self.key(url)
        want { $0.covers[key] = stamp }
    }

    /// The folder if the listing knows it, else the nearest one above it that it knows.
    private static func known(_ path: String, _ listing: NoteListing) -> String {
        var path = path
        while !path.isEmpty, listing.folder(path) == nil { path = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }
        return path
    }

    private func want(_ change: @escaping (inout Wanted) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            change(&self.wanted)
            self.lookSoon()
        }
    }

    /// Everything may be different: read at once, all of it (tests, CI; an import of folders).
    func changed() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.followed else { return }
            self.wanted.folders.insert("")
            self.wantsAll = true
            self.lookSoon()
        }
    }
    private var wantsAll = false

    /// Looks now, or — when it looked a moment ago — once after a short while, for all the changes
    /// that come meanwhile.
    private func lookSoon() {
        guard followed || keepsListingIn != nil, !readingKept, waitingLook == nil else { return }
        guard !wanted.isEmpty || wantsAll || !listWaiters.isEmpty else { return }
        guard !looking else {
            checkTurn?.stop()
            return
        }
        let wait = lastLook + 0.3 - CACurrentMediaTime()
        guard wait > 0, listWaiters.isEmpty else { return look() }
        let work = DispatchWorkItem { [weak self] in
            self?.waitingLook = nil
            self?.look()
        }
        waitingLook = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Reads the whole library at once, for someone waiting for it (only the notes whose files
    /// changed are opened); `done` gets it on the main thread. Requests made while a look is under
    /// way are answered by the next one.
    func refreshList(_ done: (([Entry]) -> Void)? = nil) {
        followed = true
        listWaiters.append(done ?? { _ in })
        waitingLook?.cancel()
        waitingLook = nil
        guard !readingKept else { return }
        if looking { checkTurn?.stop() } else { look() }
    }

    private func look() {
        guard !looking else { return }
        let all = wantsAll || !listWaiters.isEmpty || !(isFresh || hasKept)
        let now = wanted, served = listWaiters, base = listing, root = self.root
        guard all || !now.isEmpty else { return }
        wanted = Wanted()
        wantsAll = false
        listWaiters = []
        looking = true
        if all {
            check = nil
            looksForTesting.whole += 1
        } else if !now.folders.isEmpty || !now.notes.isEmpty {
            looksForTesting.parts += 1
        }
        let looker = LibraryLooker(root: root, open: openTOCs()), check = self.check, wasFresh = isFresh, top = Self.key(root)
        let log = LaunchLog.begin(all ? "一覧の読み直し（全部）" : now.folders.isEmpty && now.notes.isEmpty ? "表紙を一覧に反映"
            : "一覧の更新（フォルダ\(now.folders.count)、ノート\(now.notes.count)）")
        let work = { [weak self] in
            let next: NoteListing
            if all {
                next = WorkMeter.measure("the library read in the background") {
                    // (The library's folder cannot be read just now: what is known stays.)
                    FileManager.default.isReadableFile(atPath: root.path) || base.entries.isEmpty
                        ? Self.listingNow(root: root, open: looker.open, covers: true, after: base) : base
                }
                self?.watchFolders(next.folders)
            } else {
                func folder(of place: String) -> String { place.lastIndex(of: "/").map { String(place[..<$0]) } ?? "" }
                // (A folder is watched before it is read: nothing that comes meanwhile is missed.)
                let watch = { (path: String) in
                    if !path.isEmpty { self?.watchFolder(root.appendingPathComponent(path, isDirectory: true), isTop: false) }
                }
                var found = LibraryLooker.Found()
                // Folders not known yet are found from the nearest one that is.
                let unknown = now.notes.map(folder).filter { Self.known($0, base) != $0 }
                for path in Set(now.folders.union(unknown).map { Self.known($0, base) }) where found.folders[path] == nil {
                    looker.look(in: path, into: &found, entering: watch) { base.folder($0) != nil }
                }
                var partly = Set(now.covers.keys.compactMap { base.entry(at: $0)?.folder })
                for place in now.notes where found.folders[folder(of: place)] == nil {
                    let url = root.appendingPathComponent(place, isDirectory: true)
                    found.notes[top + "/" + place] = .some(looker.note(url, folder: folder(of: place)))
                    partly.insert(folder(of: place))
                }
                next = base.changed(by: found).with(covers: now.covers)
                check?.putIn(found)
                check?.forget(partly, whole: false)
                if !found.folders.isEmpty { self?.watchFolders(next.folders) }
            }
            let same = next.shows(sameAs: base)
            DispatchQueue.main.async {
                LaunchLog.end(log)
                guard let self else { return }
                self.looking = false
                self.lastLook = CACurrentMediaTime()
                guard self.root == root else {
                    // The library moved meanwhile: where it is now.
                    self.listWaiters = served + self.listWaiters
                    return self.lookSoon()
                }
                if all { self.isFresh = true }
                let onlyCovers = !all && now.folders.isEmpty && now.notes.isEmpty
                self.put(next, same: same, covers: onlyCovers ? Set(now.covers.keys) : nil)
                if all, !wasFresh { NotificationCenter.default.post(name: .flowNoteLibraryChecked, object: self) }
                served.forEach { $0(self.listing.entries) }
                self.lookSoon()
            }
        }
        // (The work of the person using the iPad: at once.)
        Self.listQueue.async(qos: .userInitiated, flags: .enforceQoS, execute: work)
    }

    private func put(_ next: NoteListing, same: Bool, covers: Set<String>? = nil) {
        guard !same else { return }
        let old = listing
        listing = next
        keepListing()
        if let covers {
            NotificationCenter.default.post(name: .flowNoteCoversChanged, object: self, userInfo: ["notes": covers])
        } else {
            LaunchLog.section("一覧を画面に出す") {
                WorkMeter.measure("the lists told") { NotificationCenter.default.post(name: .flowNoteLibraryChanged, object: nil) }
            }
        }
        // The list before this one is let go off the main thread (thousands of notes).
        Self.listQueue.async { withExtendedLifetime(old) {} }
    }

    /// Everything looked over once in this run, when nothing is touched: what changed while the
    /// app was closed (in the Files app, on another device) is found then. Any touch leaves it off
    /// where it is; it goes on from there.
    private func askForCheck() {
        guard keepsListingIn != nil, !isFresh, !BackgroundWork.shared.has(.libraryCheck) else { return }
        BackgroundWork.shared.add(.libraryCheck, .init(quiet: { 2 }, run: { [weak self] turn, done in
            guard let self else { return done(true) }
            self.goOnChecking(turn, done)
        }))
    }

    func goOnChecking(_ turn: BackgroundWork.Turn, _ done: @escaping (Bool) -> Void) {
        guard !isFresh else { return done(true) }
        guard !looking, !readingKept else { return done(false) }
        looking = true
        checkTurn = turn
        let check = self.check ?? LibraryCheck(), base = listing, root = self.root
        self.check = check
        let looker = LibraryLooker(root: root, open: openTOCs())
        Self.listQueue.async { [weak self] in
            let ended = WorkMeter.measure("the library looked over") {
                check.go(looker, entering: { self?.watchFolder($0.isEmpty ? root : root.appendingPathComponent($0, isDirectory: true), isTop: $0.isEmpty) }) { turn.mayGoOn }
            }
            let next = ended ? base.changed(by: check.found) : base
            let same = next.shows(sameAs: base)
            if ended { self?.watchFolders(next.folders) }
            DispatchQueue.main.async {
                guard let self else { return done(true) }
                self.looking = false
                self.checkTurn = nil
                if ended, self.root == root, self.check === check {
                    self.check = nil
                    self.hasKept = true
                    self.isFresh = true
                    self.put(next, same: same)
                    // (Told even when nothing is different: the tabs were waiting to know.)
                    NotificationCenter.default.post(name: .flowNoteLibraryChecked, object: self)
                }
                self.lookSoon()
                done(self.isFresh)
            }
        }
    }

    /// The note with this id, or at this place, as last read.
    func entry(_ id: UUID) -> Entry? { listing.entry(id) }
    func entry(at url: URL) -> Entry? { listing.entry(at: Self.key(url)) }

    /// Where a note is, from the open notes and the list as last read (no file is read).
    func url(of id: UUID) -> URL? {
        if let document = openNotes[id]?.document { return document.url }
        return listing.entry(id)?.url
    }

    /// The id of the note at `url`, from the open notes and the list as last read.
    func id(of url: URL) -> UUID? {
        let key = Self.key(url)
        if let open = openNotes.values.first(where: { Self.key($0.document.url) == key }) { return open.document.id }
        return listing.entry(at: key)?.id
    }

    // MARK: - Creating

    /// A new note of A4 portrait pages of one template (blank paper by default). With `cover` (a
    /// PDF template: a built-in colour or the user's own), page 1 is the cover and `pages` pages of
    /// paper follow it.
    @discardableResult
    func createBlank(title: String, pages: Int = 1, template: NoteTemplate? = nil, cover: NoteTemplate? = nil,
                     in folder: String = "", announces: Bool = true) throws -> URL {
        let size = CGSize(width: 595, height: 842)
        var attachments: [(file: String, data: Data)] = []
        var entries: [NoteAttachment] = []
        /// The template as this note keeps it: a new id, and its PDF (if any) attached.
        func adopted(_ given: NoteTemplate) -> NoteTemplate {
            var def = given
            def.id = UUID()
            if let data = given.pdfData {
                let id = UUID()
                let file = NoteFormat.attachmentFile(id)
                attachments.append((file, data))
                entries.append(NoteAttachment(id: id, file: file, sha256: NoteDocument.sha256(data)))
                def.attachment = id
                def.page = 0
            }
            return def
        }
        let paper = adopted(template ?? TemplateLibrary.builtInPlain)
        let first = cover.map(adopted)
        func page(_ def: NoteTemplate) -> NotePage {
            NotePage(id: UUID(), width: Double(size.width), height: Double(size.height), background: .template(def.id), ink: nil)
        }
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(), unitWidth: Double(size.width),
                          pages: (first.map { [page($0)] } ?? []) + (0..<max(pages, 1)).map { _ in page(paper) },
                          attachments: entries, templates: (first.map { [$0] } ?? []) + [paper])
        let url = uniqueURL(for: title, in: try existingDirectory(folder))
        try NoteFileStore.create(at: url, toc: toc, attachments: attachments)
        if announces { changed(at: [url]) }
        return url
    }

    /// A new note whose pages are the pages of a PDF (stored once inside the note).
    @discardableResult
    func create(title: String, pdf data: Data, in folder: String = "", announces: Bool = true) throws -> URL {
        let url = uniqueURL(for: title, in: try existingDirectory(folder))
        try Self.writePDFNote(data, title: url.deletingPathExtension().lastPathComponent, at: url)
        if announces { changed(at: [url]) }
        return url
    }

    /// A note whose pages are a PDF's, written at `url` (made here).
    static func writePDFNote(_ data: Data, title: String, at url: URL) throws {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
            throw NoteFileError.io("PDFを読めません")
        }
        let attachment = UUID()
        var pages: [NotePage] = []
        for number in 1...pdf.numberOfPages {
            guard let page = pdf.page(at: number) else { continue }
            let size = PageArt.pdfSize(page)
            pages.append(NotePage(id: UUID(), width: Double(size.width), height: Double(size.height),
                                  background: .pdf(attachment, page: number - 1), ink: nil))
        }
        let file = NoteFormat.attachmentFile(attachment)
        let toc = NoteTOC(id: UUID(), title: title, created: Date(), modified: Date(),
                          unitWidth: pages.map(\.width).max() ?? 612, pages: pages,
                          attachments: [NoteAttachment(id: attachment, file: file, sha256: NoteDocument.sha256(data))])
        try NoteFileStore.create(at: url, toc: toc, attachments: [(file, data)])
        if let sha = toc.attachments.first?.sha256 { SearchIndexer.shared.extractAtImport(sha256: sha, data: data) }
    }

    /// The test PDF that ships inside the app.
    static var bundledPDF: Data? {
        Bundle.main.url(forResource: "Sample", withExtension: "pdf").flatMap { try? Data(contentsOf: $0) }
    }

    /// Copies a note package from elsewhere (the Files app) into the library. A note that is
    /// already here (same id) is opened instead.
    func importNote(from source: URL, in folder: String = "", announces: Bool = true) throws -> URL {
        let toc = try NoteFileStore.readTOC(at: source)
        if let existing = Self.list(root: root, open: [:], thumbnails: false).first(where: { $0.id == toc.id }) { return existing.url }
        let target = uniqueURL(for: source.deletingPathExtension().lastPathComponent, in: try existingDirectory(folder))
        try FileManager.default.copyItem(at: source, to: target)
        if announces { changed(at: [target]) }
        return target
    }

    /// Unpacks a `.flownotez` into the library as a new note (checked and tidied first: see
    /// `NoteArchiveImport`). Its name is the note's own name; when a note of that name is already
    /// here, a number follows it ("講義 2"). If the same note is already here (the same id), the
    /// new one gets an id of its own, so nothing is overwritten. Off the main thread.
    func importArchive(_ data: Data, name: String, in folder: String = "", announces: Bool = true) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let unpacked = try NoteArchiveImport.unpack(data, into: temporary)
        let package = unpacked.package
        var toc = unpacked.toc
        var title = toc.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { title = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        if Self.list(root: root, open: [:], thumbnails: false).contains(where: { $0.id == toc.id }) {
            toc.id = UUID()
        }
        let target = uniqueURL(for: title, in: try existingDirectory(folder))
        // The name shown is the file's; the note keeps the same one inside.
        toc.title = target.deletingPathExtension().lastPathComponent
        if toc != unpacked.toc {
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: package.appendingPathComponent(NoteFormat.tocFile))
        }
        // Into the library (iCloud Drive's FlowNote folder when that is where the notes are).
        var moveError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do { try FileManager.default.moveItem(at: package, to: url) } catch { moveError = error }
        }
        if let error = coordinationError ?? moveError { throw error }
        if announces { changed(at: [target]) }
        return target
    }

    /// A copy of a note in the library ("講義 2"): every file of the package copied as it is, then
    /// the copy's table of contents given an id, name and dates of its own (the note copied is
    /// only read). Off the main thread, on a note that is saved (`duplicate(_:done:)` saves an
    /// open note first).
    @discardableResult
    func duplicate(_ url: URL, into directory: URL? = nil) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("duplicate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let package = temporary.appendingPathComponent(url.lastPathComponent)
        var readError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            do { try FileManager.default.copyItem(at: source, to: package) } catch { readError = error }
        }
        if let error = coordinationError ?? readError { throw error }
        var toc = try NoteFileStore.readTOC(at: package)
        let target = uniqueURL(for: url.deletingPathExtension().lastPathComponent, in: directory ?? url.deletingLastPathComponent())
        toc.id = UUID()
        toc.title = target.deletingPathExtension().lastPathComponent
        toc.created = Date()
        toc.modified = Date()
        try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: package.appendingPathComponent(NoteFormat.tocFile))
        var moveError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { destination in
            do { try FileManager.default.moveItem(at: package, to: destination) } catch { moveError = error }
        }
        if let error = coordinationError ?? moveError { throw error }
        return target
    }

    /// The note as a `.flownotez` file in a temporary folder (for sharing).
    func exportArchive(_ url: URL) throws -> URL {
        if let toc = try? NoteFileStore.readTOC(at: url), let document = openNotes[toc.id]?.document {
            NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
            try document.saveNow()
        }
        return try writeArchive(url)
    }

    /// A name that can be a file name: no "/" and the like, no dot first (hidden), not ending in
    /// ".flownote" (a folder would be read as a note), NFC (as the Files app keeps names).
    static func sanitized(_ title: String, empty: String = "ノート") -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        var cleaned = title.precomposedStringWithCanonicalMapping
            .components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.lowercased().hasSuffix(".\(NoteFormat.fileExtension)") { cleaned = String(cleaned.dropLast(NoteFormat.fileExtension.count + 1)) }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? empty : String(cleaned.prefix(80))
    }

    private func sanitized(_ title: String) -> String { Self.sanitized(title) }

    /// The directory of a folder path ("" is the top).
    func directory(_ folder: String) -> URL {
        folder.isEmpty ? root : root.appendingPathComponent(folder, isDirectory: true)
    }

    /// The folder path of a directory in the library ("" for the top; nil when outside it).
    func folderPath(of directory: URL) -> String? {
        let top = Self.key(root), here = Self.key(directory)
        if here == top { return "" }
        guard here.hasPrefix(top + "/") else { return nil }
        return String(here.dropFirst(top.count + 1))
    }

    /// A free name in `directory`: "化学", else "化学 2", "化学 3" … Notes and folders are kept
    /// apart: a note's name is taken only by a note of that name, a folder's only by a folder
    /// (or another file) of that name, so a folder 「化学」 sits beside a note 「化学」.
    /// `current` (being renamed) does not take its own name.
    static func freeName(_ base: String, in directory: URL, folder: Bool, excluding current: URL? = nil) -> String {
        func taken(_ name: String) -> Bool {
            let url = folder ? directory.appendingPathComponent(name) : directory.appendingPathComponent("\(name).\(NoteFormat.fileExtension)")
            return NoteFileStore.exists(url) && Self.key(url) != current.map(Self.key)
        }
        var name = base
        var n = 2
        while taken(name) {
            name = "\(base) \(n)"
            n += 1
        }
        return name
    }

    func uniqueURL(for title: String, in directory: URL? = nil, excluding current: URL? = nil) -> URL {
        let directory = directory ?? root
        let name = Self.freeName(sanitized(title), in: directory, folder: false, excluding: current)
        return directory.appendingPathComponent("\(name).\(NoteFormat.fileExtension)")
    }

    // MARK: - Opening (shared instances)

    /// Opens the note at `url` without the main thread waiting: its files are read in the
    /// background (after any save in progress), then `done` gets the shared instance on the main
    /// thread. Pair every success with `close`. Several requests for the same note while it is
    /// being read share one read.
    func open(_ url: URL, done: @escaping (Result<NoteDocument, Error>) -> Void) {
        let key = Self.key(url)
        if let found = openNotes.first(where: { Self.key($0.value.document.url) == key }) {
            openNotes[found.key] = (found.value.document, found.value.users + 1)
            return done(.success(found.value.document))
        }
        if opening[key] != nil {
            opening[key]?.append(done)
            return
        }
        opening[key] = [done]
        let policy = self.policy
        let asked = CACurrentMediaTime()
        NoteDocument.saveQueue.async(qos: .userInitiated) {
            // Time spent behind saves in progress (the queue keeps reads after writes).
            OpenTimings.record("0 open: waiting behind saves", CACurrentMediaTime() - asked)
            let result = Result { try NoteDocument.prepare(url, policy: policy) }
            DispatchQueue.main.async {
                let waiting = self.opening.removeValue(forKey: key) ?? []
                for callback in waiting {
                    callback(result.map { self.register($0) })
                }
            }
        }
    }

    private var opening: [String: [(Result<NoteDocument, Error>) -> Void]] = [:]

    /// The note at `url` is being read to be opened.
    func isOpening(_ url: URL) -> Bool { opening[Self.key(url)] != nil }

    /// One more user of the note read in the background (the shared instance if it is open).
    private func register(_ prepared: NoteDocument.Opening) -> NoteDocument {
        let key = Self.key(prepared.url)
        if let found = openNotes.first(where: { Self.key($0.value.document.url) == key }) {
            openNotes[found.key] = (found.value.document, found.value.users + 1)
            return found.value.document
        }
        if let entry = openNotes[prepared.toc.id] {
            openNotes[prepared.toc.id] = (entry.document, entry.users + 1)
            return entry.document
        }
        let document = OpenTimings.measure("2 open: note set-up") { NoteDocument(opening: prepared) }
        openNotes[document.id] = (document, 1)
        return document
    }

    /// Opens on the calling thread, reading files there: tests and CI set-up only (the app uses
    /// `open(_:done:)`). Pair every call with `close`.
    func open(_ url: URL) throws -> NoteDocument {
        // Already open: the shared instance (no need to read the file again).
        if let found = openNotes.first(where: { Self.key($0.value.document.url) == Self.key(url) }) {
            openNotes[found.key] = (found.value.document, found.value.users + 1)
            return found.value.document
        }
        let toc = try OpenTimings.measure("1 open: coordinated table-of-contents read") {
            try NoteFileStore.readTOCForOpening(at: url)
        }
        if let entry = openNotes[toc.id] {
            openNotes[toc.id] = (entry.document, entry.users + 1)
            return entry.document
        }
        let document = try OpenTimings.measure("2 open: note set-up") { try NoteDocument(url: url, toc: toc) }
        openNotes[document.id] = (document, 1)
        return document
    }

    /// The note is no longer shown by one of its users; the last one saves it and lets it go.
    func close(_ document: NoteDocument) {
        guard let entry = openNotes[document.id] else { return }
        if entry.users > 1 {
            openNotes[document.id] = (entry.document, entry.users - 1)
        } else {
            document.closeHistory()
            document.save()
            if document.needsAnotherSave {
                // Changed while a save was being written: open until that is saved too. Opened
                // again meanwhile, it is the same note (read from storage it would miss these).
                openNotes[document.id] = (document, 0)
                document.save {
                    guard let entry = self.openNotes[document.id], entry.document === document, entry.users == 0 else { return }
                    self.letGo(document)
                }
            } else {
                letGo(document)
            }
        }
    }

    private func letGo(_ document: NoteDocument) {
        document.stopPresenting()
        openNotes[document.id] = nil
        // Its date, pages and cover in the lists, once it is saved.
        let url = document.url
        NoteDocument.saveQueue.async { [weak self] in self?.notesChanged([url]) }
        AIMemoAuto.shared.closed(document.id)
    }

    func openDocument(_ id: UUID) -> NoteDocument? { openNotes[id]?.document }

    /// The open note at `url`, if it is open.
    func openDocument(at url: URL) -> NoteDocument? {
        let key = Self.key(url)
        return openNotes.values.first(where: { Self.key($0.document.url) == key })?.document
    }

    /// Saves every open note now: editors hand over their changes first (no autosave delay).
    func saveAll() {
        NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
        for entry in openNotes.values { entry.document.save() }
    }

    /// Same, waiting until everything is on storage (the app is being closed).
    func saveAllAndWait() {
        NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
        for entry in openNotes.values { try? entry.document.saveNow() }
    }

    // MARK: - Renaming and deleting

    func rename(_ url: URL, to title: String) throws -> URL {
        let toc = try NoteFileStore.readTOC(at: url)
        let target = uniqueURL(for: title, in: url.deletingLastPathComponent(), excluding: url)
        let name = target.deletingPathExtension().lastPathComponent
        if let document = openNotes[toc.id]?.document {
            try document.saveNow()
            NoteDocument.saveQueue.sync {}
            if target != url { try FileManager.default.moveItem(at: url, to: target) }
            document.moved(to: target)
            document.setTitle(name)
            try document.saveNow()
        } else {
            var renamed = toc
            renamed.title = name
            renamed.modified = Date()
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(renamed), to: url.appendingPathComponent(NoteFormat.tocFile))
            if target != url { try FileManager.default.moveItem(at: url, to: target) }
        }
        changed(at: [url, target])
        return target
    }

    /// Moves a note to "Recently Deleted" (the caller closes its tabs first).
    func delete(_ url: URL) throws {
        if let toc = try? NoteFileStore.readTOC(at: url), let document = openNotes[toc.id]?.document {
            try? document.saveNow()
            document.isDeleted = true
            document.stopPresenting()
            openNotes[toc.id] = nil
        }
        NoteDocument.saveQueue.sync {}
        try moveToTrash(url)
        changed(at: [url])
    }

    /// Whether the note `id` is in "Recently Deleted" (alone, or in a folder deleted with it).
    func isInTrash(_ id: UUID) -> Bool {
        let fm = FileManager.default
        func notes(in folder: URL) -> [URL] {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
            return items.flatMap { $0.pathExtension == NoteFormat.fileExtension ? [$0] : ($0.hasDirectoryPath ? notes(in: $0) : []) }
        }
        for note in notes(in: trash) {
            guard let data = try? Data(contentsOf: note.appendingPathComponent(NoteFormat.tocFile)),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["id"] as? String, UUID(uuidString: text) == id else { continue }
            return true
        }
        return false
    }

    /// What is in "Recently Deleted": each note or folder in a folder of its own with
    /// `info.json` ({"deleted": seconds since 1970, "parent": where it was, "kind": "folder"}).
    /// Notes deleted before folders were kept have no "parent" (they go back to the top).
    func trashed() -> [TrashEntry] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []).compactMap { folder in
            let info = (try? Data(contentsOf: folder.appendingPathComponent("info.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let deleted = Date(timeIntervalSince1970: (info["deleted"] as? Double) ?? 0)
            let parent = info["parent"] as? String
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if info["kind"] as? String == "folder" {
                guard let item = items.first(where: { $0.lastPathComponent != "info.json" && !$0.lastPathComponent.hasPrefix(".") })
                else { return nil }
                return TrashEntry(folder: folder, note: item, title: item.lastPathComponent, deleted: deleted, isFolder: true, parent: parent)
            }
            guard let note = items.first(where: { $0.pathExtension == NoteFormat.fileExtension }) else { return nil }
            return TrashEntry(folder: folder, note: note, title: note.deletingPathExtension().lastPathComponent, deleted: deleted,
                              parent: parent)
        }.sorted { $0.deleted > $1.deleted }
    }

    /// Puts a deleted note (or folder, with what was in it) back where it was; at the top when
    /// that folder is gone. A number follows its name when the name is taken there.
    @discardableResult
    func restore(_ entry: TrashEntry) throws -> URL {
        var directory = root
        if let parent = entry.parent, !parent.isEmpty {
            var isDirectory: ObjCBool = false
            let place = self.directory(parent)
            if FileManager.default.fileExists(atPath: place.path, isDirectory: &isDirectory), isDirectory.boolValue { directory = place }
        }
        let target: URL
        if entry.isFolder {
            target = directory.appendingPathComponent(Self.freeName(entry.title, in: directory, folder: true), isDirectory: true)
        } else {
            target = uniqueURL(for: entry.title, in: directory)
        }
        try FileManager.default.moveItem(at: entry.note, to: target)
        try? FileManager.default.removeItem(at: entry.folder)
        changed(at: [target])
        return target
    }

    /// Deletes for good (the caller asks the user first).
    func deleteForever(_ entry: TrashEntry) throws {
        let gone = Self.noteIDs(in: entry.note)
        try FileManager.default.removeItem(at: entry.folder)
        removeShortcuts(to: gone)
    }

    /// Removes notes deleted more than 30 days ago.
    func purgeTrash(now: Date = Date()) {
        for entry in trashed() where now.timeIntervalSince(entry.deleted) > Self.trashDays * 86_400 {
            let gone = Self.noteIDs(in: entry.note)
            try? FileManager.default.removeItem(at: entry.folder)
            removeShortcuts(to: gone)
        }
    }

    // MARK: - Without the main thread waiting
    //
    // What the app calls: the file work runs on the save queue (after any save in progress, in
    // order) and the result comes back on the main thread. The synchronous versions above are
    // for that background work and for tests.

    func inBackground<T>(_ work: @escaping () throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        NoteDocument.saveQueue.async(qos: .userInitiated) {
            let result = Result { try work() }
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Changing the library: refused when viewing only (nothing is written to the note folders).
    func changing<T>(_ work: @escaping () throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        inBackground(work, done: done)
    }

    func createBlank(title: String, pages: Int = 1, template: NoteTemplate? = nil, cover: NoteTemplate? = nil,
                     in folder: String = "", done: @escaping (Result<URL, Error>) -> Void) {
        changing({ () throws -> URL in
            let url = try self.createBlank(title: title, pages: pages, template: template, cover: cover, in: folder, announces: false)
            self.drawFirstCover(of: url)
            return url
        }, done: done)
    }

    /// `drawsCover`: with its cover at once (one of many files: later, as `CoverDrawing` does).
    func create(title: String, pdf data: Data, in folder: String = "", drawsCover: Bool = true,
                done: @escaping (Result<URL, Error>) -> Void) {
        changing({ () throws -> URL in
            let url = try self.create(title: title, pdf: data, in: folder, announces: !drawsCover)
            if drawsCover { self.drawFirstCover(of: url) }
            return url
        }, done: done)
    }

    /// The cover of a note just made, then the lists are told of the note: it comes with its
    /// cover (without one if it cannot be drawn). Drawn beside the save queue, which opening the
    /// note waits for; written on it, unless a save of the note has written one meanwhile.
    private func drawFirstCover(of url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            let drawn = autoreleasepool { NoteThumbnail.drawMissing(for: url) }
            NoteDocument.saveQueue.async(qos: .userInitiated) {
                if let drawn, NoteThumbnail.isMissing(for: url) { _ = NoteThumbnail.write(drawn, for: url) }
                self.changed(at: [url])
            }
        }
    }

    /// Copies a note package (or unpacks a `.flownotez`) from outside the library. `source` is
    /// read in the background; a security-scoped URL stays accessible until it is read.
    func importFile(_ source: URL, in folder: String = "", drawsCover: Bool = false, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        let scoped = source.startAccessingSecurityScopedResource()
        inBackground({ () throws -> URL in
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let url: URL
            if source.pathExtension.lowercased() == NoteFormat.archiveExtension {
                url = try self.importArchive(Data(contentsOf: source, options: .mappedIfSafe), name: source.deletingPathExtension().lastPathComponent,
                                             in: folder, announces: !drawsCover)
            } else {
                url = try self.importNote(from: source, in: folder, announces: !drawsCover)
            }
            if drawsCover { self.drawFirstCover(of: url) }
            return url
        }, done: done)
    }

    /// The note as a `.flownotez` file in a temporary folder (for sharing). An open note is
    /// saved first (its editors hand over their changes).
    func exportArchive(_ url: URL, done: @escaping (Result<URL, Error>) -> Void) {
        let work = { self.inBackground({ try self.writeArchive(url) }, done: done) }
        if let id = id(of: url), let document = openNotes[id]?.document {
            NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
            document.save(then: work)
        } else {
            work()
        }
    }

    /// A copy of a note (`duplicate(_:)`), in the background. An open note is saved first.
    func duplicate(_ url: URL, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        let work = {
            self.inBackground({ try self.duplicate(url) }, done: { result in
                if case .success(let made) = result { self.changed(at: [made]) }
                done(result)
            })
        }
        if let id = id(of: url), let document = openNotes[id]?.document {
            NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil)
            document.save(then: work)
        } else {
            work()
        }
    }

    private func writeArchive(_ url: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        let file = folder.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent).\(NoteFormat.archiveExtension)")
        do {
            try NoteExport.archive(url, to: file)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw ExportJob.plain(error)
        }
        return file
    }

    /// Renames a note (its file name is its name). An open note is saved first, then moved and
    /// told its new place.
    func rename(_ url: URL, to title: String, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        guard let id = id(of: url), let document = openNotes[id]?.document else {
            return inBackground({ () throws -> URL in
                var toc = try NoteFileStore.readTOC(at: url)
                let target = self.uniqueURL(for: title, in: url.deletingLastPathComponent(), excluding: url)
                toc.title = target.deletingPathExtension().lastPathComponent
                toc.modified = Date()
                try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: url.appendingPathComponent(NoteFormat.tocFile))
                if target != url { try FileManager.default.moveItem(at: url, to: target) }
                return target
            }, done: { result in
                if case .success(let target) = result { self.changed(at: [url, target]) }
                done(result)
            })
        }
        document.save {
            self.inBackground({ () throws -> URL in
                let target = self.uniqueURL(for: title, in: url.deletingLastPathComponent(), excluding: url)
                if target != url { try FileManager.default.moveItem(at: url, to: target) }
                return target
            }, done: { result in
                if case .success(let target) = result {
                    document.moved(to: target)
                    document.setTitle(target.deletingPathExtension().lastPathComponent)
                    document.save()
                    self.changed(at: [url, target])
                }
                done(result)
            })
        }
    }

    /// Moves a note to "Recently Deleted" (the caller closes its tabs first). An open note is
    /// saved first and writes nothing after.
    func delete(_ url: URL, done: @escaping (Result<Void, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        let move = {
            self.inBackground({ try self.moveToTrash(url) }, done: { result in
                self.changed(at: [url])
                done(result)
            })
        }
        guard let id = id(of: url), let document = openNotes[id]?.document else { return move() }
        document.save {
            document.isDeleted = true
            document.stopPresenting()
            self.openNotes[id] = nil
            move()
        }
    }

    /// Into "Recently Deleted": the note (or folder, `isFolder`) in a folder of its own, with
    /// when and from where. The record is written before the move, so a crash between them
    /// leaves the item where it was.
    private func moveToTrash(_ url: URL, isFolder: Bool = false) throws {
        let folder = trash.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var info: [String: Any] = ["deleted": Date().timeIntervalSince1970]
        if let parent = folderPath(of: url.deletingLastPathComponent()) { info["parent"] = parent }
        if isFolder { info["kind"] = "folder" }
        try? JSONSerialization.data(withJSONObject: info).write(to: folder.appendingPathComponent("info.json"))
        do {
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Moves a finished package into the library under a free name (coordinated, on the save
    /// queue); `done` on the main thread.
    func adoptImported(_ package: URL, title: String, in folder: String = "", drawsCover: Bool = false, done: @escaping (Result<URL, Error>) -> Void) {
        changing({ () throws -> URL in
            let target = self.uniqueURL(for: title, in: try self.existingDirectory(folder))
            var moveError: Error?
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
                do { try FileManager.default.moveItem(at: package, to: url) } catch { moveError = error }
            }
            if let error = coordinationError ?? moveError { throw error }
            if drawsCover { self.drawFirstCover(of: target) }
            return target
        }, done: { result in
            if case .success(let target) = result, !drawsCover { self.changed(at: [target]) }
            done(result)
        })
    }

    func trashed(done: @escaping ([TrashEntry]) -> Void) {
        inBackground({ self.trashed() }, done: { done((try? $0.get()) ?? []) })
    }

    func restore(_ entry: TrashEntry, done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.restore(entry) }, done: done)
    }

    func deleteForever(_ entry: TrashEntry, done: @escaping (Result<Void, Error>) -> Void) {
        changing({ try self.deleteForever(entry) }, done: done)
    }

    // MARK: - Folders
    //
    // A folder is a plain directory in the library (the Files app shows the same ones), so notes
    // that were in the library before folders existed are simply at the top: nothing is moved or
    // rewritten for them. A folder's path from the top ("化学/有機") names it in the app.

    /// The directory of a folder that is there ("" is the top).
    func existingDirectory(_ folder: String) throws -> URL {
        let url = directory(folder)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw NoteFileError.io("フォルダ「\(folder)」が見つかりません")
        }
        return url
    }

    /// The folder at `path`, as last read.
    func folder(_ path: String) -> Folder? { listing.folder(path) }

    /// A new folder in `parent` ("化学 2" when the name is taken there).
    @discardableResult
    func createFolder(named name: String, in parent: String = "") throws -> URL {
        let directory = try existingDirectory(parent)
        let target = directory.appendingPathComponent(Self.freeName(Self.sanitized(name, empty: "フォルダ"), in: directory, folder: true),
                                                      isDirectory: true)
        var coordinationError: NSError?
        var createError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: [], error: &coordinationError) { url in
            do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) } catch { createError = error }
        }
        if let error = coordinationError ?? createError { throw error }
        changed(at: [target])
        return target
    }

    /// The open notes at `url` (a note) or inside it (a folder).
    func openDocuments(inside url: URL) -> [NoteDocument] {
        let top = Self.key(url)
        return openNotes.values.map(\.document).filter {
            let key = Self.key($0.url)
            return key == top || key.hasPrefix(top + "/")
        }
    }

    /// Where a folder (or note) goes: renamed in its place.
    private func renamedFolderURL(_ url: URL, to name: String) -> URL {
        let parent = url.deletingLastPathComponent()
        return parent.appendingPathComponent(Self.freeName(Self.sanitized(name, empty: "フォルダ"), in: parent, folder: true, excluding: url),
                                             isDirectory: true)
    }

    /// Where a note or folder goes when moved into `directory` (its name, a number after it when
    /// taken there). A folder never goes into itself or into a folder inside it.
    func movedURL(_ url: URL, into directory: URL) throws -> URL {
        if Self.key(url.deletingLastPathComponent()) == Self.key(directory) { return url }
        guard url.pathExtension == NoteFormat.fileExtension else {
            let key = Self.key(url), destination = Self.key(directory)
            guard destination != key, !destination.hasPrefix(key + "/") else {
                throw NoteFileError.io("フォルダを、そのフォルダ自身やその中のフォルダには移動できません")
            }
            return directory.appendingPathComponent(Self.freeName(url.lastPathComponent, in: directory, folder: true), isDirectory: true)
        }
        return uniqueURL(for: url.deletingPathExtension().lastPathComponent, in: directory)
    }

    /// Moves a note or folder (coordinated). A note given another name ("化学 2") keeps that name
    /// inside too when it is not open (an open one is told by `followMove`).
    func moveItem(_ url: URL, to target: URL) throws {
        guard Self.key(url) != Self.key(target) else { return }
        let isNote = url.pathExtension == NoteFormat.fileExtension
        let newName = target.deletingPathExtension().lastPathComponent
        if isNote, newName != url.deletingPathExtension().lastPathComponent, openDocument(at: url) == nil,
           var toc = try? NoteFileStore.readTOC(at: url) {
            toc.title = newName
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: url.appendingPathComponent(NoteFormat.tocFile))
        }
        var coordinationError: NSError?
        var moveError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: target, options: .forReplacing,
                               error: &coordinationError) { from, to in
            do {
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            } catch {
                moveError = error
            }
        }
        if let error = coordinationError ?? moveError { throw error }
    }

    /// The open notes that were at or inside `from` are at `to` now (later saves go there).
    func followMove(_ documents: [NoteDocument], from: URL, to: URL) {
        let old = Self.key(from)
        for document in documents {
            let key = Self.key(document.url)
            let rest = String(key.dropFirst(old.count))
            let moved = rest.isEmpty ? to : URL(fileURLWithPath: Self.key(to) + rest, isDirectory: true)
            document.moved(to: moved)
            if rest.isEmpty { document.setTitle(moved.deletingPathExtension().lastPathComponent) }
        }
    }

    /// Renames a folder in its place, now (tests and background work). Open notes in it follow.
    @discardableResult
    func renameFolder(_ url: URL, to name: String) throws -> URL {
        try relocateNow(url) { self.renamedFolderURL(url, to: name) }
    }

    /// Moves a note or folder into `folder`, now (tests and background work).
    @discardableResult
    func move(_ url: URL, into folder: String) throws -> URL {
        let directory = try existingDirectory(folder)
        return try relocateNow(url) { try self.movedURL(url, into: directory) }
    }

    private func relocateNow(_ url: URL, target: () throws -> URL) throws -> URL {
        let open = openDocuments(inside: url)
        if !open.isEmpty { NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil) }
        for document in open { try document.saveNow() }
        NoteDocument.saveQueue.sync {}
        let destination = try target()
        try moveItem(url, to: destination)
        followMove(open, from: url, to: destination)
        changed(at: [url, destination])
        return destination
    }

    /// Saves each open note at or inside `url`, then `then` (main thread).
    func saveOpen(inside url: URL, then: @escaping ([NoteDocument]) -> Void) {
        let open = openDocuments(inside: url)
        if !open.isEmpty { NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil) }
        func next(_ rest: ArraySlice<NoteDocument>) {
            guard let document = rest.first else { return then(open) }
            document.save { next(rest.dropFirst()) }
        }
        next(open[...])
    }

    /// Moves in the background after the open notes in it are saved; they follow it.
    private func relocate(_ url: URL, target: @escaping () throws -> URL, done: @escaping (Result<URL, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        saveOpen(inside: url) { open in
            self.inBackground({ () throws -> URL in
                let destination = try target()
                try self.moveItem(url, to: destination)
                return destination
            }, done: { result in
                if case .success(let destination) = result {
                    self.followMove(open, from: url, to: destination)
                    if !open.isEmpty { open.forEach { $0.save() } }
                    self.changed(at: [url, destination])
                }
                done(result)
            })
        }
    }

    func createFolder(named name: String, in parent: String = "", done: @escaping (Result<URL, Error>) -> Void) {
        changing({ try self.createFolder(named: name, in: parent) }, done: done)
    }

    func renameFolder(_ url: URL, to name: String, done: @escaping (Result<URL, Error>) -> Void) {
        relocate(url, target: { self.renamedFolderURL(url, to: name) }, done: done)
    }

    /// Moves a note or folder into `folder` (dragged onto it).
    func move(_ url: URL, into folder: String, done: @escaping (Result<URL, Error>) -> Void) {
        relocate(url, target: { try self.movedURL(url, into: self.existingDirectory(folder)) }, done: done)
    }

    /// Moves a folder, with everything in it, to "Recently Deleted" (the caller closes the tabs
    /// of the notes in it first), now.
    func deleteFolder(_ url: URL) throws {
        for document in openDocuments(inside: url) {
            try? document.saveNow()
            document.isDeleted = true
            document.stopPresenting()
            openNotes[document.id] = nil
        }
        NoteDocument.saveQueue.sync {}
        try moveToTrash(url, isFolder: true)
        changed(at: [url])
    }

    func deleteFolder(_ url: URL, done: @escaping (Result<Void, Error>) -> Void) {
        guard !policy.readOnly else { return done(.failure(NoteFileError.io("この端末では見るだけです"))) }
        saveOpen(inside: url) { open in
            for document in open {
                document.isDeleted = true
                document.stopPresenting()
                self.openNotes[document.id] = nil
            }
            self.inBackground({ try self.moveToTrash(url, isFolder: true) }, done: { result in
                self.changed(at: [url])
                done(result)
            })
        }
    }

    // MARK: - Imports built in a hidden folder

    static let stagingPrefix = ".flownote-import-"

    /// A hidden folder in the library where a whole import is built before it shows: a crash
    /// leaves nothing half made in the list (`removeStaging` clears what is left at the next start).
    func makeStaging() throws -> URL {
        let name = "\(Self.stagingPrefix)\(UUID().uuidString)"
        stagingLock.lock()
        ownStaging.insert(name)
        stagingLock.unlock()
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Imports this library started: never cleared as left over (an import can start before the
    /// clearing at launch has run, e.g. a zip that opened the app).
    private var ownStaging = Set<String>()
    private let stagingLock = NSLock()

    /// Clears imports a crash left half made (not the ones `library` is making).
    private static func removeStaging(in root: URL, keeping library: NoteLibrary?) {
        let fm = FileManager.default
        var own = Set<String>()
        if let library {
            library.stagingLock.lock()
            own = library.ownStaging
            library.stagingLock.unlock()
        }
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(stagingPrefix) && !own.contains(name) {
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// Moves everything built in `staging` into `folder` (each under a free name there), then
    /// removes `staging`. On the save queue, so no save runs meanwhile (a background thread in
    /// the app; tests call it on the main thread).
    func adoptStaged(_ staging: URL, into folder: String) throws -> [URL] {
        var moved: [URL] = []
        var failure: Error?
        NoteDocument.saveQueue.sync {
            do {
                let directory = try existingDirectory(folder)
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).sorted()
                for name in names where !name.hasPrefix(".") {
                    let item = staging.appendingPathComponent(name)
                    let isNote = name.hasSuffix(".\(NoteFormat.fileExtension)")
                    let target = isNote ? uniqueURL(for: String(name.dropLast(NoteFormat.fileExtension.count + 1)), in: directory)
                        : directory.appendingPathComponent(Self.freeName(name, in: directory, folder: true), isDirectory: true)
                    try moveItem(item, to: target)
                    moved.append(target)
                }
            } catch {
                failure = error
            }
            try? FileManager.default.removeItem(at: staging)
        }
        changed(at: moved.isEmpty ? [] : [moved[0]])
        if let failure { throw failure }
        return moved
    }

    /// Watches the folders too (the Files app changes what is in them). On the list queue.
    private func watchFolders(_ folders: [Folder]) {
        let wanted = Set(folders.prefix(Self.mostWatched).map { Self.key($0.url) })
        for (key, source) in folderWatchers where !wanted.contains(key) {
            source.cancel()
            folderWatchers[key] = nil
        }
        for folder in folders.prefix(Self.mostWatched) { watchFolder(folder.url, isTop: false) }
    }

    /// Folders watched at most (each keeps a file open).
    static let mostWatched = 256

    /// One folder watched from now on (if it is not, and there is room). On the list queue.
    private func watchFolder(_ url: URL, isTop: Bool) {
        let key = Self.key(url)
        guard !isTop, folderWatchers[key] == nil, folderWatchers.count < Self.mostWatched, let path = folderPath(of: url) else { return }
        let fd = Darwin.open(key, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in self?.changed(in: path) }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        folderWatchers[key] = source
    }
}

extension TemplateLibrary {
    static var builtInPlain: NoteTemplate {
        NoteTemplate(id: builtIn[0].id, name: builtIn[0].name, paper: .plain, source: builtIn[0].id)
    }
}
