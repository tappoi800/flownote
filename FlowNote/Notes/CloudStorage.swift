import CryptoKit
import Foundation
import UIKit

/// Where the notes live.
///
/// - iCloud Drive is on: FlowNote's iCloud container. Notes are in its `Documents` folder, which
///   the Files app shows as "iCloud Drive > FlowNote"; "Recently Deleted" is next to it (synced,
///   not shown in the Files app).
/// - iCloud Drive is off (or not signed in): this device, as before (`Documents`, shown as
///   "On My iPad > FlowNote"). When iCloud Drive is turned on later, the notes are moved there the
///   next time the app starts (`CloudMigration`).
/// - iPhone: viewing only (nothing is written to the note folders, see `StoragePolicy`).
///
/// Looking up the container can take a while (the first time especially), so it is never done
/// on the main thread: the library shows once it is known.
final class CloudStorage {
    static let containerID = "iCloud.com.tappoi800.flownote"
    static let shared = CloudStorage()

    struct Location: Equatable {
        let root: URL
        let trash: URL
        let isCloud: Bool
    }

    static var local: Location {
        let fm = FileManager.default
        return Location(root: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                        trash: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                            .appendingPathComponent("Recently Deleted"),
                        isCloud: false)
    }

    /// Viewing only (iPhone): nothing is written to the note folders.
    static var viewingOnly: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// "このiPad" or "このiPhone" (where the notes are when iCloud Drive is off).
    static var deviceName: String { UIDevice.current.userInterfaceIdiom == .phone ? "このiPhone" : "このiPad" }

    private(set) var location: Location?
    private var waiters: [(Location) -> Void] = []
    private var looking = false
    /// Notes being moved from this device to iCloud Drive (the library says so meanwhile).
    private(set) var migrating = false

    /// The library's place, found once per app run (main thread; the lookup and the move of
    /// notes kept on this device run in the background). `ready` runs when the library can be
    /// used.
    func prepare(_ ready: @escaping (Location) -> Void) {
        if let location { return ready(location) }
        waiters.append(ready)
        guard !looking else { return }
        looking = true
        let viewingOnly = Self.viewingOnly
        // Not signed in to iCloud (or iCloud Drive off): no need to look further.
        guard FileManager.default.ubiquityIdentityToken != nil else { return settle(Self.local, viewingOnly: viewingOnly) }
        DispatchQueue.global(qos: .userInitiated).async {
            let container = FileManager.default.url(forUbiquityContainerIdentifier: Self.containerID)
            DispatchQueue.main.async {
                guard let container else { return self.settle(Self.local, viewingOnly: viewingOnly) }
                let cloud = Location(root: container.appendingPathComponent("Documents"),
                                     trash: container.appendingPathComponent("Recently Deleted"), isCloud: true)
                self.settle(cloud, viewingOnly: viewingOnly)
            }
        }
    }

    private func settle(_ location: Location, viewingOnly: Bool) {
        var policy = StoragePolicy()
        policy.shared = location.isCloud
        policy.readOnly = viewingOnly
        let finish = {
            NoteLibrary.shared.use(root: location.root, trash: location.trash, policy: policy)
            self.location = location
            if location.isCloud { CloudWatcher.shared.start() }
            let waiting = self.waiters
            self.waiters.removeAll()
            waiting.forEach { $0(location) }
        }
        guard location.isCloud, !viewingOnly else { return finish() }
        // Notes kept on this device move to iCloud Drive first (copied, checked, then the
        // originals are kept as a backup on this device).
        migrating = true
        NotificationCenter.default.post(name: .flowNoteStorageChanged, object: nil)
        CloudMigration.run(from: Self.local, to: location, device: policy.device) { _ in
            self.migrating = false
            finish()
            NotificationCenter.default.post(name: .flowNoteStorageChanged, object: nil)
        }
    }
}

extension Notification.Name {
    /// Where the notes are, or whether they are being moved, changed.
    static let flowNoteStorageChanged = Notification.Name("FlowNoteStorageChanged")
}

