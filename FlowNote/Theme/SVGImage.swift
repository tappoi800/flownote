import CoreGraphics
import Foundation
import UIKit

/// A small SVG reader and painter for theme icons (iOS cannot read an SVG file from outside the
/// app's asset catalog). What it reads: `svg` (viewBox, width, height), `g`, `path`, `circle`,
/// `ellipse`, `rect` (rx, ry), `line`, `polyline`, `polygon`, `defs` and `clipPath`; the
/// attributes fill, stroke, stroke-width, stroke-linecap, stroke-linejoin, stroke-miterlimit,
/// fill-rule, clip-rule, opacity, fill-opacity, stroke-opacity, transform, clip-path, and the
/// same inside `style`. Anything else is skipped (never a crash); a file with nothing it can
/// draw is not an SVG to it.
struct SVGImage {
    /// The drawing's own box (the viewBox, or 0 0 width height).
    let viewBox: CGRect
    /// The size it says it is (width and height, else the viewBox's).
    let size: CGSize
    fileprivate let shapes: [Shape]

    init?(data: Data) {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), let box = reader.viewBox ?? reader.sizeBox, box.width > 0, box.height > 0,
              !reader.shapes.isEmpty else { return nil }
        viewBox = box
        size = reader.size ?? box.size
        shapes = reader.shapes.map { shape in
            var shape = shape
            if let id = shape.clipID { shape.clip = reader.clips[id] }
            return shape
        }
    }

    /// Draws the drawing fitted into `rect` (its proportions kept, centred: SVG's default).
    func draw(in rect: CGRect, context ctx: CGContext) {
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let dx = rect.minX + (rect.width - viewBox.width * scale) / 2 - viewBox.minX * scale
        let dy = rect.minY + (rect.height - viewBox.height * scale) / 2 - viewBox.minY * scale
        ctx.saveGState()
        ctx.translateBy(x: dx, y: dy)
        ctx.scaleBy(x: scale, y: scale)
        for shape in shapes { shape.draw(in: ctx) }
        ctx.restoreGState()
    }

    /// A picture of it `size` points big (its own size if nil), at the screen's scale.
    /// `scale` / `offset`: drawn that much bigger about the middle, moved by that many points.
    func image(size wanted: CGSize? = nil, scale extra: CGFloat = 1, offset: CGPoint = .zero,
               screenScale: CGFloat = UIScreen.main.scale) -> UIImage {
        let canvas = wanted ?? size
        let format = UIGraphicsImageRendererFormat()
        format.scale = screenScale
        format.opaque = false
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            let w = canvas.width * extra, h = canvas.height * extra
            let rect = CGRect(x: (canvas.width - w) / 2 + offset.x, y: (canvas.height - h) / 2 + offset.y, width: w, height: h)
            draw(in: rect, context: context.cgContext)
        }
    }
}

// MARK: - Shapes

private struct Style {
    var fill: CGColor? = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    var stroke: CGColor?
    var strokeWidth: CGFloat = 1
    var cap: CGLineCap = .butt
    var join: CGLineJoin = .miter
    var miter: CGFloat = 4
    var evenOdd = false
    var clipEvenOdd = false
    var opacity: CGFloat = 1
    var fillOpacity: CGFloat = 1
    var strokeOpacity: CGFloat = 1
    var transform: CGAffineTransform = .identity
    /// The clip path it is drawn through (its own, or a group's around it).
    var clipRef: String?
}

private struct Shape {
    let path: CGPath
    let style: Style
    let clipID: String?
    var clip: (path: CGPath, evenOdd: Bool)?

