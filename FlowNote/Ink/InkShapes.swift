import CoreGraphics
import Foundation

/// Tuning for recognising and editing shapes (prototype sliders). Lengths are relative to the
/// size of the drawing (the diagonal of its bounding box) unless noted.
struct ShapeTuning {
    /// A stroke is a straight line when no point is further than this × its length from the fitted line.
    var lineTolerance: CGFloat = 0.06
    /// Corner detection (Douglas-Peucker tolerance).
    var cornerTolerance: CGFloat = 0.08
    /// The ends count as closed when they are at most this far apart.
    var closeTolerance: CGFloat = 0.25
    /// Minor / major axis at or above this: a circle; below: an ellipse.
    var circleRatio: CGFloat = 0.85
    /// A closed shape is accepted when the drawing is on average at most this far from it.
    var shapeTolerance: CGFloat = 0.06
    /// Snap angles (degrees) to horizontal / vertical while editing; twice this when recognising
    /// rectangles and ellipses.
    var angleSnapDegrees: CGFloat = 5
    /// Snap a rectangle to a square when its sides differ by at most this fraction.
    var squareSnap: CGFloat = 0.06
    /// Snap a triangle to isosceles / equilateral within this fraction of the fixed side.
    var triangleSnap: CGFloat = 0.06
}

/// A recognised shape, in canvas units.
enum InkShape {
    /// `a` stays fixed while editing, `b` follows the Pencil.
    case line(a: CGPoint, b: CGPoint)
    /// Vertices in drawing order; the last one follows the Pencil.
    case polyline([CGPoint])
    case circle(center: CGPoint, radius: CGFloat)
    case ellipse(center: CGPoint, a: CGFloat, b: CGFloat, angle: CGFloat)
    /// Rectangle with sides along `angle` and `angle` + 90°, spanned by two opposite corners;
    /// `moving` follows the Pencil.
    case rectangle(fixed: CGPoint, moving: CGPoint, angle: CGFloat)
    /// Vertices; `moving` follows the Pencil.
    case triangle([CGPoint], moving: Int)

    var kind: String {
        switch self {
        case .line: return "line"
        case .polyline: return "polyline"
        case .circle: return "circle"
        case .ellipse: return "ellipse"
        case .rectangle: return "rectangle"
        case .triangle: return "triangle"
        }
    }

    /// The outline as a densely sampled polyline (a plain stroke: erasable, lasso-able).
    func outline(step: CGFloat) -> [CGPoint] {
        func dense(_ vertices: [CGPoint]) -> [CGPoint] { InkGeometry.resample(vertices, step: step) }
        switch self {
        case let .line(a, b):
            return dense([a, b])
        case let .polyline(vertices):
            return dense(vertices)
        case let .circle(center, radius):
            return Self.ellipsePoints(center: center, a: radius, b: radius, angle: 0, step: step)
        case let .ellipse(center, a, b, angle):
            return Self.ellipsePoints(center: center, a: a, b: b, angle: angle, step: step)
        case .rectangle:
            let c = corners
            return dense(c + [c[0]])
        case let .triangle(v, _):
            return dense(v + [v[0]])
        }
    }

    /// Corners of a rectangle (fixed, along the first side, moving, along the second side).
    var corners: [CGPoint] {
        guard case let .rectangle(f, m, angle) = self else { return [] }
        let d = Self.rotate(CGPoint(x: m.x - f.x, y: m.y - f.y), by: -angle)
        let side1 = Self.rotate(CGPoint(x: d.x, y: 0), by: angle)
        let side2 = Self.rotate(CGPoint(x: 0, y: d.y), by: angle)
        return [f, CGPoint(x: f.x + side1.x, y: f.y + side1.y), m, CGPoint(x: f.x + side2.x, y: f.y + side2.y)]
    }

