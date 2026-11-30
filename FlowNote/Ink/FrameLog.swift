import QuartzCore
import UIKit

/// Developer frame log (Settings > tap the version 5 times > フレームを記録).
///
/// For each page add and each scroll it keeps every frame from 0.5 s before to 2 s after:
/// time, frame length, how long the main thread was held up, the time spent in the editor's
/// frame work and in the Metal draw, and the scroll position (to see jumps that are not dropped
/// frames), plus marks of what happened (let go, page added, animation ended, ink loaded,
/// autosave, ...). "ログを書き出す" shares the file (save it to the Files app).
final class FrameLog: NSObject {
    static let shared = FrameLog()
    static let defaultsKey = "FlowNoteFrameLog"

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.defaultsKey) }

    private struct Frame {
        var t: CFTimeInterval; var dt: Double; var work: Double; var draw: Double
        var wait: Double; var gpu: Double; var tiles: Int; var skipped: Bool; var y: Double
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
    private var pending = Frame(t: 0, dt: 0, work: 0, draw: 0, wait: 0, gpu: 0, tiles: 0, skipped: false, y: 0)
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
    }

    func stop() {
        link?.invalidate()
        link = nil
        last = 0
    }

    /// The editor reports its frame work, Metal draw (of which waiting for a drawable), the GPU
    /// time of frames finished meanwhile, tiles drawn and the scroll position.
    func editorFrame(work: Double, draw: Double, wait: Double, gpu: Double, tiles: Int, skipped: Bool, y: Double) {
        guard link != nil else { return }
        pending.work += work
        pending.draw += draw
        pending.wait += wait
        pending.gpu = max(pending.gpu, gpu)
        pending.tiles = max(pending.tiles, tiles)
        pending.skipped = pending.skipped || skipped
        pending.y = y
    }

    /// Something happened (shown in the log at this time).
    func mark(_ text: String) {
        guard link != nil else { return }
        let now = CACurrentMediaTime()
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
        pending = Frame(t: 0, dt: 0, work: 0, draw: 0, wait: 0, gpu: 0, tiles: 0, skipped: false, y: pending.y)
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
        text += String(format: "後: 落ちたコマ %d / 最長 %.1fms\n", dropped, longest)
        // Uneven pace (8 ms and 17 ms frames mixed) shows as judder even without long frames.
        let drawn = after.filter { $0.draw > 0 }.map(\.draw).sorted()
        let gpus = after.map(\.gpu).filter { $0 > 0 }.sorted()
        let waits = after.filter { $0.draw > 0 }.map(\.wait).sorted()
        func median(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs[xs.count / 2] }
        text += String(format: "後: 間隔が乱れたコマ %d / %d（%.0f%%） / 描画 中央 %.1fms（うち画面待ち %.1fms） / GPU 中央 %.1fms 最大 %.1fms / 見送り %d\n",
                       late.count, after.count, after.isEmpty ? 0 : Double(late.count) / Double(after.count) * 100,
                       median(drawn), median(waits), median(gpus), gpus.last ?? 0, after.filter(\.skipped).count)
        text += "状態: \(event.context) / \(Self.deviceState)\n"
        text += "   時刻ms   長さms  止まりms  処理ms  描画ms  画面待ち   GPUms タイル   位置y\n"
        var marks = event.marks.sorted { $0.0 < $1.0 }
        for frame in event.frames {
            while let mark = marks.first, mark.0 <= frame.t {
                text += String(format: "%8.1f  ← %@\n", (mark.0 - event.start) * 1000, mark.1)
                marks.removeFirst()
            }
            let stall = max(0, frame.dt - frameTime * 1000)
            text += String(format: "%8.1f %8.1f %8.1f %7.1f %7.1f %8.1f %7.1f %5d %8.1f%@\n", (frame.t - event.start) * 1000,
                           frame.dt, stall, frame.work, frame.draw, frame.wait, frame.gpu, frame.tiles, frame.y,
                           (frame.skipped ? "  見送り" : "") + (frame.dt > frameTime * 1500 ? "  ★" : ""))
        }
        for mark in marks { text += String(format: "%8.1f  ← %@\n", (mark.0 - event.start) * 1000, mark.1) }
        text += "\n"
        guard let data = text.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: fileURL)
        }
    }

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
        try? FileManager.default.removeItem(at: fileURL)
    }
}
