import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// A text box or a picture placed on a page: over the background (and anything brought in as
/// a picture, `NotePage.overlay`), under the ink. Pictures are drawn first, then text boxes,
/// each kind in the page's order.
///
/// Kept in the page's file (`PageInkFile.elements`). Lengths are in the page's ink units (as
/// strokes: 1000 span `NoteTOC.unitWidth` points); a text's size is in PDF points. In the editor
/// the same type holds canvas units (sizes too), see `scaled(by:)`.
///
/// A Goodnotes text box (kept in `imported/goodnotes/elements.json` until it can be replaced)
/// fits this: its font family (`TextRun.font`), size (`size`), colour (`c`), inner margins
/// (`inset`), and frame (`x`, `y`, and its width as `w`, the height following the text).
struct PageElement: Codable, Hashable {
    /// Top-left corner of the box before it is turned.
    var x: Float
    var y: Float
    /// A picture's width; a text box's own width (nil: as wide as its text, wrapping at `wrap`).
    var w: Float?
    /// A picture's height (a text box's follows its text).
    var h: Float?
    /// Turned about the box's middle, radians (clockwise on the page); nil: not turned.
    var r: Float?
    /// A picture: its file in the note, "images/<sha256>.<ext>".
    var image: String?
    /// A text box: its text, in runs of one look.
    var text: [TextRun]?
    /// A text box with no width of its own: where it wraps (its width at most), set when it is
    /// written in (to the page's right edge) and kept when it is moved.
    var wrap: Float?
    /// A text box: space between its edge and the text (top, left, bottom, right).
    var inset: [Float]?

    var isText: Bool { text != nil }
    var isImage: Bool { image != nil }
    var rotation: CGFloat { CGFloat(r ?? 0) }

    static func picture(_ file: String, frame: CGRect) -> PageElement {
        PageElement(x: Float(frame.minX), y: Float(frame.minY), w: Float(frame.width), h: Float(frame.height), r: nil,
                    image: file, text: nil, wrap: nil, inset: nil)
    }

    static func textBox(at point: CGPoint, wrap: CGFloat, style: TextRun) -> PageElement {
        var empty = style
        empty.t = ""
        return PageElement(x: Float(point.x), y: Float(point.y), w: nil, h: nil, r: nil, image: nil, text: [empty],
                           wrap: Float(max(wrap, 1)), inset: nil)
    }

    /// A text box with margins around its text (`inset`: a quarter of its text size above and
    /// below, half of it left and right). A box without them (older boxes) gets them around its
    /// text, which stays where it is: the box grows outward, and its own width or where it
    /// wraps (both the box's outer width) grow by the margins, so the text keeps its width.
    func padded() -> PageElement {
        guard isText, inset == nil else { return self }
        let size = (text?.first ?? .defaultStyle).size
        let v = size * 0.25, h = size * 0.5
        var e = self
        e.inset = [v, h, v, h]
        e.x -= h
        e.y -= v
        e.w = w.map { $0 + 2 * h }
        e.wrap = wrap.map { $0 + 2 * h }
        return e
    }

    /// The text box's text as one string.
    var string: String { (text ?? []).map(\.t).joined() }

    /// Lengths and text sizes times `k` (another unit; `pointsPerUnit`: points per length unit
    /// before and after, for the text sizes).
    func scaled(by k: CGFloat, textBy t: CGFloat) -> PageElement {
        var e = self
        e.x = Float(CGFloat(x) * k)
        e.y = Float(CGFloat(y) * k)
        e.w = w.map { Float(CGFloat($0) * k) }
        e.h = h.map { Float(CGFloat($0) * k) }
        e.wrap = wrap.map { Float(CGFloat($0) * k) }
        e.inset = inset?.map { Float(CGFloat($0) * k) }
        e.text = text?.map { run in
            var run = run
            run.size = Float(CGFloat(run.size) * t)
            return run
        }
        return e
    }

    /// Moved by (dx, dy).
    func offset(_ dx: CGFloat, _ dy: CGFloat) -> PageElement {
        var e = self
        e.x = Float(CGFloat(x) + dx)
        e.y = Float(CGFloat(y) + dy)
        return e
    }

    // MARK: - Geometry (in the element's own units; text sizes in the same units)