    /// A short description for the CI log.
    var summary: [String: Any] {
        func r(_ v: CGFloat) -> Double { (Double(v) * 100).rounded() / 100 }
        func deg(_ a: CGFloat) -> Double { r(a * 180 / .pi) }
        switch self {
        case let .line(a, b):
            return ["kind": kind, "angle": deg(atan2(b.y - a.y, b.x - a.x)), "length": r(hypot(b.x - a.x, b.y - a.y))]
        case let .polyline(v):
            let xs = v.map(\.x), ys = v.map(\.y)
            return ["kind": kind, "vertices": v.count,
                    "width": r((xs.max() ?? 0) - (xs.min() ?? 0)), "height": r((ys.max() ?? 0) - (ys.min() ?? 0)),
                    "sideAngles": (1..<v.count).map { deg(atan2(v[$0].y - v[$0 - 1].y, v[$0].x - v[$0 - 1].x)) }]
        case let .circle(_, radius):
            return ["kind": kind, "radius": r(radius)]
        case let .ellipse(_, a, b, angle):
            return ["kind": kind, "a": r(a), "b": r(b), "angle": deg(angle)]
        case let .rectangle(f, m, angle):
            let d = Self.rotate(CGPoint(x: m.x - f.x, y: m.y - f.y), by: -angle)
            return ["kind": kind, "angle": deg(angle), "width": r(abs(d.x)), "height": r(abs(d.y))]
        case let .triangle(v, _):
            let sides = (0..<3).map { r(hypot(v[$0].x - v[($0 + 1) % 3].x, v[$0].y - v[($0 + 1) % 3].y)) }
            let angles = (0..<3).map { deg(atan2(v[($0 + 1) % 3].y - v[$0].y, v[($0 + 1) % 3].x - v[$0].x)) }
            return ["kind": kind, "sides": sides, "sideAngles": angles]
        }
    }

    static func rotate(_ p: CGPoint, by angle: CGFloat) -> CGPoint {
        CGPoint(x: p.x * cos(angle) - p.y * sin(angle), y: p.x * sin(angle) + p.y * cos(angle))
    }

    static func ellipsePoints(center: CGPoint, a: CGFloat, b: CGFloat, angle: CGFloat, step: CGFloat) -> [CGPoint] {
        let perimeter = 2 * CGFloat.pi * sqrt((a * a + b * b) / 2)
        let n = max(48, Int(perimeter / max(step, 0.1)))
        return (0...n).map { i in
            let t = CGFloat(i) / CGFloat(n) * 2 * .pi
            let p = rotate(CGPoint(x: a * cos(t), y: b * sin(t)), by: angle)
            return CGPoint(x: center.x + p.x, y: center.y + p.y)
        }
    }
}

// MARK: - Recognition

enum ShapeRecognizer {
    /// Best straight line through the points (least squares of perpendicular distances, i.e.
    /// the principal direction).
    struct LineFit {
        var centroid: CGPoint
        var direction: CGPoint  // unit vector
        /// Largest perpendicular distance of a point from the line.
        var maxDeviation: CGFloat
        /// Smallest / largest position of the points projected onto the line.
        var tMin: CGFloat
        var tMax: CGFloat

        func point(at t: CGFloat) -> CGPoint {
            CGPoint(x: centroid.x + direction.x * t, y: centroid.y + direction.y * t)
        }
        func t(of p: CGPoint) -> CGFloat {
            (p.x - centroid.x) * direction.x + (p.y - centroid.y) * direction.y
        }
        var length: CGFloat { tMax - tMin }
    }

