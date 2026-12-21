import UIKit

/// A change from the text sub bar.
enum TextStyleChange {
    case color(SIMD3<Float>)
    /// Bigger or smaller by `steps` points.
    case size(Int)
    /// A font family (nil: the system font).
    case font(String?)
    case bold
    case italic
    /// 0 left, 1 centre, 2 right.
    case align(Int)

    /// Applied to one run (`pointsPerUnit`: the run's size units per point; `on`: for bold and
    /// italic, the value to set).
    func apply(to run: inout TextRun, unitsPerPoint: CGFloat, on: Bool) {
        switch self {
        case .color(let c): run.c = [c.x, c.y, c.z]
        case .size(let steps):
            let points = (CGFloat(run.size) / max(unitsPerPoint, 0.0001)).rounded()
            let next = min(max(points + CGFloat(steps), TextSettings.minSize), TextSettings.maxSize)
            run.size = Float(next * unitsPerPoint)
        case .font(let family): run.font = family
        case .bold: run.b = on ? true : nil
        case .italic: run.i = on ? true : nil
        case .align(let a): run.align = a == 0 ? nil : a
        }
    }
}

/// The look of the next text box (the text sub bar with nothing selected), kept between runs.
final class TextSettings {
    static let shared = TextSettings()
    static let changed = Notification.Name("FlowNoteTextSettingsChanged")
    static let minSize: CGFloat = 6
    static let maxSize: CGFloat = 144
    /// (Sizes in screen points; "FlowNote.textStyle" kept them in PDF points.)
    private let key = "FlowNote.textStyle.screen"
    private let oldKey = "FlowNote.textStyle"

    /// Sizes in points on the screen, the page not zoomed (see
    /// `InkNoteViewController.canvasPerTextPoint`).
    private(set) var style: TextRun

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode(TextRun.self, from: data) {
            style = saved
        } else if let data = defaults.data(forKey: oldKey), var saved = try? JSONDecoder().decode(TextRun.self, from: data) {
            // Kept before sizes were screen points: its look, at the first size.
            saved.size = TextRun.defaultSize
            style = saved
        } else {
            style = .defaultStyle
        }
    }

    /// Tests: as never changed (the first look, nothing kept).
    func resetForTesting() {
        style = .defaultStyle
        UserDefaults.standard.removeObject(forKey: key)
    }

    func apply(_ change: TextStyleChange) {
        var s = style
        let on: Bool
        switch change {
        case .bold: on = !s.bold
        case .italic: on = !s.italic
        default: on = true
        }
        change.apply(to: &s, unitsPerPoint: 1, on: on)
        style = s
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: key) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// Writing in a text box: a system text view (iOS's own text input, caret, selection, copy and
/// paste) over the page where the box is, turned and zoomed with it. Its text is laid out as the
/// page draws it (TextKit 1, no padding, the box's width or where it wraps).
///
/// Lengths and text sizes are in canvas units, like the box (`PageElement`).
final class TextBoxEditor: NSObject, UITextViewDelegate {
    /// The box's entry in the stroke list (nil: a new box, not in the list until written in).
    let stroke: InkStroke?
    /// The stroke list before writing began (for the undo step).
    let snapshot: [InkStroke]
    let original: PageElement?
    let textView: EditorTextView
    /// Canvas units per point (for the sub bar's sizes, in points).
    let unitsPerPoint: CGFloat
    var onChange: (() -> Void)?
    /// The text view stopped being written in (the keyboard closed with its own button).
    var onEndEditing: (() -> Void)?
    private var element: PageElement
    private let base: TextRun

    init(stroke: InkStroke?, element: PageElement, snapshot: [InkStroke], unitsPerPoint: CGFloat, base: TextRun) {
        self.stroke = stroke
        self.snapshot = snapshot
        self.original = stroke?.element
        self.element = element
        self.unitsPerPoint = unitsPerPoint
        self.base = base
        textView = EditorTextView(usingTextLayoutManager: false)
        super.init()
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = PageText.insets(element)
        // Laid out in the width it wraps at and with no limit on its height, whatever the view's
        // size is at the moment. (Without scrolling, a text view's container follows the view's
        // height: only the lines that fit in the box as it was would be laid out, and a new
        // line would never make the box taller.)
        textView.textContainer.widthTracksTextView = false
        textView.textContainer.heightTracksTextView = false
        textView.textContainer.size = CGSize(width: PageText.layoutWidth(element), height: .greatestFiniteMagnitude)
        textView.layoutManager.usesFontLeading = true
        textView.autocorrectionType = .default
        textView.delegate = self
        textView.accessibilityIdentifier = "textBoxEditor"
        textView.attributedText = PageText.attributed(element.text ?? [])
        textView.typingAttributes = PageText.attributes((element.text ?? []).last ?? base)
        textView.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        // Web addresses look as on the page (blue, underlined) while written in.
        textView.linkTextAttributes = [.foregroundColor: TextLinks.color, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .underlineColor: TextLinks.color]
        markLinks()
    }

