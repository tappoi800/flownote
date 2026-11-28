import CoreGraphics

/// A lasso selection: circle strokes, move them, put them down. Nothing else (for now).
///
/// The selected strokes are taken out of the committed list while selected (so the eraser and
/// scribble-erase cannot touch them) and drawn with `offset`. Placing them bakes the offset into
/// the points (canvas units) and puts them back. Taking, moving and placing is one undo step.
final class InkSelection {
    /// Every selection gets its own id, so the renderer never reuses another selection's strokes.
    private static var nextID = 0
    let id: Int

    /// Selected strokes in their original coordinates.
    let strokes: [InkStroke]
    /// The lasso outline in original coordinates.
    let outline: [CGPoint]
    /// The full stroke list before the selection was taken (for undo / cancel).
    let snapshot: [InkStroke]
    /// How far the selection has been moved, in canvas units.
    var offset: CGPoint = .zero

    init(strokes: [InkStroke], outline: [CGPoint], snapshot: [InkStroke]) {
        Self.nextID += 1
        id = Self.nextID
        self.strokes = strokes
        self.outline = outline
        self.snapshot = snapshot
    }

    var transform: CGAffineTransform { CGAffineTransform(translationX: offset.x, y: offset.y) }
    var isMoved: Bool { offset != .zero }

    var render: SelectionRender {
        SelectionRender(strokes: strokes, transform: transform, version: id)
    }

    /// The strokes as they should be put back.
    func placedStrokes() -> [InkStroke] {
        strokes.map { $0.transformed(transform) }
    }

    /// The lasso outline where it is shown now (canvas units).
    var shownOutline: [CGPoint] { outline.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) } }

    /// True if a touch at `p` (canvas units) grabs the selection: inside the outline or within
    /// `tolerance` of it.
    func contains(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        let shape = shownOutline
        if Self.polygonContains(shape, p) { return true }
        for i in 0..<shape.count {
            let a = shape[i], b = shape[(i + 1) % shape.count]
            if InkGeometry.distance(from: p, toSegment: a, b) <= tolerance { return true }
        }
        return false
    }

    // MARK: - Picking strokes with a lasso

    /// Even-odd point-in-polygon test (the lasso is closed automatically).
    static func polygonContains(_ polygon: [CGPoint], _ p: CGPoint) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    /// Strokes inside the lasso or touching its line even slightly.
    static func pick(_ strokes: [InkStroke], lasso: [CGPoint]) -> [InkStroke] {
        guard lasso.count >= 3 else { return [] }
        var box = CGRect.null
        for p in lasso { box = box.union(CGRect(origin: p, size: .zero)) }
        return strokes.filter { stroke in
            let reach = stroke.width / 2
            guard stroke.bounds.insetBy(dx: -reach, dy: -reach).intersects(box) else { return false }
            let samples = InkGeometry.resample(stroke.points, step: max(stroke.width, 1))
            if samples.contains(where: { polygonContains(lasso, $0) }) { return true }
            // Touching the lasso line from outside.
            for p in samples {
                for i in 0..<lasso.count {
                    let a = lasso[i], b = lasso[(i + 1) % lasso.count]
                    if InkGeometry.distance(from: p, toSegment: a, b) <= reach { return true }
                }
            }
            return false
        }
    }
}