    static func fitLine(_ points: [CGPoint]) -> LineFit? {
        guard points.count >= 2 else { return nil }
        let n = CGFloat(points.count)
        let mx = points.reduce(0) { $0 + $1.x } / n
        let my = points.reduce(0) { $0 + $1.y } / n
        var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0
        for p in points {
            sxx += (p.x - mx) * (p.x - mx)
            syy += (p.y - my) * (p.y - my)
            sxy += (p.x - mx) * (p.y - my)
        }
        let angle = 0.5 * atan2(2 * sxy, sxx - syy)
        var fit = LineFit(centroid: CGPoint(x: mx, y: my), direction: CGPoint(x: cos(angle), y: sin(angle)),
                          maxDeviation: 0, tMin: .infinity, tMax: -.infinity)
        for p in points {
            let t = fit.t(of: p)
            fit.tMin = min(fit.tMin, t)
            fit.tMax = max(fit.tMax, t)
            let q = fit.point(at: t)
            fit.maxDeviation = max(fit.maxDeviation, hypot(p.x - q.x, p.y - q.y))
        }
        return fit
    }

    /// Douglas-Peucker simplification; returns indices of the kept points.
    static func simplify(_ points: [CGPoint], epsilon: CGFloat) -> [Int] {
        guard points.count > 2 else { return Array(points.indices) }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (lo, hi) = stack.popLast() {
            guard hi > lo + 1 else { continue }
            var best = -1
            var bestDistance: CGFloat = 0
            for i in (lo + 1)..<hi {
                let d = InkGeometry.distance(from: points[i], toSegment: points[lo], points[hi])
                if d > bestDistance { bestDistance = d; best = i }
            }
            if bestDistance > epsilon, best >= 0 {
                keep[best] = true
                stack.append((lo, best))
                stack.append((best, hi))
            }
        }
        return keep.indices.filter { keep[$0] }
    }

    /// Drops vertices where the path hardly turns (less than `minTurn` radians).
    static func dropStraightVertices(_ indices: [Int], in points: [CGPoint], closed: Bool, minTurn: CGFloat) -> [Int] {
        var result = indices
        var changed = true
        while changed, result.count > (closed ? 3 : 2) {
            changed = false
            let range = closed ? Array(result.indices) : Array(result.indices.dropFirst().dropLast())
            for k in range {
                let prev = points[result[(k - 1 + result.count) % result.count]]
                let here = points[result[k]]
                let next = points[result[(k + 1) % result.count]]
                let a1 = atan2(here.y - prev.y, here.x - prev.x)
                let a2 = atan2(next.y - here.y, next.x - here.x)
                var turn = abs(a2 - a1)
                if turn > .pi { turn = 2 * .pi - turn }
                if turn < minTurn {
                    result.remove(at: k)
                    changed = true
                    break
                }
            }
        }
        return result
    }

    static func intersect(_ l1: LineFit, _ l2: LineFit) -> CGPoint? {
        let d = l1.direction.x * l2.direction.y - l1.direction.y * l2.direction.x
        guard abs(d) > 0.05 else { return nil }  // nearly parallel
        let dx = l2.centroid.x - l1.centroid.x, dy = l2.centroid.y - l1.centroid.y
        let t = (dx * l2.direction.y - dy * l2.direction.x) / d
        return l1.point(at: t)
    }

    /// The same line turned to exactly horizontal / vertical when it is within `within` of it.
    static func snapped(_ fit: LineFit, within: CGFloat) -> LineFit {
        let angle = atan2(fit.direction.y, fit.direction.x)
        let s = snapAngle(angle, within: within, period: .pi / 2)
        guard s != angle else { return fit }
        var result = fit
        result.direction = CGPoint(x: cos(s), y: sin(s))
        return result
    }

