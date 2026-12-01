import Darwin
import Foundation
import QuartzCore

/// Developer frame log only: finds where the main thread is when one turn of its run loop takes
/// too long. A background thread looks every few milliseconds; once the current turn has run
/// longer than `threshold`, it briefly suspends the main thread, copies the return addresses of
/// its stack (frame pointers, nothing allocated while it is suspended), and lets it go. The
/// addresses are turned into names afterwards, on the main thread, when the turn has ended.
final class MainStallSampler {
    static let shared = MainStallSampler()

    struct Sample {
        let after: CFTimeInterval   // seconds into the turn
        let frames: [UInt]
    }

    private static let threshold: CFTimeInterval = 0.010
    private static let interval: CFTimeInterval = 0.008
    private static let maxSamples = 3
    private static let maxFrames = 64

    private var lock = os_unfair_lock()
    // Guarded by `lock`.
    private var turnStart: CFTimeInterval = 0
    private var lastSample: CFTimeInterval = 0
    private var samples: [Sample] = []

    private var mainThread: thread_act_t = 0
    private var stackLow: UInt = 0
    private var stackHigh: UInt = 0
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "flownote.stall-sampler", qos: .userInteractive)

    /// Main thread.
    func start() {
        guard timer == nil else { return }
        mainThread = mach_thread_self()
        let me = pthread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(me))
        stackHigh = top
        stackLow = top - UInt(pthread_get_stacksize_np(me))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        os_unfair_lock_lock(&lock)
        turnStart = 0
        samples.removeAll()
        os_unfair_lock_unlock(&lock)
    }

    /// Main thread: a run-loop turn began.
    func turnBegan(at time: CFTimeInterval) {
        os_unfair_lock_lock(&lock)
        turnStart = time
        lastSample = 0
        samples.removeAll(keepingCapacity: true)
        os_unfair_lock_unlock(&lock)
    }

    /// Main thread: the turn ended; what was sampled in it.
    func turnEnded() -> [Sample] {
        os_unfair_lock_lock(&lock)
        let taken = samples
        samples.removeAll(keepingCapacity: true)
        turnStart = 0
        os_unfair_lock_unlock(&lock)
        return taken
    }

    private func check() {
        let now = CACurrentMediaTime()
        os_unfair_lock_lock(&lock)
        let start = turnStart
        let due = start > 0 && now - start > Self.threshold && samples.count < Self.maxSamples
            && (lastSample == 0 || now - lastSample >= Self.interval)
        os_unfair_lock_unlock(&lock)
        guard due else { return }
        let frames = capture()  // the lock is not held while the main thread is suspended
        os_unfair_lock_lock(&lock)
        if turnStart == start {  // still the same turn
            samples.append(Sample(after: now - start, frames: frames))
            lastSample = now
        }
        os_unfair_lock_unlock(&lock)
    }

    /// The main thread's return addresses (innermost first).
    private func capture() -> [UInt] {
        #if arch(arm64)
        var buffer = [UInt](repeating: 0, count: Self.maxFrames)
        var count = 0
        let low = stackLow, high = stackHigh
        buffer.withUnsafeMutableBufferPointer { out in
            guard thread_suspend(mainThread) == KERN_SUCCESS else { return }
            defer { thread_resume(mainThread) }
            var state = arm_thread_state64_t()
            var stateCount = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &state) { pointer in
                pointer.withMemoryRebound(to: natural_t.self, capacity: Int(stateCount)) {
                    thread_get_state(mainThread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &stateCount)
                }
            }
            guard kr == KERN_SUCCESS else { return }
            out[0] = Self.strip(UInt(state.__pc))
            out[1] = Self.strip(UInt(state.__lr))
            count = 2
            var fp = UInt(state.__fp)
            while count < out.count, fp >= low, fp + 16 <= high, fp & 0x7 == 0 {
                guard let frame = UnsafePointer<UInt>(bitPattern: fp) else { break }
                let next = frame[0]
                let ret = Self.strip(frame[1])
                if ret == 0 { break }
                out[count] = ret
                count += 1
                if next <= fp { break }  // the stack grows down: callers are higher
                fp = next
            }
        }
        return Array(buffer.prefix(count))
        #else
        return []
        #endif
    }

    /// Pointer authentication bits off (arm64e).
    private static func strip(_ address: UInt) -> UInt {
        address & 0x0000_000F_FFFF_FFFF
    }

    // MARK: Names

    /// "image  symbol + offset" for each address (innermost first); consecutive duplicates and
    /// the run loop / main entry frames below the first CFRunLoop frame are left out.
    static func describe(_ frames: [UInt]) -> [String] {
        var lines: [String] = []
        for (i, address) in frames.enumerated() {
            // Return addresses point after the call; look up the call itself.
            let lookup = i == 0 ? address : address &- 1
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: lookup), &info) != 0 else {
                lines.append(String(format: "0x%lx", address))
                continue
            }
            let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
            var name = info.dli_sname.map { demangle(String(cString: $0)) } ?? "?"
            if name.count > 140 { name = String(name.prefix(140)) + "…" }
            let base = UInt(bitPattern: info.dli_saddr ?? info.dli_fbase)
            let line = "\(image)  \(name) + \(address &- base)"
            if lines.last != line { lines.append(line) }
            if name.hasPrefix("__CFRunLoopRun") || name.hasPrefix("CFRunLoopRunSpecific") { break }
        }
        return lines
    }

    private typealias Demangle = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?
    private static let swiftDemangle: Demangle? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle") else { return nil }  // RTLD_DEFAULT
        return unsafeBitCast(symbol, to: Demangle.self)
    }()

    private static func demangle(_ name: String) -> String {
        guard name.hasPrefix("$s") || name.hasPrefix("_$s"), let swiftDemangle else { return name }
        return name.withCString { pointer -> String in
            guard let out = swiftDemangle(pointer, strlen(pointer), nil, nil, 0) else { return name }
            defer { free(out) }
            return String(cString: out)
        }
    }
}
