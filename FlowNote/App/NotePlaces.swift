import UIKit

/// Where each note was last looked at (by the note's id): a note opened again in a new tab starts
/// there. Kept in one small file of the app's own, never in the note or in iCloud. Only set as a
/// note is left, and written then, in the background; a file that is missing or cannot be read
/// means no places.
final class NotePlaces {
    static let shared = NotePlaces(file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NotePlaces.json"))

    private struct Place: Codable {
        var state: NoteViewState
        /// When the note was last looked at there.
        var seen: Date
    }

    private let file: URL
    private let queue = DispatchQueue(label: "flownote.places", qos: .utility)
    private let loaded = DispatchGroup()
    private let lock = NSLock()
    private var places: [String: Place] = [:]
    private var changed = false
    private var tidied = false

    init(file: URL) {
        self.file = file
        loaded.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Place].self, from: $0) } ?? [:]
            locked { places = kept }
            loaded.leave()
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func place(of note: UUID) -> NoteViewState? {
        loaded.wait()
        return locked { places[note.uuidString]?.state }
    }

    func seen(_ note: UUID) -> Date? {
        loaded.wait()
        return locked { places[note.uuidString]?.seen }
    }

    /// The note was looked at here, last at `seen`; another tab or window that showed it later stays.
    func set(_ state: NoteViewState, of note: UUID, seen: Date) {
        loaded.wait()
        locked {
            if let old = places[note.uuidString], old.seen > seen, old.seen <= Date() { return }
            places[note.uuidString] = Place(state: state, seen: seen)
            changed = true
        }
    }

    /// For a note nothing is known of yet (a tab from before places were kept).
    func setFirst(_ state: NoteViewState, of note: UUID) {
        if place(of: note) == nil { set(state, of: note, seen: Date()) }
    }

    /// Writes what changed, in the background (also while the app goes there).
    func save() {
        guard locked({ changed }) else { return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "NotePlaces")
        queue.async { [self] in
            let now: [String: Place] = locked {
                changed = false
                return places
            }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(now).write(to: file, options: .atomic)
            } catch {
                locked { changed = true }
            }
            DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) }
        }
    }

    /// Once a run, after the whole library was looked over: places of notes that are nowhere any
    /// more (nor in the trash) and were not looked at for 30 days go (written with the next save).
    /// Nothing goes while a note of the library is known only by its name.
    func tidy(_ library: NoteLibrary) {
        let entries = library.entries
        guard !tidied, library.isFresh, !entries.isEmpty, entries.allSatisfy({ $0.id != nil }) else { return }
        tidied = true
        let here = Set(entries.compactMap { $0.id?.uuidString }), limit = Date(timeIntervalSinceNow: -30 * 86_400)
        loaded.wait()
        let gone = locked { places.filter { $0.value.seen < limit && !here.contains($0.key) }.map(\.key) }
        guard !gone.isEmpty else { return }
        library.trashed { [self] trash in
            queue.async { [self] in
                let kept = Set(trash.flatMap { NoteLibrary.noteIDs(in: $0.note) }.map(\.uuidString))
                locked {
                    for id in gone where !kept.contains(id) && (places[id].map { $0.seen < limit } ?? false) {
                        places[id] = nil
                        changed = true
                    }
                }
            }
        }
    }
}