    /// Where two fitted sides meet. Nearly parallel sides (a narrow zigzag) meet far beyond the
    /// corner that was drawn; then the corner is taken from the drawing instead (`near`, projected
    /// onto both sides), so the shape never grows past what was drawn.
    static func corner(_ l1: LineFit, _ l2: LineFit, near p: CGPoint, limit: CGFloat) -> CGPoint {
        if let q = intersect(l1, l2), hypot(q.x - p.x, q.y - p.y) <= limit { return q }
        let a = l1.point(at: l1.t(of: p)), b = l2.point(at: l2.t(of: p))
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    /// Fits a line to the middle part of a side (the ends near the corners are rounded by hand).
    static func fitSide(_ points: [CGPoint]) -> LineFit? {
        let trim = points.count / 6
        let middle = points.count - 2 * trim >= 2 ? Array(points[trim..<(points.count - trim)]) : points
        return fitLine(middle)
    }

    static func meanDistance(_ points: [CGPoint], toPolygon vertices: [CGPoint], closed: Bool) -> CGFloat {
        guard vertices.count >= 2, !points.isEmpty else { return .infinity }
        let edges = closed ? vertices.indices.map { (vertices[$0], vertices[($0 + 1) % vertices.count]) }
                           : (0..<(vertices.count - 1)).map { (vertices[$0], vertices[$0 + 1]) }
        let total = points.reduce(CGFloat(0)) { sum, p in
            sum + edges.map { InkGeometry.distance(from: p, toSegment: $0.0, $0.1) }.min()!
        }
        return total / CGFloat(points.count)
    }

    /// Recognises a shape in a stroke (raw Pencil positions, canvas units).
    /// - Parameters:
    ///   - step: sampling distance (canvas units).
    ///   - pen: where the Pencil is now (decides which corner / vertex follows it).
    static func recognize(_ raw: [CGPoint], pen: CGPoint, tuning: ShapeTuning, step: CGFloat) -> InkShape? {
        let points = InkGeometry.evenlySpaced(raw, step: step)
        guard points.count >= 5 else { return nil }
        var box = CGRect.null
        for p in points { box = box.union(CGRect(origin: p, size: .zero)) }
        let size = hypot(box.width, box.height)
        guard size > 4 * step else { return nil }
        let first = points[0], last = points[points.count - 1]
        let gap = hypot(last.x - first.x, last.y - first.y)
        let pathLength = InkGeometry.length(points)

        // Closed when the ends (nearly) meet and the stroke went round, not out and back.
        if gap <= tuning.closeTolerance * size, pathLength > 2 * size * 0.9 {
            return recognizeClosed(points, pen: pen, size: size, tuning: tuning)
        }
        guard let fit = fitLine(points) else { return nil }
        if fit.maxDeviation <= tuning.lineTolerance * fit.length {
            var a = fit.point(at: fit.tMin), b = fit.point(at: fit.tMax)
            if fit.t(of: first) > fit.t(of: last) { swap(&a, &b) }  // b is where the stroke ended
            return .line(a: a, b: b)
        }
        return recognizePolyline(points, size: size, tuning: tuning)
    }

    private static func recognizePolyline(_ points: [CGPoint], size: CGFloat, tuning: ShapeTuning) -> InkShape? {
        var corners = simplify(points, epsilon: tuning.cornerTolerance * size)
        corners = dropStraightVertices(corners, in: points, closed: false, minTurn: 20 * .pi / 180)
        let segments = corners.count - 1
        guard (2...12).contains(segments) else { return nil }
        let snap = 2 * tuning.angleSnapDegrees * .pi / 180
        var fits: [LineFit] = []
        for k in 0..<segments {
            let side = Array(points[corners[k]...corners[k + 1]])
            guard side.count >= 2, let fit = fitSide(side).map({ snapped($0, within: snap) }) else { return nil }
            // Each part must itself be straight.
            guard let whole = fitLine(side), whole.maxDeviation <= max(tuning.lineTolerance * 2 * whole.length,
                                                                    tuning.cornerTolerance * size) else { return nil }
            fits.append(fit)
        }
        var vertices: [CGPoint] = []
        let firstFit = fits[0]
        vertices.append(firstFit.point(at: firstFit.t(of: points[0])))
        for k in 1..<fits.count {
            let p = points[corners[k]]
            let before = hypot(p.x - points[corners[k - 1]].x, p.y - points[corners[k - 1]].y)
            let after = hypot(points[corners[k + 1]].x - p.x, points[corners[k + 1]].y - p.y)
            vertices.append(corner(fits[k - 1], fits[k], near: p, limit: max(0.04 * size, 0.15 * min(before, after))))
        }
        let lastFit = fits[fits.count - 1]
        vertices.append(lastFit.point(at: lastFit.t(of: points[points.count - 1])))
        return .polyline(vertices)
    }

    private static func recognizeClosed(_ points: [CGPoint], pen: CGPoint, size: CGFloat, tuning: ShapeTuning) -> InkShape? {
        let snap = 2 * tuning.angleSnapDegrees * .pi / 180
        var candidates: [(InkShape, CGFloat)] = []

        // Ellipse: direction from the second moments of the outline.
        let n = CGFloat(points.count)
        let centroid = CGPoint(x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
        var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0
        for p in points {
            sxx += (p.x - centroid.x) * (p.x - centroid.x)
            syy += (p.y - centroid.y) * (p.y - centroid.y)
            sxy += (p.x - centroid.x) * (p.y - centroid.y)
        }
        var angle = 0.5 * atan2(2 * sxy, sxx - syy)
        // Axes and centre from the extent along / across the main direction (the moments are
        // biased by uneven sampling and by a gap where the ends did not quite meet).
        let local = points.map { InkShape.rotate(CGPoint(x: $0.x - centroid.x, y: $0.y - centroid.y), by: -angle) }
        let uMin = local.map(\.x).min() ?? 0, uMax = local.map(\.x).max() ?? 0
        let vMin = local.map(\.y).min() ?? 0, vMax = local.map(\.y).max() ?? 0
        let a = (uMax - uMin) / 2, b = (vMax - vMin) / 2
        let offset = InkShape.rotate(CGPoint(x: (uMax + uMin) / 2, y: (vMax + vMin) / 2), by: angle)
        let c = CGPoint(x: centroid.x + offset.x, y: centroid.y + offset.y)
        if a > 0, b > 0 {
            let distance = points.reduce(CGFloat(0)) { sum, p in
                let q = InkShape.rotate(CGPoint(x: p.x - c.x, y: p.y - c.y), by: -angle)
                let r = sqrt((q.x / a) * (q.x / a) + (q.y / b) * (q.y / b))
                return sum + (r > 0 ? abs(1 - 1 / r) * hypot(q.x, q.y) : 0)
            } / n
            if b / a >= tuning.circleRatio {
                let radius = points.reduce(CGFloat(0)) { $0 + hypot($1.x - c.x, $1.y - c.y) } / n
                candidates.append((.circle(center: c, radius: radius), distance))
            } else {
                angle = snapAngle(angle, within: snap, period: .pi / 2)
                candidates.append((.ellipse(center: c, a: a, b: b, angle: angle), distance))
            }
        }

        // Polygon: corners of the closed path (split at the point farthest from the start).
        let far = points.indices.max { hypot(points[$0].x - points[0].x, points[$0].y - points[0].y)
                                       < hypot(points[$1].x - points[0].x, points[$1].y - points[0].y) } ?? 0
        let eps = tuning.cornerTolerance * size
        let firstHalf = simplify(Array(points[0...far]), epsilon: eps)
        let secondHalf = simplify(Array(points[far...]) + [points[0]], epsilon: eps).map { $0 + far }
        var corners = Array(Set(firstHalf + secondHalf.filter { $0 < points.count })).sorted()
        corners = dropStraightVertices(corners, in: points, closed: true, minTurn: 30 * .pi / 180)
        // Merge corners that are very close together.
        corners = corners.filter { i in
            !corners.contains { j in j < i && hypot(points[i].x - points[j].x, points[i].y - points[j].y) < 0.1 * size }
        }
        if corners.count == 3 || corners.count == 4 {
            var fits: [LineFit] = []
            for k in corners.indices {
                let from = corners[k], to = corners[(k + 1) % corners.count]
                let side = from < to ? Array(points[from...to]) : Array(points[from...]) + Array(points[...to])
                if let fit = fitSide(side) { fits.append(corners.count == 3 ? snapped(fit, within: snap) : fit) }
            }
            if fits.count == corners.count {
                if corners.count == 3 {
                    var v: [CGPoint] = []
                    for k in 0..<3 { v.append(corner(fits[(k + 2) % 3], fits[k], near: points[corners[k]], limit: 0.15 * size)) }
                    let moving = v.indices.min { hypot(v[$0].x - pen.x, v[$0].y - pen.y) < hypot(v[$1].x - pen.x, v[$1].y - pen.y) }!
                    candidates.append((.triangle(v, moving: moving), meanDistance(points, toPolygon: v, closed: true)))
                } else {
                    // Rectangle: average side direction (angles modulo 90°, weighted by length).
                    var sx: CGFloat = 0, sy: CGFloat = 0
                    for fit in fits {
                        let t = 4 * atan2(fit.direction.y, fit.direction.x)
                        sx += cos(t) * fit.length
                        sy += sin(t) * fit.length
                    }
                    let theta = snapAngle(atan2(sy, sx) / 4, within: snap, period: .pi / 2)
                    var lo = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity), hi = CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity)
                    // Extent from the side lines rather than the raw extremes (rounded corners).
                    for fit in fits {
                        let q = InkShape.rotate(fit.centroid, by: -theta)
                        let along = abs(cos(atan2(fit.direction.y, fit.direction.x) - theta))
                        if along > 0.7 {  // side along the x axis: gives a y extent
                            lo.y = min(lo.y, q.y); hi.y = max(hi.y, q.y)
                        } else {
                            lo.x = min(lo.x, q.x); hi.x = max(hi.x, q.x)
                        }
                    }
                    if lo.x < hi.x, lo.y < hi.y {
                        let local = [CGPoint(x: lo.x, y: lo.y), CGPoint(x: hi.x, y: lo.y), CGPoint(x: hi.x, y: hi.y), CGPoint(x: lo.x, y: hi.y)]
                        let world = local.map { InkShape.rotate($0, by: theta) }
                        let m = world.indices.min { hypot(world[$0].x - pen.x, world[$0].y - pen.y) < hypot(world[$1].x - pen.x, world[$1].y - pen.y) }!
                        let rect = InkShape.rectangle(fixed: world[(m + 2) % 4], moving: world[m], angle: theta)
                        candidates.append((rect, meanDistance(points, toPolygon: world, closed: true)))
                    }
                }
            }
        }
        guard let best = candidates.min(by: { $0.1 < $1.1 }), best.1 <= tuning.shapeTolerance * size else { return nil }
        return best.0
    }

