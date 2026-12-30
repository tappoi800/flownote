import Network
import UIKit

/// A place for only so many at once; the others wait in line. `most` is asked each time.
final class AIMemoSlots {
    fileprivate final class Waiter {
        let byHand: Bool
        var go: CheckedContinuation<Void, Error>?
        var isOver = false
        init(byHand: Bool) { self.byHand = byHand }
    }

    private let lock = NSLock()
    private let most: () -> Int
    /// Of those begun by themselves, at most.
    private let mostAuto: Int
    private var inside = 0
    private var insideAuto = 0
    private var waiting: [Waiter] = []

    init(mostAuto: Int = .max, most: @escaping () -> Int) {
        self.most = most
        self.mostAuto = mostAuto
    }

    func enter(byHand: Bool = true) async throws {
        let one = Waiter(byHand: byHand)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, Error>) in
                lock.lock()
                let over = one.isOver
                if !over {
                    one.go = go
                    waiting.append(one)
                }
                lock.unlock()
                if over { go.resume(throwing: CancellationError()) } else { letIn() }
            }
        } onCancel: {
            lock.lock()
            one.isOver = true
            let go = one.go
            one.go = nil
            waiting.removeAll { $0 === one }
            lock.unlock()
            go?.resume(throwing: CancellationError())
        }
    }

    func leave(byHand: Bool = true) {
        lock.lock()
        inside -= 1
        if !byHand { insideAuto -= 1 }
        lock.unlock()
        letIn()
    }

    /// Those begun by hand first.
    private func nextInLine() -> Int? {
        if let hand = waiting.firstIndex(where: { $0.byHand }) { return hand }
        return waiting.isEmpty || insideAuto >= mostAuto ? nil : 0
    }

    func letIn() {
        let most = self.most()
        var next: [CheckedContinuation<Void, Error>] = []
        lock.lock()
        while inside < most, let at = nextInLine() {
            let one = waiting.remove(at: at)
            guard let go = one.go else { continue }
            one.go = nil
            inside += 1
            if !one.byHand { insideAuto += 1 }
            next.append(go)
        }
        lock.unlock()
        next.forEach { $0.resume() }
    }
}

/// How many pages are looked at at once, whoever asked: sixteen, fewer after the API said it is
/// too much (half each time, slowly up again); four while someone writes; one while a question is
/// being answered. Those made by themselves: four. Any thread.
enum AIMemoGate {
    static let most = 16
    private static let mostWriting = 4
    private static let mostAuto = 4
    /// Notes open (being read and drawn) at once.
    static let mostNotes = 3

    private static let lock = NSLock()
    private static var asking = false
    private static var ceiling = most
    private static var wentWell = 0
    private static var lastCut = Date.distantPast
    private static var lastWritten: CFTimeInterval = -1000

    private static let slots = AIMemoSlots(mostAuto: mostAuto) { now }
    /// Pages drawn at once: three, one while someone writes.
    static let drawing = AIMemoSlots { isWriting ? 1 : 3 }
    static let notes = AIMemoSlots { mostNotes }
    static let downloads = AIMemoSlots { mostNotes }

    private static func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private static var now: Int {
        let isWriting = self.isWriting
        return locked { asking ? 1 : isWriting ? min(ceiling, mostWriting) : ceiling }
    }

    static var isAsking: Bool {
        get { locked { asking } }
        set {
            locked { asking = newValue }
            slots.letIn()
        }
    }

    /// A stroke was just written in a note.
    static func wrote() {
        let time = CACurrentMediaTime()
        locked { lastWritten = time }
    }

    private static var isWriting: Bool {
        let time = CACurrentMediaTime()
        return locked { time - lastWritten < 30 }
    }

    static func enter(byHand: Bool) async throws { try await slots.enter(byHand: byHand) }
    static func leave(byHand: Bool) { slots.leave(byHand: byHand) }

    /// 429 or 529. (Those sent together are told together: one cut for them all.)
    static func busy() {
        locked {
            wentWell = 0
            guard Date().timeIntervalSince(lastCut) > 10 else { return }
            lastCut = Date()
            ceiling = max(1, ceiling / 2)
        }
    }

    static func answered() {
        let isMore = locked { () -> Bool in
            guard ceiling < most else { return false }
            wentWell += 1
            guard wentWell >= ceiling * 2 else { return false }
            wentWell = 0
            ceiling += 1
            return true
        }
        if isMore { slots.letIn() }
    }
}

/// Whether this device has a line at all (iCloud's files do not come without one).
enum AIMemoLine {
    private static let lock = NSLock()
    private static var down = false
    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            lock.lock()
            down = path.status == .unsatisfied
            lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "flownote.ai-line", qos: .utility))
        return monitor
    }()

    static var isDown: Bool {
        _ = monitor
        lock.lock()
        defer { lock.unlock() }
        return down
    }
}
