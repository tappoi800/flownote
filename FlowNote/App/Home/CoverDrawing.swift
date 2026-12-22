import UIKit

/// Covers for notes that have none yet (brought in and never opened: a note's cover is drawn when
/// it is saved). First the notes on the screen, once nothing is touched; the others only as the
/// left-over handwriting is read (charging and untouched for a while, or by iOS while charging
/// unused; not when hot or in Low Power Mode). One at a time; a touch stops even the one being
/// drawn, and what is not drawn is drawn another time, in a later run of the app too. Main thread.
final class CoverDrawing {
    static let shared = CoverDrawing()

    /// The notes shown now without a cover (how many cells show each), the first shown first.
    private var shown: [String: (entry: NoteLibrary.Entry, count: Int, order: Int)] = [:]
    private var order = 0
    /// Notes whose cover could not be drawn (nothing to draw it from): not again in this run.
    private var failed = Set<String>()
    private static let queue = DispatchQueue(label: "flownote.cover-drawing", qos: .utility)
    /// Covers drawn in this run (tests, CI).
    private(set) var drawnForTesting = 0

    /// A cell shows a note without a cover; `letGo` when it does not any more.
    func want(_ entry: NoteLibrary.Entry) {
        guard entry.id != nil, !failed.contains(entry.key), !NoteLibrary.shared.policy.readOnly else { return }
        order += 1
        let before = shown[entry.key]
        shown[entry.key] = (entry, (before?.count ?? 0) + 1, before?.order ?? order)
        guard !BackgroundWork.shared.has(.visibleCovers) else { return BackgroundWork.shared.look() }
        BackgroundWork.shared.add(.visibleCovers, .init(quiet: { 1 }, allowed: { [weak self] in self?.shown.isEmpty == false }, run: { [weak self] turn, done in
            guard let self, let next = self.shown.values.min(by: { $0.order < $1.order })?.entry else { return done(true) }
            self.draw(next, turn) { done(self.shown.isEmpty) }
        }))
    }

    func letGo(_ key: String) {
        guard let now = shown[key] else { return }
        shown[key] = now.count > 1 ? (now.entry, now.count - 1, now.order) : nil
    }

    /// The covers left over, whenever the iPad allows big jobs.
    func drawTheRest() {
        BackgroundWork.shared.add(.leftCovers, .init(quiet: { HandwritingReader.longQuiet }, allowed: { [weak self] in
            BackgroundWork.shared.mayDoBigJobs() && self?.nextLeft() != nil
        }, run: { [weak self] turn, done in
            guard let self, let next = self.nextLeft() else { return done(false) }
            self.draw(next, turn) { done(false) }
        }))
    }

    private func nextLeft() -> NoteLibrary.Entry? {
        let library = NoteLibrary.shared
        guard !library.policy.readOnly else { return nil }  // (nothing is written when only viewing)
        return library.entries.first { $0.cover == nil && $0.id != nil && !failed.contains($0.key) && library.openDocument(at: $0.url) == nil }
    }

    var hasLeft: Bool { nextLeft() != nil }

    private func draw(_ entry: NoteLibrary.Entry, _ turn: BackgroundWork.Turn, _ then: @escaping () -> Void) {
        Self.queue.async {
            let made = autoreleasepool { WorkMeter.measure("a cover drawn") { NoteThumbnail.writeMissing(for: entry.url, mayGoOn: { turn.mayGoOn }) } }
            // (There already: drawn by a save meanwhile, or the list did not know of it.)
            let there = made || FileManager.default.fileExists(atPath: entry.thumbnailURL.path)
            if there { NoteLibrary.shared.coverDrawn(entry.url) }
            DispatchQueue.main.async {
                if there {
                    self.drawnForTesting += made ? 1 : 0
                    self.shown[entry.key] = nil
                } else if turn.mayGoOn {
                    self.failed.insert(entry.key)
                    self.shown[entry.key] = nil
                }
                then()
            }
        }
    }

    /// The iPad charging, unused (iOS's time for it): the covers left over, until `mayGoOn` says
    /// no. Off the main thread.
    static func drawAll(_ entries: [NoteLibrary.Entry], mayGoOn: () -> Bool) {
        for entry in entries where entry.cover == nil && entry.id != nil {
            guard mayGoOn(), BackgroundWork.isCoolEnough else { return }
            if autoreleasepool(invoking: { NoteThumbnail.writeMissing(for: entry.url, mayGoOn: mayGoOn) }) {
                NoteLibrary.shared.coverDrawn(entry.url)
            } else if mayGoOn() {
                DispatchQueue.main.async { shared.failed.insert(entry.key) }
            }
        }
    }
}