    /// Rounds `angle` to the nearest multiple of `period` when it is within `within` of it.
    static func snapAngle(_ angle: CGFloat, within: CGFloat, period: CGFloat) -> CGFloat {
        let k = (angle / period).rounded()
        return abs(angle - k * period) <= within ? k * period : angle
    }
}

// MARK: - Editing while the Pencil is still down

/// Moves the recognised shape with the Pencil. The Pencil's movement since recognition is
/// applied to the handle (the end, corner or vertex it holds); the rest stays fixed.
struct ShapeEdit {
    let original: InkShape
    let penStart: CGPoint
    private(set) var current: InkShape
    /// The snap in effect now ("horizontal", "vertical", "square", "isosceles", "equilateral"), if any.
    private(set) var snap: String?

    init(shape: InkShape, pen: CGPoint) {
        original = shape
        penStart = pen
        current = shape
    }

    /// `p` moved so that the triangle `p a b` gets a right angle (at `p`, `a` or `b`), when one of
    /// its angles is within `within` of 90°.
    static func rightAngle(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint, within: CGFloat) -> CGPoint? {
        func angle(at o: CGPoint, _ x: CGPoint, _ y: CGPoint) -> CGFloat {
            let a1 = atan2(x.y - o.y, x.x - o.x), a2 = atan2(y.y - o.y, y.x - o.x)
            var d = abs(a1 - a2)
            if d > .pi { d = 2 * .pi - d }
            return d
        }
        // At a fixed vertex: p onto the line through it perpendicular to the fixed side.
        for (o, other) in [(a, b), (b, a)] where abs(angle(at: o, p, other) - .pi / 2) <= within {
            let side = CGPoint(x: other.x - o.x, y: other.y - o.y)
            let len = hypot(side.x, side.y)
            guard len > 0 else { continue }
            let n = CGPoint(x: -side.y / len, y: side.x / len)
            let t = (p.x - o.x) * n.x + (p.y - o.y) * n.y
            return CGPoint(x: o.x + n.x * t, y: o.y + n.y * t)
        }
        // At p: onto the circle with diameter ab (Thales).
        if abs(angle(at: p, a, b) - .pi / 2) <= within {
            let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let r = hypot(b.x - a.x, b.y - a.y) / 2
            let d = hypot(p.x - m.x, p.y - m.y)
            guard d > 0 else { return nil }
            return CGPoint(x: m.x + (p.x - m.x) / d * r, y: m.y + (p.y - m.y) / d * r)
        }
        return nil
    }

