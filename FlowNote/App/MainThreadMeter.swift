import QuartzCore
import UIKit

/// CI, and the launch's record (`LaunchLog`): how long the main thread works in each display frame (not only whether frames came
/// late): the time from waking up to going back to sleep, added up between two ticks of the
/// display link. `cpu` leaves out the time other threads had the processor.
final class MainThreadMeter: NSObject {
    struct Frame {
        /// Milliseconds: the main thread awake, its own processor time, and since the last frame.
        var wall: Double
        var cpu: Double
        var gap: Double
        /// When it ended (`CACurrentMediaTime`).
        var at: CFTimeInterval = 0
    }

    private(set) var frames: [Frame] = []
    /// Called on each frame (what else to look at while measuring).
    var onFrame: (() -> Void)?
    /// The main thread woke up or a new frame began (when), or it goes to sleep (nil).
    var onAwake: ((CFTimeInterval?) -> Void)?
    private var link: CADisplayLink?
    private var observers: [CFRunLoopObserver] = []
    private var awakeSince: (wall: CFTimeInterval, cpu: UInt64)?
    private var wall: CFTimeInterval = 0
    private var cpu: UInt64 = 0
    private var last: CFTimeInterval = 0
    private var frameTime: CFTimeInterval = 1.0 / 60

    private static func now() -> (wall: CFTimeInterval, cpu: UInt64) {
        (CACurrentMediaTime(), clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
    }

    func start() {
        awakeSince = Self.now()
        func observe(_ activity: CFRunLoopActivity, order: CFIndex, _ body: @escaping () -> Void) {
            guard let observer = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order, { _, _ in body() }) else { return }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
        // Before anything else when it wakes; after everything (the screen's commit too) before it sleeps.
        observe(.afterWaiting, order: CFIndex.min) { [weak self] in
            let now = Self.now()
            self?.awakeSince = now
            self?.onAwake?(now.wall)
        }
        observe(.beforeWaiting, order: CFIndex.max) { [weak self] in
            self?.close()
            self?.awakeSince = nil
            self?.onAwake?(nil)
        }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func close() {
        guard let since = awakeSince else { return }
        let now = Self.now()
        wall += now.wall - since.wall
        cpu += now.cpu - since.cpu
        awakeSince = now
    }

    @objc private func tick(_ link: CADisplayLink) {
        close()
        if link.targetTimestamp > link.timestamp { frameTime = link.targetTimestamp - link.timestamp }
        if last > 0 {
            frames.append(Frame(wall: wall * 1000, cpu: Double(cpu) / 1_000_000, gap: (link.timestamp - last) * 1000, at: CACurrentMediaTime()))
        }
        last = link.timestamp
        onAwake?(awakeSince?.wall)
        wall = 0
        cpu = 0
        onFrame?()
    }

    /// Stops; the frames as numbers (milliseconds).
    func stop() -> [String: Any] {
        link?.invalidate()
        link = nil
        observers.forEach { CFRunLoopObserverInvalidate($0) }
        observers = []
        func numbers(_ values: [Double]) -> [Double] {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return [0, 0, 0] }
            return [sorted[sorted.count / 2], sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], sorted[sorted.count - 1]]
        }
        let ms = frameTime * 1000
        let dropped = frames.filter { $0.gap > ms * 1.5 }.reduce(0) { $0 + Int(($1.gap / ms).rounded()) - 1 }
        return ["frames": frames.count, "frameMs": ms, "dropped": dropped, "longestGapMs": frames.map(\.gap).max() ?? 0,
                "wall": numbers(frames.map(\.wall)), "cpu": numbers(frames.map(\.cpu)),
                "over8wall": frames.filter { $0.wall > 8.3 }.count, "over8cpu": frames.filter { $0.cpu > 8.3 }.count]
    }

    /// The app's memory as iOS counts it (MB).
    static func memoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}

/// CI only (`isOn`): how often a piece of work runs, how long in all and at most, and how much of
/// that on the main thread.
enum WorkMeter {
    static var isOn = false
    private static let lock = NSLock()
    private static var rows: [String: (count: Int, total: Double, longest: Double, main: Double, longestMain: Double)] = [:]

    @discardableResult
    static func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard isOn else { return try body() }
        let start = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - start) * 1000
            lock.lock()
            var row = rows[name] ?? (0, 0, 0, 0, 0)
            row.count += 1
            row.total += ms
            row.longest = max(row.longest, ms)
            if Thread.isMainThread {
                row.main += ms
                row.longestMain = max(row.longestMain, ms)
            }
            rows[name] = row
            lock.unlock()
        }
        return try body()
    }

    /// name -> [times, total, longest, on the main thread, longest there] since the last call.
    static func take() -> [String: [Double]] {
        lock.lock()
        defer { lock.unlock() }
        let all = rows.mapValues { [Double($0.count), $0.total, $0.longest, $0.main, $0.longestMain] }
        rows = [:]
        return all
    }
}
