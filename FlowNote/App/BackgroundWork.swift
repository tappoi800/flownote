import UIKit

/// The work that can wait, one piece at a time: looking the library over, iCloud's word on it,
/// covers, handwriting, the search's text, tidying. Each is a job here; the next one starts (at a
/// low priority, off the main thread) only once the first screen is there and nothing has been
/// touched or moved for as long as the job asks, and any touch stops the one under way — it goes
/// on from there later. Nothing runs side by side, however many notes there are. Main thread.
final class BackgroundWork {
    static let shared = BackgroundWork()

    /// One go at a job; stopped from any thread, at once.
    final class Turn {
        let name: String
        private let lock = NSLock()
        private var stopped = false
        private var bodies: [() -> Void] = []

        init(_ name: String) { self.name = name }

        /// Asked between the job's steps.
        var mayGoOn: Bool {
            lock.lock()
            defer { lock.unlock() }
            return !stopped
        }

        /// Runs `body` when the turn is stopped (at once if it was).
        func whenStopped(_ body: @escaping () -> Void) {
            lock.lock()
            let now = stopped
            if !now { bodies.append(body) }
            lock.unlock()
            if now { body() }
        }

        func stop() {
            lock.lock()
            let run = stopped ? [] : bodies
            stopped = true
            bodies = []
            lock.unlock()
            run.forEach { $0() }
        }
    }

    /// The jobs, in the order they are taken.
    enum Kind: Int, CaseIterable {
        case libraryCheck, cloudCheck, visibleCovers, writtenHandwriting, searchText, marks, tidying, leftCovers, leftHandwriting

        var name: String {
            switch self {
            case .libraryCheck: return "一覧の確認"
            case .cloudCheck: return "iCloudの確認"
            case .visibleCovers: return "表紙作り（見えている分）"
            case .writtenHandwriting: return "手書きの読み取り（書いた分）"
            case .searchText: return "検索用の文字"
            case .marks: return "手書きの印"
            case .tidying: return "片付け"
            case .leftCovers: return "表紙作り（残り）"
            case .leftHandwriting: return "手書きの読み取り（残り）"
            }
        }
    }

    struct Job {
        /// Seconds of stillness before it starts.
        var quiet: () -> TimeInterval
        /// Whether it may run now (charging, ...); looked at again when that can have changed.
        var allowed: () -> Bool = { true }
        /// Starts a turn; calls back (main thread) with whether the job is finished — else it gets
        /// another turn.
        var run: (Turn, @escaping (Bool) -> Void) -> Void
    }

    private var jobs: [Kind: [Job]] = [:]
    private var notBefore: [Kind: CFTimeInterval] = [:]
    /// Taken away while their turn was under way.
    private var removed = Set<Kind>()
    private var current: (kind: Kind, turn: Turn, job: Job)?
    private let lock = NSLock()
    /// The turn under way, for `interrupt` (any thread).
    private var running: Turn?
    private var next: (work: DispatchWorkItem, at: CFTimeInterval)?
    private var isOpen = false
    private var observers: [NSObjectProtocol] = []
    /// Turns begun, by kind (tests).
    private(set) var turnsForTesting: [Kind: Int] = [:]

    init() {
        UserActivity.shared.whenBusy { [weak self] in self?.interrupt() }
        let center = NotificationCenter.default
        for name in [UIDevice.batteryStateDidChangeNotification, UIApplication.didBecomeActiveNotification,
                     ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // (Unplugged, hot...: what needed it stops.)
                if let now = self?.current, !now.job.allowed() { now.turn.stop() }
                self?.look()
            })
        }
        // (If no screen ever says so.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.screenShown() }
    }

    /// The first screen of the app is there: the jobs may begin (once it is still).
    func screenShown() {
        guard !isOpen else { return }
        isOpen = true
        look()
    }

    /// A job to do: in place of one of its kind waiting (`also`: after those).
    func add(_ kind: Kind, also: Bool = false, _ job: Job) {
        removed.remove(kind)
        if also { jobs[kind, default: []].append(job) } else { jobs[kind] = [job] }
        notBefore[kind] = nil
        look()
    }

    func has(_ kind: Kind) -> Bool { jobs[kind]?.isEmpty == false }

    func remove(_ kind: Kind) {
        jobs[kind] = nil
        guard current?.kind == kind else { return }
        removed.insert(kind)
        current?.turn.stop()
    }

    /// Something was touched or moved (any thread).
    private func interrupt() {
        lock.lock()
        let turn = running
        lock.unlock()
        turn?.stop()
    }

    /// Whether the iPad may do the big jobs with the app open: charging, not hot, not in Low Power
    /// Mode, nothing being brought in. (Tests: their own.)
    var mayDoBigJobs: () -> Bool = {
        let device = UIDevice.current
        return (device.batteryState == .charging || device.batteryState == .full) && FileImportBatch.shared.state == nil && isCoolEnough
    }

    /// Not hot, not in Low Power Mode. Any thread.
    static var isCoolEnough: Bool {
        let info = ProcessInfo.processInfo
        return info.thermalState != .serious && info.thermalState != .critical && !info.isLowPowerModeEnabled
    }

    /// Starts the first job that may run now, or looks again when one may.
    func look() {
        guard Thread.isMainThread else { return DispatchQueue.main.async { self.look() } }
        guard isOpen, current == nil, UIApplication.shared.applicationState == .active else { return }
        let now = CACurrentMediaTime(), idle = UserActivity.shared.idle
        var soonest: CFTimeInterval?
        for kind in Kind.allCases {
            guard let job = jobs[kind]?.first, job.allowed() else { continue }
            let wait = max(job.quiet() - idle, (notBefore[kind] ?? 0) - now)
            if wait <= 0 { return start(kind, job) }
            soonest = min(soonest ?? wait, wait)
        }
        guard let soonest else { return }
        let at = now + soonest + 0.02
        if let next {
            guard at < next.at else { return }
            next.work.cancel()
        }
        let work = DispatchWorkItem { [weak self] in
            self?.next = nil
            self?.look()
        }
        next = (work, at)
        DispatchQueue.main.asyncAfter(deadline: .now() + (at - now), execute: work)
    }

    private func start(_ kind: Kind, _ job: Job) {
        let turn = Turn(kind.name)
        current = (kind, turn, job)
        lock.lock()
        running = turn
        lock.unlock()
        turnsForTesting[kind, default: 0] += 1
        let log = LaunchLog.begin(kind.name)
        jobs[kind]?.removeFirst()
        job.run(turn) { [weak self] finished in
            LaunchLog.end(log, note: turn.mayGoOn ? nil : "触ったので中断")
            guard let self else { return }
            self.lock.lock()
            self.running = nil
            self.lock.unlock()
            self.current = nil
            let dropped = self.removed.remove(kind) != nil
            // (A newer one of its kind may have come meanwhile: that one.)
            if !finished, !dropped, kind == .tidying || !self.has(kind) {
                self.jobs[kind, default: []].insert(job, at: 0)
                // Not stopped, yet not done (a note not saved yet, say): a little later.
                if turn.mayGoOn { self.notBefore[kind] = CACurrentMediaTime() + 3 }
            }
            DispatchQueue.main.async { self.look() }
        }
    }

    var isWorkingForTesting: Bool { current != nil }
}