/// Moves notes from this device into iCloud Drive without ever risking them:
/// 1. the note is copied into iCloud Drive (a coordinated write);
/// 2. the copy is checked against the original: every file there, with the same contents
///    (SHA-256), and its table of contents readable;
/// 3. only then is the original moved into a backup folder on this device ("Moved to iCloud"),
///    where it stays 30 days.
/// A note that fails at any step stays where it was and is tried again the next time. A copy
/// already in iCloud Drive from an earlier, interrupted run (same note id, same contents) is not
/// copied twice. "Recently Deleted" notes move the same way.
enum CloudMigration {
    struct Summary: Equatable {
        var moved = 0
        var failed = 0
    }

    static let backupDays: Double = 30

    static var backupRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Moved to iCloud")
    }

    /// Runs on the save queue (nothing else writes notes meanwhile); `done` on the main thread.
    static func run(from local: CloudStorage.Location, to cloud: CloudStorage.Location, device: String,
                    backup: URL = backupRoot, now: Date = Date(), done: @escaping (Summary) -> Void) {
        NoteDocument.saveQueue.async(qos: .userInitiated) {
            let summary = moveAll(from: local, to: cloud, backup: backup, now: now)
            DispatchQueue.main.async { done(summary) }
        }
    }

    /// The work itself, on the calling thread (background, and tests).
    static func moveAll(from local: CloudStorage.Location, to cloud: CloudStorage.Location, backup: URL, now: Date) -> Summary {
        let fm = FileManager.default
        var summary = Summary()
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let backupFolder = backup.appendingPathComponent(stamp)
        try? fm.createDirectory(at: cloud.root, withIntermediateDirectories: true)
        try? fm.createDirectory(at: cloud.trash, withIntermediateDirectories: true)

        // Notes, in their folders: each folder is made in iCloud Drive (empty ones too), then
        // the notes in it are moved one by one. The folders left here are not deleted.
        func moveNotes(in directory: URL, to destination: URL, backup: URL, top: Bool) {
            let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
            for name in names {
                let source = directory.appendingPathComponent(name)
                if name.hasSuffix(".\(NoteFormat.fileExtension)") {
                    if moveOne(source, into: destination, keepName: false, backup: backup) {
                        summary.moved += 1
                    } else {
                        summary.failed += 1
                    }
                    continue
                }
                var isDirectory: ObjCBool = false
                guard NoteLibrary.isFolderName(name, atTop: top), fm.fileExists(atPath: source.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { continue }
                let folder = destination.appendingPathComponent(name, isDirectory: true)
                do {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                } catch {
                    summary.failed += 1
                    continue
                }
                moveNotes(in: source, to: folder, backup: backup.appendingPathComponent(name), top: false)
            }
        }
        moveNotes(in: local.root, to: cloud.root, backup: backupFolder.appendingPathComponent("Notes"), top: true)
        // Recently deleted: each in its own folder (with the time it was deleted).
        let deleted = ((try? fm.contentsOfDirectory(atPath: local.trash.path)) ?? []).filter { !$0.hasPrefix(".") }
        for name in deleted {
            let source = local.trash.appendingPathComponent(name)
            if moveOne(source, into: cloud.trash, keepName: true, backup: backupFolder.appendingPathComponent("Recently Deleted")) {
                summary.moved += 1
            } else {
                summary.failed += 1
            }
        }
        purgeBackups(backup, now: now)
        return summary
    }

    /// Copies, checks, then puts the original into the backup. True when the note is in iCloud
    /// Drive and checked.
    private static func moveOne(_ source: URL, into folder: URL, keepName: Bool, backup: URL) -> Bool {
        let fm = FileManager.default
        guard let original = try? manifest(of: source) else { return false }
        // Already copied by an earlier run (same contents under the same name)?
        var target = folder.appendingPathComponent(source.lastPathComponent)
        let alreadyThere = NoteFileStore.exists(target) && (try? coordinatedManifest(of: target)) == original
        if !alreadyThere {
            if NoteFileStore.exists(target) {
                guard !keepName else { return false }  // a different item with this name: leave both alone
                target = uniqueTarget(for: source, in: folder)
            }
            var copyError: Error?
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
                do { try fm.copyItem(at: source, to: url) } catch { copyError = error }
            }
            guard coordinationError == nil, copyError == nil else {
                try? fm.removeItem(at: target)
                return false
            }
            guard (try? coordinatedManifest(of: target)) == original else {
                // The copy is not the same: it goes, the original stays.
                NSFileCoordinator().coordinate(writingItemAt: target, options: .forDeleting, error: nil) { url in
                    try? fm.removeItem(at: url)
                }
                return false
            }
        }
        // Checked: the original goes to the backup on this device (never deleted here).
        try? fm.createDirectory(at: backup, withIntermediateDirectories: true)
        var kept = backup.appendingPathComponent(source.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: kept.path) {
            kept = backup.appendingPathComponent("\(n) \(source.lastPathComponent)")
            n += 1
        }
        return (try? fm.moveItem(at: source, to: kept)) != nil
    }

    private static func uniqueTarget(for source: URL, in folder: URL) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var n = 2
        var candidate = folder.appendingPathComponent("\(base) \(n).\(ext)")
        while NoteFileStore.exists(candidate) {
            n += 1
            candidate = folder.appendingPathComponent("\(base) \(n).\(ext)")
        }
        return candidate
    }

    /// Every file of a note (relative path -> SHA-256), the table of contents read once to make
    /// sure it is a note. Temporary files of interrupted saves are left out.
    static func manifest(of item: URL) throws -> [String: String] {
        let fm = FileManager.default
        var result: [String: String] = [:]
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: item.path, isDirectory: &isDirectory) else { throw NoteFileError.io("ありません") }
        guard isDirectory.boolValue else {
            result[""] = sha(try Data(contentsOf: item))
            return result
        }
        let base = item.standardizedFileURL.path
        guard let walker = fm.enumerator(at: item, includingPropertiesForKeys: [.isRegularFileKey]) else { throw NoteFileError.io("読めません") }
        for case let file as URL in walker {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  !file.lastPathComponent.contains(".tmp-") else { continue }
            let relative = String(file.standardizedFileURL.path.dropFirst(base.count))
            result[relative] = sha(try Data(contentsOf: file))
        }
        if item.pathExtension == NoteFormat.fileExtension {
            _ = try NoteFileStore.readTOC(at: item)
        }
        return result
    }

    /// The same, read with file coordination (the copy in iCloud Drive).
    private static func coordinatedManifest(of item: URL) throws -> [String: String] {
        var result: Result<[String: String], Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: item, options: [], error: &coordinationError) { url in
            result = Result { try manifest(of: url) }
        }
        if let coordinationError { throw coordinationError }
        return try result!.get()
    }

    private static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Backups older than 30 days go.
    static func purgeBackups(_ backup: URL, now: Date) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: backup.path)) ?? [] {
            let folder = backup.appendingPathComponent(name)
            let made = (try? fm.attributesOfItem(atPath: folder.path)[.creationDate]) as? Date
            if let made, now.timeIntervalSince(made) > backupDays * 86_400 {
                try? fm.removeItem(at: folder)
            }
        }
    }
}

