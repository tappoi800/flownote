import UIKit

/// One stroke: modeled points and a constant width, both in canvas units.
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

/// Draws all ink in screen space, on top of the scroll view, at the screen's resolution.
///
/// Committed strokes and the stroke being written go through the very same drawing code
/// (Core Graphics, opaque black, round caps and joins), so lifting the Pencil changes nothing
/// about how a stroke looks; only the provisional prediction at the tip is removed. The view
/// follows the scroll view's zoom and offset and redraws, so ink is always rendered at the
/// current zoom, never scaled from a bitmap.
final class InkOverlayView: UIView {
    var strokes: [InkStroke] = []
    var live: InkStroke?
    var prediction: [CGPoint] = []
    private(set) var zoom: CGFloat = 1
    private(set) var offset: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Follow the scroll view (call on every scroll / zoom change).
    func follow(zoom: CGFloat, offset: CGPoint) {
        guard zoom != self.zoom || offset != self.offset else { return }
        self.zoom = zoom
        self.offset = offset
        setNeedsDisplay()
    }

    /// Redraw only the area around these canvas-space points.
    func invalidate(_ points: [CGPoint], width: CGFloat) {
        guard let first = points.first else { return }
        var box = CGRect(origin: first, size: .zero)
        for p in points.dropFirst() { box = box.union(CGRect(origin: p, size: .zero)) }
        let screen = CGRect(
            x: box.minX * zoom - offset.x, y: box.minY * zoom - offset.y,
            width: box.width * zoom, height: box.height * zoom
        )
        setNeedsDisplay(screen.insetBy(dx: -(width * zoom / 2 + 2), dy: -(width * zoom / 2 + 2)))
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(UIColor.black.cgColor)
        ctx.setAlpha(1)
        ctx.setBlendMode(.normal)

        let visible = CGRect(
            x: (rect.minX + offset.x) / zoom, y: (rect.minY + offset.y) / zoom,
            width: rect.width / zoom, height: rect.height / zoom
        )
        for stroke in strokes {
            let margin = stroke.width / 2 + 1
            guard stroke.bounds.insetBy(dx: -margin, dy: -margin).intersects(visible) else { continue }
            draw(stroke.points, width: stroke.width, in: ctx)
        }
        if let live {
            draw(live.points + prediction, width: live.width, in: ctx)
        }
    }

    private func draw(_ points: [CGPoint], width: CGFloat, in ctx: CGContext) {
        guard let first = points.first else { return }
        func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * zoom - offset.x, y: p.y * zoom - offset.y) }
        ctx.setLineWidth(width * zoom)
        ctx.beginPath()
        ctx.move(to: screen(first))
        if points.count == 1 {
            ctx.addLine(to: screen(first)) // a dot, drawn by the round cap
        } else {
            for p in points.dropFirst() { ctx.addLine(to: screen(p)) }
        }
        ctx.strokePath()
    }
}
