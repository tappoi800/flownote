import CoreGraphics
import Foundation

/// Finds the "hook" at the end (or start) of a stroke written with the Pencil: the short flick
/// the hand makes as the tip leaves the glass (or touches down), which digital ink records and
/// paper does not. Pressure is used only to tell it apart; the pen's width does not change.
///
/// The end: the samples after the last one with pressure ("strong": at least `forceRatio` x the
/// mean pressure so far) are cut when all of these hold:
/// - they are short: at most `maxLength` long (canvas units), and at least a twelfth of it;
/// - the pressure went suddenly: from twice that limit within `maxLength` before them;
/// - they turn away: from the direction of the stroke just before by `minAngle` or more.
/// The start: the same, mirrored, for the samples before the first one with pressure (against
/// the median pressure of the stroke's first stretch), decided once the stroke has gone three
/// times `maxLength` (or when the pen lifts, if sooner).
/// A deliberate flick (the hane of し, は, よ) keeps pressure on most of its length and goes on in
/// its own direction where the pressure finally fades, so it is kept.
///
/// `Tracker` takes the samples as they come, so the editor knows while the stroke is written
/// which sample a hook at the end would be cut after (it saves the modeler's state just before
/// feeding each such sample, and goes back to it on lifting).
enum PenHookTrim {
    struct Sample: Equatable {
        var point: CGPoint
        var time: TimeInterval
        /// 0...1 (force / maximum possible force).
        var force: CGFloat
    }

    struct Settings: Equatable {
        /// 0 = off (strokes exactly as before); 1 = strongest.
        var strength: CGFloat
        /// "Nearly no pressure": this fraction of the stroke's typical pressure (at strength 0.5).
        var forceRatio: CGFloat
        /// Longest part that can be cut, canvas units (at strength 0.5).
        var maxLength: CGFloat
        /// Smallest turn that counts as a hook, radians (at strength 0.5).
        var minAngle: CGFloat

        /// The thresholds at this strength: stronger cuts at more pressure, longer, at smaller turns.
        var effective: (force: CGFloat, length: CGFloat, angle: CGFloat) {
            let s = max(0, min(1, strength))
            return (forceRatio * 2 * s, maxLength * 2 * s, minAngle * (1.5 - s))
        }
    }

    struct Tracker {
        let settings: Settings
        private(set) var samples: [Sample] = []
        /// Mean pressure of samples 0...i.
        private var means: [CGFloat] = []
        /// Sample i had pressure (at least the limit, against the mean so far).
        private(set) var strong: [Bool] = []
        private var forceSum: CGFloat = 0

        init(_ settings: Settings) { self.settings = settings }

        /// Adds a sample; true when it is strong.
        @discardableResult
        mutating func add(_ sample: Sample) -> Bool {
            samples.append(sample)
            forceSum += sample.force
            let mean = forceSum / CGFloat(samples.count)
            means.append(mean)
            let isStrong = mean > 0 && sample.force >= settings.effective.force * mean
            strong.append(isStrong)
            return isStrong
        }

        /// The samples to cut at the start: nil while it cannot be told yet (the stroke has not
        /// gone far enough); `final` tells it with what there is (the pen lifted).
        func headCut(final: Bool) -> Int? {
            let n = samples.count
            let limits = settings.effective
            guard n >= 2, settings.strength > 0 else { return final ? 0 : nil }
            let travelled = PenHookTrim.length(samples, 0, n - 1)
            guard final || travelled >= 3 * limits.length else { return nil }
            let typical = samples.map(\.force).sorted()[n / 2]
            guard typical > 0 else { return 0 }
            let low = limits.force * typical
            var p = 0
            while p < n, samples[p].force < low { p += 1 }
            guard p > 0, p < n - 1 else { return 0 }
            let length = PenHookTrim.length(samples, 0, p)
            guard length <= limits.length, length >= settings.maxLength / 12 else { return 0 }
            var j = p
            while j < n - 1, samples[j].force < 2 * low { j += 1 }
            guard samples[j].force >= 2 * low, PenHookTrim.length(samples, p, j) <= limits.length else { return 0 }
            // Mirrored: the stroke after the corner, against the part before it.
            guard let after = PenHookTrim.point(samples, from: p, distance: max(length, limits.length / 2), step: 1, end: n - 1)
            else { return 0 }
            return PenHookTrim.turns(before: after, corner: samples[p].point, end: samples[0].point, limit: limits.angle) ? p : 0
        }

