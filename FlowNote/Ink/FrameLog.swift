import QuartzCore
import UIKit

/// Developer frame log (Settings > tap the version 5 times > フレームを記録).
///
/// For each page add, scroll and pen-down it keeps every frame from 0.5 s before to 2 s after.
/// Two threads are recorded side by side:
/// - the main thread (input and views): frame length, how long it was held up, its frame work;
/// - the render thread (the note on screen), per main frame: frames drawn, the longest gap
///   between its display frames (more than one display frame = a frame the screen did not
///   get), its CPU time, the GPU time and the tiles drawn;
/// plus the scroll position and marks of what happened (let go, page added, animation ended,
/// ink loaded, autosave, ...). "ログを書き出す" shares the file (save it to the Files app).
final class FrameLog: NSObject {
    static let shared = FrameLog()
    static let defaultsKey = "FlowNoteFrameLog"

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.defaultsKey) }

    private struct Frame {
        var t: CFTimeInterval; var dt: Double; var work: Double; var y: Double
        /// Render thread during this main frame: frames drawn, longest display-frame gap (ms),
        /// longest CPU time (ms), longest GPU time (ms), most tiles.
        var drawn = 0; var gap: Double = 0; var cpu: Double = 0; var gpu: Double = 0; var tiles = 0
        var renderGaps: [Double] = []
        /// The render thread's display link started or resumed during this main frame.
        var resumed = false
        /// The longest render gap came within 3 callbacks of a resume.
        var gapAfterResume = false
    }
    private struct Event {
        var name: String; var start: CFTimeInterval; var end: CFTimeInterval; var frames: [Frame]
        var marks: [(CFTimeInterval, String)]; var context: String
    }

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var frameTime: CFTimeInterval = 1.0 / 120
    private var recent: [Frame] = []           // the last 0.5 s, always
    private var recentMarks: [(CFTimeInterval, String)] = []
    private var events: [Event] = []           // open events (until 2 s after their start)
    private var pending = Frame(t: 0, dt: 0, work: 0, y: 0)
    /// What the editor shows (zoom, page kind...), written in each event's header.
    var context = ""
    var isRunning: Bool { link != nil }

    var fileURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("FlowNote-frame-log.txt")
    }

    /// Starts watching frames (when the switch is on).
    func startIfEnabled() {
        guard isEnabled, link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        RenderLog.shared.setEnabled(true)
        watchRunLoop()
    }

    func stop() {
        link?.invalidate()
        link = nil
        last = 0
        RenderLog.shared.setEnabled(false)
        for observer in runLoopObservers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        runLoopObservers.removeAll()
        MainStallSampler.shared.stop()
    }

    // MARK: Main run loop

    /// The main run loop is timed in stretches: from waking up (or starting the next round of
    /// timers or event sources) to the next such point or going back to sleep. A stretch longer
    /// than `slowStretch` is marked in the log with what ran in it, and, when it went on past
    /// 10 ms, where the main thread was at that moment (sampled from another thread): so a frame
    /// the main thread missed shows whether our code, the views or a system part held it up.
    private var runLoopObservers: [CFRunLoopObserver] = []
    private var stretchStart: CFTimeInterval = 0
    private var stretchMarks: [String] = []
    private static let slowStretch: CFTimeInterval = 0.006

    private func watchRunLoop() {
        guard runLoopObservers.isEmpty else { return }
        let main = CFRunLoopGetMain()
        let begins = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeTimers.rawValue
            | CFRunLoopActivity.beforeSources.rawValue
        // First of all observers: a new stretch begins (the one before it ends).
        let begin = CFRunLoopObserverCreateWithHandler(nil, begins, true, Int.min) { [weak self] _, _ in
            self?.endStretch()
            self?.beginStretch()
        }
        // Last of all observers (after the views were committed): about to sleep.
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { [weak self] _, _ in
            self?.endStretch()
        }
        for observer in [begin, sleep].compactMap({ $0 }) {
            CFRunLoopAddObserver(main, observer, .commonModes)
            runLoopObservers.append(observer)
        }
        MainStallSampler.shared.start()
    }

    private func beginStretch() {
        stretchStart = CACurrentMediaTime()
        stretchMarks.removeAll()
        MainStallSampler.shared.turnBegan(at: stretchStart)
    }

    private func endStretch() {
        guard stretchStart > 0 else { return }
        let now = CACurrentMediaTime()
        let start = stretchStart
        let marks = stretchMarks
        stretchStart = 0
        stretchMarks.removeAll()
        let samples = MainStallSampler.shared.turnEnded()
        guard now - start > Self.slowStretch else { return }
        var text = String(format: "メインが続けて %.1fms 動いた", (now - start) * 1000)
        if !marks.isEmpty { text += "（この間: \(marks.joined(separator: "、"))）" }
        for sample in samples {
            text += String(format: "\n            %.0fms の時点でメインがいた場所:", sample.after * 1000)
            for line in MainStallSampler.describe(sample.frames) { text += "\n              \(line)" }
        }
        mark(text)
    }

    /// The editor reports its main-thread frame work and the scroll position.
    func editorFrame(work: Double, y: Double) {
        guard link != nil else { return }
        pending.work += work
        pending.y = y
    }

    /// Something happened (shown in the log at this time).
    func mark(_ text: String) {
        guard link != nil else { return }
        let now = CACurrentMediaTime()
        if stretchStart > 0, !text.hasPrefix("メインが続けて") { stretchMarks.append(text) }
        recentMarks.append((now, text))
        for i in events.indices { events[i].marks.append((now, text)) }
    }

    /// An event to record: from 0.5 s before now to 2 s after.
    func begin(_ name: String) {
        guard link != nil else { return }
        let now = CACurrentMediaTime()
        events.append(Event(name: name, start: now, end: now + 2, frames: recent,
                            marks: recentMarks.filter { now - $0.0 <= 0.5 } + [(now, "▶︎ \(name)")], context: context))
    }

    @objc private func tick(_ link: CADisplayLink) {
        if link.targetTimestamp > link.timestamp { frameTime = link.targetTimestamp - link.timestamp }
        defer { last = link.timestamp }
        guard last > 0 else { return }
        var frame = pending
        frame.t = link.timestamp
        frame.dt = (link.timestamp - last) * 1000
        // The render thread's frames since the last main frame (tried only: if the render thread
        // is writing them right now they come with the next main frame).
        if let render = RenderLog.shared.take() {
            for record in render.frames {
                if record.drew { frame.drawn += 1 }
                if record.sinceResume == 1 { frame.resumed = true }
                if record.gap > frame.gap { frame.gapAfterResume = record.sinceResume <= 3 }
                frame.gap = max(frame.gap, record.gap)
                frame.renderGaps.append(record.gap)
                frame.cpu = max(frame.cpu, record.cpu)
                frame.tiles = max(frame.tiles, record.tiles)
            }
            frame.gpu = render.gpu.max() ?? 0
        }
        pending = Frame(t: 0, dt: 0, work: 0, y: pending.y)
        recent.append(frame)
        recent.removeAll { link.timestamp - $0.t > 0.5 }
        recentMarks.removeAll { link.timestamp - $0.0 > 0.5 }
        for i in events.indices { events[i].frames.append(frame) }
        let done = events.filter { link.timestamp >= $0.end }
        events.removeAll { link.timestamp >= $0.end }
        for event in done { write(event) }
    }

    private func write(_ event: Event) {
        var text = "=== \(event.name)  \(Date())  1コマ \(String(format: "%.1f", frameTime * 1000))ms ===\n"
        let after = event.frames.filter { $0.t >= event.start }
        let late = after.filter { $0.dt > frameTime * 1500 }
        let dropped = late.reduce(0) { $0 + Int(($1.dt / (frameTime * 1000)).rounded()) - 1 }
        let longest = after.map(\.dt).max() ?? 0
        text += String(format: "後: メイン（入力・画面の部品） 落ちたコマ %d / 最長 %.1fms / 処理 最大 %.1fms\n",
                       dropped, longest, after.map(\.work).max() ?? 0)
        // The note on screen: render-thread display frames more than one display frame apart.
        let gaps = after.flatMap(\.renderGaps).filter { $0 > 0 }
        let lateGaps = gaps.filter { $0 > frameTime * 1500 }
        let missed = lateGaps.reduce(0) { $0 + Int(($1 / (frameTime * 1000)).rounded()) - 1 }
        let cpus = after.map(\.cpu).filter { $0 > 0 }.sorted()
        let gpus = after.map(\.gpu).filter { $0 > 0 }.sorted()
        func median(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs[xs.count / 2] }
        text += String(format: "後: ノートの描画（描画スレッド） 描いたコマ %d / 落ちたコマ %d / 最長間隔 %.1fms / 描画 中央 %.1fms 最大 %.1fms / GPU 中央 %.1fms 最大 %.1fms\n",
                       after.reduce(0) { $0 + $1.drawn }, missed, gaps.max() ?? 0,
                       median(cpus), cpus.last ?? 0, median(gpus), gpus.last ?? 0)
        text += "状態: \(event.context) / \(Self.deviceState)\n"
        text += "   時刻ms   長さms  止まりms  処理ms | 描いた 最長間隔  描画ms   GPUms タイル |   位置y\n"
        var marks = event.marks.sorted { $0.0 < $1.0 }
        for frame in event.frames {
            while let mark = marks.first, mark.0 <= frame.t {
                text += String(format: "%8.1f  ← %@\n", (mark.0 - event.start) * 1000, mark.1)
                marks.removeFirst()
            }
            let stall = max(0, frame.dt - frameTime * 1000)
            let renderLate = frame.gap > frameTime * 1500
            text += String(format: "%8.1f %8.1f %8.1f %7.1f | %6d %8.1f %7.1f %7.1f %5d | %8.1f%@\n", (frame.t - event.start) * 1000,
                           frame.dt, stall, frame.work, frame.drawn, frame.gap, frame.cpu, frame.gpu, frame.tiles, frame.y,
                           (frame.dt > frameTime * 1500 ? "  ★メイン" : "")
                            + (renderLate ? (frame.gapAfterResume ? "  ☆描画（休止からの再開直後）" : "  ☆描画") : "")
                            + (frame.resumed ? "  ▷描画再開" : ""))
        }
        for mark in marks { text += String(format: "%8.1f  ← %@\n", (mark.0 - event.start) * 1000, mark.1) }
        text += "\n"
        guard let data = text.data(using: .utf8) else { return }
        // Written in the background: the log must not hold the main thread up itself.
        let url = fileURL
        Self.writeQueue.async {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    private static let writeQueue = DispatchQueue(label: "flownote.frame-log", qos: .utility)

    /// Heat and Low Power Mode (either can make iPadOS slow the screen down).
    private static var deviceState: String {
        let heat: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: heat = "平常"
        case .fair: heat = "やや熱い"
        case .serious: heat = "熱い"
        case .critical: heat = "とても熱い"
        @unknown default: heat = "不明"
        }
        return "本体の熱 \(heat) / 低電力モード \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "オン" : "オフ")"
    }

    func clear() {
        let url = fileURL
        Self.writeQueue.async { try? FileManager.default.removeItem(at: url) }
    }

    /// The file with every event written so far (sharing it, CI): waits for the writes, so only
    /// when the person asks for the file, never while drawing.
    func flushedFileURL() -> URL {
        Self.writeQueue.sync {}
        return fileURL
    }
}
