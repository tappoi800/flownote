import CoreGraphics
import Foundation

/// A paper drawn from settings (blank, ruled, grid, dots), at whatever size the page is.
/// Lengths are in PDF points; colours are r, g, b, a in 0...1.
struct PaperStyle: Codable, Equatable {
    enum Pattern: String, Codable { case plain, ruled, grid, dots }

    var pattern: Pattern
    /// Distance between lines / dots.
    var spacing: Double
    /// Line width (dot diameter is twice this).
    var lineWidth: Double
    var lineColor: [Double]
    var paperColor: [Double]
    /// The pattern is drawn inside these margins.
    var marginTop: Double
    var marginBottom: Double
    var marginLeft: Double
    var marginRight: Double

    static let white: [Double] = [1, 1, 1, 1]
    static let line: [Double] = [0.62, 0.71, 0.82, 1]

    static let plain = PaperStyle(pattern: .plain, spacing: 0, lineWidth: 0, lineColor: line, paperColor: white,
                                  marginTop: 0, marginBottom: 0, marginLeft: 0, marginRight: 0)
    /// 8 mm ruled lines.
    static let ruled = PaperStyle(pattern: .ruled, spacing: 22.68, lineWidth: 0.5, lineColor: line, paperColor: white,
                                  marginTop: 56, marginBottom: 28, marginLeft: 0, marginRight: 0)
    /// 5 mm grid.
    static let grid = PaperStyle(pattern: .grid, spacing: 14.17, lineWidth: 0.4, lineColor: line, paperColor: white,
                                 marginTop: 0, marginBottom: 0, marginLeft: 0, marginRight: 0)
    /// 5 mm dots.
    static let dots = PaperStyle(pattern: .dots, spacing: 14.17, lineWidth: 0.6, lineColor: line, paperColor: white,
                                 marginTop: 14.17, marginBottom: 14.17, marginLeft: 14.17, marginRight: 14.17)

    /// Plain white paper needs nothing drawn (the renderer's page is white).
    var isPlainWhite: Bool { pattern == .plain && paperColor == Self.white }
}

/// Draws a page's background: paper colour and pattern, then the PDF page (a note PDF at its
/// own size, or a PDF template scaled to fit the page, keeping its proportions, centred).
/// The context is in page points with y pointing down and the page's top-left at the origin.
enum PageArt {
    static func pdfSize(_ ref: CGPDFPage) -> CGSize {
        let box = ref.getBoxRect(.cropBox)
        let quarterTurns = ((ref.rotationAngle / 90) % 4 + 4) % 4
        return quarterTurns % 2 == 1 ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// Then the page's overlay (pictures pasted over the background), if any, at the page's size.
    static func draw(paper: PaperStyle?, pdf ref: CGPDFPage?, fitPDF: Bool, size: CGSize, overlay: CGPDFPage? = nil,
                     in ctx: CGContext) {
        drawBackground(paper: paper, pdf: ref, fitPDF: fitPDF, size: size, in: ctx)
        if let overlay { drawBackground(paper: nil, pdf: overlay, fitPDF: false, size: size, in: ctx) }
    }

    private static func drawBackground(paper: PaperStyle?, pdf ref: CGPDFPage?, fitPDF: Bool, size: CGSize, in ctx: CGContext) {
        if let paper, !paper.isPlainWhite {
            drawPaper(paper, size: size, in: ctx)
        }
        guard let ref, let transform = pdfTransform(ref, fitPDF: fitPDF, size: size) else { return }
        ctx.saveGState()
        ctx.concatenate(transform)
        ctx.drawPDFPage(ref)
        ctx.restoreGState()
    }

    /// Where the PDF page is drawn: from its own space (PDF points, y up, as its links and
    /// bookmarks give places) to the page's points (y down, top-left at the origin).
    static func pdfTransform(_ ref: CGPDFPage, fitPDF: Bool, size: CGSize) -> CGAffineTransform? {
        let pdf = pdfSize(ref)
        guard pdf.width > 0, pdf.height > 0 else { return nil }
        var sx = size.width / pdf.width, sy = size.height / pdf.height
        var offset = CGPoint.zero
        if fitPDF {
            let s = min(sx, sy)
            sx = s
            sy = s
            offset = CGPoint(x: (size.width - pdf.width * s) / 2, y: (size.height - pdf.height * s) / 2)
        }
        // PDF space: y up, in PDF points.
        return ref.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: pdf), rotate: 0, preserveAspectRatio: true)
            .concatenating(CGAffineTransform(scaleX: sx, y: -sy))
            .concatenating(CGAffineTransform(translationX: offset.x, y: offset.y + pdf.height * sy))
    }

    private static func color(_ c: [Double]) -> CGColor {
        let v = c.count >= 3 ? c : [0, 0, 0]
        return CGColor(srgbRed: CGFloat(v[0]), green: CGFloat(v[1]), blue: CGFloat(v[2]), alpha: CGFloat(c.count >= 4 ? c[3] : 1))
    }

    private static func drawPaper(_ paper: PaperStyle, size: CGSize, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setFillColor(color(paper.paperColor))
        ctx.fill(CGRect(origin: .zero, size: size))
        let area = CGRect(x: paper.marginLeft, y: paper.marginTop,
                          width: Double(size.width) - paper.marginLeft - paper.marginRight,
                          height: Double(size.height) - paper.marginTop - paper.marginBottom)
        let step = CGFloat(paper.spacing)
        guard paper.pattern != .plain, step > 0.5, area.width > 0, area.height > 0 else {
            ctx.restoreGState()
            return
        }
        ctx.setStrokeColor(color(paper.lineColor))
        ctx.setFillColor(color(paper.lineColor))
        ctx.setLineWidth(CGFloat(paper.lineWidth))
        switch paper.pattern {
        case .plain:
            break
        case .ruled:
            var y = area.minY + step
            while y <= area.maxY {
                ctx.move(to: CGPoint(x: area.minX, y: y))
                ctx.addLine(to: CGPoint(x: area.maxX, y: y))
                y += step
            }
            ctx.strokePath()
        case .grid:
            var y = area.minY
            while y <= area.maxY + 0.01 {
                ctx.move(to: CGPoint(x: area.minX, y: y))
                ctx.addLine(to: CGPoint(x: area.maxX, y: y))
                y += step
            }
            var x = area.minX
            while x <= area.maxX + 0.01 {
                ctx.move(to: CGPoint(x: x, y: area.minY))
                ctx.addLine(to: CGPoint(x: x, y: area.maxY))
                x += step
            }
            ctx.strokePath()
        case .dots:
            let r = CGFloat(paper.lineWidth)
            var y = area.minY
            while y <= area.maxY + 0.01 {
                var x = area.minX
                while x <= area.maxX + 0.01 {
                    ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                    x += step
                }
                y += step
            }
        }
        ctx.restoreGState()
    }
}
