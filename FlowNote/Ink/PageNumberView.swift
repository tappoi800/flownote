import UIKit

/// "40 / 79" at the bottom left while the note is scrolled by hand: the page in the middle of the
/// screen and how many there are. There at once as the scrolling starts, it stays 2 seconds after
/// everything has come to rest, then fades. Only scrolling by hand counts (a finger and the glide
/// after it, the scroll bar's knob, a trackpad or mouse): not writing, tapping, zooming, nor the
/// note moved by the app. Touches go through it to the note.
///
/// While scrolling, each frame only compares two numbers and notes the time: the text (and the
/// width) change with the page, and one timer runs, which looks at that time when it ends.
final class PageNumberView: UIView {
    /// From the left and the bottom of the note's window.
    static let margin = CGPoint(x: 20, y: 31.5)
    static let height: CGFloat = 21.5
    /// Left and right of the text.
    static let padding: CGFloat = 10.75
    /// How long it stays once the note rests, and how long it takes to go.
    static let stays: TimeInterval = 2
    static let fades: TimeInterval = 0.3
    /// Regular, about 14 points, every digit as wide as the others: the size at which "40 / 79" is 48.5 points wide.
    static let font: UIFont = {
        let width = ("40 / 79" as NSString).size(withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular)]).width
        return .monospacedDigitSystemFont(ofSize: min(max(14 * 48.5 / max(width, 1), 13.5), 14.8), weight: .regular)
    }()

    private static func color(_ key: String, _ light: UInt32, dark: UInt32) -> UIColor {
        let day = ThemeColor.color(key, ThemeColor.hex(light)), night = ThemeColor.color(key + ".dark", ThemeColor.hex(dark))
        return UIColor { $0.userInterfaceStyle == .dark ? night : day }
    }

    private let label = UILabel()
    private var page = -1
    private var count = -1
    /// Out, and not on its way out.
    private var isOut = false
    /// Being scrolled by hand; when it last moved so.
    private var moving = false
    private var lastMoved: CFTimeInterval = 0
    private weak var scroller: UIScrollView?
    /// Nothing counts until the next drag begins: this one is a pinch, or the note is being left.
    private var waitsForDrag = false
    private var waitID = 0

    init() {
        super.init(frame: CGRect(x: Self.margin.x, y: 0, width: 0, height: Self.height))
        isUserInteractionEnabled = false
        isHidden = true
        layer.cornerRadius = Self.height / 2
        label.font = Self.font
        label.textAlignment = .center
        label.accessibilityIdentifier = "pageNumber"
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Its place: from the note's left edge and the bottom (above the search strip when that is out).
    func place(left: CGFloat, bottom: CGFloat) {
        let origin = CGPoint(x: left + Self.margin.x, y: bottom - Self.margin.y - Self.height)
        if frame.origin != origin { frame.origin = origin }
    }

    // MARK: What the scroll view tells

    func dragBegan(_ scroll: UIScrollView) {
        if !scroll.isZooming { waitsForDrag = false }
    }

    func zoomed(_ scroll: UIScrollView) {
        if scroll.isZooming || scroll.isZoomBouncing { waitsForDrag = true }
    }

    /// The note moved (every frame while it does). `page` is asked for only when needed.
    func scrolled(_ scroll: UIScrollView, page: () -> Int, count: Int) {
        if !waitsForDrag, scroll.isDragging || scroll.isDecelerating, !scroll.isZooming, !scroll.isZoomBouncing {
            lastMoved = CACurrentMediaTime()
            scroller = scroll
            moving = true
            if !isOut { appear() }
        }
        guard !isHidden else { return }
        show(page: page(), count: count)
    }

    /// Everything has come to rest: 2 seconds from now.
    func stopped() {
        waitsForDrag = false
        guard moving else { return }
        moving = false
        lastMoved = CACurrentMediaTime()
        if isOut { wait(Self.stays) }
    }

    /// Pages were added, moved or taken away.
    func pagesChanged(page: Int, count: Int) {
        guard !isHidden else { return }
        show(page: page, count: count)
    }

    /// Gone at once (the note is being left), whatever still glides.
    func hide() {
        waitsForDrag = true
        isOut = false
        moving = false
        waitID += 1
        isHidden = true
        layer.removeAllAnimations()
    }

    // MARK: Out and gone

    private func show(page: Int, count: Int) {
        guard page != self.page || count != self.count else { return }
        self.page = page
        self.count = count
        label.text = "\(min(page + 1, count)) / \(count)"
        let width = ((label.intrinsicContentSize.width + 2 * Self.padding) * 2).rounded() / 2
        if bounds.width != width {
            frame.size.width = width
            label.frame = CGRect(x: 0, y: 0, width: width, height: Self.height)
        }
    }

    private func appear() {
        isOut = true
        layer.removeAllAnimations()
        alpha = 1
        if isHidden {
            backgroundColor = Self.color("pagenumber.background", 0xF3EEE8, dark: 0x2E2A27)
            label.textColor = Self.color("pagenumber.text", 0x8C8279, dark: 0x968D85)
            isHidden = false
        }
        wait(Self.stays)
    }

    private func wait(_ seconds: TimeInterval) {
        waitID += 1
        let id = waitID
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.waitID == id, self.isOut else { return }
            self.look()
        }
    }

    private func look() {
        // Still scrolled (or held by the finger): `stopped` counts from its end. Looked at again
        // all the same: a glide stopped by a touch may not tell.
        if moving, !waitsForDrag, let scroller, scroller.isDragging || scroller.isDecelerating { return wait(0.25) }
        moving = false
        let left = lastMoved + Self.stays - CACurrentMediaTime()
        if left > 0.005 { return wait(left) }
        isOut = false
        UIView.animate(withDuration: Self.fades, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 0
        } completion: { [weak self] _ in
            guard let self, !self.isOut else { return }
            self.isHidden = true
        }
    }
}
