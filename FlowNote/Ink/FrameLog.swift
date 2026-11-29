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

    private struct Frame { var t: CFTimeInterval; var dt: Double; var work: Double; var draw: Double; var y: Double }
    private struct Event { var name: String; var start: CFTimeInterval; var end: CFTimeInterval; var frames: [Frame]; var marks: [(CFTimeInterval, String)] }

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var frameTime: CFTimeInterval = 1.0 / 120
    private var recent: [Frame] = []           // the last 0.5 s, always
    private var recentMarks: [(CFTimeInterval, String)] = []
    private var events: [Event] = []           // open events (until 2 s after their start)
    private var pending: (work: Double, draw: Double, y: Double) = (0, 0, 0)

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

    /// The editor reports its frame work, Metal draw and scroll position for the current frame.
    func editorFrame(work: Double, draw: Double, y: Double) {
        guard link != nil else { return }
        pending = (pending.work + work, pending.draw + draw, y)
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
                            marks: recentMarks.filter { now - $0.0 <= 0.5 } + [(now, "▶︎ \(name)")]))
    }

    @objc private func tick(_ link: CADisplayLink) {
        if link.targetTimestamp > link.timestamp { frameTime = link.targetTimestamp - link.timestamp }
        defer { last = link.timestamp }
        guard last > 0 else { return }
        let frame = Frame(t: link.timestamp, dt: (link.timestamp - last) * 1000, work: pending.work, draw: pending.draw, y: pending.y)
        pending = (0, 0, pending.y)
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
        let late = event.frames.filter { $0.t >= event.start && $0.dt > frameTime * 1500 }
        let dropped = late.reduce(0) { $0 + Int(($1.dt / (frameTime * 1000)).rounded()) - 1 }
        let longest = event.frames.filter { $0.t >= event.start }.map(\.dt).max() ?? 0
        text += String(format: "後: 落ちたコマ %d / 最長 %.1fms\n", dropped, longest)
        text += "   時刻ms   長さms  止まりms  処理ms  描画ms   位置y\n"
        var marks = event.marks.sorted { $0.0 < $1.0 }
        for frame in event.frames {
            while let mark = marks.first, mark.0 <= frame.t {
                text += String(format: "%8.1f  ← %@\n", (mark.0 - event.start) * 1000, mark.1)
                marks.removeFirst()
            }
            let stall = max(0, frame.dt - frameTime * 1000)
            text += String(format: "%8.1f %8.1f %8.1f %7.1f %7.1f %8.1f%@\n", (frame.t - event.start) * 1000, frame.dt, stall,
                           frame.work, frame.draw, frame.y, frame.dt > frameTime * 1500 ? "  ★" : "")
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

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