    /// The web addresses in the text marked as links (their look only: the colour kept in the
    /// box is the text's own). Not while a word is being converted (the keyboard's marked text).
    private func markLinks() {
        guard textView.markedTextRange == nil else { return }
        let storage = textView.textStorage
        let links = TextLinks.all(in: storage)
        var marked: [NSRange] = []
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil { marked.append(range) }
        }
        if marked != links.map(\.range) {
            let keep = textView.selectedRange
            storage.beginEditing()
            storage.removeAttribute(.link, range: NSRange(location: 0, length: storage.length))
            for link in links { storage.addAttribute(.link, value: link.url, range: link.range) }
            storage.endEditing()
            textView.selectedRange = keep
        }
        plainTyping()
    }

    /// What is typed next is never a link of itself (web addresses: the finder decides; a link
    /// to a note is only what was put in with the link button).
    private func plainTyping() {
        if textView.typingAttributes[.link] != nil || textView.typingAttributes[.flowNoteLink] != nil {
            textView.typingAttributes.removeValue(forKey: .link)
            textView.typingAttributes.removeValue(forKey: .flowNoteLink)
        }
    }

    /// Puts `title` at the caret (or in place of the characters selected) as a link to `link`;
    /// what is typed after it is plain text again.
    func insertLink(_ title: String, to link: NoteLink) {
        let storage = textView.textStorage
        let range = textView.selectedRange
        var attributes = textView.typingAttributes
        attributes.removeValue(forKey: .link)
        attributes[.flowNoteLink] = link.url
        storage.beginEditing()
        storage.replaceCharacters(in: range, with: NSAttributedString(string: title, attributes: attributes))
        storage.endEditing()
        textView.selectedRange = NSRange(location: range.location + (title as NSString).length, length: 0)
        markLinks()
        changed()
        onChange?()
    }

    /// The ranges marked as links now (tests).
    var linkRangesForTesting: [NSRange] {
        var out: [NSRange] = []
        textView.textStorage.enumerateAttribute(.link, in: NSRange(location: 0, length: textView.textStorage.length)) { value, range, _ in
            if value != nil { out.append(range) }
        }
        return out
    }

    /// The box as written so far.
    var current: PageElement {
        var e = element
        e.text = PageText.runs(textView.attributedText, base: typingRun)
        return e
    }

    private var typingRun: TextRun {
        PageText.run("", textView.typingAttributes, scale: 1, base: base)
    }

    /// The look where the caret is (or of the first character selected).
    var currentStyle: TextRun {
        let range = textView.selectedRange
        if range.length > 0, range.location < textView.attributedText.length {
            return PageText.run("", textView.attributedText.attributes(at: range.location, effectiveRange: nil), scale: 1, base: base)
        }
        return typingRun
    }

    /// The box's size as it is being written, as the page draws it (`PageText.boxSize`): its own
    /// width, or (none set) as wide as its text, at most where it wraps, one character wide
    /// while empty; as high as its text; the margins round it. The text is laid out in the width
    /// it shows (as drawn), so it does not move when writing ends.
    var editingSize: CGSize {
        if let cachedSize { return cachedSize }
        let insets = PageText.insets(element)
        let wrapWidth = PageText.layoutWidth(element)
        // Laid out where it wraps first (with no limit on its height: without scrolling, a text
        // view's container follows the view's height, and only the lines that fit in the box as
        // it was would be laid out).
        let manager = textView.layoutManager, container = textView.textContainer
        let full = CGSize(width: wrapWidth, height: .greatestFiniteMagnitude)
        if container.size != full { container.size = full }
        manager.ensureLayout(for: container)
        var used = manager.usedRect(for: container).size
        let storage = textView.textStorage
        let font = (textView.typingAttributes[.font] as? UIFont) ?? PageText.font(base)
        if storage.length == 0 || storage.string.hasSuffix("\n") {
            used.height = max(used.height, manager.extraLineFragmentRect.maxY, font.lineHeight)
            used.width = max(used.width, 1)
        }
        used = CGSize(width: ceil(used.width * 2) / 2, height: ceil(used.height * 2) / 2)
        var inner = element.w != nil ? wrapWidth : min(used.width + 0.5, wrapWidth)
        if element.w == nil, storage.length == 0 { inner = min(max(inner, font.pointSize), wrapWidth) }
        // Then in the width it shows (alignment inside the box as drawn).
        let shown = CGSize(width: element.w != nil ? wrapWidth : inner, height: .greatestFiniteMagnitude)
        if container.size != shown {
            container.size = shown
            manager.ensureLayout(for: container)
        }
        let size = CGSize(width: inner + insets.left + insets.right, height: used.height + insets.top + insets.bottom)
        cachedSize = size
        return size
    }
    private var cachedSize: CGSize?

    /// The text, its look or the box changed: laid out again.
    private func changed() {
        cachedSize = nil
        revision += 1
    }
    /// Bumped whenever the text, its look or the box changes.
    private(set) var revision = 0

    /// The box moved, turned or given a width of its own (its handles while written in).
    func setGeometry(_ e: PageElement) {
        element.x = e.x
        element.y = e.y
        element.w = e.w
        element.wrap = e.wrap
        element.r = e.r
        changed()
        onChange?()
    }

    /// Placed over the page: `toScreen` canvas units -> the text view's superview, `scale` screen
    /// points per canvas unit.
    func layout(toScreen: (CGPoint) -> CGPoint, scale: CGFloat, screenScale: CGFloat) {
        let size = editingSize
        textView.transform = .identity
        textView.bounds = CGRect(origin: .zero, size: size)
        // Turned about the box's middle as the page draws it.
        let centre = CGPoint(x: CGFloat(element.x) + size.width / 2, y: CGFloat(element.y) + size.height / 2)
        textView.center = toScreen(centre)
        textView.transform = CGAffineTransform(scaleX: scale, y: scale).rotated(by: element.rotation)
        // Sharp at the zoom (the view is drawn at its own size, then scaled).
        let factor = min(screenScale * scale, screenScale * 6)
        if abs(textView.contentScaleFactor - factor) > 0.01 { Self.setScale(factor, textView) }
    }

    /// The box's outline as it is being written (its margins included), in canvas units: top-left,
    /// top-right, bottom-right, bottom-left, turned about its middle as the page draws it.
    var frameCorners: [CGPoint] {
        let size = editingSize
        let c = CGPoint(x: CGFloat(element.x) + size.width / 2, y: CGFloat(element.y) + size.height / 2)
        let turn = CGAffineTransform(rotationAngle: element.rotation)
        return [CGPoint(x: -size.width / 2, y: -size.height / 2), CGPoint(x: size.width / 2, y: -size.height / 2),
                CGPoint(x: size.width / 2, y: size.height / 2), CGPoint(x: -size.width / 2, y: size.height / 2)]
            .map { $0.applying(turn) }.map { CGPoint(x: c.x + $0.x, y: c.y + $0.y) }
    }

    /// The line the caret is on (the end of the selection), in `target`'s coordinates (nil: no caret).
    func caretRect(in target: UIView) -> CGRect? {
        guard let range = textView.selectedTextRange else { return nil }
        let caret = textView.caretRect(for: range.end)
        guard caret.height > 0, caret.minX.isFinite, caret.minY.isFinite else { return nil }
        return textView.convert(caret, to: target)
    }

    private static func setScale(_ factor: CGFloat, _ view: UIView) {
        view.contentScaleFactor = factor
        view.layer.contentsScale = factor
        for sub in view.subviews { setScale(factor, sub) }
    }

    /// Puts the caret where the canvas point `p` is (nearest character).
    func placeCaret(at p: CGPoint) {
        let size = editingSize
        let placement = CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2)
            .concatenating(CGAffineTransform(rotationAngle: element.rotation))
            .concatenating(CGAffineTransform(translationX: CGFloat(element.x) + size.width / 2, y: CGFloat(element.y) + size.height / 2))
        let local = p.applying(placement.inverted())
        if let position = textView.closestPosition(to: local) {
            textView.selectedTextRange = textView.textRange(from: position, to: position)
        }
    }

    /// A change from the sub bar: on the characters selected, or (none selected) on the whole
    /// box and what is typed next.
    func apply(_ change: TextStyleChange, all: Bool = false) {
        let storage = textView.textStorage
        var range = textView.selectedRange
        if range.length == 0 || all { range = NSRange(location: 0, length: storage.length) }
        if case .align(_) = change {
            // Alignment: whole paragraphs.
            range = (storage.string as NSString).paragraphRange(for: range)
        }
        let style = currentStyle
        let on: Bool
        switch change {
        case .bold: on = !style.bold
        case .italic: on = !style.italic
        default: on = true
        }
        let keep = textView.selectedRange
        if range.length > 0 {
            storage.beginEditing()
            var pieces: [(NSRange, [NSAttributedString.Key: Any])] = []
            storage.enumerateAttributes(in: range) { attributes, sub, _ in
                var run = PageText.run("", attributes, scale: 1, base: base)
                change.apply(to: &run, unitsPerPoint: unitsPerPoint, on: on)
                pieces.append((sub, PageText.attributes(run)))
            }
            for (sub, attributes) in pieces { storage.setAttributes(attributes, range: sub) }
            storage.endEditing()
        }
        var typing = typingRun
        change.apply(to: &typing, unitsPerPoint: unitsPerPoint, on: on)
        textView.typingAttributes = PageText.attributes(typing)
        textView.selectedRange = keep
        markLinks()
        changed()
        onChange?()
    }

    func textViewDidChange(_ textView: UITextView) {
        markLinks()
        changed()
        onChange?()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        plainTyping()
        changed()
        onChange?()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        onEndEditing?()
    }
}

/// The text view written in: touches on the box's handles (where they lie over its edges) go
/// through to the page under it, which handles them.
final class EditorTextView: UITextView {
    /// A point in this view on a handle of the box.
    var passesThrough: ((CGPoint) -> Bool)?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if passesThrough?(point) == true { return false }
        return super.point(inside: point, with: event)
    }
}
