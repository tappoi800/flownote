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
        /// A text box alone: its left (0) or right (1) edge, setting its width.
        case side(Int)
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
    /// The transform it was taken with (a turned text box or picture is held upright, turned by
    /// this): put down unchanged while the transform is still this.
    private(set) var startTransform: CGAffineTransform = .identity

    init(mode: Mode, strokes: [InkStroke], outline: [CGPoint], snapshot: [InkStroke], isNew: Bool) {
        Self.nextID += 1
        id = Self.nextID
        self.mode = mode
        self.strokes = strokes
        self.outline = outline
        self.snapshot = snapshot
        self.isNew = isNew
    }

    /// One text box or picture as a block: held upright and turned by the transform, so that
    /// its frame is its own box.
    convenience init(element stroke: InkStroke, snapshot: [InkStroke], isNew: Bool) {
        var upright = stroke.element
        let angle = upright?.rotation ?? 0
        upright?.r = nil
        let held = InkStroke(element: upright ?? PageElement(x: 0, y: 0))
        self.init(mode: .block, strokes: [held], outline: [], snapshot: snapshot, isNew: isNew)
        if let box = upright?.box, angle != 0 {
            let c = CGPoint(x: box.midX, y: box.midY)
            transform = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: angle))
                .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
            startTransform = transform
        }
    }

    /// Pasted or duplicated as a block: one text box or picture is held upright (as when tapped).
    static func block(_ strokes: [InkStroke], snapshot: [InkStroke], isNew: Bool) -> InkSelection {
        if strokes.count == 1, strokes[0].isElement {
            return InkSelection(element: strokes[0], snapshot: snapshot, isNew: isNew)
        }
        return InkSelection(mode: .block, strokes: strokes, outline: [], snapshot: snapshot, isNew: isNew)
    }

    var isModified: Bool { isNew || colorChanged || transform != startTransform }

    /// A text box alone, held upright (its width is set by its sides, not its corners).
    var isTextBox: Bool { strokes.count == 1 && strokes[0].element?.isText == true && strokes[0].element?.r == nil }
    /// Only pictures (no colour to set).
    var isPicturesOnly: Bool { !strokes.isEmpty && strokes.allSatisfy { $0.element?.isImage == true } }

    /// The colours of what is selected (a text box: its text's; pictures have none).
    var colors: [SIMD3<Float>] {
        strokes.compactMap { stroke in
            guard let element = stroke.element else { return stroke.color }
            guard let c = element.text?.first?.c, c.count >= 3 else { return nil }
            return SIMD3(c[0], c[1], c[2])
        }
    }

    /// Changed in place (a text box's width or look): the strokes as given from now on.
    func replace(_ newStrokes: [InkStroke]) {
        strokes = newStrokes
        colorChanged = true
        revision += 1
    }

    var render: SelectionRender {
        // Unique per selection and per change of its strokes.
        SelectionRender(strokes: strokes, transform: transform, version: id * 10_000 + revision)
    }

    func recolor(_ color: SIMD3<Float>) {
        strokes = strokes.map { $0.transformed(.identity, color: color) }
        colorChanged = true
        revision += 1
    }

    /// A link to a note put at the end of the held text box's text, in the look of its last
    /// characters.
    func appendLink(_ title: String, to link: NoteLink) {
        guard strokes.count == 1, var element = strokes[0].element, element.isText else { return }
        let runs = (element.text ?? []).filter { !$0.t.isEmpty }
        var run = runs.last ?? element.text?.last ?? TextRun.defaultStyle
        run.t = title
        run.l = link
        element.text = runs + [run]
        strokes = [InkStroke(element: element)]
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
        // One text box or picture: its own box.
        if strokes.count == 1, let element = strokes[0].element, element.r == nil { return element.box }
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

    /// The middles of the left and right edges (a text box's width handles).
    var sideHandles: [CGPoint] {
        let c = frameCorners
        return [CGPoint(x: (c[0].x + c[3].x) / 2, y: (c[0].y + c[3].y) / 2),
                CGPoint(x: (c[1].x + c[2].x) / 2, y: (c[1].y + c[2].y) / 2)]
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
            if isTextBox {
                // Grabbed only outside the text (in the margin or beyond): a touch on the text
                // itself is for the caret.
                let local = p.applying(transform.inverted())
                let text = localFrame.inset(by: strokes[0].element.map(PageText.insets) ?? .zero)
                for (i, s) in sideHandles.enumerated() where hypot(p.x - s.x, p.y - s.y) <= tolerance * 1.2 {
                    if i == 0 ? local.x < text.minX : local.x > text.maxX { return .side(i) }
                }
            } else {
                for (i, c) in frameCorners.enumerated() where hypot(p.x - c.x, p.y - c.y) <= tolerance {
                    return .corner(i)
                }
            }
            let local = p.applying(transform.inverted())
            let scale = max(sqrt(abs(transform.a * transform.d - transform.b * transform.c)), 0.001)
            return localFrame.insetBy(dx: -tolerance / scale, dy: -tolerance / scale).contains(local) ? .move : nil
        }
        // A lasso selection is grabbed only inside the shape drawn (not around it).
        return Self.polygonContains(shownOutline, p) ? .move : nil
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
            // A text box or picture: picked when the lasso goes round its middle or crosses its box.
            if let element = stroke.element {
                if polygonContains(lasso, element.center) { return true }
                let corners = element.corners
                if corners.contains(where: { polygonContains(lasso, $0) }) { return true }
                return lasso.contains { element.contains($0) }
            }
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
