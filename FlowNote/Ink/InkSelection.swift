import CoreGraphics
import simd

/// A lasso selection (Goodnotes-style), built on one general transform.
///
/// - `.lasso` (state A): made by circling strokes. Shown as the dashed lasso outline; can only be
///   moved. Menu: colour, transform, cut, duplicate, delete.
/// - `.block` (state B): reached via "transform", paste or duplicate. Shown with a rectangular frame, corner
///   handles (uniform scale from the opposite corner; stroke widths scale too) and a rotation
///   handle. Menu: cut, copy, duplicate, delete.
///
/// The selected strokes are taken out of the committed list while selected (so the eraser and
/// scribble-erase cannot touch them) and drawn by the renderer with `transform`. Placing bakes the
/// transform into points and widths (canvas units) and puts them back. Taking, changing and
/// placing is one undo step.
final class InkSelection {
    enum Mode { case lasso, block }
    enum Handle: Equatable {
        case move
        case corner(Int)  // 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left (local frame)
        case rotate
    }

    /// Every selection gets its own id, so the renderer never reuses another selection's strokes.
    private static var nextID = 0
    let id: Int

    var mode: Mode
    /// Selected strokes in their original coordinates.
    private(set) var strokes: [InkStroke]
    /// Bumped when the strokes change (recolouring), so the renderer re-uploads them.
    private var revision = 0
    private(set) var colorChanged = false
    /// The lasso outline in original coordinates (empty for pasted selections).
    let outline: [CGPoint]
    /// The full stroke list before the selection was taken (for undo / cancel).
    let snapshot: [InkStroke]
    /// True for pasted / duplicated selections (their strokes are not in `snapshot`).
    let isNew: Bool
    /// Applied on top of the original coordinates.
    var transform: CGAffineTransform = .identity

    init(mode: Mode, strokes: [InkStroke], outline: [CGPoint], snapshot: [InkStroke], isNew: Bool) {
        Self.nextID += 1
        id = Self.nextID
        self.mode = mode
        self.strokes = strokes
        self.outline = outline
        self.snapshot = snapshot
        self.isNew = isNew
    }

    var isModified: Bool { isNew || colorChanged || transform != .identity }

    var render: SelectionRender {
        // Unique per selection and per change of its strokes.
        SelectionRender(strokes: strokes, transform: transform, version: id * 10_000 + revision)
    }

    func recolor(_ color: SIMD3<Float>) {
        strokes = strokes.map { $0.transformed(.identity, color: color) }
        colorChanged = true
        revision += 1
    }

    /// The strokes as they should be put back (transform baked into points and widths).
    func placedStrokes() -> [InkStroke] {
        strokes.map { $0.transformed(transform) }
    }

    // MARK: - Geometry (canvas units)

    /// Frame of the selected strokes in original coordinates (padded by half the widest stroke).
    var localFrame: CGRect {
        var box = CGRect.null
        var widest: CGFloat = 0
        for s in strokes {
            box = box.union(s.bounds)
            widest = max(widest, s.width)
        }
        if box.isNull { return .zero }
        let pad = widest / 2 + 4
        return box.insetBy(dx: -pad, dy: -pad)
    }

    /// Corners of the (possibly rotated) frame: TL, TR, BR, BL.
    var frameCorners: [CGPoint] {
        let r = localFrame
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { $0.applying(transform) }
    }

    var frameCenter: CGPoint {
        CGPoint(x: localFrame.midX, y: localFrame.midY).applying(transform)
    }

    /// The lasso outline where it is shown now.
    var shownOutline: [CGPoint] { outline.map { $0.applying(transform) } }

    /// Where the rotation handle is: above the middle of the top edge, `offset` out.
    func rotationHandle(offset: CGFloat) -> CGPoint {
        let c = frameCorners
        let top = CGPoint(x: (c[0].x + c[1].x) / 2, y: (c[0].y + c[1].y) / 2)
        let center = frameCenter
        let dx = top.x - center.x, dy = top.y - center.y
        let len = max(hypot(dx, dy), 0.001)
        return CGPoint(x: top.x + dx / len * offset, y: top.y + dy / len * offset)
    }

    /// The points outlining the selection as shown (lasso outline or frame).
    var visualPoints: [CGPoint] { mode == .lasso && !outline.isEmpty ? shownOutline : frameCorners }

    /// What a touch at `p` would grab, or nil if it is outside the selection.
    func hit(_ p: CGPoint, tolerance: CGFloat, handleOffset: CGFloat) -> Handle? {
        if mode == .block {
            let r = rotationHandle(offset: handleOffset)
            if hypot(p.x - r.x, p.y - r.y) <= tolerance * 1.4 { return .rotate }
            for (i, c) in frameCorners.enumerated() where hypot(p.x - c.x, p.y - c.y) <= tolerance {
                return .corner(i)
            }
            let local = p.applying(transform.inverted())
            let scale = max(sqrt(abs(transform.a * transform.d - transform.b * transform.c)), 0.001)
            return localFrame.insetBy(dx: -tolerance / scale, dy: -tolerance / scale).contains(local) ? .move : nil
        }
        let shape = shownOutline
        if Self.polygonContains(shape, p) { return .move }
        for i in 0..<shape.count {
            let a = shape[i], b = shape[(i + 1) % shape.count]
            if InkGeometry.distance(from: p, toSegment: a, b) <= tolerance { return .move }
        }
        return nil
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