    /// The box's size before it is turned.
    var size: CGSize {
        if isImage { return CGSize(width: CGFloat(w ?? 0), height: CGFloat(h ?? 0)) }
        return PageText.boxSize(self)
    }

    /// The box before it is turned.
    var box: CGRect { CGRect(origin: CGPoint(x: CGFloat(x), y: CGFloat(y)), size: size) }

    var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }

    /// From the box's own space (top-left at 0, 0, not turned) to the page.
    var placement: CGAffineTransform {
        let s = size
        return CGAffineTransform(translationX: -s.width / 2, y: -s.height / 2)
            .concatenating(CGAffineTransform(rotationAngle: rotation))
            .concatenating(CGAffineTransform(translationX: CGFloat(x) + s.width / 2, y: CGFloat(y) + s.height / 2))
    }

    /// The box's corners on the page (top-left, top-right, bottom-right, bottom-left).
    var corners: [CGPoint] {
        let s = size, t = placement
        return [CGPoint.zero, CGPoint(x: s.width, y: 0), CGPoint(x: s.width, y: s.height), CGPoint(x: 0, y: s.height)]
            .map { $0.applying(t) }
    }

    /// The box as it is on the page (turned), as an upright rectangle around it.
    var bounds: CGRect {
        var r = CGRect.null
        for c in corners { r = r.union(CGRect(origin: c, size: .zero)) }
        return r
    }

    /// Whether `p` is on the box (as turned).
    func contains(_ p: CGPoint, slop: CGFloat = 0) -> Bool {
        let local = p.applying(placement.inverted())
        return CGRect(origin: .zero, size: size).insetBy(dx: -slop, dy: -slop).contains(local)
    }

    /// With `t` applied (moved, scaled, turned as a whole, like strokes): the box keeps its shape,
    /// lengths and the text's size follow the scale, the turn adds to its own.
    func transformed(_ t: CGAffineTransform) -> PageElement {
        let scale = sqrt(abs(t.a * t.d - t.b * t.c))
        let angle = atan2(t.b, t.a)
        let c = center.applying(t)
        var e = scaled(by: scale, textBy: scale)
        e.x = 0
        e.y = 0
        let s = e.size
        e.x = Float(c.x - s.width / 2)
        e.y = Float(c.y - s.height / 2)
        let turned = rotation + angle
        e.r = abs(turned) < 1e-6 ? nil : Float(turned)
        return e
    }
}

/// A run of text of one look in a text box.
struct TextRun: Codable, Hashable {
    var t: String
    /// Font family (nil: the system font).
    var font: String?
    /// Size in PDF points (in the editor: canvas units).
    var size: Float
    var b: Bool?
    var i: Bool?
    /// 0 left, 1 centre, 2 right (a paragraph takes its first run's).
    var align: Int?
    /// Colour: r, g, b in 0...1 (as the pens').
    var c: [Float]
    /// A link to a note (and a page of it): the run's text is the link (nil: none; boxes written
    /// before links have none).
    var l: NoteLink?

    var bold: Bool { b ?? false }
    var italic: Bool { i ?? false }

    /// A new text box's size: screen points with the page not zoomed (the text sub bar's unit).
    static let defaultSize: Float = 18

    /// The look of a new text box (the text sub bar's settings).
    static var defaultStyle: TextRun {
        TextRun(t: "", font: nil, size: defaultSize, b: nil, i: nil, align: nil, c: [0, 0, 0], l: nil)
    }

    func sameLook(as other: TextRun) -> Bool {
        font == other.font && size == other.size && bold == other.bold && italic == other.italic
            && (align ?? 0) == (other.align ?? 0) && c == other.c && l == other.l
    }
}

/// Where a link in a text box goes: a note, by its id (kept when it is renamed or moved), and a
/// page of it, by the page's id (kept when pages are reordered); nil page: the note's first.
struct NoteLink: Codable, Hashable {
    var note: UUID
    var page: UUID?

    static let scheme = "flownote-note"

    /// As a URL (the text's attribute, and what a tap on it gives).
    var url: URL {
        URL(string: "\(Self.scheme)://\(note.uuidString)" + (page.map { "/\($0.uuidString)" } ?? ""))!
    }

