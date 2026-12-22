import QuartzCore
import UIKit

/// The first 20 seconds of the app, for finding on the iPad itself what makes them heavy: part of
/// 「フレームを記録」 (settings, developer). On: from the app's start it notes when the first screen
/// and the note were there, every frame the main thread worked longer than 8.3 ms and what it was
/// doing, and each background job's beginning and end; written into the same file as the frame
/// log (「ログを書き出す」 sends it). Off: nothing is started and nothing kept. No names or contents
/// of notes: only what kind of work, how many and how long.
enum LaunchLog {
    /// Read once, at the app's start.
    private(set) static var isOn = false
    static let length: TimeInterval = 20

    struct Span {
        var name: String
        var from: CFTimeInterval
        var to: CFTimeInterval?
        var note: String?
    }

    private static let lock = NSLock()
    private static var began: CFTimeInterval = 0
    private static var spans: [Span] = []
    private static var sections: [Span] = []
    private static var marks: [(at: CFTimeInterval, text: String)] = []
    private static var meter: MainThreadMeter?
    private static var sampler: MainThreadSampler?
    private static var memory: (first: Double, most: Double) = (0, 0)
    private static var heat = ""
    private static var ended = false

    // MARK: What the app says (nothing at all when off)

    /// A background job (or a read) begins; `end` with what this gives.
    static func begin(_ name: String) -> Int? {
        guard isOn else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return nil }
        spans.append(Span(name: name, from: CACurrentMediaTime()))
        return spans.count - 1
    }

    static func end(_ number: Int?, note: String? = nil) {
        guard let number else { return }
        lock.lock()
        defer { lock.unlock() }
        guard spans.indices.contains(number) else { return }
        spans[number].to = CACurrentMediaTime()
        spans[number].note = note
    }

    /// Work on the main thread, by name.
    @discardableResult
    static func section<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard isOn, Thread.isMainThread else { return try body() }
        let from = CACurrentMediaTime()
        defer {
            lock.lock()
            if !ended { sections.append(Span(name: name, from: from, to: CACurrentMediaTime())) }
            lock.unlock()
        }
        return try body()
    }

    /// Something happened (once each: the first time counts).
    static func mark(_ text: String) {
        guard isOn else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !ended, !marks.contains(where: { $0.text == text }) else { return }
        marks.append((CACurrentMediaTime(), text))
    }

    // MARK: Recording

    /// At the app's start (main thread).
    static func startIfEnabled() {
        guard FrameLog.shared.isEnabled, !isOn else { return }
        isOn = true
        began = CACurrentMediaTime() - (sinceProcess() ?? 0)
        heat = FrameLog.deviceState
        memory = (MainThreadMeter.memoryMB(), 0)
        let sampler = MainThreadSampler()
        let meter = MainThreadMeter()
        meter.onAwake = { sampler.mainIsAwake($0) }
        meter.onFrame = { if meter.frames.count % 15 == 0 { memory.most = max(memory.most, MainThreadMeter.memoryMB()) } }
        self.meter = meter
        self.sampler = sampler
        sampler.start()
        meter.start()
        let left = max(began + length - CACurrentMediaTime(), 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + left) { finish() }
    }

    /// Seconds since iOS made the app's process.
    private static func sinceProcess() -> TimeInterval? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return nil }
        let made = info.kp_proc.p_starttime
        let seconds = Date().timeIntervalSince1970 - Double(made.tv_sec) - Double(made.tv_usec) / 1_000_000
        return (0..<60).contains(seconds) ? seconds : nil
    }

    private static func finish() {
        guard let meter, let sampler else { return }
        _ = meter.stop()
        self.meter = nil
        self.sampler = nil
        lock.lock()
        ended = true
        let spans = self.spans, sections = self.sections, marks = self.marks
        lock.unlock()
        isOn = false
        let library = NoteLibrary.shared, listing = library.listing, looks = library.looksForTesting
        let place = library.policy.shared ? "iCloud Drive" : "このデバイスの中", checked = library.isFresh
        let after = FrameLog.deviceState, last = MainThreadMeter.memoryMB(), began = self.began, memory = self.memory, heat = self.heat
        let frames = meter.frames
        // Written (and the names of what ran looked up) off the main thread.
        DispatchQueue.global(qos: .utility).async {
            sampler.stop()
            let info = Bundle.main.infoDictionary
            func ms(_ t: CFTimeInterval) -> String { String(format: "%.0f", (t - began) * 1000) }
            var text = "=== 起動の記録（アプリを開いてから\(Int(length))秒）  \(Date()) ===\n"
            text += "版 \(info?["CFBundleShortVersionString"] ?? "")（\(info?["CFBundleVersion"] ?? "")） / iOS \(ProcessInfo.processInfo.operatingSystemVersionString) / 保存先 \(place)\n"
            text += "ノート \(listing.entries.count)冊（表紙なし \(listing.entries.filter { $0.cover == nil }.count)冊）、フォルダ \(listing.folders.count)個\n"
            text += "始め: \(heat)\n終わり: \(after)\n"
            text += String(format: "メモリ: 始め %.0fMB / 最大 %.0fMB / 終わり %.0fMB\n", memory.first, max(memory.most, last), last)
            text += "一覧の読み直し: 全部 \(looks.whole)回、一部 \(looks.parts)回 / 一覧の確認は\(checked ? "終わった" : "まだ")\n"
            text += "時刻はすべて、アプリを開いてからのms\n"
            for mark in marks { text += "\(ms(mark.at))  \(mark.text)\n" }
            let long = frames.filter { $0.wall > 8.3 }
            text += String(format: "8.3msを超えたコマ: %d / %d（いちばん長いもの %.1fms）\n", long.count, frames.count, long.map(\.wall).max() ?? 0)
            let samples = sampler.samples
            for frame in long.prefix(120) {
                let from = frame.at - max(frame.gap, frame.wall) / 1000, to = frame.at
                text += String(format: "  %@  %.1fms（処理 %.1fms）", ms(from), frame.wall, frame.cpu)
                let names = sections.filter { $0.from < to && ($0.to ?? to) > from }.map(\.name)
                if !names.isEmpty { text += "  " + Array(Set(names)).sorted().joined(separator: "、") }
                text += "\n"
                // What the main thread was in, as seen while this frame was late.
                for sample in samples.filter({ $0.at >= from && $0.at <= to }).prefix(3) {
                    text += "      " + MainThreadSampler.names(sample.stack).joined(separator: " < ") + "\n"
                }
            }
            text += "裏の作業（始まり → 終わり、長さ）\n"
            for span in spans {
                let end = span.to.map { "\(ms($0))  \(String(format: "%.0f", ($0 - span.from) * 1000))ms" } ?? "（まだ続いている）"
                text += "  \(ms(span.from)) → \(end)  \(span.name)\(span.note.map { "（\($0)）" } ?? "")\n"
            }
            text += "\n"
            FrameLog.shared.append(text)
        }
    }
}

