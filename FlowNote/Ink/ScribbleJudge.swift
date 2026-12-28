import CoreGraphics
import Foundation

/// The new scratch-out rule (「新しいゴシゴシ判定」): whether a stroke is a scratch-out and which
/// strokes it erases. A port, in the same order of calculation, of a rule finished elsewhere on the
/// owner's own way of writing: no number here is to be tuned. `goshi-vectors.json` (tests) holds
/// what it must answer.
///
/// Units: the page's width is 1000 (`Page`), so the page's size and the zoom do not matter. Times
/// in seconds. The other strokes come in the order they were written: "the stroke before / after"
/// is told by it.
///
/// Where the answer cannot change it does less work than the rule as written: strokes and the
/// scratch-out's path are cut into short parts with boxes (`Line.parts`, `Path.parts`), the path is
/// looked up by place (`Path.isNear`) and by row (`Path.turns`), and a smallest distance is only
/// looked for below the one known.
enum ScribbleJudge {
    struct Point {
        var x: Double, y: Double
    }

    /// In the rule's units.
    struct Stroke {
        var points: [Point]
        var width: Double
        /// When it was written (nil: not known, e.g. a note opened again).
        var from: TimeInterval?, to: TimeInterval?
    }

    struct Answer {
        /// Indexes into the other strokes.
        var erased: [Int] = []
        var swings = 0
    }

    /// As drawn, in canvas units.
    struct Drawn {
        var points: [CGPoint]
        var width: CGFloat
        var from: TimeInterval?, to: TimeInterval?
    }

    /// The page the strokes are on (its frame in canvas units): from those units to the rule's.
    struct Page {
        var frame: CGRect
        func toRule(_ s: Drawn) -> Stroke {
            let k = 1000 / max(Double(frame.width), 0.0001), x = Double(frame.minX), y = Double(frame.minY)
            return Stroke(points: s.points.map { Point(x: (Double($0.x) - x) * k, y: (Double($0.y) - y) * k) },
                          width: Double(s.width) * k, from: s.from, to: s.to)
        }
    }

    /// `scribble` and `others` in canvas units; `dotSide` in the rule's: a scratch-out no larger
    /// on a long line is a dot or a small circle drawn there (0: none is).
    static func judge(_ scribble: Drawn, others: [Drawn], on page: Page, dotSide: Double = usualDotSide) -> Answer {
        let s = page.toRule(scribble)
        // (Most strokes written end here, before the page's other strokes are looked at.)
        guard let shape = Shape(s) else { return Answer() }
        return judge(s, shape, others.map(page.toRule), dotSide)
    }

    /// In the rule's units.
    static func judge(_ scribble: Stroke, others: [Stroke], dotSide: Double = usualDotSide) -> Answer {
        guard let shape = Shape(scribble) else { return Answer() }
        return judge(scribble, shape, others, dotSide)
    }

    // MARK: - Numbers

    static let usualDotSide = 26.0
    /// Where two lines cross, dots up to this much larger are kept (their diagonal, by `dotSide`).
    private static let crossShare = 45.0 / 26
    private static let step = 2.0
    private static let need = 9.0, guardGap = 0.6, inside = 0.6, restShare = 0.7, edge = 0.06, strongSwings = 7

    // MARK: - Small geometry

    struct Box {
        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity

        init() {}
        init(_ p: ArraySlice<Point>) { for q in p { add(q) } }
        mutating func add(_ q: Point) {
            if q.x < x0 { x0 = q.x }
            if q.y < y0 { y0 = q.y }
            if q.x > x1 { x1 = q.x }
            if q.y > y1 { y1 = q.y }
        }
        mutating func add(_ b: Box) {
            x0 = min(x0, b.x0); y0 = min(y0, b.y0); x1 = max(x1, b.x1); y1 = max(y1, b.y1)
        }
        func grown(_ g: Double) -> Box {
            var b = self
            b.x0 -= g; b.y0 -= g; b.x1 += g; b.y1 += g
            return b
        }
        func hits(_ b: Box) -> Bool { x0 <= b.x1 && b.x0 <= x1 && y0 <= b.y1 && b.y0 <= y1 }
        func contains(_ x: Double, _ y: Double) -> Bool { x >= x0 && x <= x1 && y >= y0 && y <= y1 }
        var size: Double { ScribbleJudge.hypotenuse(x1 - x0, y1 - y0) }
        var midX: Double { (x0 + x1) / 2 }
        var midY: Double { (y0 + y1) / 2 }
        /// The square of the distance from a point.
        func distance2(_ x: Double, _ y: Double) -> Double {
            let u = max(x0 - x, 0, x - x1), v = max(y0 - y, 0, y - y1)
            return u * u + v * v
        }
        /// The gap between two boxes.
        func gap(_ b: Box) -> Double {
            ScribbleJudge.hypotenuse(max(x0 - b.x1, b.x0 - x1, 0), max(y0 - b.y1, b.y0 - y1, 0))
        }
    }