    func draw(in ctx: CGContext) {
        ctx.saveGState()
        if let clip {
            ctx.addPath(clip.path)
            ctx.clip(using: clip.evenOdd ? .evenOdd : .winding)
        } else if clipID != nil {
            // A clip-path that is not there: nothing is drawn (as browsers do).
            ctx.restoreGState()
            return
        }
        ctx.concatenate(style.transform)
        let opacity = style.opacity
        if let fill = style.fill {
            ctx.addPath(path)
            ctx.setFillColor(fill.copy(alpha: fill.alpha * style.fillOpacity * opacity) ?? fill)
            ctx.fillPath(using: style.evenOdd ? .evenOdd : .winding)
        }
        if let stroke = style.stroke, style.strokeWidth > 0 {
            ctx.addPath(path)
            ctx.setStrokeColor(stroke.copy(alpha: stroke.alpha * style.strokeOpacity * opacity) ?? stroke)
            ctx.setLineWidth(style.strokeWidth)
            ctx.setLineCap(style.cap)
            ctx.setLineJoin(style.join)
            ctx.setMiterLimit(style.miter)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

// MARK: - Reading

private final class Reader: NSObject, XMLParserDelegate {
    var viewBox: CGRect?
    var sizeBox: CGRect?
    var size: CGSize?
    var shapes: [Shape] = []
    var clips: [String: (path: CGPath, evenOdd: Bool)] = [:]

    private var styles: [Style] = []
    /// Inside `defs` (not drawn) / the clip path being read.
    private var defsDepth = 0
    private var clipID: String?
    private var clipPath: CGMutablePath?
    private var clipEvenOdd = false
    private var clipDepth = 0
    private var skipDepth = 0
    private var depth = 0

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes raw: [String: String]) {
        depth += 1
        let element = name.split(separator: ":").last.map(String.init) ?? name
        if skipDepth > 0 { skipDepth += 1; styles.append(styles.last ?? Style()); return }
        var attributes = raw
        if let style = raw["style"] {
            for part in style.split(separator: ";") {
                let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2 { attributes[pair[0]] = pair[1] }
            }
        }
        var style = styles.last ?? Style()
        style.transform = .identity  // transforms are applied to points below, one level at a time
        let parentTransform = styles.last?.transform ?? .identity
        apply(attributes, to: &style)
        style.transform = (SVGParse.transform(attributes["transform"]) ?? .identity).concatenating(parentTransform)
        styles.append(style)

        switch element {
        case "svg" where depth == 1:
            if let box = attributes["viewBox"].map(SVGParse.numbers), box.count == 4 {
                viewBox = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            }
            let w = attributes["width"].flatMap(SVGParse.length), h = attributes["height"].flatMap(SVGParse.length)
            if let w, let h, w > 0, h > 0 {
                size = CGSize(width: w, height: h)
                sizeBox = CGRect(x: 0, y: 0, width: w, height: h)
            }
        case "defs":
            defsDepth += 1
        case "clipPath":
            clipID = attributes["id"]
            clipPath = CGMutablePath()
            clipEvenOdd = style.clipEvenOdd
            clipDepth = depth
        case "g", "svg":
            break
        case "path", "circle", "ellipse", "rect", "line", "polyline", "polygon":
            guard let path = Self.path(element, attributes) else { break }
            if let clipPath {
                clipPath.addPath(path, transform: style.transform)
                if attributes["clip-rule"] == "evenodd" { clipEvenOdd = true }
            } else if defsDepth == 0 {
                let clip = style.clipRef
                var drawn = style
                drawn.transform = style.transform
                if element == "line" || element == "polyline" { drawn.fill = element == "polyline" ? drawn.fill : nil }
                shapes.append(Shape(path: path, style: drawn, clipID: clip, clip: nil))
            }
        default:
            // Something it does not draw (text, images, gradients, use...): skipped with all
            // that is inside it.
            skipDepth = 1
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let element = name.split(separator: ":").last.map(String.init) ?? name
        defer {
            depth -= 1
            if !styles.isEmpty { styles.removeLast() }
        }
        if skipDepth > 0 { skipDepth -= 1; return }
        if element == "defs" { defsDepth = max(0, defsDepth - 1) }
        if element == "clipPath", depth == clipDepth, let clipPath {
            if let clipID { clips[clipID] = (path: clipPath as CGPath, evenOdd: clipEvenOdd) }
            self.clipPath = nil
            self.clipID = nil
        }
    }

    private func apply(_ a: [String: String], to style: inout Style) {
        if let v = a["fill"] { style.fill = SVGParse.color(v) }
        if let v = a["stroke"] { style.stroke = SVGParse.color(v) }
        if let v = a["stroke-width"].flatMap(SVGParse.length) { style.strokeWidth = v }
        switch a["stroke-linecap"] {
        case "round": style.cap = .round
        case "square": style.cap = .square
        case "butt": style.cap = .butt
        default: break
        }
        switch a["stroke-linejoin"] {
        case "round": style.join = .round
        case "bevel": style.join = .bevel
        case "miter": style.join = .miter
        default: break
        }
        if let v = a["stroke-miterlimit"].flatMap(SVGParse.length) { style.miter = v }
        if let v = a["fill-rule"] { style.evenOdd = v == "evenodd" }
        if let v = a["clip-rule"] { style.clipEvenOdd = v == "evenodd" }
        if let v = a["clip-path"] { style.clipRef = SVGParse.urlID(v) }
        if let v = a["opacity"].flatMap(SVGParse.length) { style.opacity = min(max(v, 0), 1) }
        if let v = a["fill-opacity"].flatMap(SVGParse.length) { style.fillOpacity = min(max(v, 0), 1) }
        if let v = a["stroke-opacity"].flatMap(SVGParse.length) { style.strokeOpacity = min(max(v, 0), 1) }
    }

    private static func path(_ element: String, _ a: [String: String]) -> CGPath? {
        func n(_ key: String) -> CGFloat { a[key].flatMap(SVGParse.length) ?? 0 }
        switch element {
        case "path":
            return a["d"].flatMap(SVGParse.pathData)
        case "circle":
            let r = n("r")
            guard r > 0 else { return nil }
            return CGPath(ellipseIn: CGRect(x: n("cx") - r, y: n("cy") - r, width: 2 * r, height: 2 * r), transform: nil)
        case "ellipse":
            let rx = n("rx"), ry = n("ry")
            guard rx > 0, ry > 0 else { return nil }
            return CGPath(ellipseIn: CGRect(x: n("cx") - rx, y: n("cy") - ry, width: 2 * rx, height: 2 * ry), transform: nil)
        case "rect":
            let rect = CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
            guard rect.width > 0, rect.height > 0 else { return nil }
            var rx = a["rx"].flatMap(SVGParse.length), ry = a["ry"].flatMap(SVGParse.length)
            if rx == nil { rx = ry }
            if ry == nil { ry = rx }
            let cx = min(rx ?? 0, rect.width / 2), cy = min(ry ?? 0, rect.height / 2)
            if cx > 0, cy > 0 { return CGPath(roundedRect: rect, cornerWidth: cx, cornerHeight: cy, transform: nil) }
            return CGPath(rect: rect, transform: nil)
        case "line":
            let path = CGMutablePath()
            path.move(to: CGPoint(x: n("x1"), y: n("y1")))
            path.addLine(to: CGPoint(x: n("x2"), y: n("y2")))
            return path
        case "polyline", "polygon":
            let v = SVGParse.numbers(a["points"] ?? "")
            guard v.count >= 4 else { return nil }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: v[0], y: v[1]))
            var i = 2
            while i + 1 < v.count { path.addLine(to: CGPoint(x: v[i], y: v[i + 1])); i += 2 }
            if element == "polygon" { path.closeSubpath() }
            return path
        default:
            return nil
        }
    }
}

// MARK: - Values

enum SVGParse {
    /// Numbers in a list ("0 0 30 30", "1,2", "1.5.5", "-1-2", "1e-3").
    static func numbers(_ text: String) -> [CGFloat] {
        var scanner = NumberScanner(text)
        var out: [CGFloat] = []
        while let v = scanner.next() { out.append(v) }
        return out
    }