/// Looks at what the main thread is in while a frame takes too long: another thread stops it for a
/// moment (microseconds), notes the addresses on its stack, and lets it go on. Their names are
/// looked up afterwards. Only while `LaunchLog` records.
final class MainThreadSampler {
    struct Sample {
        var at: CFTimeInterval
        var stack: [UInt]
    }
    private(set) var samples: [Sample] = []
    private static let depth = 40
    private let main: thread_t
    private let stackTop: UInt
    private let stackBottom: UInt
    /// When the main thread woke up (its frame began); 0 while it sleeps. One word: written by the
    /// main thread, read by the other.
    private let awakeSince = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    private let addresses = UnsafeMutablePointer<UInt>.allocate(capacity: MainThreadSampler.depth)
    private var running = false
    private let done = DispatchSemaphore(value: 0)

    /// On the main thread.
    init() {
        let thread = pthread_self()
        main = pthread_mach_thread_np(thread)
        stackTop = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        stackBottom = stackTop - UInt(pthread_get_stacksize_np(thread))
        awakeSince.initialize(to: 0)
        addresses.initialize(repeating: 0, count: Self.depth)
        samples.reserveCapacity(600)
        // (Made now, not while the main thread is stopped.)
        _ = (Self.plain, Self.depth)
    }

    deinit {
        awakeSince.deallocate()
        addresses.deallocate()
    }

    func mainIsAwake(_ since: CFTimeInterval?) { awakeSince.pointee = since ?? 0 }

    func start() {
        running = true
        let thread = Thread { [self] in
            while running, samples.count < 600 {
                usleep(4_000)
                let since = awakeSince.pointee, now = CACurrentMediaTime()
                guard since > 0, now - since > 0.006 else { continue }
                let count = capture()
                if count > 0 { samples.append(Sample(at: now, stack: (0..<count).map { addresses[$0] })) }
            }
            done.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "flownote.launch-sampler"
        thread.start()
    }

    /// Waits for the other thread's last look (a few milliseconds).
    func stop() {
        running = false
        done.wait()
    }

    /// While the main thread is stopped nothing here may take memory (it could be holding the lock
    /// for it): only words are copied to a place made before.
    private func capture() -> Int {
        #if arch(arm64)
        var state = arm_thread_state64_t()
        var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
        guard thread_suspend(main) == KERN_SUCCESS else { return 0 }
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(size)) { thread_get_state(main, ARM_THREAD_STATE64, $0, &size) }
        }
        var count = 0
        if result == KERN_SUCCESS {
            addresses[0] = UInt(state.__pc) & Self.plain
            addresses[1] = UInt(state.__lr) & Self.plain
            count = 2
            var frame = UInt(state.__fp)
            while count < Self.depth, frame >= stackBottom, frame + 16 <= stackTop, frame & 7 == 0,
                  let pointer = UnsafePointer<UInt>(bitPattern: frame) {
                let above = pointer[0], back = pointer[1] & Self.plain
                if back == 0 { break }
                addresses[count] = back
                count += 1
                guard above > frame else { break }
                frame = above
            }
        }
        thread_resume(main)
        return count
        #else
        return 0
        #endif
    }

    /// Without the signature arm64e puts in a return address's top bits.
    private static let plain: UInt = 0x0000_000F_FFFF_FFFF

    /// The innermost calls with their names (the system's functions; the app's own as places in
    /// it, for the build's symbols), the run loop's own left out.
    static func names(_ stack: [UInt]) -> [String] {
        var names: [String] = []
        for address in stack {
            guard let pointer = UnsafeRawPointer(bitPattern: address) else { continue }
            var info = Dl_info()
            guard dladdr(pointer, &info) != 0 else { continue }
            let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
            let place = String(format: "+0x%lx", address - UInt(bitPattern: info.dli_fbase))
            let symbol = info.dli_sname.map { String(cString: $0) }.flatMap { $0 == "<redacted>" ? nil : $0 }
            if image == "CoreFoundation", symbol?.hasPrefix("__CFRunLoop") == true || symbol?.hasPrefix("CFRunLoop") == true { continue }
            if image == "GraphicsServices" { break }
            // (In the app itself the place too: the names there are only the nearest exported ones.)
            let name = symbol.map { String($0.prefix(110)) }
            names.append(image == "FlowNote" ? "FlowNote\(place)\(name.map { " \($0)" } ?? "")" : "\(image) \(name ?? place)")
            if names.count == 26 { break }
        }
        return names
    }
}
