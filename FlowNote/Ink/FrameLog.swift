import QuartzCore
import UIKit

/// (The first 20 seconds of the app are recorded too: `LaunchLog`.)
///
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
        /// How the view moved this main frame (nil: still), whether a new scroll / zoom position
        /// was handed to the render thread, and when the render thread drew a new position.
        var phase: String?
        var newPosition = false
        var screenMoves: [CFTimeInterval] = []
    }
    private struct Event {
        var name: String; var start: CFTimeInterval; var end: CFTimeInterval; var frames: [Frame]
        var marks: [(CFTimeInterval, String)]; var context: String
        /// A motion (scroll, fling, bounce, zoom): recorded until the view has been still 0.5 s.
        var isMotion = false
    }
    private var stillSince: CFTimeInterval?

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
    }

    func stop() {
        link?.invalidate()
        link = nil
        last = 0
        RenderLog.shared.setEnabled(false)
    }

    /// The editor reports its main-thread frame work and the scroll position.
    func editorFrame(work: Double, y: Double) {
        guard link != nil else { return }
        pending.work += work
        pending.y = y
    }

    /// The editor's motion this main frame (see `InkNoteViewController.Motion`) and whether it
    /// handed a new position over. A motion is recorded from 0.5 s before it starts until the
    /// view has been still for 0.5 s (10 s at most).
    func motion(_ phase: String?, newPosition: Bool) {
        guard link != nil else { return }
        if let phase { pending.phase = phase }
        pending.newPosition = pending.newPosition || newPosition
        let now = CACurrentMediaTime()
        if phase != nil {
            stillSince = nil
            if !events.contains(where: \.isMotion) {
                var event = Event(name: "動き（スクロール・慣性・ゴム・拡大縮小）", start: now, end: now + 10, frames: recent,
                                  marks: recentMarks.filter { now - $0.0 <= 0.5 } + [(now, "▶︎ 動き始め")], context: context)
                event.isMotion = true
                events.append(event)
            }
        } else if let i = events.firstIndex(where: \.isMotion) {
            if let still = stillSince {
                if now - still >= 0.5 { events[i].end = min(events[i].end, now) }
            } else {
                stillSince = now
            }
        }
    }

    /// Something happened (shown in the log at this time).
    func mark(_ text: String) {
        guard link != nil else { return }
        let now = CACurrentMediaTime()
        recentMarks.append((now, text))
        for i in events.indices { events[i].marks.append((now, text)) }
    }

    /// Text being selected (iOS asks the selection while a handle or the magnifier moves): one
    /// event from 0.5 s before until 1 s after the last question (15 s at most).
    func selecting() {
        guard link != nil else { return }
        let now = CACurrentMediaTime()
        let name = "文字選択（つまみ・ルーペ）"
        if let i = events.lastIndex(where: { $0.name == name && $0.end > now }) {
            events[i].end = min(max(events[i].end, now + 1), events[i].start + 15)
        } else {
            begin(name)
            if let i = events.indices.last { events[i].end = now + 1 }
        }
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
                if record.moved { frame.screenMoves.append(record.time) }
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
        if event.isMotion { text += Self.motionSummary(after) }
        text += "   時刻ms   長さms  止まりms  処理ms | 描いた 最長間隔  描画ms   GPUms タイル |   位置y | 動き 新位置 画面が動いた\n"
        var marks = event.marks.sorted { $0.0 < $1.0 }
        for frame in event.frames {
            while let mark = marks.first, mark.0 <= frame.t {
                text += String(format: "%8.1f  ← %@\n", (mark.0 - event.start) * 1000, mark.1)
                marks.removeFirst()
            }
            let stall = max(0, frame.dt - frameTime * 1000)
            let renderLate = frame.gap > frameTime * 1500
            text += String(format: "%8.1f %8.1f %8.1f %7.1f | %6d %8.1f %7.1f %7.1f %5d | %8.1f | %@ %@ %d%@\n", (frame.t - event.start) * 1000,
                           frame.dt, stall, frame.work, frame.drawn, frame.gap, frame.cpu, frame.gpu, frame.tiles, frame.y,
                           frame.phase ?? "-", frame.newPosition ? "○" : "-", frame.screenMoves.count,
                           (frame.dt > frameTime * 1500 ? "  ★メイン" : "") + (renderLate ? "  ☆描画" : ""))
        }
        for mark in marks { text += String(format: "%8.1f  ← %@\n", (mark.0 - event.start) * 1000, mark.1) }
        text += "\n"
        append(text)
    }

    /// Adds to the file (in the background).
    func append(_ text: String) {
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

    /// For each kind of motion: how often the screen moved (the render thread drew a new
    /// position), counted in 120 Hz frames (1 = 8.3 ms, every display frame at 120 Hz;
    /// 2 = 60 Hz), and how often the main thread ran and handed a new position over.
    private static func motionSummary(_ frames: [Frame]) -> String {
        var moves: [String: [Double]] = [:]
        var ticks: [String: [Double]] = [:]
        var positions: [String: (new: Int, all: Int)] = [:]
        var previous: CFTimeInterval?
        for frame in frames {
            for time in frame.screenMoves {
                if let previous, let phase = frame.phase { moves[phase, default: []].append((time - previous) * 1000) }
                previous = time
            }
            if let phase = frame.phase {
                ticks[phase, default: []].append(frame.dt)
                positions[phase, default: (0, 0)].all += 1
                if frame.newPosition { positions[phase, default: (0, 0)].new += 1 }
            }
        }
        var text = ""
        for phase in ["指で動かす", "慣性", "ゴム", "拡大縮小", "アニメーション"] {
            guard let gaps = moves[phase], !gaps.isEmpty else {
                if let p = positions[phase] { text += "動きの間隔 \(phase): 画面が動いたコマなし（メイン \(p.all)コマ）\n" }
                continue
            }
            var counts = [0, 0, 0, 0]  // 1, 2, 3, 4+ frames of 120 Hz
            for gap in gaps { counts[min(max(Int((gap / (1000.0 / 120)).rounded()), 1), 4) - 1] += 1 }
            let main = (ticks[phase] ?? []).sorted()
            let p = positions[phase] ?? (0, 0)
            text += String(format: "動きの間隔 %@: 画面が動いた間隔 1コマ(8.3ms) %d回 / 2コマ %d回 / 3コマ %d回 / 4コマ以上 %d回 | メインの更新 中央 %.1fms 最長 %.1fms | 新しい位置が届いたメインのコマ %d/%d\n",
                           phase, counts[0], counts[1], counts[2], counts[3],
                           main.isEmpty ? 0 : main[main.count / 2], main.last ?? 0, p.new, p.all)
        }
        return text
    }

    /// Heat and Low Power Mode (either can make iPadOS slow the screen down).
    static var deviceState: String {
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
        HoverLog.forget()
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
