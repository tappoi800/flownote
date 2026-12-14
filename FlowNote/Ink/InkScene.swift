import CoreGraphics
import simd

/// One stroke: modeled points, a constant width and a colour. Points and width are in canvas units.
/// Strokes are never edited in place by erasing, undo or the lasso (those create new strokes),
/// except `scale(by:)` when the window width changes.
final class InkStroke {
    var points: [CGPoint] = [] {
        didSet { cachedBounds = nil }
    }
    var width: CGFloat
    /// Linear RGB 0...1.
    var color: SIMD3<Float>
    /// While being written: shown only inside this rectangle (its page), canvas units.
    var clip: CGRect?
    /// Solid, dashed or dotted, and where along its pattern the line starts (canvas units).
    var style = LineStyle.solid
    var phase: CGFloat = 0
    /// How it is drawn over what is under it: false (strokes saved before build 97 and the lines
    /// brought in from Goodnotes): darken, keeping the darker of the ink and the page in each of
    /// red, green and blue; true (strokes written since): the pen's colour painted over (opaque).
    var paints = false
    private var cachedBounds: CGRect?

    init(width: CGFloat, color: SIMD3<Float> = SIMD3(0, 0, 0)) {
        self.width = width
        self.color = color
    }

    /// Bounding box of the centre line (canvas units).
    var bounds: CGRect {
        if let cachedBounds { return cachedBounds }
        var box = CGRect.null
        for p in points { box = box.union(CGRect(origin: p, size: .zero)) }
        cachedBounds = box
        return box
    }

    func scale(by factor: CGFloat) {
        points = points.map { CGPoint(x: $0.x * factor, y: $0.y * factor) }
        width *= factor
        phase *= factor
    }

    /// A new stroke with `transform` applied to the points; the width follows the transform's
    /// scale (like scaling a picture).
    func transformed(_ transform: CGAffineTransform, color newColor: SIMD3<Float>? = nil) -> InkStroke {
        let scale = sqrt(abs(transform.a * transform.d - transform.b * transform.c))
        let result = InkStroke(width: width * scale, color: newColor ?? color)
        result.points = points.map { $0.applying(transform) }
        result.style = style
        result.phase = phase * scale
        result.paints = paints
        return result
    }
}

/// The strokes currently held by the lasso, drawn on top of the committed ink with `transform`.
struct SelectionRender {
    var strokes: [InkStroke]
    var transform: CGAffineTransform
    var version: Int
}

/// Everything the renderer draws as ink: committed strokes, the stroke being written and its
/// provisional prediction, and the lasso selection. Any change asks for a new frame via `onChange`.
final class InkScene {
    var strokes: [InkStroke] = [] {
        didSet {
            version &+= 1
            changed()
        }
    }
    var live: InkStroke? {
        didSet {
            if live != nil { retiredLive = nil }
            changed()
        }
    }
    var prediction: [CGPoint] = [] {
        didSet { changed() }
    }
    var selection: SelectionRender? {
        didSet { changed() }
    }
    /// The stroke being written was dropped, not kept (a scribble that erased, a cancelled
    /// stroke): the renderer stops drawing it at once. A stroke that is kept goes on being drawn
    /// as the live stroke until it is drawn as committed ink (never a frame without it).
    private(set) var retiredLive: ObjectIdentifier?

    func retire(_ stroke: InkStroke) {
        retiredLive = ObjectIdentifier(stroke)
        changed()
    }

    // MARK: One hand-over for several changes

    private var batchDepth = 0
    private var changedInBatch = false

    /// Changes made in `body` reach the renderer together, as one state (for example: the live
    /// stroke ends and the same stroke is added to the committed ink): the render thread never
    /// sees a state in between.
    func batch(_ body: () -> Void) {
        batchDepth += 1
        body()
        batchDepth -= 1
        if batchDepth == 0, changedInBatch {
            changedInBatch = false
            onChange?()
        }
    }

    private func changed() {
        if batchDepth > 0 {
            changedInBatch = true
        } else {
            onChange?()
        }
    }
    /// Bumped whenever `strokes` is replaced or changed, so the GPU copy can be updated.
    private(set) var version = 0
    var onChange: (() -> Void)?

    /// The live stroke's points changed (the renderer redraws everything visible each frame).
    func invalidate(_ points: [CGPoint], width: CGFloat) {
        changed()
    }

    func setNeedsDisplay() {
        changed()
    }

    /// Set when strokes were edited in place; the GPU copy must be rebuilt from scratch.
    var needsFullRebuild = false

    /// Strokes were edited in place (window width change): rebuild the GPU copy.
    func strokesEditedInPlace() {
        needsFullRebuild = true
        version &+= 1
        changed()
    }

    /// These strokes were edited in place (moved with their page): only they are sent to the GPU again.
    private(set) var editedStrokes = Set<ObjectIdentifier>()

    func strokesEditedInPlace(_ strokes: [InkStroke]) {
        guard !strokes.isEmpty else { return }
        editedStrokes.formUnion(strokes.map(ObjectIdentifier.init))
        version &+= 1
        changed()
    }

    func takeEditedStrokes() -> Set<ObjectIdentifier> {
        defer { editedStrokes.removeAll() }
        return editedStrokes
    }
}
