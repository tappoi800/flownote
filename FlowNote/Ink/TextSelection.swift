import PDFKit
import UIKit

/// Web addresses in a text box's text: found each time the text is drawn or tapped (the note keeps
/// only the text). iOS's own finder (`NSDataDetector`, links), web pages only (http / https; "www."
/// without a scheme comes back as http).
enum TextLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// The links in `string` (ranges in UTF-16 units, as NSString).
    static func find(in string: String) -> [(range: NSRange, url: URL)] {
        guard let detector, !string.isEmpty else { return [] }
        let all = NSRange(location: 0, length: (string as NSString).length)
        let text = string as NSString
        return detector.matches(in: string, options: [], range: all).compactMap { match in
            guard var url = match.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
            var range = match.range
            // The address ends at a Japanese (any non-ASCII) character written right after it.
            let found = text.substring(with: range)
            if let cut = found.unicodeScalars.firstIndex(where: { !$0.isASCII }) {
                let kept = String(String.UnicodeScalarView(found.unicodeScalars[..<cut]))
                guard !kept.isEmpty else { return nil }
                range.length = (kept as NSString).length
                let address = kept.lowercased().hasPrefix("http") ? kept : "http://" + kept
                guard let shorter = URL(string: address) else { return nil }
                url = shorter
            }
            return (range, url)
        }
    }

    /// A link's look: the usual blue, underlined (whatever the box's colour).
    static let color = UIColor.link.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))

    /// The links to notes in `text` (their ranges and where they go).
    static func notes(in text: NSAttributedString) -> [(range: NSRange, url: URL)] {
        var out: [(range: NSRange, url: URL)] = []
        text.enumerateAttribute(.flowNoteLink, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let url = value as? URL { out.append((range, url)) }
        }
        return out
    }

    /// Every link in `text`: to notes, and web addresses (not inside a link to a note).
    static func all(in text: NSAttributedString) -> [(range: NSRange, url: URL)] {
        let notes = notes(in: text)
        let web = find(in: text.string).filter { w in !notes.contains { NSIntersectionRange($0.range, w.range).length > 0 } }
        return (notes + web).sorted { $0.range.location < $1.range.location }
    }

    /// The links in `storage` given their look (drawing).
    static func style(_ storage: NSTextStorage) {
        let links = all(in: storage)
        guard !links.isEmpty else { return }
        storage.beginEditing()
        for link in links {
            storage.addAttributes([.foregroundColor: color, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                   .underlineColor: color], range: link.range)
        }
        storage.endEditing()
    }
}

/// Text that can be selected with a finger: one text box, or the text of one PDF page. Its own
/// space: canvas units, top-left at 0, 0 (a box: not turned); `toCanvas` places it.
protocol SelectableText: AnyObject {
    var string: NSString { get }
    var size: CGSize { get }
    var toCanvas: CGAffineTransform { get }
    /// The parts of `range` line by line.
    func lineRects(_ range: NSRange) -> [CGRect]
    /// The caret before character `index` (`index` == length: after the last).
    func caretRect(_ index: Int) -> CGRect
    /// The place between characters nearest `p`.
    func closestIndex(_ p: CGPoint) -> Int
    /// The character (not a space) at `p`, within `slop`.
    func characterIndex(at p: CGPoint, slop: CGFloat) -> Int?
}

/// A text box's text, laid out as the page draws it (`PageText.draw`).
final class BoxText: SelectableText {
    let stroke: InkStroke
    let element: PageElement
    let size: CGSize
    let toCanvas: CGAffineTransform
    let string: NSString
    private let manager: NSLayoutManager
    private let container: NSTextContainer
    private let storage: NSTextStorage
    private let origin: CGPoint

    init(stroke: InkStroke, element: PageElement) {
        self.stroke = stroke
        self.element = element
        let insets = PageText.insets(element)
        size = PageText.boxSize(element)
        let width = max(size.width - insets.left - insets.right, 1)
        let laid = PageText.layout(element, width: element.w != nil ? PageText.layoutWidth(element) : width)
        manager = laid.0
        container = laid.1
        storage = laid.2
        origin = CGPoint(x: insets.left, y: insets.top)
        toCanvas = element.placement
        string = storage.string as NSString
    }

    private func glyphs(_ range: NSRange) -> NSRange {
        manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    }

