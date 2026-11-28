import CoreGraphics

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
            let result = InkStroke(width: stroke.width)
            result.points = piece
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