    /// `p` moved so that its side to one of `from` is exactly horizontal or vertical, when it is
    /// within `within` of that.
    static func axisSide(_ p: CGPoint, from: [CGPoint], within: CGFloat) -> (CGPoint, String)? {
        var best: (CGPoint, String, CGFloat)?
        for o in from {
            let angle = atan2(p.y - o.y, p.x - o.x)
            let s = ShapeRecognizer.snapAngle(angle, within: within, period: .pi / 2)
            guard s != angle else { continue }
            let off = abs(s - angle)
            let horizontal = Int((s / (.pi / 2)).rounded()) % 2 == 0
            let q = horizontal ? CGPoint(x: p.x, y: o.y) : CGPoint(x: o.x, y: p.y)
            if best == nil || off < best!.2 { best = (q, horizontal ? "horizontal" : "vertical", off) }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// Updates the shape for the Pencil at `pen`. Returns true when a snap newly took hold.
    mutating func update(pen: CGPoint, tuning: ShapeTuning, minSize: CGFloat) -> Bool {
        let delta = CGPoint(x: pen.x - penStart.x, y: pen.y - penStart.y)
        let snapAngle = tuning.angleSnapDegrees * .pi / 180
        var newSnap: String?

        /// The end `b` moved by the Pencil with `a` fixed: length and angle change together; the
        /// angle snaps to horizontal / vertical.
        func moveEnd(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            let target = CGPoint(x: b.x + delta.x, y: b.y + delta.y)
            let length = max(hypot(target.x - a.x, target.y - a.y), minSize)
            var angle = atan2(target.y - a.y, target.x - a.x)
            let snapped = ShapeRecognizer.snapAngle(angle, within: snapAngle, period: .pi / 2)
            if snapped != angle {
                angle = snapped
                let k = Int((angle / (.pi / 2)).rounded())
                newSnap = k % 2 == 0 ? "horizontal" : "vertical"
            }
            return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
        }

        switch original {
        case let .line(a, b):
            current = .line(a: a, b: moveEnd(a, b))
        case var .polyline(v):
            v[v.count - 1] = moveEnd(v[v.count - 2], v[v.count - 1])
            current = .polyline(v)
        case let .circle(c, r):
            let grow = hypot(pen.x - c.x, pen.y - c.y) - hypot(penStart.x - c.x, penStart.y - c.y)
            current = .circle(center: c, radius: max(r + grow, minSize))
        case let .ellipse(c, a, b, angle):
            // Size and rotation from the Pencil's position relative to the centre.
            var v0 = CGPoint(x: penStart.x - c.x, y: penStart.y - c.y)
            let l0 = hypot(v0.x, v0.y)
            if l0 < b * 0.5 {  // too close to the centre to steer: use a reach of half the minor axis
                v0 = l0 > 0 ? CGPoint(x: v0.x / l0 * b * 0.5, y: v0.y / l0 * b * 0.5) : CGPoint(x: b * 0.5, y: 0)
            }
            let v = CGPoint(x: v0.x + delta.x, y: v0.y + delta.y)
            let scale = max(hypot(v.x, v.y) / hypot(v0.x, v0.y), minSize / max(b, minSize))
            var newAngle = angle + atan2(v.y, v.x) - atan2(v0.y, v0.x)
            let snapped = ShapeRecognizer.snapAngle(newAngle, within: snapAngle, period: .pi / 2)
            if snapped != newAngle {
                newAngle = snapped
                newSnap = "axis"
            }
            current = .ellipse(center: c, a: a * scale, b: b * scale, angle: newAngle)
        case let .rectangle(f, m, angle):
            let target = CGPoint(x: m.x + delta.x, y: m.y + delta.y)
            var d = InkShape.rotate(CGPoint(x: target.x - f.x, y: target.y - f.y), by: -angle)
            let w = abs(d.x), h = abs(d.y)
            if max(w, h) > 0, abs(w - h) <= tuning.squareSnap * max(w, h) {
                let s = (w + h) / 2
                d = CGPoint(x: d.x < 0 ? -s : s, y: d.y < 0 ? -s : s)
                newSnap = "square"
            }
            let r = InkShape.rotate(d, by: angle)
            current = .rectangle(fixed: f, moving: CGPoint(x: f.x + r.x, y: f.y + r.y), angle: angle)
        case let .triangle(v, moving):
            let a = v[(moving + 1) % 3], b = v[(moving + 2) % 3]
            var p = CGPoint(x: v[moving].x + delta.x, y: v[moving].y + delta.y)
            let ab = hypot(b.x - a.x, b.y - a.y)
            let tol = tuning.triangleSnap * ab
            if ab > 0 {
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let u = CGPoint(x: (b.x - a.x) / ab, y: (b.y - a.y) / ab)
                let normal = CGPoint(x: -u.y, y: u.x)
                let side: CGFloat = ((p.x - mid.x) * normal.x + (p.y - mid.y) * normal.y) >= 0 ? 1 : -1
                let apex = CGPoint(x: mid.x + normal.x * side * ab * sqrt(3) / 2,
                                   y: mid.y + normal.y * side * ab * sqrt(3) / 2)
                let offBisector = (p.x - mid.x) * u.x + (p.y - mid.y) * u.y
                // Right isosceles: the right angle at the held vertex (apex half the base above the
                // base's middle), or at a fixed vertex (the held one as far from it as the other).
                let rightIsosceles = [
                    CGPoint(x: mid.x + normal.x * side * ab / 2, y: mid.y + normal.y * side * ab / 2),
                    CGPoint(x: a.x + normal.x * side * ab, y: a.y + normal.y * side * ab),
                    CGPoint(x: b.x + normal.x * side * ab, y: b.y + normal.y * side * ab),
                ].min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) }!
                if hypot(p.x - apex.x, p.y - apex.y) <= tol {
                    p = apex
                    newSnap = "equilateral"
                } else if hypot(p.x - rightIsosceles.x, p.y - rightIsosceles.y) <= tol {
                    p = rightIsosceles
                    newSnap = "right isosceles"
                } else if abs(offBisector) <= tol {
                    // Isosceles only with the held vertex as the apex (|PA| = |PB|).
                    p = CGPoint(x: p.x - u.x * offBisector, y: p.y - u.y * offBisector)
                    newSnap = "isosceles"
                } else if let q = Self.rightAngle(p, a, b, within: snapAngle) {
                    p = q
                    newSnap = "right angle"
                } else if let hit = Self.axisSide(p, from: [a, b], within: snapAngle) {
                    p = hit.0
                    newSnap = hit.1
                }
            }
            var w = v
            w[moving] = p
            current = .triangle(w, moving: moving)
        }
        let took = newSnap != nil && newSnap != snap
        snap = newSnap
        return took
    }
}
