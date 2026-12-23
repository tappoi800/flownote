import Foundation

/// One export under way: how far it is (over everything it makes), the way to stop it, and the
/// folder all its files are made in. Worked on in the background, looked at by the screen a few
/// times a second.
final class ExportJob {
    /// Stopped by the person: not an error to show.
    struct Cancelled: Error {}

    struct State: Equatable {
        /// 0...1, never less than before; 1 only once everything is made.
        var fraction = 0.0
        /// The note being made (from 0), of how many, and its name.
        var note = 0
        var notes = 1
        var title = ""
        /// The notes are made, the one zip of them is being written.
        var isPacking = false
    }

    let folder: URL
    private let lock = NSLock()
    private var now = State()
    private var stopped = false
    /// Each note's share of the whole (by its pages), then the zip's.
    private var shares: [Double] = [1]
    private var current = 0
    /// Tests: told every change, on the thread it is made on.
    var onChange: ((State) -> Void)?

    init(in directory: URL = FileManager.default.temporaryDirectory) {
        folder = directory.appendingPathComponent("export-\(UUID().uuidString)")
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var state: State { locked { now } }
    var isCancelled: Bool { locked { stopped } }

    func cancel() { locked { stopped = true } }

    /// Between two pages or files: throws when the export was stopped.
    func check() throws {
        if isCancelled { throw Cancelled() }
    }

    /// The notes to make, by their pages, and the part of the whole the zip of them takes.
    func plan(pages: [Int], packing: Double) {
        let weights = pages.map { Double(max($0, 1)) }, all = max(weights.reduce(0, +), 1)
        locked {
            shares = weights.map { $0 / all * (1 - packing) } + [packing]
            now.notes = pages.count
        }
    }

    func begin(_ note: Int, title: String) {
        locked {
            current = note
            now.note = note
            now.title = title
        }
        onChange?(state)
    }

    func beginPacking() {
        locked {
            current = shares.count - 1
            now.isPacking = true
        }
        onChange?(state)
    }

    /// How much of the note (or the zip) being made is done, 0...1.
    func advance(_ part: Double) {
        locked {
            guard shares.indices.contains(current) else { return }
            let done = shares[..<current].reduce(0, +) + shares[current] * min(max(part, 0), 1)
            now.fraction = max(now.fraction, min(done, 0.99))
        }
        onChange?(state)
    }

    /// Everything is made.
    func finish() {
        locked { now.fraction = 1 }
        onChange?(state)
    }

    /// Deletes everything made (off the main thread: it may be a lot).
    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    /// The error to show: a full disk said plainly.
    static func plain(_ error: Error) -> Error {
        isFull(error) ? NoteFileError.io("空き容量が足りません。空きを増やしてから、もう一度書き出してください") : error
    }

    private static func isFull(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) || error.code == Int(EDQUOT) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isFull) ?? false
    }
}
