import UIKit

/// The memos made because someone asked for them: of a note, of several, of all. Main thread; the
/// work itself is `AIMemoWork`'s.
final class AIMemoMaker {
    static let shared = AIMemoMaker()
    /// Posted (main thread) when a job began, went on, ended or was put away.
    static let changed = Notification.Name("FlowNoteAIMemoChanged")

    /// What there is to make (`AIMemoSurvey.plan`).
    struct Plan {
        /// Notes with something to make, and those that could not be counted.
        var items: [AIMemoWork.Item] = []
        /// Notes with pages to send, and their pages.
        var notes = 0
        var pages = 0
        var blanks = 0
        var done = 0
        /// Notes not on this device yet (not counted).
        var away = 0
        var cost = 0.0
    }

    enum State: Equatable {
        case working, ended, stopped
        case failed(String)
    }

    final class Job {
        let items: [AIMemoWork.Item]
        let window: String
        fileprivate(set) var status = AIMemoWork.Status()
        fileprivate(set) var state = State.working
        fileprivate let work: AIMemoWork
        fileprivate var task: Task<Void, Never>?
        /// The app was away while it worked: what broke off then goes on by itself.
        fileprivate var wentBack = false
        fileprivate(set) var waitsForReturn = false

        fileprivate init(_ plan: Plan, window: String) {
            items = plan.items
            self.window = window
            let title = plan.items.count == 1 ? plan.items[0].title : "\(plan.items.count)冊"
            work = AIMemoWork(plan.items, title: title, model: AISettings.memoModel, byHand: true)
            status.total = plan.pages
            status.note = 1
        }
    }

    private(set) var jobs: [Job] = []

    /// Memos of this note alone are being made.
    func isMaking(_ note: UUID) -> Bool {
        jobs.contains { $0.state == .working && $0.items.count == 1 && $0.items[0].note == note }
    }

    var isWorking: Bool { jobs.contains { $0.state == .working } }
    /// Really at it (not only waiting for the app to be back).
    var runsNow: Bool { jobs.contains { $0.state == .working && !$0.waitsForReturn } }

    private var keepsAwake = false

    private func tell() {
        let works = runsNow
        if works != keepsAwake {
            keepsAwake = works
            if works { ScreenAwake.begin() } else { ScreenAwake.end() }
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func start(_ plan: Plan, window: String) {
        guard !plan.items.isEmpty else { return }
        // (What came of the one before is not needed any more.)
        jobs.removeAll { $0.window == window && $0.state != .working }
        let job = Job(plan, window: window)
        jobs.append(job)
        run(job)
    }

    private func run(_ job: Job) {
        job.state = .working
        job.waitsForReturn = false
        job.wentBack = UIApplication.shared.applicationState == .background
        let work = job.work
        job.task = Task.detached(priority: .utility) { [weak job] in
            let end = await work.run { status in
                DispatchQueue.main.async {
                    guard let job, job.state == .working, job.status != status else { return }
                    job.status = status
                    AIMemoMaker.shared.tell()
                }
            }
            DispatchQueue.main.async {
                if let job { AIMemoMaker.shared.ended(job, end) }
            }
        }
        AIBackground.shared.look()
        tell()
    }

    private func ended(_ job: Job, _ end: AIMemoWork.End) {
        guard job.state == .working else { return }
        switch end {
        case .ended: job.state = .ended
        case .stopped: job.state = .stopped
        case .failed(let error):
            if job.wentBack, Self.isLine(error) {
                if UIApplication.shared.applicationState == .active { return run(job) }
                job.waitsForReturn = true
            } else {
                job.state = .failed(error.localizedDescription)
            }
        }
        AIBackground.shared.look()
        tell()
    }

    /// The line broke (nothing wrong with the key or the page).
    static func isLine(_ error: Error) -> Bool {
        switch error as? AIError {
        case .offline?, .network?, .noAnswer?: return true
        default: return false
        }
    }

    /// What was made stays.
    func stop(_ job: Job) {
        job.task?.cancel()
        job.state = .stopped
        putAway(job)
        AIBackground.shared.look()
    }

    /// The rest of a job that broke off.
    func goOn(_ job: Job) {
        guard case .failed = job.state else { return }
        run(job)
    }

    func putAway(_ job: Job) {
        jobs.removeAll { $0 === job }
        tell()
    }

    func wentToBackground() {
        for job in jobs where job.state == .working { job.wentBack = true }
        AIMemoAuto.shared.wentToBackground()
    }

    func cameBack() {
        for job in jobs where job.state == .working && job.waitsForReturn { run(job) }
        AIMemoAuto.shared.cameBack()
    }
}

/// The screen does not go dark while anything holds it. Main thread.
enum ScreenAwake {
    private static var holders = 0

    static func begin() {
        holders += 1
        UIApplication.shared.isIdleTimerDisabled = true
    }

    static func end() {
        holders = max(0, holders - 1)
        if holders == 0 { UIApplication.shared.isIdleTimerDisabled = false }
    }
}