    /// The length of (a, b), to the last bit as the rule's own (`Math.hypot`): how many steps a
    /// segment is cut into hangs on it.
    static func hypotenuse(_ a: Double, _ b: Double) -> Double {
        let a = abs(a), b = abs(b), m = a > b ? a : b
        if m == 0 { return 0 }
        let n = a / m, k = b / m
        return (n * n + k * k).squareRoot() * m
    }

    /// Points at most `step` apart, the stroke's own among them.
    private static func resample(_ p: [Point], _ step: Double) -> [Point] {
        guard p.count >= 2 else { return p }
        var out = [p[0]]
        for i in 1..<p.count {
            let a = p[i - 1], b = p[i]
            let n = max((hypotenuse(b.x - a.x, b.y - a.y) / step).rounded(.up), 1)
            var k = 1.0
            while k <= n {
                out.append(Point(x: a.x + (b.x - a.x) * k / n, y: a.y + (b.y - a.y) * k / n))
                k += 1
            }
        }
        return out
    }

    /// Points at least `step` apart.
    private static func even(_ p: [Point], _ step: Double) -> [Point] {
        var out: [Point] = []
        for q in resample(p, step / 4) {
            if let l = out.last, hypotenuse(q.x - l.x, q.y - l.y) < step { continue }
            out.append(q)
        }
        return out
    }

    private static func length(_ p: [Point]) -> Double {
        var s = 0.0
        for i in p.indices.dropFirst() { s += hypotenuse(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y) }
        return s
    }