    init(note: UUID, page: UUID?) {
        self.note = note
        self.page = page
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme, let host = url.host, let note = UUID(uuidString: host) else { return nil }
        self.note = note
        let rest = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        page = rest.isEmpty ? nil : UUID(uuidString: rest)
    }
}

/// Laying out and drawing a text box's text (TextKit 1, as the editing view, so both wrap the
/// same). Every length is in the element's units, the text's size too.
enum PageText {
    static func font(_ run: TextRun, scale: CGFloat = 1) -> UIFont {
        let size = max(CGFloat(run.size) * scale, 0.5)
        var descriptor: UIFontDescriptor
        if let family = run.font, !family.isEmpty {
            descriptor = UIFontDescriptor(fontAttributes: [.family: family])
        } else {
            descriptor = UIFont.systemFont(ofSize: size).fontDescriptor
        }
        var traits = descriptor.symbolicTraits
        if run.bold { traits.insert(.traitBold) }
        if run.italic { traits.insert(.traitItalic) }
        if let styled = descriptor.withSymbolicTraits(traits) { descriptor = styled }
        return UIFont(descriptor: descriptor, size: size)
    }

    static func color(_ c: [Float]) -> UIColor {
        let v = c.count >= 3 ? c : [0, 0, 0]
        return UIColor(red: CGFloat(v[0]), green: CGFloat(v[1]), blue: CGFloat(v[2]), alpha: 1)
    }

    static func alignment(_ value: Int?) -> NSTextAlignment {
        switch value ?? 0 {
        case 1: return .center
        case 2: return .right
        default: return .left
        }
    }