        /// The samples to cut at the end (the stroke starting at `start`, after a hook cut there).
        func tailCut(start: Int = 0) -> Int {
            let n = samples.count
            let limits = settings.effective
            guard settings.strength > 0, n - start >= 3 else { return 0 }
            // The last sample with pressure; the ones after it have none.
            guard let k = (start..<n).last(where: { strong[$0] }), k >= start + 1, k < n - 1 else { return 0 }
            let length = PenHookTrim.length(samples, k, n - 1)
            guard length <= limits.length, length >= settings.maxLength / 12 else { return 0 }
            let low = limits.force * means[k]
            var j = k
            while j > start, samples[j].force < 2 * low { j -= 1 }
            guard samples[j].force >= 2 * low, PenHookTrim.length(samples, j, k) <= limits.length else { return 0 }
            guard let before = PenHookTrim.point(samples, from: k, distance: max(length, limits.length / 2), step: -1, end: start)
            else { return 0 }
            return PenHookTrim.turns(before: before, corner: samples[k].point, end: samples[n - 1].point, limit: limits.angle) ? n - 1 - k : 0
        }
    }

    /// The samples to keep (a range of `samples`); all of them when nothing is cut. The same
    /// as the editor does while the stroke is written and when the pen lifts.
    static func kept(_ samples: [Sample], _ settings: Settings) -> Range<Int> {
        let all = 0..<samples.count
        guard settings.strength > 0, samples.count >= 3 else { return all }
        var tracker = Tracker(settings)
        var head: Int?
        for sample in samples {
            tracker.add(sample)
            if head == nil { head = tracker.headCut(final: false) }
        }
        let start = head ?? tracker.headCut(final: true) ?? 0
        let end = samples.count - tracker.tailCut(start: start)
        return end - start >= 2 ? start..<end : all
    }

    // MARK: Geometry

    static func length(_ samples: [Sample], _ a: Int, _ b: Int) -> CGFloat {
        guard b > a else { return 0 }
        var total: CGFloat = 0
        for i in a..<b {
            total += hypot(samples[i + 1].point.x - samples[i].point.x, samples[i + 1].point.y - samples[i].point.y)
        }
        return total
    }

    /// The sample about `distance` along the stroke from `index` (going `step` +1 or -1, not
    /// past `end`); nil if there is not a tenth of that.
    static func point(_ samples: [Sample], from index: Int, distance: CGFloat, step: Int, end: Int) -> CGPoint? {
        var walked: CGFloat = 0
        var i = index
        while i != end, walked < distance {
            let next = i + step
            walked += hypot(samples[next].point.x - samples[i].point.x, samples[next].point.y - samples[i].point.y)
            i = next
        }
        return walked >= distance / 10 ? samples[i].point : nil
    }

    /// The turn at `corner` between coming from `before` and going to `end` is `limit` or more.
    static func turns(before: CGPoint, corner: CGPoint, end: CGPoint, limit: CGFloat) -> Bool {
        let a = CGVector(dx: corner.x - before.x, dy: corner.y - before.y)
        let b = CGVector(dx: end.x - corner.x, dy: end.y - corner.y)
        let la = hypot(a.dx, a.dy), lb = hypot(b.dx, b.dy)
        guard la > 0, lb > 0 else { return false }
        let cosine = max(-1, min(1, (a.dx * b.dx + a.dy * b.dy) / (la * lb)))
        return acos(cosine) >= limit
    }
}