    func lineRects(_ range: NSRange) -> [CGRect] {
        guard range.length > 0 else { return [] }
        var out: [CGRect] = []
        let g = glyphs(range)
        manager.enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: g, in: container) { rect, _ in
            out.append(rect.offsetBy(dx: self.origin.x, dy: self.origin.y))
        }
        return out
    }

    func caretRect(_ index: Int) -> CGRect {
        let length = string.length
        func line(_ glyph: Int) -> CGRect { manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil) }
        if length == 0 {
            let h = PageText.font((element.text ?? []).last ?? .defaultStyle).lineHeight
            return CGRect(x: origin.x, y: origin.y, width: 2, height: h)
        }
        if index >= length, string.character(at: length - 1) == 10 {
            let extra = manager.extraLineFragmentRect
            return CGRect(x: origin.x + extra.minX, y: origin.y + extra.minY, width: 2, height: extra.height)
        }
        // At the start of a line: before its first character; else after the one before.
        let i = min(index, length)
        if i < length {
            let g = manager.glyphIndexForCharacter(at: i)
            let starts = i == 0 || string.character(at: i - 1) == 10
                || line(g) != line(manager.glyphIndexForCharacter(at: i - 1))
            if starts {
                let l = line(g)
                let x = l.minX + manager.location(forGlyphAt: g).x
                return CGRect(x: origin.x + x, y: origin.y + l.minY, width: 2, height: l.height)
            }
        }
        let g = manager.glyphIndexForCharacter(at: i - 1)
        let l = line(g)
        let r = manager.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: container)
        return CGRect(x: origin.x + r.maxX, y: origin.y + l.minY, width: 2, height: l.height)
    }

    func closestIndex(_ p: CGPoint) -> Int {
        let local = CGPoint(x: p.x - origin.x, y: p.y - origin.y)
        let used = manager.usedRect(for: container)
        if local.y > used.maxY { return string.length }
        if local.y < used.minY { return 0 }
        var fraction: CGFloat = 0
        var i = manager.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        if fraction > 0.5, i < string.length, string.character(at: i) != 10 { i += 1 }
        return min(max(i, 0), string.length)
    }

    func characterIndex(at p: CGPoint, slop: CGFloat) -> Int? {
        guard string.length > 0 else { return nil }
        let local = CGPoint(x: p.x - origin.x, y: p.y - origin.y)
        let g = manager.glyphIndex(for: local, in: container, fractionOfDistanceThroughGlyph: nil)
        guard g < manager.numberOfGlyphs else { return nil }
        let r = manager.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: container)
        guard r.insetBy(dx: -slop, dy: -slop).contains(local) else { return nil }
        let i = manager.characterIndexForGlyph(at: g)
        guard i < string.length, !TextSelectionView.isSpace(string.character(at: i)) else { return nil }
        return i
    }

    /// The link at `p` (own space), if any: a web address or a note (`NoteLink.url`).
    func link(at p: CGPoint, slop: CGFloat) -> URL? {
        guard let i = characterIndex(at: p, slop: slop) else { return nil }
        return TextLinks.all(in: storage).first { NSLocationInRange(i, $0.range) }?.url
    }
}

/// A PDF page's text and web links (read with PDFKit, on a background queue: `make`), placed as
/// the page draws it (`PageArt.pdfTransform`).
final class PDFText: SelectableText {
    let index: Int
    let size: CGSize
    let toCanvas: CGAffineTransform
    let string: NSString
    /// Each character's box in own space (.null: none, e.g. a line break).
    let characters: [CGRect]
    let links: [(rect: CGRect, url: URL)]

    init(index: Int, frame: CGRect, string: NSString, characters: [CGRect], links: [(rect: CGRect, url: URL)]) {
        self.index = index
        size = frame.size
        toCanvas = CGAffineTransform(translationX: frame.minX, y: frame.minY)
        self.string = string
        self.characters = characters
        self.links = links
    }

    /// Reads `page` (any thread; not the main one: a page's text takes a moment).
    static func make(page: PDFPage, index: Int, frame: CGRect, pointSize: CGSize, scale: CGFloat, fitPDF: Bool) -> PDFText? {
        guard let ref = page.pageRef, let transform = PageArt.pdfTransform(ref, fitPDF: fitPDF, size: pointSize) else { return nil }
        let toOwn = transform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let string = (page.string ?? "") as NSString
        let characters: [CGRect] = (0..<string.length).map { i in
            let r = page.characterBounds(at: i)
            return r.isEmpty || r.isNull ? .null : r.applying(toOwn).standardized
        }
        var links: [(rect: CGRect, url: URL)] = []
        for annotation in page.annotations {
            let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url
            guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
            links.append((annotation.bounds.applying(toOwn).standardized, url))
        }
        return PDFText(index: index, frame: frame, string: string, characters: characters, links: links)
    }