    /// The runs as attributed text (sizes times `scale`).
    static func attributed(_ runs: [TextRun], scale: CGFloat = 1) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in runs where !run.t.isEmpty {
            out.append(NSAttributedString(string: run.t, attributes: attributes(run, scale: scale)))
        }
        // A paragraph's alignment: its first run's.
        let text = out.string as NSString
        var start = 0
        while start < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
            let style = NSMutableParagraphStyle()
            let align = out.attribute(.flowNoteAlign, at: paragraph.location, effectiveRange: nil) as? Int
            style.alignment = alignment(align)
            out.addAttribute(.paragraphStyle, value: style, range: paragraph)
            start = NSMaxRange(paragraph)
        }
        return out
    }

    static func attributes(_ run: TextRun, scale: CGFloat = 1) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment(run.align)
        var out: [NSAttributedString.Key: Any] = [.font: font(run, scale: scale), .foregroundColor: color(run.c), .paragraphStyle: style,
                                                  .flowNoteAlign: run.align ?? 0, .flowNoteFamily: run.font ?? ""]
        if let link = run.l { out[.flowNoteLink] = link.url }
        return out
    }

    /// Attributed text back to runs (`base`: the look of an empty box's caret).
    static func runs(_ text: NSAttributedString, scale: CGFloat = 1, base: TextRun) -> [TextRun] {
        var out: [TextRun] = []
        let all = NSRange(location: 0, length: text.length)
        text.enumerateAttributes(in: all) { attributes, range, _ in
            let string = (text.string as NSString).substring(with: range)
            out.append(run(string, attributes, scale: scale, base: base))
        }
        if out.isEmpty {
            var empty = base
            empty.t = ""
            out = [empty]
        }
        // Neighbours of one look become one run.
        var merged: [TextRun] = []
        for r in out {
            if let last = merged.last, last.sameLook(as: r) {
                merged[merged.count - 1].t += r.t
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    static func run(_ string: String, _ attributes: [NSAttributedString.Key: Any], scale: CGFloat, base: TextRun) -> TextRun {
        var r = base
        r.t = string
        r.l = (attributes[.flowNoteLink] as? URL).flatMap(NoteLink.init(url:))
        if let font = attributes[.font] as? UIFont {
            r.size = Float(font.pointSize / max(scale, 0.0001))
            let traits = font.fontDescriptor.symbolicTraits
            r.b = traits.contains(.traitBold) ? true : nil
            r.i = traits.contains(.traitItalic) ? true : nil
        }
        if let family = attributes[.flowNoteFamily] as? String { r.font = family.isEmpty ? nil : family }
        if let color = attributes[.foregroundColor] as? UIColor {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            r.c = [Float(red), Float(green), Float(blue)]
        }
        if let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
            switch paragraph.alignment {
            case .center: r.align = 1
            case .right: r.align = 2
            default: r.align = nil
            }
        }
        return r
    }

    static func insets(_ e: PageElement) -> UIEdgeInsets {
        guard let i = e.inset, i.count == 4 else { return .zero }
        return UIEdgeInsets(top: CGFloat(i[0]), left: CGFloat(i[1]), bottom: CGFloat(i[2]), right: CGFloat(i[3]))
    }

    /// The width the text is laid out in: the box's own, or where it wraps.
    static func layoutWidth(_ e: PageElement) -> CGFloat {
        let insets = insets(e)
        let outer = CGFloat(e.w ?? e.wrap ?? 10_000)
        return max(outer - insets.left - insets.right, 1)
    }

    /// TextKit objects laying out `e`'s text in `width`. Keep the text storage while the layout
    /// manager is used: the storage owns the manager, not the other way round (a manager whose
    /// storage has gone lays out and draws nothing).
    static func layout(_ e: PageElement, width: CGFloat) -> (NSLayoutManager, NSTextContainer, NSTextStorage) {
        let storage = NSTextStorage(attributedString: attributed(e.text ?? []))
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        return (manager, container, storage)
    }

    /// The text's own size in `width` (an empty text: one line of its first run's font).
    static func usedSize(_ e: PageElement, width: CGFloat) -> CGSize {
        let (manager, container, storage) = layout(e, width: width)
        var used = manager.usedRect(for: container).size
        if storage.length == 0 || storage.string.hasSuffix("\n") {
            let font = font((e.text ?? []).last ?? .defaultStyle)
            used.height = max(used.height, manager.extraLineFragmentRect.maxY, font.lineHeight)
            used.width = max(used.width, 1)
        }
        return CGSize(width: ceil(used.width * 2) / 2, height: ceil(used.height * 2) / 2)
    }

    /// The text box's size: its own width (or as wide as its text, at most where it wraps) and
    /// as high as its text, with the inner margins.
    static func boxSize(_ e: PageElement) -> CGSize {
        let insets = insets(e)
        let width = layoutWidth(e)
        let used = usedSize(e, width: width)
        var inner = e.w != nil ? width : min(used.width + 0.5, width)
        // Nothing written yet (no width of its own): one character wide.
        if e.w == nil, e.string.isEmpty {
            inner = min(max(inner, font((e.text ?? []).last ?? .defaultStyle).pointSize), width)
        }
        return CGSize(width: inner + insets.left + insets.right, height: used.height + insets.top + insets.bottom)
    }

    /// Draws the text in the box's own space (top-left at 0, 0), in a context with y down.
    static func draw(_ e: PageElement, in cg: CGContext) {
        let insets = insets(e)
        let size = boxSize(e)
        // Laid out in the width it shows (alignment inside the box as drawn).
        let width = max(size.width - insets.left - insets.right, 1)
        let (manager, container, storage) = layout(e, width: e.w != nil ? layoutWidth(e) : width)
        // Web addresses: blue and underlined (found each time; the note keeps only the text).
        TextLinks.style(storage)
        // The storage kept until the text is drawn (see `layout`).
        withExtendedLifetime(storage) {
            UIGraphicsPushContext(cg)
            let glyphs = manager.glyphRange(for: container)
            let origin = CGPoint(x: insets.left, y: insets.top)
            manager.drawBackground(forGlyphRange: glyphs, at: origin)
            manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
            UIGraphicsPopContext()
        }
    }
}

extension NSAttributedString.Key {
    /// The run's alignment and font family as the box keeps them (the font's own family name may
    /// differ from the one chosen).
    static let flowNoteAlign = NSAttributedString.Key("FlowNoteAlign")
    static let flowNoteFamily = NSAttributedString.Key("FlowNoteFamily")
    /// A link to a note (`NoteLink.url`): kept in the box's text (`TextRun.l`).
    static let flowNoteLink = NSAttributedString.Key("FlowNoteLink")
}

/// Draws a page's text boxes and pictures (pictures first), in a context in page points with y
/// down and the page's top-left at the origin; `unit`: points per ink unit.
enum ElementArt {
    static func draw(_ elements: [PageElement], unit: CGFloat, images: NoteImages?, in cg: CGContext) {
        guard !elements.isEmpty else { return }
        let ordered = elements.filter(\.isImage) + elements.filter(\.isText)
        for element in ordered {
            // In points (text sizes are already).
            let e = element.scaled(by: unit, textBy: 1)
            cg.saveGState()
            cg.concatenate(e.placement)
            drawLocal(e, images: images, pixelsPerUnit: 4, in: cg)
            cg.restoreGState()
        }
    }

    /// One element in its own space (top-left at 0, 0, not turned), y down; pictures decoded at
    /// `pixelsPerUnit` pixels per unit of the box.
    static func drawLocal(_ e: PageElement, images: NoteImages?, pixelsPerUnit: CGFloat, in cg: CGContext) {
        let size = e.size
        if let file = e.image {
            if let picture = images?.image(file, longestSide: max(size.width, size.height) * pixelsPerUnit) {
                // CGContext draws images y up: flipped into the box.
                cg.saveGState()
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 1, y: -1)
                cg.interpolationQuality = .high
                cg.draw(picture, in: CGRect(origin: .zero, size: size))
                cg.restoreGState()
            }
        } else {
            PageText.draw(e, in: cg)
        }
    }
}

