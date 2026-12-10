import QuartzCore
import UIKit

/// CI only: records the main thread's frame intervals with a display link and counts frames
/// that came late (longer than 1.5 x the frame time), before and after `mark()`.
final class FrameRecorder: NSObject {
    private var link: CADisplayLink?
    private var times: [CFTimeInterval] = []
    private var markIndex = 0
    private var frameTime: CFTimeInterval = 1.0 / 60
    /// The frame rate asked for (120: ProMotion; the display gives what it can, `frameMs` says).
    var rate: Float = 60

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        times.append(link.timestamp)
        if link.targetTimestamp > link.timestamp { frameTime = link.targetTimestamp - link.timestamp }
    }

    /// The action happens now.
    func mark() {
        markIndex = times.count
    }

    /// Stops and returns {beforeDropped, beforeLongestMs, afterDropped, afterLongestMs, frameMs}.
    func stop() -> [String: Any] {
        link?.invalidate()
        link = nil
        func stats(_ range: Range<Int>) -> (Int, Double) {
            guard range.count > 1 else { return (0, 0) }
            var dropped = 0
            var longest: CFTimeInterval = 0
            for i in (range.lowerBound + 1)..<range.upperBound {
                let gap = times[i] - times[i - 1]
                longest = max(longest, gap)
                if gap > frameTime * 1.5 { dropped += Int((gap / frameTime).rounded()) - 1 }
            }
            return (dropped, longest * 1000)
        }
        let before = stats(0..<min(markIndex, times.count))
        let after = stats(max(markIndex - 1, 0)..<times.count)
        return ["beforeDropped": before.0, "beforeLongestMs": before.1,
                "afterDropped": after.0, "afterLongestMs": after.1, "frameMs": frameTime * 1000]
    }
}

/// CI only: runs `step` once per frame until it sets `done`.
final class DisplayLinkLoop: NSObject {
    private var link: CADisplayLink?
    private let step: (inout Bool) -> Void
    private var keepAlive: DisplayLinkLoop?

    init(_ step: @escaping (inout Bool) -> Void) {
        self.step = step
    }

    func start() {
        keepAlive = self
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        var done = false
        step(&done)
        if done {
            link?.invalidate()
            link = nil
            keepAlive = nil
        }
    }
}
