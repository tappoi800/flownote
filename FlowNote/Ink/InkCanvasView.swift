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

/// Draws the ink inside the zooming content, on top of the PDF, in canvas coordinates.
///
/// Because it is a subview of the same content view as the PDF, UIScrollView moves and scales
/// it together with the PDF in every frame, including zoom animations and the bounce back.
///
/// It covers a region around the visible area (not the whole document, which would need a
/// huge bitmap when zoomed in). The view controller calls `configure(region:scale:)` when the
/// visible area leaves that region and when a zoom ends; the ink is then redrawn at
/// `screen scale x zoom`, i.e. at the screen's resolution for the current zoom.
///
/// Committed strokes and the stroke being written go through the very same drawing code
/// (Core Graphics, opaque black, round caps and joins), so lifting the Pencil changes nothing
/// about how a stroke looks; only the provisional prediction at the tip is removed.
final class InkCanvasView: UIView {
    var strokes: [InkStroke] = []
    var live: InkStroke?
    var prediction: [CGPoint] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        layer.zPosition = 1 // above the PDF pages
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Cover `region` (canvas units) and render it at `scale` pixels per canvas unit.
    func configure(region: CGRect, scale: CGFloat) {
        if frame != region { frame = region }
        if contentScaleFactor != scale { contentScaleFactor = scale }
        setNeedsDisplay()
    }

    /// Redraw only the area around these canvas-space points.
    func invalidate(_ points: [CGPoint], width: CGFloat) {
        guard let first = points.first else { return }
        var box = CGRect(origin: first, size: .zero)
        for p in points.dropFirst() { box = box.union(CGRect(origin: p, size: .zero)) }
        let margin = width / 2 + 2 / max(contentScaleFactor, 1)
        let local = box.offsetBy(dx: -frame.minX, dy: -frame.minY).insetBy(dx: -margin, dy: -margin)
        setNeedsDisplay(local)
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
        // Draw in canvas units.
        ctx.translateBy(x: -frame.minX, y: -frame.minY)
        let visible = rect.offsetBy(dx: frame.minX, dy: frame.minY)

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
        ctx.setLineWidth(width)
        ctx.beginPath()
        ctx.move(to: first)
        if points.count == 1 {
            ctx.addLine(to: first) // a dot, drawn by the round cap
        } else {
            for p in points.dropFirst() { ctx.addLine(to: p) }
        }
        ctx.strokePath()
    }
}
