import CoreGraphics
import Foundation

/// Geometry for erasing: the partial eraser, scribble detection and "does this touch that".
/// Everything is in canvas units (the same units the strokes are stored in).
enum InkGeometry {
    // MARK: - Polyline helpers

    /// Cumulative arc length at each point.
    static func arcLengths(_ points: [CGPoint]) -> [CGFloat] {
        var result = [CGFloat](repeating: 0, count: points.count)
        for i in 1..<max(points.count, 1) {
            result[i] = result[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        return result
    }

    static func length(_ points: [CGPoint]) -> CGFloat {
        arcLengths(points).last ?? 0
    }

    /// The point at arc length `s` along the polyline.
    static func point(at s: CGFloat, _ points: [CGPoint], _ arc: [CGFloat]) -> CGPoint {
        guard points.count > 1 else { return points.first ?? .zero }
        if s <= 0 { return points[0] }
        if s >= arc[arc.count - 1] { return points[points.count - 1] }
        var lo = 0, hi = arc.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if arc[mid] <= s { lo = mid } else { hi = mid }
        }
        let span = arc[hi] - arc[lo]
        let t = span > 0 ? (s - arc[lo]) / span : 0
        return CGPoint(x: points[lo].x + (points[hi].x - points[lo].x) * t,
                       y: points[lo].y + (points[hi].y - points[lo].y) * t)
    }

    // MARK: - Dashed and dotted lines

    /// The drawn parts of a dashed or dotted line along `points` (nil: solid, drawn whole):
    /// each a polyline drawn with round ends, a dot a single point. `phase` is where along its
    /// pattern the line starts (same units as the points): a piece cut from a line keeps the
    /// pattern where it was.
    static func patternPieces(_ points: [CGPoint], style: LineStyle, width: CGFloat, phase: CGFloat) -> [[CGPoint]]? {
        guard let pattern = style.pattern(width: width), pattern.period > 0.0001, let first = points.first else { return nil }
        if points.count == 1 { return [[first]] }
        let arc = arcLengths(points)
        let total = arc[arc.count - 1]
        // Very many pieces (a long line drawn very thin): drawn solid.
        guard total / pattern.period < 20_000 else { return nil }
        var start = -phase.truncatingRemainder(dividingBy: pattern.period)
        if start > 0 { start -= pattern.period }
        var out: [[CGPoint]] = []
        out.reserveCapacity(Int(total / pattern.period) + 2)
        var j = 1  // the first point after the piece's start
        while start <= total {
            if pattern.on <= 0 {
                if start >= 0 { out.append([point(at: start, points, arc)]) }
            } else {
                let a = max(start, 0), b = min(start + pattern.on, total)
                if b > a || (b == a && start >= 0) {
                    while j < arc.count - 1 && arc[j] <= a { j += 1 }
                    var piece = [point(at: a, points, arc)]
                    var k = j
                    while k < arc.count - 1 && arc[k] < b {
                        piece.append(points[k])
                        k += 1
                    }
                    piece.append(point(at: b, points, arc))
                    out.append(piece)
                }
            }
            start += pattern.period
        }
        return out
    }

    /// How far along `points` (arc length) the point `p` on it is, looking from `from` on.
    static func arcPosition(of p: CGPoint, along points: [CGPoint], from: CGFloat = 0) -> CGFloat {
        guard points.count > 1 else { return 0 }
        let arc = arcLengths(points)
        var best = CGFloat.infinity, position = from
        for i in 0..<(points.count - 1) where arc[i + 1] >= from {
            let a = points[i], b = points[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0), 1) : 0
            let d = hypot(a.x + dx * t - p.x, a.y + dy * t - p.y)
            if d < best {
                best = d
                position = arc[i] + t * (arc[i + 1] - arc[i])
                if d < 1e-4 { break }
            }
        }
        return position
    }

    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
        return hypot(p.x - (a.x + dx * t), p.y - (a.y + dy * t))
    }

    // MARK: - Partial eraser

    /// Cuts out of `stroke` every part within `radius` of `center` (measured to the edge of the
    /// stroke), widened by `extra` along the stroke on both sides. Returns nil if the stroke is not
    /// touched, otherwise the remaining pieces (possibly none). Pieces keep the stroke's width.
    static func erase(_ stroke: InkStroke, center: CGPoint, radius: CGFloat, extra: CGFloat) -> [InkStroke]? {
        let reach = radius + stroke.width / 2
        let box = stroke.bounds.insetBy(dx: -reach, dy: -reach)
        guard box.contains(center), let first = stroke.points.first else { return nil }
        let points = stroke.points

        if points.count == 1 {
            return hypot(first.x - center.x, first.y - center.y) <= reach ? [] : nil
        }

        let arc = arcLengths(points)
        var removed: [(CGFloat, CGFloat)] = []
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let d = CGPoint(x: b.x - a.x, y: b.y - a.y)
            let f = CGPoint(x: a.x - center.x, y: a.y - center.y)
            let qa = d.x * d.x + d.y * d.y
            let qb = 2 * (f.x * d.x + f.y * d.y)
            let qc = f.x * f.x + f.y * f.y - reach * reach
            var t0: CGFloat, t1: CGFloat
            if qa == 0 {
                guard qc <= 0 else { continue }
                t0 = 0; t1 = 1
            } else {
                let disc = qb * qb - 4 * qa * qc
                guard disc >= 0 else { continue }
                let root = disc.squareRoot()
                t0 = (-qb - root) / (2 * qa)
                t1 = (-qb + root) / (2 * qa)
                guard t1 >= 0, t0 <= 1 else { continue }
                t0 = max(t0, 0); t1 = min(t1, 1)
            }
            let segLength = arc[i + 1] - arc[i]
            removed.append((arc[i] + t0 * segLength - extra, arc[i] + t1 * segLength + extra))
        }
        guard !removed.isEmpty else { return nil }

        // Merge removed intervals, then keep the complement.
        removed.sort { $0.0 < $1.0 }
        var merged: [(CGFloat, CGFloat)] = []
        for r in removed {
            if let last = merged.last, r.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, r.1)
            } else {
                merged.append(r)
            }
        }
        let total = arc[arc.count - 1]
        var kept: [(CGFloat, CGFloat)] = []
        var cursor: CGFloat = 0
        for r in merged {
            if r.0 > cursor { kept.append((cursor, min(r.0, total))) }
            cursor = max(cursor, r.1)
        }
        if cursor < total { kept.append((cursor, total)) }

        let minPiece = max(stroke.width * 0.25, 0.3)
        return kept.compactMap { k0, k1 -> InkStroke? in
            guard k1 - k0 >= minPiece else { return nil }
            var piece = [point(at: k0, points, arc)]
            for i in 0..<points.count where arc[i] > k0 && arc[i] < k1 {
                piece.append(points[i])
            }
            piece.append(point(at: k1, points, arc))
            let result = InkStroke(width: stroke.width, color: stroke.color)
            result.points = piece
            // A dashed or dotted piece keeps the pattern where it was.
            result.style = stroke.style
            result.phase = stroke.phase + k0
            result.paints = stroke.paints
            result.written = stroke.written
            return result
        }
    }

    // MARK: - Scribble ("gosh-gosh") detection

    /// How many times, on average, the stroke passes over the same spot: the number of times it
    /// enters a grid cell divided by the number of distinct cells. Writing and a single circle
    /// give about 1, a circle drawn twice about 2, a scribble 3 or more.
    static func passes(_ points: [CGPoint], cell: CGFloat) -> (passes: CGFloat, cells: Int) {
        guard points.count > 1, cell > 0 else { return (0, 0) }
        struct Cell: Hashable { let x: Int; let y: Int }
        func cellOf(_ p: CGPoint) -> Cell { Cell(x: Int((p.x / cell).rounded(.down)), y: Int((p.y / cell).rounded(.down))) }

        var unique = Set<Cell>()
        var entries = 0
        var current = cellOf(points[0])
        unique.insert(current)
        entries = 1
        let step = cell / 3
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let n = max(Int((hypot(b.x - a.x, b.y - a.y) / step).rounded(.up)), 1)
            for k in 1...n {
                let t = CGFloat(k) / CGFloat(n)
                let c = cellOf(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                if c != current {
                    current = c
                    entries += 1
                    unique.insert(c)
                }
            }
        }
        return (CGFloat(entries) / CGFloat(unique.count), unique.count)
    }

    /// True if the stroke looks like a scribble: long enough and passing over the same spots at
    /// least `threshold` times on average.
    static func isScribble(_ stroke: InkStroke, threshold: CGFloat, cell: CGFloat) -> Bool {
        guard length(stroke.points) > cell * 6 else { return false }
        let (passes, cells) = passes(stroke.points, cell: cell)
        return cells >= 4 && passes >= threshold
    }

    /// How many times the stroke crosses itself. Loops that drift a little at each turn (a common
    /// way of scribbling) cross each other many times: 3 loops about 6-7, 4 loops about 12. The
    /// loop of 「あ」, a circle drawn twice or cursive "llll" cross only about 4 times.
    static func selfIntersections(_ points: [CGPoint], step: CGFloat) -> Int {
        // Resample to about `step` spacing so jitter does not add tiny crossings.
        var path: [CGPoint] = []
        for p in resample(points, step: step / 2) where path.last.map({ hypot(p.x - $0.x, p.y - $0.y) >= step }) ?? true {
            path.append(p)
        }
        guard path.count >= 4 else { return 0 }
        func side(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (c.y - a.y) * (b.x - a.x) - (b.y - a.y) * (c.x - a.x)
        }
        var count = 0
        let n = path.count - 1
        for i in 0..<n {
            let a = path[i], b = path[i + 1]
            let minX = min(a.x, b.x), maxX = max(a.x, b.x), minY = min(a.y, b.y), maxY = max(a.y, b.y)
            // Skip neighbouring segments, which always touch.
            var j = i + 3
            while j < n {
                let c = path[j], d = path[j + 1]
                if max(c.x, d.x) >= minX, min(c.x, d.x) <= maxX, max(c.y, d.y) >= minY, min(c.y, d.y) <= maxY,
                   (side(a, b, c) > 0) != (side(a, b, d) > 0),
                   (side(c, d, a) > 0) != (side(c, d, b) > 0) {
                    count += 1
                }
                j += 1
            }
        }
        return count
    }

    /// A scribble either crosses itself at least `minCrossings` times (drifting loops) or passes
    /// over the same spots at least `minPasses` times on average (back and forth on one place).
    static func isScribble(_ stroke: InkStroke, minCrossings: Int, minPasses: CGFloat, cell: CGFloat) -> Bool {
        guard length(stroke.points) > cell * 6 else { return false }
        if selfIntersections(stroke.points, step: cell * 3 / 8) >= minCrossings { return true }
        return isScribble(stroke, threshold: minPasses, cell: cell)
    }

    // MARK: - Scribble over existing ink (the rule in use)

    /// Points about `step` apart along the stroke.
    static func evenlySpaced(_ points: [CGPoint], step: CGFloat) -> [CGPoint] {
        var out: [CGPoint] = []
        for p in resample(points, step: step / 4) where out.last.map({ hypot(p.x - $0.x, p.y - $0.y) >= step }) ?? true {
            out.append(p)
        }
        return out
    }

    /// How many times the stroke swings back and forth: reversals across its main direction of
    /// travel (zigzag, wavy scratch-out, loops) plus reversals along it (back and forth on one
    /// place). A reversal counts once the stroke has come back at least `minSwing` (or 15% of its
    /// extent in that direction), so hand jitter is ignored.
    /// Simulated: zigzags and wavy scratch-outs 3-7, drifting loops 5, a circle 2, a straight line 0.
    static func swingCount(_ points: [CGPoint], step: CGFloat, minSwing: CGFloat) -> Int {
        let profile = swingProfile(points, step: step, minSwing: minSwing)
        return profile.across + profile.along
    }

    struct SwingProfile {
        /// Reversals across / along the main direction of travel.
        var across = 0
        var along = 0
        /// Extent of the stroke along / across the main direction of travel.
        var extentAlong: CGFloat = 0
        var extentAcross: CGFloat = 0
    }

    static func swingProfile(_ points: [CGPoint], step: CGFloat, minSwing: CGFloat) -> SwingProfile {
        let path = evenlySpaced(points, step: step)
        guard path.count >= 4 else { return SwingProfile() }
        let n = CGFloat(path.count)
        let mx = path.reduce(0) { $0 + $1.x } / n
        let my = path.reduce(0) { $0 + $1.y } / n
        var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0
        for p in path {
            sxx += (p.x - mx) * (p.x - mx)
            syy += (p.y - my) * (p.y - my)
            sxy += (p.x - mx) * (p.y - my)
        }
        let angle = 0.5 * atan2(2 * sxy, sxx - syy)  // main direction of travel
        let along = path.map { ($0.x - mx) * cos(angle) + ($0.y - my) * sin(angle) }
        let across = path.map { -($0.x - mx) * sin(angle) + ($0.y - my) * cos(angle) }

        func reversals(_ values: [CGFloat]) -> Int {
            guard let lo = values.min(), let hi = values.max() else { return 0 }
            let h = max(minSwing, (hi - lo) * 0.15)
            var count = 0
            var direction = 0
            var extreme = values[0]
            for v in values.dropFirst() {
                switch direction {
                case 0:
                    if v - extreme >= h { direction = 1; extreme = v } else if extreme - v >= h { direction = -1; extreme = v }
                case 1:
                    if v > extreme { extreme = v } else if extreme - v >= h { count += 1; direction = -1; extreme = v }
                default:
                    if v < extreme { extreme = v } else if v - extreme >= h { count += 1; direction = 1; extreme = v }
                }
            }
            return count
        }
        return SwingProfile(across: reversals(across), along: reversals(along),
                            extentAlong: (along.max() ?? 0) - (along.min() ?? 0),
                            extentAcross: (across.max() ?? 0) - (across.min() ?? 0))
    }

    /// How many times the stroke crosses the centre lines of the other strokes.
    static func inkCrossings(_ stroke: InkStroke, others: [InkStroke], step: CGFloat) -> Int {
        let path = evenlySpaced(stroke.points, step: step)
        guard path.count >= 2 else { return 0 }
        func side(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (c.y - a.y) * (b.x - a.x) - (b.y - a.y) * (c.x - a.x)
        }
        let box = stroke.bounds
        var count = 0
        for other in others where other.points.count >= 2 && other.bounds.intersects(box.insetBy(dx: -1, dy: -1)) {
            let q = other.points
            for i in 0..<(path.count - 1) {
                let a = path[i], b = path[i + 1]
                let minX = min(a.x, b.x), maxX = max(a.x, b.x), minY = min(a.y, b.y), maxY = max(a.y, b.y)
                for j in 0..<(q.count - 1) {
                    let c = q[j], d = q[j + 1]
                    if max(c.x, d.x) >= minX, min(c.x, d.x) <= maxX, max(c.y, d.y) >= minY, min(c.y, d.y) <= maxY,
                       (side(a, b, c) > 0) != (side(a, b, d) > 0),
                       (side(c, d, a) > 0) != (side(c, d, b) > 0) {
                        count += 1
                    }
                }
            }
        }
        return count
    }

    // MARK: - What a scribble erases (the rule in use)

    /// Distance from `p` to the stroke's centre line.
    static func distance(from p: CGPoint, toStroke stroke: InkStroke) -> CGFloat {
        let q = stroke.points
        guard let first = q.first else { return .infinity }
        if q.count == 1 { return hypot(p.x - first.x, p.y - first.y) }
        var best = CGFloat.infinity
        for i in 0..<(q.count - 1) { best = min(best, distance(from: p, toSegment: q[i], q[i + 1])) }
        return best
    }

    /// How many separate times `path` passes over the stroke's ink (comes within `radius` of its
    /// centre line). A pass ends once the path is more than twice `radius` away, so jitter at the
    /// edge does not count twice.
    static func passes(over stroke: InkStroke, path: [CGPoint], radius: CGFloat) -> Int {
        let box = stroke.bounds.insetBy(dx: -2 * radius, dy: -2 * radius)
        var count = 0
        var on = false
        for p in path {
            let d = box.contains(p) ? distance(from: p, toStroke: stroke) : .infinity
            if !on, d <= radius { count += 1; on = true } else if on, d > 2 * radius { on = false }
        }
        return count
    }

    /// How far a scribble "paints" around its own line: half the spacing between its passes (so a
    /// forward zigzag fills the band it sweeps), between `step` and 4 × `step`, and at most a
    /// quarter of the scribble's smaller extent (so a small scribble over a small character does
    /// not reach the next one).
    static func paintReach(_ profile: SwingProfile, step: CGFloat) -> CGFloat {
        let spacing = profile.across >= profile.along
            ? profile.extentAlong / CGFloat(profile.across + 1)
            : profile.extentAcross / CGFloat(profile.along + 1)
        let sizeCap = max(min(profile.extentAlong, profile.extentAcross) / 4, step)
        return min(max(spacing / 2, step), 4 * step, sizeCap)
    }

    /// How many turns `path` makes around `p` (0 for a point it does not go round). Loops round a
    /// point and passes back and forth on both sides of it both wind round it.
    static func windingTurns(of path: [CGPoint], around p: CGPoint) -> CGFloat {
        guard let first = path.first else { return 0 }
        var previous = atan2(first.y - p.y, first.x - p.x)
        var total: CGFloat = 0
        for q in path.dropFirst() {
            let a = atan2(q.y - p.y, q.x - p.x)
            var d = a - previous
            if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
            total += d
            previous = a
        }
        return abs(total) / (2 * .pi)
    }

    /// Fraction (0...1) of `stroke`'s length that the scribble paints: within `reach` (plus half
    /// the stroke's width) of `path`, or wound round by it at least 3/4 of a turn (inside its
    /// loops, or between its passes).
    static func coverage(of stroke: InkStroke, by path: [CGPoint], reach: CGFloat) -> CGFloat {
        let samples = resample(stroke.points, step: max(stroke.width, 0.5))
        guard !samples.isEmpty, !path.isEmpty else { return 0 }
        let r = reach + stroke.width / 2
        let r2 = r * r
        var covered = 0
        for s in samples {
            if path.contains(where: { ($0.x - s.x) * ($0.x - s.x) + ($0.y - s.y) * ($0.y - s.y) <= r2 })
                || windingTurns(of: path, around: s) >= 0.75 {
                covered += 1
            }
        }
        return CGFloat(covered) / CGFloat(samples.count)
    }

    /// Decides whether `scribble` is a scratch-out and, if so, which strokes it erases.
    ///
    /// - It is a scribble when it swings back and forth at least `minSwings` times AND its line
    ///   actually runs over existing ink at least `minInkPasses` times in all, or it goes round
    ///   some stroke at least `minTurnsRound` (2) times, touching it or not (only when
    ///   `scribbleByTurns`, the 「2周で消す」 switch). Circling a word once
    ///   is not a scribble, and writing on empty paper is never one.
    /// - Only once it is a scribble does it decide what to erase: the strokes it paints, i.e. that
    ///   lie near its line or inside its loops / between its passes (see `coverage`).
    ///   - A stroke the line runs over goes when at least `minCoverage` of it is painted; a
    ///     neighbour it only grazes keeps its strokes.
    ///   - A stroke the line never touches goes only when it is painted all over (90%): the inner
    ///     strokes and dots of a character scribbled round (「雲」, 「、」). A neighbour outside
    ///     the loops is not painted, so it stays. Circling a word alone erases nothing, because
    ///     it is not a scribble in the first place.
    /// - Returns nil if the stroke is not a scribble.
    ///
    /// The shape is measured on the raw input (`raw`), not on the smoothed stroke: smoothing
    /// flattens fast back-and-forth movement, which is exactly what a scribble is.
    ///
    /// Two more conditions keep deliberate drawing (a sine curve traced over an axis, a wavy line)
    /// from being taken for a scribble:
    /// - pace: at least `minSwingsPerSecond` reversals per second (scribbling is quick; this does
    ///   not depend on the size of the scribble or on the zoom);
    /// - density: for zigzag-like strokes, the spacing between swings is at most `maxSpacing` times
    ///   the swing height (a scratch-out packs its swings tightly; a sine curve's spacing is about
    ///   its height). Loops and back and forth on one place (reversals along the stroke) are exempt.
    static let minTurnsRound: CGFloat = 2

    static func scribbleTargets(_ scribble: InkStroke, raw: [CGPoint], others: [InkStroke], minSwings: Int,
                                minInkPasses: Int, minCoverage: CGFloat, step: CGFloat, duration: TimeInterval,
                                minSwingsPerSecond: CGFloat, maxSpacing: CGFloat,
                                scribbleByTurns: Bool = true) -> [InkStroke]? {
        let shape = raw.count >= 2 ? raw : scribble.points
        guard length(shape) > step * 6 else { return nil }
        let profile = swingProfile(shape, step: step, minSwing: step)
        let swings = profile.across + profile.along
        guard swings >= minSwings else { return nil }
        guard CGFloat(swings) / CGFloat(max(duration, 0.001)) >= minSwingsPerSecond else { return nil }
        // Density only applies to strokes that keep moving forward (a sine curve has no reversals
        // along its direction); loops come back along it and are exempt.
        if profile.across > profile.along, profile.along <= 1 {
            let spacing = profile.extentAlong / CGFloat(profile.across + 1)
            guard spacing <= maxSpacing * max(profile.extentAcross, step) else { return nil }
        }

        let reach = paintReach(profile, step: step)
        let path = evenlySpaced(shape, step: step / 2)
        guard let first = path.first else { return nil }
        var box = CGRect(origin: first, size: .zero)
        for p in path { box = box.union(CGRect(origin: p, size: .zero)) }
        box = box.insetBy(dx: -reach - step, dy: -reach - step)

        let scribbleSize = hypot(box.width, box.height)
        var totalPasses = 0
        var mostTurns: CGFloat = 0  // most turns made round any one stroke that fits inside
        var targets: [InkStroke] = []
        for stroke in others where stroke.bounds.insetBy(dx: -stroke.width, dy: -stroke.width).intersects(box) {
            let radius = (stroke.width + scribble.width) / 2 + step
            var n = passes(over: stroke, path: path, radius: radius)
            // Loops round a small mark (a dot, a short stroke) touch it only now and then, or not
            // at all. Turns round it are measured; once touched, each half turn counts as a pass.
            if hypot(stroke.bounds.width, stroke.bounds.height) <= 0.8 * scribbleSize {
                let centre = CGPoint(x: stroke.bounds.midX, y: stroke.bounds.midY)
                let turns = windingTurns(of: path, around: centre)
                mostTurns = max(mostTurns, turns)
                if n > 0 { n = max(n, Int(turns * 2)) }
            }
            totalPasses += n
            let c = coverage(of: stroke, by: path, reach: reach)
            if n > 0 ? c >= minCoverage : c >= 0.9 { targets.append(stroke) }
        }
        // Going round something several times is only ever done to scratch it out, touching or
        // not; circling a word once (about 1-1.5 turns) is not.
        guard totalPasses >= minInkPasses || (scribbleByTurns && mostTurns >= minTurnsRound) else { return nil }
        return targets
    }

    /// The rule in use: a stroke is a scribble when it swings back and forth at least `minSwings`
    /// times AND crosses existing ink at least `minInkCrossings` times. Writing happens on empty
    /// paper, so ordinary characters (even 「あ」 with its loop) do not cross ink and are never
    /// taken for scribbles, which lets the shape test be generous.
    static func isScribbleOverInk(_ stroke: InkStroke, others: [InkStroke], minSwings: Int, minInkCrossings: Int,
                                  step: CGFloat) -> Bool {
        guard length(stroke.points) > step * 8 else { return false }
        guard swingCount(stroke.points, step: step, minSwing: step) >= minSwings else { return false }
        return inkCrossings(stroke, others: others, step: step) >= minInkCrossings
    }

    // MARK: - Scribbled area

    /// Convex hull (counter-clockwise, Andrew's monotone chain).
    static func convexHull(_ points: [CGPoint]) -> [CGPoint] {
        let sorted = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard sorted.count > 2 else { return sorted }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [CGPoint] = []
        for p in sorted {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [CGPoint] = []
        for p in sorted.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }

    /// True if `p` is inside the convex polygon `hull` or within `margin` of its edge.
    static func hullContains(_ hull: [CGPoint], _ p: CGPoint, margin: CGFloat) -> Bool {
        guard let first = hull.first else { return false }
        if hull.count == 1 { return hypot(p.x - first.x, p.y - first.y) <= margin }
        var inside = hull.count >= 3
        for i in 0..<hull.count {
            let a = hull[i], b = hull[(i + 1) % hull.count]
            if distance(from: p, toSegment: a, b) <= margin { return true }
            // Counter-clockwise hull: inside means left of every edge.
            if (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) < 0 { inside = false }
        }
        return inside
    }

    /// Fraction (0...1) of the stroke's length that lies inside the scribbled area.
    static func fractionInside(_ stroke: InkStroke, hull: [CGPoint], margin: CGFloat) -> CGFloat {
        let samples = resample(stroke.points, step: max(stroke.width, 0.5))
        guard !samples.isEmpty else { return 0 }
        let inside = samples.filter { hullContains(hull, $0, margin: margin) }.count
        return CGFloat(inside) / CGFloat(samples.count)
    }

    // MARK: - Touching

    /// True if the two strokes' inked areas touch or overlap.
    static func touches(_ a: InkStroke, _ b: InkStroke) -> Bool {
        let reach = (a.width + b.width) / 2
        guard a.bounds.insetBy(dx: -reach, dy: -reach).intersects(b.bounds) else { return false }
        // Sample `a` densely and test against every segment of `b`.
        let step = max(min(a.width, b.width) / 2, 0.5)
        let samples = resample(a.points, step: step)
        let bp = b.points
        for p in samples {
            if bp.count == 1 {
                if hypot(p.x - bp[0].x, p.y - bp[0].y) <= reach { return true }
                continue
            }
            for i in 0..<(bp.count - 1) where distance(from: p, toSegment: bp[i], bp[i + 1]) <= reach {
                return true
            }
        }
        return false
    }

    static func resample(_ points: [CGPoint], step: CGFloat) -> [CGPoint] {
        guard points.count > 1 else { return points }
        var out = [points[0]]
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let n = max(Int((hypot(b.x - a.x, b.y - a.y) / step).rounded(.up)), 1)
            for k in 1...n {
                let t = CGFloat(k) / CGFloat(n)
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return out
    }
}