// MARK: - "Keep Downloaded"

extension CloudStorage {
    static let keepDownloadedShownKey = "FlowNote.keepDownloadedGuideShown"

    /// How to keep the notes on this device (there is no way for an app to set it).
    static func keepDownloadedGuide() -> UIAlertController {
        let alert = UIAlertController(
            title: "ノートをこの端末に置いたままにする",
            message: """
            iPadの空きが少なくなると、iOSはiCloud Driveのファイルの中身をこの端末から消すことがあります（iCloudには残ります）。そうなると、ノートを開くときに読み込みを待つことになります。

            防ぐには、「ファイル」アプリで次のように設定してください。
            1. 「ファイル」アプリを開き、「iCloud Drive」を選ぶ
            2. 「FlowNote」フォルダを長押しする
            3. 「ダウンロードを保持」を選ぶ
            """,
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        return alert
    }

    /// The first time the notes are in iCloud Drive (iPad), the guide is shown once.
    static func showKeepDownloadedGuideOnce(from controller: UIViewController) {
        guard shared.location?.isCloud == true, !viewingOnly,
              !UserDefaults.standard.bool(forKey: keepDownloadedShownKey) else { return }
        UserDefaults.standard.set(true, forKey: keepDownloadedShownKey)
        controller.present(keepDownloadedGuide(), animated: true)
    }
}

// MARK: - Watching iCloud Drive

/// Watches FlowNote's iCloud Drive folder: notes another device added, changed, renamed or
/// deleted. What iCloud says of each note is gone through on a background queue; it only decides
/// which notes' files are looked at again, never whether a file is there.
final class CloudWatcher: NSObject {
    static let shared = CloudWatcher()