    private func sameLine(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.midY - b.midY) < max(a.height, b.height) * 0.5
    }

    func lineRects(_ range: NSRange) -> [CGRect] {
        var out: [CGRect] = []
        let end = min(NSMaxRange(range), characters.count)
        guard range.location < end else { return [] }
        for i in range.location..<end {
            let r = characters[i]
            guard !r.isNull else { continue }
            if let last = out.last, sameLine(last, r), r.minX >= last.minX - r.height {
                out[out.count - 1] = last.union(r)
            } else {
                out.append(r)
            }
        }
        return out
    }

    func caretRect(_ index: Int) -> CGRect {
        let n = characters.count
        let i = min(max(index, 0), n)
        let after = (i..<n).first { !characters[$0].isNull }.map { characters[$0] }
        let before = (0..<i).last { !characters[$0].isNull }.map { characters[$0] }
        // At the start of a line: before its first character; else after the one before.
        if let after {
            if let before, sameLine(before, after) {
                return CGRect(x: before.maxX, y: before.minY, width: 2, height: before.height)
            }
            return CGRect(x: after.minX, y: after.minY, width: 2, height: after.height)
        }
        if let before { return CGRect(x: before.maxX, y: before.minY, width: 2, height: before.height) }
        return CGRect(x: 0, y: 0, width: 2, height: 12)
    }

    func closestIndex(_ p: CGPoint) -> Int {
        var best = -1
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (i, r) in characters.enumerated() where !r.isNull {
            let dx = max(r.minX - p.x, 0, p.x - r.maxX)
            // Lines first: a point beside a line is nearer it than the line above or below.
            let dy = max(r.minY - p.y, 0, p.y - r.maxY) * 3
            if dx + dy < bestDistance {
                bestDistance = dx + dy
                best = i
            }
        }
        guard best >= 0 else { return 0 }
        return p.x > characters[best].midX ? best + 1 : best
    }

    func characterIndex(at p: CGPoint, slop: CGFloat) -> Int? {
        for (i, r) in characters.enumerated() where !r.isNull && r.insetBy(dx: -slop, dy: -slop).contains(p) {
            if !TextSelectionView.isSpace(string.character(at: i)) { return i }
        }
        return nil
    }

    /// The web link (a link annotation that opens a URL) at `p` (own space), if any.
    func link(at p: CGPoint) -> URL? {
        links.first { $0.rect.contains(p) }?.url
    }
}

/// Selecting text with a finger, as Safari: iOS's own text interaction (read only), its handles,
/// magnifier and menu. A clear view in the scroll view over the text chosen (`source`); it takes
/// touches only on text and on the selection (others go on to the page). Its own coordinates:
/// the text's own space times the zoom (so the handles keep their size), turned with a box.
final class TextSelectionView: UIView, UITextInput {
    /// The text under a point of the scroll view (nil: none there; this view then takes no touch).
    var finder: ((CGPoint) -> SelectableText?)?
    /// The selection began, changed or ended.
    var onChange: (() -> Void)?
    /// The text copied (CI).
    var onCopy: ((String) -> Void)?
    /// CI: what the text interaction asked and was told.
    var log: ((String) -> Void)?
    /// CI: the questions iOS asked, and the time spent answering them (main thread).
    static var measuring = false
    static var asked = 0
    static var answering: CFTimeInterval = 0
    @inline(__always) private func timed<T>(_ answer: () -> T) -> T {
        FrameLog.shared.selecting()
        guard Self.measuring else { return answer() }
        let start = CACurrentMediaTime()
        defer {
            Self.asked += 1
            Self.answering += CACurrentMediaTime() - start
        }
        return answer()
    }
    private(set) var source: SelectableText?
    /// CI: nothing selected told to iOS as a caret at the text's start (as before), to compare.
    static var emptyIsCaret = false
    private var zoom: CGFloat = 1
    private var selected = NSRange(location: 0, length: 0)
    private let interaction = UITextInteraction(for: .nonEditable)
    private let noKeyboard = UIView(frame: .zero)