    /// A length ("1.5", "30px", "30pt" as points; percentages are not lengths here).
    static func length(_ text: String) -> CGFloat? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasSuffix("%") else { return nil }
        var scanner = NumberScanner(trimmed)
        return scanner.next()
    }

    static func urlID(_ text: String) -> String? {
        guard let start = text.range(of: "url(#"), let end = text[start.upperBound...].firstIndex(of: ")") else { return nil }
        return String(text[start.upperBound..<end])
    }

    static func color(_ raw: String) -> CGColor? {
        let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
        if text == "none" || text == "transparent" { return nil }
        if text.hasPrefix("#") {
            let hex = Array(text.dropFirst())
            func v(_ s: String) -> CGFloat? { UInt8(s, radix: 16).map { CGFloat($0) / 255 } }
            if hex.count == 3, let r = v(String([hex[0], hex[0]])), let g = v(String([hex[1], hex[1]])), let b = v(String([hex[2], hex[2]])) {
                return rgb(r, g, b)
            }
            if hex.count == 6, let r = v(String(hex[0...1])), let g = v(String(hex[2...3])), let b = v(String(hex[4...5])) {
                return rgb(r, g, b)
            }
            return rgb(0, 0, 0)
        }
        if text.hasPrefix("rgb") {
            let v = numbers(text)
            let percent = text.contains("%")
            guard v.count >= 3 else { return rgb(0, 0, 0) }
            let d: CGFloat = percent ? 100 : 255
            return CGColor(srgbRed: v[0] / d, green: v[1] / d, blue: v[2] / d, alpha: v.count >= 4 ? min(max(v[3], 0), 1) : 1)
        }
        let named: [String: (CGFloat, CGFloat, CGFloat)] = [
            "black": (0, 0, 0), "white": (1, 1, 1), "red": (1, 0, 0), "green": (0, 128 / 255, 0), "blue": (0, 0, 1),
            "gray": (128 / 255, 128 / 255, 128 / 255), "grey": (128 / 255, 128 / 255, 128 / 255),
        ]
        if let c = named[text] { return rgb(c.0, c.1, c.2) }
        // currentColor and the rest: black (a template icon's shape is what counts).
        return rgb(0, 0, 0)
    }