    private var query: NSMetadataQuery?
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "flownote.cloud-watcher"
        queue.qualityOfService = .utility
        return queue
    }()
    private var tokens: [NSObjectProtocol] = []
    /// What iCloud last said of each note (the query's queue).
    private var known: [String: Item] = [:]
    /// The first word on every note was gone through (the query's queue).
    private var isGathered = false
    /// The first going through, where it was left off (a touch), by place in the query's results.
    private var gathering: (next: Int, items: [String: Item])?

    /// What decides whether a note is looked at again.
    struct Item: Codable, Equatable {
        /// The files on this device: iCloud's word for how new they are, when they changed, their size.
        var here: String?
        var changed: Date?
        var size: Int64?
        var uploading: Bool

        /// The note's files on this device may be different now. (Its upload going on, or ending,
        /// changes nothing here: with thousands of notes on their way up that comes all the time.)
        func isNews(after old: Item?) -> Bool {
            guard let old else { return true }
            return here != old.here || changed != old.changed || size != old.size
        }
    }

    /// iCloud's first word in a run, against what was kept of its last one and the notes the
    /// library knows (by `NoteLibrary.key`): the notes to look at — new here, gone, or changed since.
    /// Hearing of a note that is known and as it was is no news.
    /// `unread`: known only by their names (not on this device when they were looked at).
    static func firstNews(_ now: [String: Item], kept: [String: Item], listed: Set<String>, unread: Set<String> = []) -> Set<String> {
        // (Nothing at all: iCloud is not ready, not a library emptied.)
        guard !now.isEmpty else { return [] }
        var news = unread
        for (key, item) in now {
            if let old = kept[key] {
                if item.here != old.here || item.changed != old.changed || item.size != old.size || !listed.contains(key) { news.insert(key) }
            } else if !listed.contains(key) {
                news.insert(key)
            }
        }
        // Known, and iCloud does not have it: moved or deleted elsewhere (or only not sent yet).
        news.formUnion(listed.subtracting(now.keys))
        return news
    }

    /// Main thread, when the notes' place is known: iCloud is asked once the first screen is there
    /// and still (the notes on this device are shown meanwhile, and a note opened is looked at by
    /// itself).
    func start() {
        guard query == nil else { return }
        BackgroundWork.shared.add(.cloudCheck, .init(quiet: { 2 }, allowed: { [weak self] in self.map { $0.query == nil || $0.hasAnswer } ?? false }, run: { [weak self] turn, done in
            guard let self else { return done(true) }
            self.goOnGathering(turn, done)
        }))
    }

