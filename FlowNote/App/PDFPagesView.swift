import UIKit

/// Draws the PDF pages underneath the PencilKit ink.
///
/// It is backed by a CATiledLayer, so when the canvas zooms in, the visible tiles are
/// redrawn from the vector PDF at the new resolution instead of stretching a bitmap.
/// NoteViewController puts this view inside the canvas's own zooming content view, behind the
/// ink, so PDF and ink share one coordinate system and move together. The view keeps its
/// unzoomed size; the tiled layer picks the level of detail from the zoom applied above it.
final class PDFPagesView: UIView {
    override class var layerClass: AnyClass { CATiledLayer.self }

    private let layout: PDFLayout

    init(layout: PDFLayout) {
        self.layout = layout
        super.init(frame: CGRect(origin: .zero, size: layout.contentSize))
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        let tiled = layer as! CATiledLayer
        tiled.tileSize = CGSize(width: 512, height: 512)
        tiled.levelsOfDetail = 8
        tiled.levelsOfDetailBias = 6 // up to 64x magnification stays sharp
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // CATiledLayer calls this on background threads, one tile at a time.
    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        for page in layout.pages where page.frame.intersects(rect) {
            let frame = page.frame

            // Paper and a thin edge so pages stand out from the gray desk.
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(frame)
            ctx.setStrokeColor(UIColor(white: 0, alpha: 0.18).cgColor)
            ctx.setLineWidth(0.5)
            ctx.stroke(frame.insetBy(dx: -0.25, dy: -0.25))

            ctx.saveGState()
            ctx.clip(to: frame)
            // PDF space has its origin at the bottom left; UIKit at the top left.
            ctx.translateBy(x: frame.minX, y: frame.maxY)
            ctx.scaleBy(x: 1, y: -1)
            // Scale PDF points to canvas units. (getDrawingTransform never scales up, so the
            // scaling is applied here and getDrawingTransform only handles /Rotate.)
            ctx.scaleBy(x: frame.width / page.pointSize.width, y: frame.height / page.pointSize.height)
            let target = CGRect(origin: .zero, size: page.pointSize)
            if let ref = page.ref {
                ctx.concatenate(ref.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
                ctx.interpolationQuality = .high
                ctx.setRenderingIntent(.defaultIntent)
                ctx.drawPDFPage(ref)
            }
            ctx.restoreGState()
        }
    }
}