    /// From a point to the segment a-b: the vector to the nearest place on it.
    @inline(__always)
    private static func offset(_ x: Double, _ y: Double, _ a: Point, _ b: Point) -> (Double, Double) {
        let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
        let t = l > 0 ? max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / l)) : 0
        return (x - a.x - dx * t, y - a.y - dy * t)
    }

    // MARK: - The scratch-out's shape

    /// How often it swings back and forth, across and along its main direction, and how far it
    /// goes in each. nil: too short or too few swings to be a scratch-out in any case.
    private struct Shape {
        var across = 0, along = 0
        var extentAlong = 0.0, extentAcross = 0.0
        var swings: Int { across + along }

        init?(_ s: Stroke) {
            guard s.points.count >= 2, s.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }), s.width.isFinite,
                  length(s.points) > step * 6 else { return nil }
            let q = even(s.points, step)
            guard q.count >= 4 else { return nil }
            let n = Double(q.count)
            var mx = 0.0, my = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
            for p in q {
                mx += p.x / n
                my += p.y / n
            }
            for p in q {
                sxx += (p.x - mx) * (p.x - mx)
                syy += (p.y - my) * (p.y - my)
                sxy += (p.x - mx) * (p.y - my)
            }
            let angle = 0.5 * atan2(2 * sxy, sxx - syy), ca = cos(angle), sa = sin(angle)
            let al: [Double] = q.map { ($0.x - mx) * ca + ($0.y - my) * sa }
            let ac: [Double] = q.map { -($0.x - mx) * sa + ($0.y - my) * ca }
            (across, extentAcross) = Self.reversals(ac)
            (along, extentAlong) = Self.reversals(al)
            guard swings >= 3 else { return nil }
        }

        private static func reversals(_ v: [Double]) -> (count: Int, extent: Double) {
            var lo = Double.infinity, hi = -Double.infinity
            for x in v {
                if x < lo { lo = x }
                if x > hi { hi = x }
            }
            let h = max(step, (hi - lo) * 0.15)
            var count = 0, direction = 0, e = v[0]
            for x in v.dropFirst() {
                if direction == 0 {
                    if x - e >= h { direction = 1; e = x } else if e - x >= h { direction = -1; e = x }
                } else if direction == 1 {
                    if x > e { e = x } else if e - x >= h { count += 1; direction = -1; e = x }
                } else {
                    if x < e { e = x } else if x - e >= h { count += 1; direction = 1; e = x }
                }
            }
            return (count, hi - lo)
        }

        /// How far it paints around its line.
        var reach: Double {
            let spacing = across >= along ? extentAlong / Double(across + 1) : extentAcross / Double(along + 1)
            return min(max(spacing / 2, step), 4 * step, max(min(extentAlong, extentAcross) / 4, step))
        }
        /// A wave going forward, its swings far apart.
        var isOpen: Bool {
            across > along && along <= 1 && extentAlong / Double(across + 1) > 0.6 * max(extentAcross, step)
        }
    }

    // MARK: - A stroke on the page

    private final class Line {
        static let part = 8
        let i: Int
        let p: [Point]
        let w: Double, from: TimeInterval?, to: TimeInterval?
        let box: Box
        let size: Double
        /// Boxes round every `part` segments.
        private(set) lazy var parts: [Box] = stride(from: 1, to: p.count, by: Line.part).map {
            Box(p[($0 - 1)..<min($0 + Line.part, p.count)])
        }
        // What the scratch-out did to it.
        var passes = 0, turns = 0.0, crossings = 0

        init(_ s: Stroke, _ i: Int) {
            self.i = i
            p = s.points
            w = s.width
            from = s.from
            to = s.to
            box = Box(s.points[...])
            size = box.size
        }

        /// Whether its centre line comes within `limit` of a point.
        func isWithin(_ limit: Double, _ x: Double, _ y: Double) -> Bool {
            let l2 = limit * limit
            func near(_ e: (Double, Double)) -> Bool {
                let d = e.0 * e.0 + e.1 * e.1
                return d <= l2 * (1 - 1e-12) || (d <= l2 * (1 + 1e-12) && hypotenuse(e.0, e.1) <= limit)
            }
            if p.count == 1 { return near((x - p[0].x, y - p[0].y)) }
            for (c, b) in parts.enumerated() where b.distance2(x, y) <= l2 * (1 + 1e-9) + 1e-9 {
                for j in (c * Self.part + 1)...min(c * Self.part + Self.part, p.count - 1) where near(offset(x, y, p[j - 1], p[j])) {
                    return true
                }
            }
            return false
        }

        /// The smallest distance from this stroke's points to `other`'s line if it is below
        /// `bound`; else something not below it.
        func gap(to other: Line, below bound: Double = .infinity) -> Double {
            var m = bound, m2 = bound * bound
            let q = other.p
            func see(_ e: (Double, Double)) {
                let d = e.0 * e.0 + e.1 * e.1
                guard d <= m2 * (1 + 1e-12) else { return }
                let h = hypotenuse(e.0, e.1)
                if h < m { m = h }
                if d < m2 { m2 = d }
            }
            for a in resample(p, 2) {
                if q.count == 1 {
                    see((a.x - q[0].x, a.y - q[0].y))
                    continue
                }
                for (c, b) in other.parts.enumerated() where b.distance2(a.x, a.y) <= m2 * (1 + 1e-9) + 1e-12 {
                    for j in (c * Self.part + 1)...min(c * Self.part + Self.part, q.count - 1) { see(offset(a.x, a.y, q[j - 1], q[j])) }
                }
            }
            return m
        }

        /// Written in one go with the next one. Not known when: taken as in one go, the order alone tells.
        func isSoon(before next: Line) -> Bool {
            guard let to, let from = next.from else { return true }
            return from - to < 0.9
        }
    }

    // MARK: - The scratch-out's path

    private struct Path {
        static let part = 32, cell = 8.0
        let p: [Point]
        let box: Box
        /// Boxes round every `part` points (and the one after them).
        let parts: [Box]
        /// The segments (by their end) in each row one unit high; the points in each square of
        /// `cell`: `starts[r]..<starts[r + 1]` of the list.
        private var rowStarts: [Int] = [], rowSegments: [Int32] = []
        private var cellStarts: [Int] = [], cellPoints: [Point] = []
        private let columns: Int, rows: Int

        init(_ q: [Point]) {
            p = q
            let b = Box(q[...])
            box = b
            parts = stride(from: 0, to: q.count, by: Self.part).map { Box(q[$0..<min($0 + Self.part + 1, q.count)]) }
            columns = Int(((b.x1 - b.x0) / Self.cell).rounded(.down)) + 1
            rows = Int(((b.y1 - b.y0) / Self.cell).rounded(.down)) + 1

            func row(_ y: Double) -> Int { Int((y - b.y0).rounded(.down)) }
            var starts = [Int](repeating: 0, count: row(b.y1) + 2)
            for i in 1..<max(q.count, 1) {
                for r in row(min(q[i - 1].y, q[i].y))...row(max(q[i - 1].y, q[i].y)) { starts[r + 1] += 1 }
            }
            for r in 1..<starts.count { starts[r] += starts[r - 1] }
            var segments = [Int32](repeating: 0, count: starts[starts.count - 1]), at = starts
            for i in 1..<max(q.count, 1) {
                for r in row(min(q[i - 1].y, q[i].y))...row(max(q[i - 1].y, q[i].y)) {
                    segments[at[r]] = Int32(i)
                    at[r] += 1
                }
            }
            rowStarts = starts
            rowSegments = segments

            let columns = self.columns
            func cell(_ c: Point) -> Int {
                Int(((c.y - b.y0) / Self.cell).rounded(.down)) * columns + Int(((c.x - b.x0) / Self.cell).rounded(.down))
            }
            starts = [Int](repeating: 0, count: columns * rows + 1)
            for c in q { starts[cell(c) + 1] += 1 }
            for r in 1..<starts.count { starts[r] += starts[r - 1] }
            var points = q
            at = starts
            for c in q {
                let k = cell(c)
                points[at[k]] = c
                at[k] += 1
            }
            cellStarts = starts
            cellPoints = points
        }

        /// How many turns it makes round a point.
        func turns(_ x: Double, _ y: Double) -> Double {
            // The turn from its start to its end as seen from the point, and a whole one each time
            // it goes past on the left (only segments in the point's row can).
            var whole = 0
            if y >= box.y0, y <= box.y1 {
                let r = Int((y - box.y0).rounded(.down))
                for k in rowStarts[r]..<rowStarts[r + 1] {
                    let i = Int(rowSegments[k]), a = p[i - 1], b = p[i]
                    let d1 = a.y - y, d2 = b.y - y, above = d1 >= 0
                    if above == (d2 >= 0) { continue }
                    let u = (a.x - x) * d2, v = d1 * (b.x - x), c = u - v
                    // Right through the point: as the rule is written.
                    if abs(c) <= 1e-9 * (abs(u) + abs(v)) + 1e-12 { return turnsStepByStep(x, y) }
                    if above { if c > 0 { whole += 1 } } else if c < 0 { whole -= 1 }
                }
            }
            let last = p[p.count - 1], first = p[0]
            let t = abs(atan2(last.y - y, last.x - x) - atan2(first.y - y, first.x - x) + 2 * .pi * Double(whole)) / 2 / .pi
            // On the edge of a number it is compared with.
            let quarter = (4 * t).rounded()
            if quarter >= 2, abs(4 * t - quarter) < 1e-7 { return turnsStepByStep(x, y) }
            return t
        }

        private func turnsStepByStep(_ x: Double, _ y: Double) -> Double {
            var before = atan2(p[0].y - y, p[0].x - x), t = 0.0
            for q in p.dropFirst() {
                let a = atan2(q.y - y, q.x - x)
                var d = a - before
                if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
                t += d
                before = a
            }
            return abs(t) / 2 / .pi
        }

        /// Whether one of its points is within `r` (`r2`: its square) of a point.
        private func isNear(_ x: Double, _ y: Double, _ r: Double, _ r2: Double) -> Bool {
            let g = r + 1e-6
            func at(_ v: Double, _ count: Int) -> Int { Int(min(max((v / Self.cell).rounded(.down), -1), Double(count))) }
            let x0 = max(at(x - g - box.x0, columns), 0), x1 = min(at(x + g - box.x0, columns), columns - 1)
            let y0 = max(at(y - g - box.y0, rows), 0), y1 = min(at(y + g - box.y0, rows), rows - 1)
            guard x0 <= x1, y0 <= y1 else { return false }
            for j in y0...y1 {
                for k in cellStarts[j * columns + x0]..<cellStarts[j * columns + x1 + 1] {
                    let u = cellPoints[k].x - x, v = cellPoints[k].y - y
                    if u * u + v * v <= r2 { return true }
                }
            }
            return false
        }

        /// How much of a stroke it paints (0...1).
        func coverage(_ k: Line, reach: Double) -> Double {
            let s = resample(k.p, max(k.w, 0.5)), r = reach + k.w / 2, r2 = r * r
            var c = 0
            for q in s where isNear(q.x, q.y, r, r2) || turns(q.x, q.y) >= 0.75 { c += 1 }
            return Double(c) / Double(s.count)
        }

        /// How many separate times it passes over a stroke.
        func passes(_ k: Line, _ r: Double) -> Int {
            let b = k.box.grown(2 * r)
            var c = 0, on = false
            for (m, part) in parts.enumerated() {
                guard part.hits(b) else {
                    on = false
                    continue
                }
                for i in (m * Self.part)..<min(m * Self.part + Self.part, p.count) {
                    let q = p[i], inside = b.contains(q.x, q.y)
                    if !on {
                        if inside, k.isWithin(r, q.x, q.y) {
                            c += 1
                            on = true
                        }
                    } else if !inside || !k.isWithin(2 * r, q.x, q.y) {
                        on = false
                    }
                }
            }
            return c
        }

        /// How many times it really crosses a stroke's centre line (following it beside does not count).
        func crossings(_ k: Line) -> Int {
            func side(_ a: Point, _ b: Point, _ c: Point) -> Bool {
                (c.y - a.y) * (b.x - a.x) - (b.y - a.y) * (c.x - a.x) > 0
            }
            let b = k.box.grown(1), q = k.p
            var c = 0, last = -9
            for (m, part) in parts.enumerated() where part.hits(b) {
                let from = m * Self.part + 1, to = min(m * Self.part + Self.part, p.count - 1)
                guard from <= to else { continue }
                for i in from...to {
                    let a = p[i - 1], z = p[i]
                    if !b.contains(a.x, a.y), !b.contains(z.x, z.y) { continue }
                    var own = Box()
                    own.add(a)
                    own.add(z)
                    own = own.grown(1e-6)
                    let crossed = k.parts.enumerated().contains { s, box in
                        guard box.hits(own) else { return false }
                        for j in (s * Line.part + 1)...min(s * Line.part + Line.part, q.count - 1)
                        where side(a, z, q[j - 1]) != side(a, z, q[j]) && side(q[j - 1], q[j], a) != side(q[j - 1], q[j], z) {
                            return true
                        }
                        return false
                    }
                    if crossed {
                        if i - last > 4 { c += 1 }
                        last = i
                    }
                }
            }
            return c
        }

        /// Seen from the stroke's middle and ends, the path is near on two sides facing each other
        /// (at two of the three at least).
        func isBothSides(of k: Line, _ wide: Double) -> Bool {
            var ok = 0
            for c in [k.p[0], k.p[k.p.count >> 1], k.p[k.p.count - 1]] {
                var near = [Bool](repeating: false, count: 12), both = false
                search: for (m, part) in parts.enumerated() where part.distance2(c.x, c.y) <= wide * wide * (1 + 1e-9) + 1e-9 {
                    for i in (m * Self.part)..<min(m * Self.part + Self.part, p.count) {
                        let dx = p[i].x - c.x, dy = p[i].y - c.y
                        guard dx * dx + dy * dy <= wide * wide else { continue }
                        let n = Int(((atan2(dy, dx) + .pi) / (2 * .pi) * 11.999).rounded(.down))
                        guard !near[n] else { continue }
                        near[n] = true
                        both = (0..<6).contains { near[$0] && (near[$0 + 6] || near[($0 + 5) % 12] || near[($0 + 7) % 12]) }
                        if both { break search }
                    }
                }
                if both { ok += 1 }
            }
            return ok >= 2
        }
    }

    /// The (turned) rectangle of the smallest area round the path.
    private struct Frame {
        var area = 0.0, c = 1.0, s = 0.0
        var a = 0.0, b = 0.0, d = 0.0, e = 0.0

        init(_ q: [Point]) {
            for k in 0..<18 {
                let t = Double.pi / 2 * Double(k) / 18, c = cos(t), s = sin(t)
                var a = Double.infinity, b = -Double.infinity, d = Double.infinity, e = -Double.infinity
                for p in q {
                    let u = p.x * c + p.y * s, v = -p.x * s + p.y * c
                    if u < a { a = u }
                    if u > b { b = u }
                    if v < d { d = v }
                    if v > e { e = v }
                }
                let area = (b - a) * (e - d)
                if k == 0 || area < self.area * 0.97 {
                    (self.area, self.c, self.s) = (area, c, s)
                    (self.a, self.b, self.d, self.e) = (a, b, d, e)
                }
            }
        }

        func contains(_ x: Double, _ y: Double, _ g: Double) -> Bool {
            let u = x * c + y * s, v = -x * s + y * c
            return u >= a - g && u <= b + g && v >= d - g && v <= e + g
        }
    }

    // MARK: - The rule

    private static func judge(_ s: Stroke, _ f: Shape, _ strokes: [Stroke], _ dotSide: Double) -> Answer {
        let sw = f.swings
        let nothing = Answer(erased: [], swings: sw)
        // Strokes without points (or with broken ones) are not there at all.
        let kept = strokes.indices.filter { i in
            !strokes[i].points.isEmpty && strokes[i].width.isFinite && strokes[i].points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
        }
        let od = kept.enumerated().map { Line(strokes[$1], $0) }
        guard !od.isEmpty, let start = s.from, let end = s.to else { return nothing }
        let rate = Double(sw) / max(end - start, 0.001)
        let path = Path(even(s.points, step / 2)), sb = path.box, big = sb.size

        // The character being written now: close by, each written right after the one before.
        var guarded = [Bool](repeating: false, count: od.count)
        var next = start
        for k in od.reversed() {
            guard let from = k.from, let to = k.to, next - to <= guardGap else { break }
            if k.box.gap(sb) > max(6, big * 0.3) { break }
            guarded[k.i] = true
            next = from
        }

        let near = od.filter { $0.box.grown($0.w + 9).hits(sb) }
        let frame = Frame(path.p)
        var all = 0, total = 0, most = 0.0, aim = 0
        for k in near {
            var n = path.passes(k, (k.w + s.width) / 2 + step)
            let t = k.size <= 0.8 * (big + 8) ? path.turns(k.box.midX, k.box.midY) : 0
            if n > 0 { n = max(n, Int((t * 2).rounded(.down))) }
            var x = n > 0 ? path.crossings(k) : 0
            // Over a small dot the path never leaves it: counted by the swings.
            if n > 0, k.size < max(4, big * 0.4), k.size < 14, frame.contains(k.box.midX, k.box.midY, -big * 0.12) {
                n = max(n, sw)
                x = n
            }
            all += n
            if !guarded[k.i] {
                total += n
                aim = max(aim, x)
                most = max(most, t)
            }
            k.passes = max(n, x)
            k.turns = t
            k.crossings = x
        }
        let strong = sw >= strongSwings && all >= (sw >= strongSwings + 1 ? 5 : 9)
        if strong {
            total = all
            for k in near { most = max(most, k.turns) }
        }
        let score = Double(sw) + min(rate, 6) * 0.5 + Double(min(total, 8)) * 0.4 + (Double(aim) >= max(4, Double(sw) * 0.7) ? 2 : 0)
        let round = most >= 2 && sw >= 4
        if !round, f.isOpen || total < 3 || score < need { return nothing }

        // How much of each lies in what was scratched.
        let reach = f.reach, w = frame.b - frame.a, h = frame.e - frame.d
        let can = near.filter { strong || round || !guarded[$0.i] }
        let wide = max(4 * step, min(w, h) * 0.35), e = min(min(w, h) * edge, 2.5)
        var middle = frame
        middle.a = frame.a + e
        middle.b = frame.b - e
        middle.d = frame.d + e
        middle.e = frame.e - e
        var on = [Bool](repeating: false, count: od.count), count = 0
        func take(_ i: Int) {
            on[i] = true
            count += 1
        }
        var maybe: [Line] = [], isMaybe = on
        for k in can {
            let r = resample(k.p, 1.5)
            var q = 0
            for p in r where frame.contains(p.x, p.y, 0) { q += 1 }
            let inn = Double(q) / Double(r.count)
            if inn < inside {
                // Sticking out a little: goes if gone round again and again and painted. A short
                // one scratched several times: decided by the order of writing, below.
                let cv = inn > 0.15 && k.passes >= 3 ? path.coverage(k, reach: reach) : 0
                if !(inn >= 0.4 && k.turns >= 1 && cv >= 0.7) {
                    if cv >= 0.9 {
                        maybe.append(k)
                        isMaybe[k.i] = true
                    }
                    continue
                }
            }
            // Not touched: goes if it lies between the scratches.
            if k.passes == 0, path.coverage(k, reach: reach) < 0.6, !(sw >= 5 && path.isBothSides(of: k, wide)) { continue }
            // A short one only grazed at the edge stays.
            let c = r[r.count >> 1]
            if !middle.contains(c.x, c.y, 0), k.passes <= 2, k.size < min(w, h) * 0.5 { continue }
            take(k.i)
        }
        if !maybe.isEmpty, count > 0 {
            let first = on
            func nearest(_ k: Line, erased: Bool) -> Double {
                var d = Double.infinity
                for q in od where q !== k && on[q.i] == erased && !(!erased && isMaybe[q.i]) && q.box.gap(k.box) < min(d, big) {
                    d = min(d, k.gap(to: q, below: d))
                }
                return d
            }
            for k in maybe {
                let pre = k.i > 0 && on[k.i - 1] && od[k.i - 1].isSoon(before: k)
                let post = k.i + 1 < od.count && first[k.i + 1] && k.isSoon(before: od[k.i + 1])
                // The one before goes and this is nearer to those that go: the same part goes on.
                if pre, nearest(k, erased: true) < nearest(k, erased: false) {
                    take(k.i)
                } else if pre || post, k.size < big * 0.2, count > 1 {
                    // A very short one right before or after one that goes.
                    take(k.i)
                }
            }
        }
        // Nothing inside: a long line crossed again and again was meant, unless it is a dot or a
        // small circle on the line, or a little larger one where two lines cross (an origin's O).
        if count == 0 {
            if dotSide > 0 {
                if max(w, h) <= dotSide { return nothing }
                if big <= dotSide * crossShare {
                    let long = near.filter { $0.passes > 0 && $0.size > big }
                    for (i, k) in long.enumerated() where long[(i + 1)...].contains(where: { meet(k, $0, in: frame) }) {
                        return nothing
                    }
                }
            }
            for k in can where Double(k.crossings) >= max(3, Double(sw) * 0.55) { take(k.i) }
        }
        guard count > 0 else { return nothing }
        takeBetween(od, &on)
        takeLeftovers(od, &on)
        return Answer(erased: od.filter { on[$0.i] }.map { kept[$0.i] }, swings: sw)
    }

    /// Whether two strokes cross inside the frame.
    private static func meet(_ k: Line, _ l: Line, in frame: Frame) -> Bool {
        func side(_ a: Point, _ b: Point, _ c: Point) -> Bool {
            (c.y - a.y) * (b.x - a.x) - (b.y - a.y) * (c.x - a.x) > 0
        }
        func segments(_ p: [Point]) -> [(Point, Point)] {
            var out: [(Point, Point)] = []
            for i in p.indices.dropFirst() {
                let a = p[i - 1], b = p[i], half = hypotenuse(a.x - b.x, a.y - b.y) / 2
                if frame.contains((a.x + b.x) / 2, (a.y + b.y) / 2, half + 1) { out.append((a, b)) }
            }
            return out
        }
        let other = segments(l.p)
        for (a, b) in segments(k.p) {
            for (c, d) in other where side(a, b, c) != side(a, b, d) && side(c, d, a) != side(c, d, b) {
                let abx = b.x - a.x, aby = b.y - a.y, cdx = d.x - c.x, cdy = d.y - c.y
                let u = abx * cdy - aby * cdx
                let t = u != 0 ? ((c.x - a.x) * cdy - (c.y - a.y) * cdx) / u : 0.5
                if frame.contains(a.x + t * abx, a.y + t * aby, 0) { return true }
            }
        }
        return false
    }

    private static func box(of lines: [Line]) -> Box {
        var b = Box()
        for k in lines { b.add(k.box) }
        return b
    }

    /// The ones before and after go, all written in one go: the one between is of the same part.
    private static func takeBetween(_ od: [Line], _ on: inout [Bool]) {
        let was = on, gone = od.filter { was[$0.i] }
        guard gone.count >= 2 else { return }
        let size = box(of: gone).size
        for k in od.dropFirst().dropLast() {
            let a = od[k.i - 1], c = od[k.i + 1]
            guard !was[k.i], on[a.i], was[c.i], a.isSoon(before: k), k.isSoon(before: c) else { continue }
            if k.size > size * 1.5 || min(k.gap(to: a), k.gap(to: c)) > max(3, size * 0.15) { continue }
            on[k.i] = true
        }
    }

    /// What is left of the same character: short strokes right beside those that go, written in
    /// one go with them.
    private static func takeLeftovers(_ od: [Line], _ on: inout [Bool]) {
        let set = on, gone = od.filter { set[$0.i] }
        guard gone.count >= 2 else { return }
        let b = box(of: gone), size = b.size, height = min(b.x1 - b.x0, b.y1 - b.y0)
        let g = b.grown(max(2, height * 0.14))
        let candidate = od.map { !set[$0.i] && g.contains($0.box.midX, $0.box.midY) && $0.size <= max(size * 0.5, 6) }
        let same = od.filter { set[$0.i] || (b.contains($0.box.midX, $0.box.midY) && $0.size <= size * 1.1) }.count
        if Double(gone.count) / Double(same) < restShare { return }
        for k in od where candidate[k.i] {
            let before = stride(from: k.i - 1, through: max(k.i - 4, 0), by: -1).first { set[$0] }.map { od[$0] }
            let after = stride(from: k.i + 1, through: min(k.i + 4, od.count - 1), by: 1).first { set[$0] }.map { od[$0] }
            let between = before != nil && after != nil
            let one = before.map { $0.isSoon(before: k) } ?? after.map { k.isSoon(before: $0) } ?? false
            guard between || one else { continue }
            var d = Double.infinity
            for t in gone where k.box.gap(t.box) <= d + 1e-9 { d = min(d, k.gap(to: t, below: d)) }
            if d > max(2.5, height * (between ? 0.3 : 0.16)) { continue }
            // The next character is nearer: it is one of its strokes.
            if !between, od.contains(where: { t in
                guard !set[t.i], t !== k, !candidate[t.i] else { return false }
                let gap = t.box.gap(k.box)
                return gap < height * 0.5 && gap <= d + 1e-9 && k.gap(to: t, below: d) < d
            }) { continue }
            on[k.i] = true
        }
    }
}

/// When strokes were written, for the scratch-out rule: only those written since the app started,
/// only in memory, never in a file. A page's strokes are made anew from the note after an undo or
/// when it is opened again: they find their time here by their points.
enum StrokeTimes {
    typealias Times = (from: TimeInterval, to: TimeInterval)
    private static let lock = NSLock()
    private static var kept: [Int: Times] = [:]

    private static func key(_ s: PageStroke) -> Int {
        var h = Hasher()
        let n = s.p.count
        h.combine(n)
        h.combine(s.w)
        for i in [0, n / 4, n / 2, n * 3 / 4, n - 4] {
            for j in max(i, 0)..<max(min(i + 4, n), max(i, 0)) { h.combine(s.p[j]) }
        }
        return h.finalize()
    }

    static func keep(_ times: Times, for stroke: PageStroke) {
        let k = key(stroke)
        lock.lock()
        defer { lock.unlock() }
        if kept.count > 200_000 { kept.removeAll() }
        kept[k] = times
    }

    static func times(of stroke: PageStroke) -> Times? {
        lock.lock()
        let any = !kept.isEmpty
        lock.unlock()
        guard any else { return nil }
        let k = key(stroke)
        lock.lock()
        defer { lock.unlock() }
        return kept[k]
    }
}