    /// The query is made; it says when its first gathering is over.
    private func ask() {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*.\(NoteFormat.fileExtension)")
        query.operationQueue = queue
        tokens.append(NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: queue) { [weak self] _ in
            query.disableUpdates()  // (until all of it was gone through)
            DispatchQueue.main.async { self?.hasAnswer = true }
        })
        tokens.append(NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidUpdate, object: query, queue: queue) { [weak self] note in
            self?.updated(query, note.userInfo ?? [:])
        })
        self.query = query
        query.start()
    }
    private var hasAnswer = false {
        didSet { BackgroundWork.shared.look() }
    }

    /// iCloud's first word on every note, a note at a time; a touch leaves it off, and it goes on.
    private func goOnGathering(_ turn: BackgroundWork.Turn, _ done: @escaping (Bool) -> Void) {
        guard let query else {
            ask()
            return done(false)
        }
        guard hasAnswer else { return done(false) }
        let library = NoteLibrary.shared, listed = Set(library.entries.map(\.key)), root = library.root
        let unread = Set(library.entries.filter { $0.id == nil }.map(\.key))
        queue.addOperation { [weak self] in
            guard let self else { return DispatchQueue.main.async { done(true) } }
            var (next, items) = self.gathering ?? (0, [:])
            while next < query.resultCount, turn.mayGoOn {
                if let item = query.result(at: next) as? NSMetadataItem, let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL {
                    items[NoteLibrary.key(url)] = Self.item(item)
                }
                next += 1
            }
            guard next >= query.resultCount else {
                self.gathering = (next, items)
                return DispatchQueue.main.async { done(false) }
            }
            self.gathering = nil
            self.isGathered = true
            self.known = items
            let news = Self.firstNews(items, kept: Self.kept(root), listed: listed, unread: unread)
            Self.keep(items, root)
            query.enableUpdates()
            DispatchQueue.main.async {
                self.tell(news)
                done(true)
            }
        }
    }

    /// iCloud has news of some notes (the query's queue).
    private func updated(_ query: NSMetadataQuery, _ info: [AnyHashable: Any]) {
        guard isGathered else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        func items(_ key: String) -> [NSMetadataItem] { info[key] as? [NSMetadataItem] ?? [] }
        func place(_ item: NSMetadataItem) -> URL? { item.value(forAttribute: NSMetadataItemURLKey) as? URL }
        var news = Set<String>()
        for item in items(NSMetadataQueryUpdateAddedItemsKey) + items(NSMetadataQueryUpdateChangedItemsKey) {
            guard let url = place(item) else { continue }
            let key = NoteLibrary.key(url), told = Self.item(item)
            if told.isNews(after: known[key]) { news.insert(key) }
            known[key] = told
        }
        for item in items(NSMetadataQueryUpdateRemovedItemsKey) {
            if let url = place(item), known.removeValue(forKey: NoteLibrary.key(url)) != nil { news.insert(NoteLibrary.key(url)) }
        }
        // A note renamed comes as a changed one with another place: its old place goes.
        if !news.isEmpty, known.count != query.resultCount {
            let there = Set(query.results.compactMap { ($0 as? NSMetadataItem).flatMap(place).map(NoteLibrary.key) })
            for key in known.keys where !there.contains(key) {
                known[key] = nil
                news.insert(key)
            }
        }
        guard !news.isEmpty else { return }
        keepSoon()
        DispatchQueue.main.async { self.tell(news) }
    }

    /// Main thread: only these notes are looked at; the open ones among them look at storage again
    /// (in the background).
    private func tell(_ news: Set<String>) {
        guard !news.isEmpty else { return }
        let library = NoteLibrary.shared
        for open in library.openNotes.values where news.contains(NoteLibrary.key(open.document.url)) { open.document.storageChanged() }
        library.notesChanged(keys: news)
    }

    // MARK: Kept between runs (Library/Caches; it can be deleted)

    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("LibraryCloud.json")

    static func keep(_ items: [String: Item], _ root: URL, in file: URL = file) {
        let top = NoteLibrary.key(root) + "/"
        let places = Dictionary(items.compactMap { key, item in key.hasPrefix(top) ? (String(key.dropFirst(top.count)), item) : nil }, uniquingKeysWith: { a, _ in a })
        if let data = try? JSONEncoder().encode(places) { try? data.write(to: file, options: .atomic) }
    }

    static func kept(_ root: URL, in file: URL = file) -> [String: Item] {
        guard let data = try? Data(contentsOf: file), let places = try? JSONDecoder().decode([String: Item].self, from: data) else { return [:] }
        let top = NoteLibrary.key(root) + "/"
        return Dictionary(places.map { (top + $0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    private var keepAsked = false
    /// On the query's queue: a little later, once for news that comes one after another.
    private func keepSoon() {
        guard !keepAsked else { return }
        keepAsked = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.queue.addOperation {
                guard let self else { return }
                self.keepAsked = false
                Self.keep(self.known, NoteLibrary.shared.root)
            }
        }
    }

    private static func item(_ item: NSMetadataItem) -> Item {
        let values = item.values(forAttributes: [NSMetadataUbiquitousItemDownloadingStatusKey, NSMetadataItemFSContentChangeDateKey, NSMetadataItemFSSizeKey,
                                                 NSMetadataUbiquitousItemIsUploadingKey]) ?? [:]
        return Item(here: values[NSMetadataUbiquitousItemDownloadingStatusKey] as? String, changed: values[NSMetadataItemFSContentChangeDateKey] as? Date,
                    size: (values[NSMetadataItemFSSizeKey] as? NSNumber)?.int64Value, uploading: values[NSMetadataUbiquitousItemIsUploadingKey] as? Bool ?? false)
    }
}
