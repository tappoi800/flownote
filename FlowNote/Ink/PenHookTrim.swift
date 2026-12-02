import CoreGraphics
import Foundation

/// Finds the "hook" at the end (or start) of a stroke written with the Pencil: the short flick
/// the hand makes as the tip leaves the glass (or touches down), which digital ink records and
/// paper does not. Pressure is used only to tell it apart; the pen's width does not change.
///
/// A hook is cut only when all of these hold at that end of the stroke:
/// - the pressure there is nearly gone: below `forceRatio` x the stroke's typical (median) pressure;
/// - it went there suddenly: from twice that to below it within `maxLength`;
/// - that part is short: at most `maxLength` long (canvas units);
/// - it turns away: its direction differs from the stroke just before it by `minAngle` or more.
/// A deliberate flick (the hane of し, は, よ) keeps pressure on most of its length and goes on in
/// its own direction where the pressure finally fades, so it is kept.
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

    /// The samples to keep (a range of `samples`); all of them when nothing is cut.
    static func kept(_ samples: [Sample], _ settings: Settings) -> Range<Int> {
        let all = 0..<samples.count
        guard settings.strength > 0, samples.count >= 4 else { return all }
        let tail = cut(samples, settings)
        let head = cut(Array(samples.reversed()), settings)
        let lower = head, upper = samples.count - tail
        // Never cut a stroke away: keep at least two samples.
        guard upper - lower >= 2 else { return all }
        return lower..<upper
    }

    /// How many samples to cut from the end of `samples`.
    static func cut(_ samples: [Sample], _ settings: Settings) -> Int {
        let n = samples.count
        guard n >= 4 else { return 0 }
        let forces = samples.map(\.force).sorted()
        let typical = forces[n / 2]
        guard typical > 0 else { return 0 }
        let limits = settings.effective
        let low = limits.force * typical
        // The part at the end with nearly no pressure: samples t..<n.
        var t = n
        while t > 0, samples[t - 1].force < low { t -= 1 }
        guard t < n, t >= 2 else { return 0 }
        // Its length, from the last sample with pressure. Shorter than a twelfth of the longest
        // (half a point on screen, by default) does not show: left as it is.
        let length = pathLength(samples, from: t - 1, to: n - 1)
        guard length <= limits.length, length >= settings.maxLength / 12 else { return 0 }
        // Sudden: the pressure was at least twice the limit a short way before.
        var j = t - 1
        while j > 0, samples[j].force < 2 * low { j -= 1 }
        guard samples[j].force >= 2 * low, pathLength(samples, from: j, to: t - 1) <= limits.length else { return 0 }
        // Turning away: the direction of the cut part against the stroke just before it.
        let corner = samples[t - 1].point
        let end = samples[n - 1].point
        guard let before = pointBefore(samples, index: t - 1, distance: max(length, limits.length / 2)) else { return 0 }
        let a = CGVector(dx: corner.x - before.x, dy: corner.y - before.y)
        let b = CGVector(dx: end.x - corner.x, dy: end.y - corner.y)
        let la = hypot(a.dx, a.dy), lb = hypot(b.dx, b.dy)
        guard la > 0, lb > 0 else { return 0 }
        let cosine = max(-1, min(1, (a.dx * b.dx + a.dy * b.dy) / (la * lb)))
        return acos(cosine) >= limits.angle ? n - t : 0
    }

    private static func pathLength(_ samples: [Sample], from a: Int, to b: Int) -> CGFloat {
        guard b > a else { return 0 }
        var total: CGFloat = 0
        for i in a..<b {
            total += hypot(samples[i + 1].point.x - samples[i].point.x, samples[i + 1].point.y - samples[i].point.y)
        }
        return total
    }

    /// The sample about `distance` back along the stroke from `index` (nil if the stroke is
    /// shorter than a tenth of that before it).
    private static func pointBefore(_ samples: [Sample], index: Int, distance: CGFloat) -> CGPoint? {
        var walked: CGFloat = 0
        var i = index
        while i > 0, walked < distance {
            walked += hypot(samples[i].point.x - samples[i - 1].point.x, samples[i].point.y - samples[i - 1].point.y)
            i -= 1
        }
        return walked >= distance / 10 ? samples[i].point : nil
    }
}
