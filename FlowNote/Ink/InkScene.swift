import CoreGraphics

/// One stroke: modeled points and a constant width, both in canvas units.
/// Strokes are never edited in place by erasing or undo (those create new strokes), except
/// `scale(by:)` when the window width changes.
final class InkStroke {
    var points: [CGPoint] = [] {
        didSet { cachedBounds = nil }
    }
    var width: CGFloat
    private var cachedBounds: CGRect?

    init(width: CGFloat) {
        self.width = width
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
    }
}

/// Everything the renderer draws as ink: committed strokes, the stroke being written and its
/// provisional prediction. Any change asks for a new frame through `onChange`.
final class InkScene {
    var strokes: [InkStroke] = [] {
        didSet {
            version &+= 1
            onChange?()
        }
    }
    var live: InkStroke? {
        didSet { onChange?() }
    }
    var prediction: [CGPoint] = [] {
        didSet { onChange?() }
    }
    /// Bumped whenever `strokes` is replaced or changed, so the GPU copy can be updated.
    private(set) var version = 0
    var onChange: (() -> Void)?

    /// The live stroke's points changed (the renderer redraws everything visible each frame).
    func invalidate(_ points: [CGPoint], width: CGFloat) {
        onChange?()
    }

    func setNeedsDisplay() {
        onChange?()
    }

    /// Set when strokes were edited in place; the GPU copy must be rebuilt from scratch.
    var needsFullRebuild = false

    /// Strokes were edited in place (window width change): rebuild the GPU copy.
    func strokesEditedInPlace() {
        needsFullRebuild = true
        version &+= 1
        onChange?()
    }
}
