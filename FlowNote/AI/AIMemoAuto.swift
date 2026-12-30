import UIKit

/// 自動でAIメモを作る: pages written or added on this device, and notes made or read in here, get
/// their memos by themselves — when the note is closed, or ten minutes after it was last written
/// in. Which pages are still to be done (ids only) is kept on this device. No band: what fails is
/// tried another time. Main thread.
final class AIMemoAuto {
    static let shared = AIMemoAuto()
    /// Posted (main thread) when what stops it changed.
    static let changed = Notification.Name("FlowNoteAIMemoAutoChanged")
    /// Read in at once, more pages than this: not made by themselves.
    static let mostPages = 300

    private static let onKey = "FlowNoteAI.autoMemos"
    private static let quiet: TimeInterval = 600
    private static let mostTries = 3

    /// The setting (on at first).
    var isOn: Bool {
        get { UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.onKey)
            isWanted = newValue
            if newValue {
                why = nil
                look(after: 3)
            } else {
                running?.cancel()
            }
        }
    }

    /// Why it stopped (the key, no credits); nil: it did not.
    private(set) var why: String? {
        didSet {
            if why != oldValue { NotificationCenter.default.post(name: Self.changed, object: nil) }
        }
    }

    private var hasBegun = false
    private var isWanted = true
    /// nil: not looked up yet.
    private var hasKey: Bool?
    /// Note → page → how often it failed.
    private var pending: [UUID: [UUID: Int]] = [:]
    /// A number that is new each time a page is marked: written on again while its memo is made,
    /// it stays marked.
    private var marks: [UUID: Int] = [:]
    private var lastMark = 0
    /// When a note was last written in (in this run of the app).
    private var written: [UUID: Date] = [:]
    /// Notes not in the library when their turn came.
    private var gone: [UUID: Int] = [:]
    private var running: Task<Void, Never>?
    private var work: AIMemoWork?
    private var wentBack = false
    private var notBefore = Date.distantPast
    private var timer: DispatchWorkItem?
    private var saving: DispatchWorkItem?

    var isRunning: Bool { running != nil }

    private let queue = DispatchQueue(label: "flownote.ai-auto", qos: .utility)
    private let place = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIMemoAuto/pages.json")

    /// When the app has started (not on the devices that only show notes).
    func begin() {
        guard !hasBegun, !CloudStorage.viewingOnly else { return }
        hasBegun = true
        isWanted = isOn
        let place = self.place
        queue.async {
            let read = (try? Data(contentsOf: place)).flatMap { try? JSONDecoder().decode([String: [String: Int]].self, from: $0) } ?? [:]
            DispatchQueue.main.async {
                for (note, pages) in read {
                    guard let id = UUID(uuidString: note) else { continue }
                    for (page, tries) in pages {
                        guard let page = UUID(uuidString: page), self.pending[id]?[page] == nil else { continue }
                        self.pending[id, default: [:]][page] = tries
                    }
                }
                self.look(after: 20)
            }
        }
        _ = NotificationCenter.default.addObserver(forName: AIKey.changed, object: nil, queue: .main) { [weak self] _ in
            self?.why = nil
            self?.lookForKey()
        }
        lookForKey()
        AIBackground.shared.look()
    }

    private func lookForKey() {
        queue.async {
            let isSet = AIKey.isSet
            DispatchQueue.main.async {
                self.hasKey = isSet
                if isSet { self.look(after: 5) }
            }
        }
    }

    // MARK: What is to be done

    /// Pages of an open note were written on, or added. (Called as the pen writes: only noted.)
    func mark(note: UUID, pages: [UUID]) {
        guard hasBegun, isWanted, hasKey != false, pages.count <= Self.mostPages else { return }
        written[note] = Date()
        var isNew = false
        for page in pages {
            lastMark += 1
            marks[page] = lastMark
            if pending[note]?[page] != 0 {
                pending[note, default: [:]][page] = 0
                isNew = true
            }
        }
        if isNew { save(after: 2) }
        if timer == nil { look(after: Self.quiet) }
    }

    /// Notes (or folders of them) were made or read in, together.
    func made(_ places: [URL]) {
        guard hasBegun, isWanted, hasKey != false, !places.isEmpty else { return }
        queue.async {
            var found: [(UUID, [UUID])] = []
            var pages = 0
            for url in places.flatMap(Self.notes) {
                guard let toc = try? NoteFileStore.readTOC(at: url) else { continue }
                pages += toc.pages.count
                if pages > Self.mostPages { return }
                found.append((toc.id, toc.pages.map(\.id)))
            }
            DispatchQueue.main.async { found.forEach { self.mark(note: $0.0, pages: $0.1) }; self.look(after: 5) }
        }
    }

    private static func notes(in url: URL) -> [URL] {
        if url.pathExtension == NoteFormat.fileExtension { return [url] }
        let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return inside.filter { $0.pathExtension == NoteFormat.fileExtension || $0.hasDirectoryPath }.flatMap(notes)
    }

    /// The last window let go of a note (its last save may still be on its way).
    func closed(_ note: UUID) {
        guard hasBegun, pending[note] != nil else { return }
        NoteDocument.saveQueue.async {
            DispatchQueue.main.async { self.look(after: 2) }
        }
    }

    private func save(after seconds: TimeInterval) {
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func saveNow() {
        saving?.cancel()
        saving = nil
        let all = pending, place = self.place
        queue.async {
            var written: [String: [String: Int]] = [:]
            for (note, pages) in all {
                written[note.uuidString] = Dictionary(pages.map { ($0.key.uuidString, $0.value) }, uniquingKeysWith: { a, _ in a })
            }
            var folder = place.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            if let data = try? JSONEncoder().encode(written) { try? data.write(to: place, options: .atomic) }
        }
    }

    // MARK: When

    /// Looks whether something can be begun, this much later (one look at a time: the earliest).
    private func look(after seconds: TimeInterval) {
        guard hasBegun else { return }
        let at = Date().addingTimeInterval(seconds)
        if timer != nil, let next = nextLook, next <= at { return }
        timer?.cancel()
        nextLook = at
        let work = DispatchWorkItem { [weak self] in
            self?.timer = nil
            self?.look()
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private var nextLook: Date?

    private func look() {
        guard isWanted, hasKey == true, why == nil, running == nil, !pending.isEmpty,
              UIApplication.shared.applicationState != .background else { return }
        let wait = notBefore.timeIntervalSinceNow
        guard wait <= 0 else { return look(after: wait) }
        // Not while anyone writes; after what was begun by hand.
        guard UserActivity.shared.idle >= 5 else { return look(after: 5) }
        guard !AIMemoMaker.shared.isWorking else { return look(after: 30) }
        let library = NoteLibrary.shared
        var items: [AIMemoWork.Item] = []
        var soonest: TimeInterval?
        for (note, pages) in pending {
            if library.openDocument(note) != nil, let last = written[note] {
                let left = Self.quiet + last.timeIntervalSinceNow
                if left > 0 {
                    soonest = min(soonest ?? left, left)
                    continue
                }
            }
            guard let url = library.url(of: note) else {
                // (Deleted; or not in the list yet.)
                if library.isFresh { gone[note, default: 0] += 1 }
                if gone[note, default: 0] > 3 { pending[note] = nil }
                continue
            }
            gone[note] = nil
            let title = library.openDocument(note)?.title ?? library.entry(note)?.title ?? ""
            items.append(AIMemoWork.Item(note: note, url: url, title: title, pages: pages.count, only: Set(pages.keys)))
        }
        guard !items.isEmpty else {
            if let soonest { look(after: soonest + 1) } else if !pending.isEmpty { look(after: Self.quiet) }
            return
        }
        run(items)
    }

    private func run(_ items: [AIMemoWork.Item]) {
        let taken = marks
        wentBack = false
        let title = "自動：" + (items.count == 1 ? items[0].title : "\(items.count)冊")
        let work = AIMemoWork(items, title: title, model: AISettings.memoModel, byHand: false) { note, page, isDone in
            DispatchQueue.main.async { AIMemoAuto.shared.did(note, page, isDone, taken[page]) }
        }
        self.work = work
        running = Task.detached(priority: .utility) {
            let end = await work.run { _ in }
            DispatchQueue.main.async { AIMemoAuto.shared.ended(end, items) }
        }
        AIBackground.shared.look()
    }

    private func did(_ note: UUID, _ page: UUID, _ isDone: Bool, _ taken: Int?) {
        guard let tries = pending[note]?[page], marks[page] == taken else { return }
        if isDone || tries + 1 >= Self.mostTries {
            pending[note]?[page] = nil
            marks[page] = nil
            if pending[note]?.isEmpty == true { pending[note] = nil }
        } else {
            pending[note]?[page] = tries + 1
        }
        save(after: 2)
    }

    private func ended(_ end: AIMemoWork.End, _ items: [AIMemoWork.Item]) {
        running = nil
        work = nil
        AIBackground.shared.look()
        if case .failed(let error) = end {
            switch error as? AIError {
            case .noKey?: hasKey = false
            case .badKey?, .noCredits?, .spendLimit?, .notAllowed?, .noModel?: why = error.localizedDescription
            default: break
            }
            let isActive = UIApplication.shared.applicationState == .active
            // (Broken off while the app was away: at once when it is back.)
            notBefore = wentBack && AIMemoMaker.isLine(error) ? .distantPast : Date().addingTimeInterval(Self.quiet)
            if isActive || !wentBack { look(after: 5) }
            return
        }
        // Something of it is left (it failed, or was written on meanwhile): not again at once.
        if items.contains(where: { $0.note.map { pending[$0] != nil } ?? false }) { notBefore = Date().addingTimeInterval(Self.quiet) }
        look(after: 5)
    }

    /// The API answered: what stopped it may be over.
    func worked() {
        guard why != nil else { return }
        why = nil
        notBefore = .distantPast
        look(after: 5)
    }

    func wentToBackground() {
        guard hasBegun else { return }
        if running != nil { wentBack = true }
        if let work { Task.detached { await work.goAway() } }
        if saving != nil { saveNow() }
    }

    func cameBack() {
        guard hasBegun else { return }
        if let work { Task.detached { await work.wake() } }
        lookForKey()
    }
}