    static func transform(_ text: String?) -> CGAffineTransform? {
        guard let text, !text.isEmpty else { return nil }
        var result = CGAffineTransform.identity
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")") {
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\t\n"))
            let v = numbers(String(rest[rest.index(after: open)..<close]))
            var t = CGAffineTransform.identity
            switch name {
            case "matrix" where v.count == 6: t = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            case "translate" where !v.isEmpty: t = CGAffineTransform(translationX: v[0], y: v.count > 1 ? v[1] : 0)
            case "scale" where !v.isEmpty: t = CGAffineTransform(scaleX: v[0], y: v.count > 1 ? v[1] : v[0])
            case "rotate" where !v.isEmpty:
                let a = v[0] * .pi / 180
                if v.count >= 3 {
                    t = CGAffineTransform(translationX: -v[1], y: -v[2]).concatenating(CGAffineTransform(rotationAngle: a))
                        .concatenating(CGAffineTransform(translationX: v[1], y: v[2]))
                } else {
                    t = CGAffineTransform(rotationAngle: a)
                }
            case "skewX" where !v.isEmpty: t = CGAffineTransform(a: 1, b: 0, c: tan(v[0] * .pi / 180), d: 1, tx: 0, ty: 0)
            case "skewY" where !v.isEmpty: t = CGAffineTransform(a: 1, b: tan(v[0] * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            default: break
            }
            // Listed left to right: the rightmost is applied to the points first.
            result = t.concatenating(result)
            rest = rest[rest.index(after: close)...]
        }
        return result
    }

    /// Path data (M L H V C S Q T A Z, upper case absolute, lower case relative).
    static func pathData(_ d: String) -> CGPath? {
        let path = CGMutablePath()
        var scanner = NumberScanner(d)
        var command: Character = " "
        var current = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?
        var lastWasCubic = false, lastWasQuad = false
        var drew = false
        while true {
            scanner.skipSeparators()
            guard let c = scanner.peekCharacter() else { break }
            if c.isLetter {
                command = c
                scanner.advance()
                if command == "Z" || command == "z" {
                    if drew { path.closeSubpath() }
                    current = start
                    lastWasCubic = false; lastWasQuad = false
                    continue
                }
            } else if command == " " {
                return nil
            }
            let relative = command.isLowercase
            func point() -> CGPoint? {
                guard let x = scanner.next(), let y = scanner.next() else { return nil }
                return relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            }
            var cubic = false, quad = false
            switch command.uppercased().first! {
            case "M":
                guard let p = point() else { return drew ? path : nil }
                path.move(to: p)
                current = p; start = p
                // More pairs after a move are lines.
                command = relative ? "l" : "L"
            case "L":
                guard let p = point() else { return drew ? path : nil }
                if path.isEmpty { path.move(to: current) }
                path.addLine(to: p); current = p; drew = true
            case "H":
                guard let x = scanner.next() else { return drew ? path : nil }
                let p = CGPoint(x: relative ? current.x + x : x, y: current.y)
                path.addLine(to: p); current = p; drew = true
            case "V":
                guard let y = scanner.next() else { return drew ? path : nil }
                let p = CGPoint(x: current.x, y: relative ? current.y + y : y)
                path.addLine(to: p); current = p; drew = true
            case "C":
                guard let c1 = point(), let c2 = point(), let p = point() else { return drew ? path : nil }
                path.addCurve(to: p, control1: c1, control2: c2)
                lastControl = c2; current = p; cubic = true; drew = true
            case "S":
                guard let c2 = point(), let p = point() else { return drew ? path : nil }
                let c1 = lastWasCubic && lastControl != nil
                    ? CGPoint(x: 2 * current.x - lastControl!.x, y: 2 * current.y - lastControl!.y) : current
                path.addCurve(to: p, control1: c1, control2: c2)
                lastControl = c2; current = p; cubic = true; drew = true
            case "Q":
                guard let c1 = point(), let p = point() else { return drew ? path : nil }
                path.addQuadCurve(to: p, control: c1)
                lastControl = c1; current = p; quad = true; drew = true
            case "T":
                guard let p = point() else { return drew ? path : nil }
                let c1 = lastWasQuad && lastControl != nil
                    ? CGPoint(x: 2 * current.x - lastControl!.x, y: 2 * current.y - lastControl!.y) : current
                path.addQuadCurve(to: p, control: c1)
                lastControl = c1; current = p; quad = true; drew = true
            case "A":
                guard let rx = scanner.next(), let ry = scanner.next(), let angle = scanner.next(),
                      let large = scanner.nextFlag(), let sweep = scanner.nextFlag(), let p = point() else { return drew ? path : nil }
                arc(path, from: current, to: p, rx: rx, ry: ry, angle: angle, large: large, sweep: sweep)
                current = p; drew = true
            default:
                return drew ? path : nil
            }
            lastWasCubic = cubic
            lastWasQuad = quad
        }
        return drew || !path.isEmpty ? path : nil
    }

    /// An SVG arc (endpoint form) as cubic curves.
    private static func arc(_ path: CGMutablePath, from p0: CGPoint, to p1: CGPoint, rx rx0: CGFloat, ry ry0: CGFloat,
                            angle: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rx0), ry = abs(ry0)
        if p0 == p1 { return }
        if rx == 0 || ry == 0 { path.addLine(to: p1); return }
        let phi = angle * .pi / 180
        let cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosP * dx + sinP * dy, y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = den == 0 ? 0 : sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cxp = coef * rx * y1 / ry, cyp = -coef * ry * x1 / rx
        let cx = cosP * cxp - sinP * cyp + (p0.x + p1.x) / 2
        let cy = sinP * cxp + cosP * cyp + (p0.y + p1.y) / 2
        func angleOf(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angleOf(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angleOf((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let k = 4 / 3 * tan(step / 4)
        func at(_ t: CGFloat) -> (CGPoint, CGPoint) {
            let x = rx * cos(t), y = ry * sin(t)
            let point = CGPoint(x: cosP * x - sinP * y + cx, y: sinP * x + cosP * y + cy)
            let tx = -rx * sin(t), ty = ry * cos(t)
            let tangent = CGPoint(x: cosP * tx - sinP * ty, y: sinP * tx + cosP * ty)
            return (point, tangent)
        }
        var t = theta1
        for i in 0..<segments {
            let (a, ta) = at(t)
            let (b, tb) = at(t + step)
            let c1 = CGPoint(x: a.x + k * ta.x, y: a.y + k * ta.y)
            let c2 = CGPoint(x: b.x - k * tb.x, y: b.y - k * tb.y)
            path.addCurve(to: i == segments - 1 ? p1 : b, control1: c1, control2: c2)
            t += step
        }
    }
}

/// Reads numbers (and arc flags) out of path data and lists.
private struct NumberScanner {
    private let chars: [Character]
    private var i = 0

    init(_ text: String) { chars = Array(text) }

    mutating func skipSeparators() {
        while i < chars.count, chars[i] == " " || chars[i] == "," || chars[i] == "\n" || chars[i] == "\t" || chars[i] == "\r" { i += 1 }
    }

    func peekCharacter() -> Character? { i < chars.count ? chars[i] : nil }
    mutating func advance() { i += 1 }

    /// An arc flag: a single 0 or 1 (it may be written with no space after it).
    mutating func nextFlag() -> Bool? {
        skipSeparators()
        guard i < chars.count, chars[i] == "0" || chars[i] == "1" else { return nil }
        defer { i += 1 }
        return chars[i] == "1"
    }

    mutating func next() -> CGFloat? {
        skipSeparators()
        var s = ""
        var seenDot = false, seenDigit = false, seenExp = false
        if i < chars.count, chars[i] == "-" || chars[i] == "+" { s.append(chars[i]); i += 1 }
        while i < chars.count {
            let c = chars[i]
            if c.isASCII, c.isNumber {
                s.append(c); seenDigit = true
            } else if c == ".", !seenDot, !seenExp {
                s.append(c); seenDot = true
            } else if (c == "e" || c == "E"), seenDigit, !seenExp {
                // An exponent only if a number follows (not the start of something else).
                let next = i + 1 < chars.count ? chars[i + 1] : " "
                let after = i + 2 < chars.count ? chars[i + 2] : " "
                guard next.isNumber || ((next == "-" || next == "+") && after.isNumber) else { break }
                seenExp = true
                s.append(c)
                if next == "-" || next == "+" { s.append(next); i += 1 }
            } else {
                break
            }
            i += 1
        }
        guard seenDigit, let v = Double(s), v.isFinite, abs(v) < 1e6 else {
            // Not a number (or a silly one): what was read is given back (a sign alone is not one).
            i -= s.count
            return nil
        }
        return CGFloat(v)
    }
}
