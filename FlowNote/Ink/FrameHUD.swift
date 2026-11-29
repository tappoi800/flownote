import QuartzCore
import UIKit

/// Developer switch (Settings > tap the version 5 times > フレーム計測を表示): a small readout in
/// the editor's corner with, for the last page add and for the last scroll, the frames that came
/// late, the longest frame and the longest Metal draw. For checking smoothness on the device.
final class FrameHUD: NSObject {
    static let defaultsKey = "FlowNoteFrameHUD"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    let label = UILabel()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var frameTime: CFTimeInterval = 1.0 / 60
    private var current: (name: String, dropped: Int, longest: CFTimeInterval, draw: Double, end: CFTimeInterval?)?
    private var lines: [String: String] = [:]

    override init() {
        super.init()
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        label.numberOfLines = 0
        label.layer.cornerRadius = 6
        label.clipsToBounds = true
        label.isUserInteractionEnabled = false
        label.text = " フレーム計測: ページ追加・スクロールを待っています "
    }

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    /// Starts measuring an event ("ページ追加" for `duration` seconds, or "スクロール" until `end`).
    func begin(_ name: String, duration: CFTimeInterval? = nil) {
        current = (name, 0, 0, 0, duration.map { CACurrentMediaTime() + $0 })
        last = 0
    }

    func end() {
        guard let event = current else { return }
        lines[event.name] = String(format: "%@: 落ちたコマ %d / 最長 %.0fms / 描画最長 %.1fms",
                                   event.name, event.dropped, event.longest * 1000, event.draw)
        current = nil
        label.text = lines.keys.sorted().compactMap { lines[$0] }.map { " \($0) " }.joined(separator: "\n")
            + String(format: "\n 1コマ %.1fms ", frameTime * 1000)
    }

    /// The editor reports each Metal draw (milliseconds).
    func noteDraw(_ ms: Double) {
        guard var event = current else { return }
        event.draw = max(event.draw, ms)
        current = event
    }

    @objc private func tick(_ link: CADisplayLink) {
        if link.targetTimestamp > link.timestamp { frameTime = link.targetTimestamp - link.timestamp }
        defer { last = link.timestamp }
        guard var event = current, last > 0 else { return }
        let gap = link.timestamp - last
        event.longest = max(event.longest, gap)
        if gap > frameTime * 1.5 { event.dropped += Int((gap / frameTime).rounded()) - 1 }
        current = event
        if let end = event.end, CACurrentMediaTime() >= end { self.end() }
    }
}