/// A note's pictures (`images/<sha256>.<ext>` in its package), decoded at the sizes asked for and
/// kept for a while; pictures added since the last save are held here until they are written.
/// Safe to use from any thread.
final class NoteImages {
    static let directory = "images"

    private let lock = NSLock()
    private var package: URL
    private var pending: [String: Data] = [:]
    private var decoded: [String: (side: CGFloat, image: CGImage)] = [:]
    private var order: [String] = []
    private var heldFiles: Set<String> = []

    /// Pictures a selection holds (not on any page while it is held): kept by saves.
    var held: Set<String> {
        get {
            lock.lock()
            defer { lock.unlock() }
            return heldFiles
        }
        set {
            lock.lock()
            heldFiles = newValue
            lock.unlock()
        }
    }

    init(package: URL) {
        self.package = package
    }

    func moved(to url: URL) {
        lock.lock()
        package = url
        lock.unlock()
    }

    /// A picture's file name for `data` (the same picture is kept once).
    static func file(for data: Data) -> String {
        var ext = "jpg"
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) {
            let name = type as String
            ext = name == "public.png" ? "png" : name == "public.heic" ? "heic" : "jpg"
        }
        return "\(directory)/\(NoteDocument.sha256(data)).\(ext)"
    }

    /// Keeps `data` until it is saved; returns its file name.
    func add(_ data: Data) -> String {
        let file = Self.file(for: data)
        lock.lock()
        if !FileManager.default.fileExists(atPath: package.appendingPathComponent(file).path) { pending[file] = data }
        lock.unlock()
        return file
    }

    /// Pictures not written yet (taken for a save).
    func unsaved() -> [(file: String, data: Data)] {
        lock.lock()
        defer { lock.unlock() }
        return pending.map { ($0.key, $0.value) }
    }

    func saved(_ files: [String]) {
        lock.lock()
        for f in files { pending[f] = nil }
        lock.unlock()
    }

    /// The bytes of a picture (written or not).
    func data(_ file: String) -> Data? {
        lock.lock()
        let held = pending[file]
        let url = package.appendingPathComponent(file)
        lock.unlock()
        return held ?? (try? Data(contentsOf: url))
    }

    /// The picture, its longest side at least `longestSide` pixels where it has them (at most 4096).
    func image(_ file: String, longestSide: CGFloat) -> CGImage? {
        let side = min(max(longestSide, 64), 4096)
        lock.lock()
        if let kept = decoded[file], kept.side >= side {
            lock.unlock()
            return kept.image
        }
        lock.unlock()
        guard let data = data(file), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: Int(side.rounded(.up))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        lock.lock()
        decoded[file] = (side, image)
        order.removeAll { $0 == file }
        order.append(file)
        if order.count > 24 { decoded[order.removeFirst()] = nil }
        lock.unlock()
        return image
    }

    /// The picture's size in pixels (upright, as shown).
    func pixelSize(_ file: String) -> CGSize? {
        guard let data = data(file), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
}