    static func isSpace(_ c: unichar) -> Bool {
        c == 32 || c == 9 || c == 10 || c == 13 || c == 0x3000 || c == 0xA0
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        // The selection's colour as in Safari (the system's blue, not the app's tint).
        tintColor = .systemBlue
        accessibilityIdentifier = "textSelection"
        interaction.textInput = self
        addInteraction(interaction)
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        fingersOnly()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The interaction's gestures take fingers only: the Pencil writes on text as anywhere.
    private func fingersOnly() {
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        for g in (gestureRecognizers ?? []) + interaction.gesturesForFailureRequirements where g.allowedTouchTypes != fingers {
            g.allowedTouchTypes = fingers
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        fingersOnly()
        setPointer(false)
    }

    /// The pointer turned into a text cursor over the text: for a mouse or trackpad only. The
    /// Pencil held over the page moves the same pointer, but it writes there as anywhere.
    private func setPointer(_ on: Bool) {
        for case let pointer as UIPointerInteraction in interactions where pointer.isEnabled != on { pointer.isEnabled = on }
    }

    /// Something held over the screen that is not a mouse or trackpad (so: the Pencil).
    static func isPencilHover(_ event: UIEvent?) -> Bool {
        guard let event, event.type == .hover else { return false }
        let touches = event.allTouches ?? []
        return touches.isEmpty || touches.contains { $0.type != .indirectPointer }
    }

    var hasSelectedText: Bool { source != nil && selected.length > 0 }
    var selectedString: String? { hasSelectedText ? source!.string.substring(with: selected) : nil }
    var selectedRangeNow: NSRange { selected }

    /// Placed over `text` in `scrollView` (the content view: canvas units; `zoom`: the zoom).
    func place(_ text: SelectableText, contentView: UIView, scrollView: UIScrollView, zoom: CGFloat) {
        let changed = text !== source || abs(zoom - self.zoom) > 0.0001
        if text !== source {
            clear()
            // Another text: iOS is told its document changed (else it keeps what it read of
            // the last one, its length too).
            log?("document \(text.string.length)")
            inputDelegate?.textWillChange(self)
            source = text
            inputDelegate?.textDidChange(self)
        }
        self.zoom = zoom
        let t = text.toCanvas
        let angle = atan2(t.b, t.a)
        let centre = CGPoint(x: text.size.width / 2, y: text.size.height / 2).applying(t)
        transform = .identity
        bounds = CGRect(origin: .zero, size: CGSize(width: text.size.width * zoom, height: text.size.height * zoom))
        center = contentView.convert(centre, to: scrollView)
        transform = CGAffineTransform(rotationAngle: angle)
        if changed { refresh() }
    }

    /// Nothing selected, nothing chosen.
    func reset() {
        clear()
        guard source != nil else { return }
        inputDelegate?.textWillChange(self)
        source = nil
        inputDelegate?.textDidChange(self)
    }

    /// The selection gone (the text kept).
    func clear() {
        guard selected.length > 0 || isFirstResponder else { return }
        inputDelegate?.selectionWillChange(self)
        selected = NSRange(location: 0, length: 0)
        inputDelegate?.selectionDidChange(self)
        refresh()
        if isFirstResponder { _ = resignFirstResponder() }
        onChange?()
    }

    /// Selects `range` (tests; as a long press on it).
    func selectRange(_ range: NSRange) {
        inputDelegate?.selectionWillChange(self)
        selected = range
        selectionBegan = ProcessInfo.processInfo.systemUptime
        inputDelegate?.selectionDidChange(self)
        refresh()
        onChange?()
    }

    private func refresh() {
        for case let display as UITextSelectionDisplayInteraction in interactions { display.setNeedsSelectionUpdate() }
    }

    /// In this view's coordinates: the selection's lines.
    var selectionRectsNow: [CGRect] { source.map { s in s.lineRects(selected).map(scaled) } ?? [] }

    private func scaled(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * zoom, y: r.minY * zoom, width: r.width * zoom, height: r.height * zoom)
    }

    private func own(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / max(zoom, 0.0001), y: p.y / max(zoom, 0.0001)) }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, let superview, let finder else { return nil }
        if Self.isPencilHover(event) {
            setPointer(false)
            return nil
        }
        if event?.type == .hover { setPointer(true) }
        fingersOnly()
        // On the selection or near it (its handles): the interaction's.
        if hasSelectedText, selectionRectsNow.contains(where: { $0.insetBy(dx: -36, dy: -36).contains(point) }) {
            return super.hitTest(point, with: event) ?? self
        }
        // Elsewhere while text is selected: on to the page (it scrolls, zooms; a tap ends the
        // selection there).
        if hasSelectedText { return nil }
        guard let text = finder(convert(point, to: superview)) else {
            log?("hit none")
            return nil
        }
        if text !== source, let place = placer { place(text) }
        log?("hit \(text is BoxText ? "box" : "pdf") \(Int(point.x)),\(Int(point.y)) in \(Int(bounds.width))x\(Int(bounds.height))")
        return self
    }

    /// Places this view over a text found by a touch.
    var placer: ((SelectableText) -> Void)?

    // MARK: Menu

    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { noKeyboard }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.copy(_:)) { return hasSelectedText }
        let editing: [Selector] = [#selector(UIResponderStandardEditActions.cut(_:)), #selector(UIResponderStandardEditActions.paste(_:)),
                                   #selector(UIResponderStandardEditActions.delete(_:)), #selector(UIResponderStandardEditActions.select(_:)),
                                   #selector(UIResponderStandardEditActions.selectAll(_:))]
        if editing.contains(action) { return false }
        return super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) {
        guard let text = selectedString else { return }
        UIPasteboard.general.string = text
        onCopy?(text)
    }

    // MARK: UITextInput

    final class Position: UITextPosition {
        let i: Int
        init(_ i: Int) { self.i = i }
    }

    final class Span: UITextRange {
        let a: Int, b: Int
        init(_ a: Int, _ b: Int) {
            self.a = min(a, b)
            self.b = max(a, b)
        }
        override var start: UITextPosition { Position(a) }
        override var end: UITextPosition { Position(b) }
        override var isEmpty: Bool { a == b }
    }

    final class SelectionRect: UITextSelectionRect {
        private let r: CGRect, starts: Bool, ends: Bool
        init(_ r: CGRect, starts: Bool, ends: Bool) {
            self.r = r
            self.starts = starts
            self.ends = ends
        }
        override var rect: CGRect { r }
        override var writingDirection: NSWritingDirection { .leftToRight }
        override var containsStart: Bool { starts }
        override var containsEnd: Bool { ends }
        override var isVertical: Bool { false }
    }

    private var length: Int { source?.string.length ?? 0 }
    private func index(_ p: UITextPosition) -> Int { min(max((p as? Position)?.i ?? 0, 0), length) }

    weak var inputDelegate: UITextInputDelegate?
    lazy var tokenizer: UITextInputTokenizer = LoggingTokenizer(textInput: self, owner: self)

    /// iOS's own tokenizer; what it answers is noted (CI).
    final class LoggingTokenizer: UITextInputStringTokenizer {
        weak var owner: TextSelectionView?
        init(textInput: UIResponder & UITextInput, owner: TextSelectionView) {
            self.owner = owner
            super.init(textInput: textInput)
        }
        override func rangeEnclosingPosition(_ position: UITextPosition, with granularity: UITextGranularity,
                                             inDirection direction: UITextDirection) -> UITextRange? {
            let r = super.rangeEnclosingPosition(position, with: granularity, inDirection: direction)
            let p = (position as? Position)?.i ?? -1
            let found = (r as? Span).map { "\($0.a)-\($0.b)" } ?? "nil"
            owner?.log?("enclosing \(p) g\(granularity.rawValue) d\(direction.rawValue) -> \(found)")
            return r
        }
    }

    var selectedTextRange: UITextRange? {
        get {
            log?("get sel")
            // Nothing selected: no selection at all. (Read only text has no caret; an empty
            // range would be one, at the text's start, and a long press near it would move
            // that caret instead of selecting the word there.)
            return selected.length > 0 || Self.emptyIsCaret ? Span(selected.location, NSMaxRange(selected)) : nil
        }
        set {
            guard let r = newValue as? Span else {
                selected = NSRange(location: 0, length: 0)
                onChange?()
                return
            }
            let a = min(max(r.a, 0), length), b = min(max(r.b, 0), length)
            selected = NSRange(location: a, length: b - a)
            log?("set \(a)-\(b)")
            if selected.length > 0 { selectionBegan = ProcessInfo.processInfo.systemUptime }
            onChange?()
        }
    }
    /// When text was last selected (the touch that did it is not a tap on the page).
    private(set) var selectionBegan: TimeInterval = 0

    var markedTextRange: UITextRange? { nil }
    var markedTextStyle: [NSAttributedString.Key: Any]?
    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {}
    func unmarkText() {}

    var beginningOfDocument: UITextPosition { Position(0) }
    var endOfDocument: UITextPosition { Position(length) }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        log?("range \(index(fromPosition))-\(index(toPosition))")
        return Span(index(fromPosition), index(toPosition))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        let i = (position as? Position)?.i ?? 0
        let j = i + offset
        log?("position \(i)+\(offset)" + (j < 0 || j > length ? " none" : ""))
        return j >= 0 && j <= length ? Position(j) : nil
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        log?("move \(index(position)) d\(direction.rawValue) \(offset)")
        switch direction {
        case .left, .up: return self.position(from: position, offset: -offset)
        default: return self.position(from: position, offset: offset)
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let a = index(position), b = index(other)
        return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        log?("offset \(index(from))-\(index(toPosition))")
        return index(toPosition) - index(from)
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        log?("within d\(direction.rawValue)")
        guard let r = range as? Span else { return nil }
        switch direction {
        case .left, .up: return Position(r.a)
        default: return Position(r.b)
        }
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        let i = index(position)
        log?("extend \(i) d\(direction.rawValue)")
        switch direction {
        case .left, .up: return Span(max(i - 1, 0), i)
        default: return Span(i, min(i + 1, length))
        }
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .leftToRight }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    func firstRect(for range: UITextRange) -> CGRect { timed { firstRectNow(range) } }
    private func firstRectNow(_ range: UITextRange) -> CGRect {
        log?("firstRect")
        guard let source, let r = range as? Span else { return .null }
        return source.lineRects(NSRange(location: r.a, length: r.b - r.a)).first.map(scaled) ?? caretRect(for: Position(r.a))
    }

    func caretRect(for position: UITextPosition) -> CGRect { timed { caretRectNow(position) } }
    private func caretRectNow(_ position: UITextPosition) -> CGRect {
        guard let source else { return .null }
        var r = scaled(source.caretRect(index(position)))
        r.size.width = 2
        log?("caret \(index(position)) \(Int(r.minX)),\(Int(r.minY)) h\(Int(r.height))")
        return r
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { timed { rectsAnswer(range) } }
    private func rectsAnswer(_ range: UITextRange) -> [UITextSelectionRect] {
        log?("rects \((range as? Span).map { "\($0.a)-\($0.b)" } ?? "?")")
        guard let source, let r = range as? Span, r.b > r.a else { return [] }
        let lines = source.lineRects(NSRange(location: r.a, length: r.b - r.a)).map(scaled)
        return lines.enumerated().map { i, rect in SelectionRect(rect, starts: i == 0, ends: i == lines.count - 1) }
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? { timed { closestNow(point) } }
    private func closestNow(_ point: CGPoint) -> UITextPosition? {
        guard let source else { return nil }
        let i = source.closestIndex(own(point))
        log?("closest \(Int(point.x)),\(Int(point.y)) -> \(i)")
        return Position(i)
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        log?("closest within \(Int(point.x)),\(Int(point.y))")
        guard let r = range as? Span, let p = closestPosition(to: point) as? Position else { return nil }
        return Position(min(max(p.i, r.a), r.b))
    }

    func characterRange(at point: CGPoint) -> UITextRange? { timed { characterRangeNow(point) } }
    private func characterRangeNow(_ point: CGPoint) -> UITextRange? {
        guard let source, let i = source.characterIndex(at: own(point), slop: 6 / max(zoom, 0.0001)) else {
            log?("char at \(Int(point.x)),\(Int(point.y)) none")
            return nil
        }
        log?("char at \(Int(point.x)),\(Int(point.y)) -> \(i)")
        return Span(i, i + 1)
    }

    func text(in range: UITextRange) -> String? { timed { textNow(range) } }
    private func textNow(_ range: UITextRange) -> String? {
        guard let source, let r = range as? Span else {
            log?("text in ? nil")
            return nil
        }
        log?("text \(r.a)-\(r.b)")
        return source.string.substring(with: NSRange(location: r.a, length: r.b - r.a))
    }

    func replace(_ range: UITextRange, withText text: String) {}
    var hasText: Bool { length > 0 }
    func insertText(_ text: String) {}
    func deleteBackward() {}
}
