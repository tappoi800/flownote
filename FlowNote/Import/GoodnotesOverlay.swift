import CoreGraphics
import CoreText
import Foundation

extension GoodnotesImport {
    /// The pictures pasted over a note's pages (`NotePage.overlay`): one PDF, one page for each
    /// note page that has any, the size of that page. Drawn in Goodnotes units, y down, in the
    /// order Goodnotes draws them, with Goodnotes' own colours, so they look as they did:
    ///
    /// - an image: its file stretched to its frame (as Goodnotes does), a GIF's first frame;
    /// - a sticky note: its colour with rounded corners (5 pt), its text 8 units in, its
    ///   author small at its foot;
    /// - a text box: its fill if it has one, its text `inset` in;
    /// - a line under one of them: as Goodnotes draws it (colour and opacity, width).
    ///
    /// Text: the box's font (the system's for characters it has none of), lines `ascent +
    /// descent + leading` of that font apart, the first baseline `ascent` below the inset, as in
    /// the PDFs Goodnotes exports.
    final class Overlay {
        let id = UUID()
        private let data = NSMutableData()
        private var context: CGContext?
        private var count = 0
        private var scale: CGFloat = 1

        /// Starts a page (`size` in points, `scale` Goodnotes units -> points); its index in the PDF.
        func begin(size: CGSize, scale: CGFloat) -> Int {
            var box = CGRect(origin: .zero, size: size)
            if context == nil, let consumer = CGDataConsumer(data: data as CFMutableData) {
                context = CGContext(consumer: consumer, mediaBox: &box, nil)
            }
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            context?.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            context?.saveGState()
            context?.translateBy(x: 0, y: size.height)
            context?.scaleBy(x: scale, y: -scale)
            self.scale = scale
            count += 1
            return count - 1
        }

        func end() {
            context?.restoreGState()
            context?.endPDFPage()
        }

        /// The PDF, nil if no page has anything pasted.
        func finish() -> Data? {
            guard let context else { return nil }
            context.closePDF()
            self.context = nil
            return data as Data
        }

        // MARK: Elements

        func draw(_ image: CGImage, in rect: CGRect) {
            guard let ctx = context else { return }
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        }

        func draw(_ item: GoodnotesFile.Other, in rect: CGRect, sticky: Bool) {
            guard let ctx = context else { return }
            ctx.saveGState()
            if let fill = item.fill, fill.count == 4, fill[3] > 0 {
                ctx.setFillColor(Self.color(fill))
                if sticky {
                    let radius = min(5 / scale, rect.width / 2, rect.height / 2)
                    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    ctx.fillPath()
                } else {
                    ctx.fill(rect)
                }
            }
            ctx.clip(to: rect)
            var textColor: [Float] = [0, 0, 0, 1]
            if let color = item.textColor, color.count == 4, color[3] > 0 { textColor = color }
            if let text = item.text, !text.isEmpty {
                // The frame fits the text as Goodnotes measured it; half a character to spare, so
                // that a font measuring a little wider here does not break a line there was not.
                let size = item.fontSize ?? 24
                let font = Self.font(item.fontName, size: size)
                drawText(text, font: font, color: Self.color(textColor),
                         at: CGPoint(x: rect.minX + item.inset, y: rect.minY + item.inset), width: rect.width - item.inset * 2 + size / 2)
            }
            if sticky, let footer = item.footer, !footer.isEmpty {
                // Lighter than the text, 12 units, its baseline 12.44 units above the foot.
                let light: [Float] = textColor.prefix(3).map { min(1, $0 * 1.5) } + [textColor[3]]
                let font = Self.font(item.fontName, size: 12)
                drawText(footer, font: font, color: Self.color(light),
                         at: CGPoint(x: rect.minX + item.inset, y: rect.maxY - 12.44 - CTFontGetAscent(font)), width: .greatestFiniteMagnitude)
            }
            ctx.restoreGState()
        }

        /// A line as Goodnotes draws it: its colour and opacity, round ends.
        func draw(_ stroke: GoodnotesFile.Stroke) {
            guard let ctx = context, let first = stroke.points.first else { return }
            let c = stroke.color
            ctx.saveGState()
            ctx.setStrokeColor(Self.color([c.r, c.g, c.b, c.a]))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let widths = stroke.points.map(\.width)
            let low = widths.min() ?? first.width, high = widths.max() ?? first.width
            if stroke.dash != nil || high <= low * 1.01 || c.a < 1 {
                if let dash = stroke.dash {
                    ctx.setLineDash(phase: 0, lengths: dash > 0 ? [dash, dash] : [0.01, first.width * 2])
                }
                ctx.setLineWidth(stroke.dash != nil || high <= low * 1.01 ? first.width : widths.reduce(0, +) / CGFloat(widths.count))
                ctx.move(to: CGPoint(x: first.x, y: first.y))
                if stroke.points.count == 1 { ctx.addLine(to: CGPoint(x: first.x, y: first.y)) }
                for point in stroke.points.dropFirst() { ctx.addLine(to: CGPoint(x: point.x, y: point.y)) }
                ctx.strokePath()
            } else {
                // Width changing (opaque): each piece with its own width.
                for (a, b) in zip(stroke.points, stroke.points.dropFirst()) {
                    ctx.setLineWidth((a.width + b.width) / 2)
                    ctx.move(to: CGPoint(x: a.x, y: a.y))
                    ctx.addLine(to: CGPoint(x: b.x, y: b.y))
                    ctx.strokePath()
                }
            }
            ctx.restoreGState()
        }

        // MARK: Text

        private func drawText(_ text: String, font: CTFont, color: CGColor, at origin: CGPoint, width: CGFloat) {
            guard let ctx = context else { return }
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
            let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let box = CGRect(x: 0, y: 0, width: min(max(width, 1) + 1, 100_000), height: 100_000)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), nil)
            let lines = (CTFrameGetLines(frame) as? [CTLine]) ?? []
            let ascent = CTFontGetAscent(font)
            let lineHeight = ascent + CTFontGetDescent(font) + CTFontGetLeading(font)
            for (i, line) in lines.enumerated() {
                ctx.saveGState()
                ctx.translateBy(x: origin.x, y: origin.y + ascent + CGFloat(i) * lineHeight)
                ctx.scaleBy(x: 1, y: -1)
                ctx.textMatrix = .identity
                ctx.textPosition = .zero
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            }
        }

        /// The font Goodnotes names (a family such as "Helvetica Neue", or a font's own name);
        /// Helvetica Neue if this device has none of that name.
        static func font(_ name: String?, size: CGFloat) -> CTFont {
            if let name, !name.isEmpty {
                let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute as String: name] as CFDictionary)
                let byFamily = CTFontCreateWithFontDescriptor(descriptor, size, nil)
                if (CTFontCopyFamilyName(byFamily) as String) == name { return byFamily }
                let byName = CTFontCreateWithName(name as CFString, size, nil)
                if (CTFontCopyPostScriptName(byName) as String) == name || (CTFontCopyFullName(byName) as String) == name {
                    return byName
                }
            }
            return CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
        }

        static func color(_ rgba: [Float]) -> CGColor {
            let c = rgba.map { CGFloat(max(0, min(1, $0))) } + [1, 1, 1, 1]
            return CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: c[3])
        }
    }
}
