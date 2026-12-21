import simd
import UIKit

/// The lasso's look, as Goodnotes (sizes measured on its screenshots, 2 px = 1 pt).
enum LassoStyle {
    // The button bar: a capsule 44 high, buttons 44 apart, the first and last centre 26.5 in from
    // its ends; filled, with a 0.5 line and a wide, faint shadow falling down.
    static let barHeight: CGFloat = 44
    static let pitch: CGFloat = 44
    static let endToCentre: CGFloat = 26.5
    static var fill: UIColor { ThemeColor.color("lasso.fill", ThemeColor.hex(0xF3EEE8)) }
    static var edge: UIColor { ThemeColor.color("lasso.edge", ThemeColor.hex(0xC4B8AC)) }
    static let edgeWidth: CGFloat = 0.5
    static let shadowOpacity: Float = 0.06
    static let shadowRadius: CGFloat = 32
    static let shadowOffset = CGSize(width: 0, height: 7.5)
    /// Between the bar and the lasso (its line's middle), above or below it.
    static let gap: CGFloat = 14
    /// Kept this far in from the left and right edges.
    static let margin: CGFloat = 8
    /// The icons' box (the theme's are drawn 24 x 24).
    static let icon: CGFloat = 24
    static let iconColor = UIColor.black
    static var deleteColor: UIColor { PagePanelStyle.trashRed }

    // The lasso: a dashed line 2 wide, 5 drawn and 5 left out, round ends (each dash shows
    // about 7 long).
    static var line: UIColor { ThemeColor.color("lasso.line", ThemeColor.hex(0xD9771E)) }
    static let lineWidth: CGFloat = 2
    static let dash: [NSNumber] = [5, 5]

    // The bar coming and going: as quick as the bubbles.
    static let showDuration: TimeInterval = 0.25
    static let hideDuration: TimeInterval = 0.15
    static let shownFrom: CGFloat = 0.9

    static func barWidth(buttons: Int) -> CGFloat { 2 * endToCentre + CGFloat(max(buttons - 1, 0)) * pitch }

    /// Where the bar goes: above `box` (the lasso as shown), or below it when above would leave
    /// `bounds` (the note's part of the screen, under the tool bar and the sub bar); across, on
    /// the box's middle, kept inside the left and right edges.
    static func place(_ size: CGSize, around box: CGRect, in bounds: CGRect) -> (frame: CGRect, below: Bool) {
        var y = box.minY - gap - size.height
        var below = false
        if y < bounds.minY {
            y = box.maxY + gap
            below = true
        }
        // Too tall a selection for either: kept on screen.
        y = max(min(y, bounds.maxY - size.height - margin), bounds.minY + margin)
        let lowest = bounds.minX + margin, highest = max(bounds.maxX - size.width - margin, lowest)
        let x = min(max(box.midX - size.width / 2, lowest), highest)
        return (CGRect(x: x, y: y, width: size.width, height: size.height), below)
    }
}

/// The selection's colour for the colour button: one colour, or several (the rainbow).
enum LassoColor: Equatable {
    case single(SIMD3<Float>)
    case mixed

    /// From the colours of the strokes picked (nearly equal ones count as one).
    init?(_ colors: [SIMD3<Float>]) {
        guard let first = colors.first else { return nil }
        let same = colors.allSatisfy { simd_reduce_max(abs($0 - first)) < 1.0 / 255 }
        self = same ? .single(first) : .mixed
    }
}

/// The buttons over a lasso selection, as Goodnotes, without its AI button, its separators and
/// its "…": colour, transform, copy, cut, duplicate, make an element, delete. While transforming,
/// the same without "transform".
final class LassoBarView: UIView {
    enum Item: String, CaseIterable {
        case color, transform, copy, cut, duplicate, element, link, delete

        /// The lasso's buttons (a link is only a text box's).
        static let lasso: [Item] = allCases.filter { $0 != .link }

        var icon: String? {
            switch self {
            case .color: return nil
            case .transform: return "lasso-transform"
            case .copy: return "page-copy"
            case .cut: return "lasso-cut"
            case .duplicate: return "page-duplicate"
            case .element: return "lasso-element"
            case .link: return "text-link"
            case .delete: return "page-trash"
            }
        }

        var title: String {
            switch self {
            case .color: return "色"
            case .transform: return "変形"
            case .copy: return "コピー"
            case .cut: return "カット"
            case .duplicate: return "複製"
            case .element: return "エレメントを作成"
            case .link: return "リンク"
            case .delete: return "削除"
            }
        }
    }

    /// A button pressed (the view it is, for a bubble to point at).
    var onItem: ((Item, UIView) -> Void)?
    private(set) var items: [Item] = Item.lasso
    private(set) var color: LassoColor = .single(SIMD3(0, 0, 0))
    let colorDot = ColorDotView()
    private let card = UIView()
    private var buttons: [Item: UIView] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = LassoStyle.shadowOpacity
        layer.shadowRadius = LassoStyle.shadowRadius
        layer.shadowOffset = LassoStyle.shadowOffset
        card.backgroundColor = LassoStyle.fill
        card.layer.borderColor = LassoStyle.edge.cgColor
        card.layer.borderWidth = LassoStyle.edgeWidth
        card.layer.cornerRadius = LassoStyle.barHeight / 2
        card.layer.cornerCurve = .circular
        card.isUserInteractionEnabled = false
        addSubview(card)
        colorDot.setChosen(true, animated: false)
        colorDot.accessibilityIdentifier = "lasso-color"
        colorDot.accessibilityLabel = Item.color.title
        colorDot.onTap = { [weak self] in
            guard let self else { return }
            self.onItem?(.color, self.colorDot)
        }
        for item in Item.allCases where item != .color {
            let button = UIButton(type: .custom)
            button.accessibilityIdentifier = "lasso-\(item.rawValue)"
            button.accessibilityLabel = item.title
            button.tintColor = item == .delete ? LassoStyle.deleteColor : LassoStyle.iconColor
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                self.onItem?(item, button)
            }, for: .touchUpInside)
            buttons[item] = button
        }
        buttons[.color] = colorDot
        setIcons()
        setItems(Item.lasso)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func themeChanged() { setIcons() }

    private func setIcons() {
        let box = CGSize(width: LassoStyle.icon, height: LassoStyle.icon)
        for (item, view) in buttons {
            guard let id = item.icon, let button = view as? UIButton else { continue }
            button.setImage(Theme.shared.icon(id, size: box)?.withRenderingMode(.alwaysTemplate), for: .normal)
        }
    }

    /// The buttons shown, in this order (from the left).
    func setItems(_ items: [Item]) {
        self.items = items
        for (item, view) in buttons {
            if items.contains(item) {
                if view.superview !== self { addSubview(view) }
            } else {
                view.removeFromSuperview()
            }
        }
        bounds.size = intrinsicContentSize
        setNeedsLayout()
    }

    func setColor(_ color: LassoColor) {
        self.color = color
        switch color {
        case .single(let rgb):
            colorDot.rainbow = false
            colorDot.color = rgb.uiColor
        case .mixed:
            colorDot.rainbow = true
        }
    }

    func view(for item: Item) -> UIView? { items.contains(item) ? buttons[item] : nil }

    override var intrinsicContentSize: CGSize {
        CGSize(width: LassoStyle.barWidth(buttons: items.count), height: LassoStyle.barHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).cgPath
        for (i, item) in items.enumerated() {
            let x = LassoStyle.endToCentre + CGFloat(i) * LassoStyle.pitch
            buttons[item]?.frame = CGRect(x: x - LassoStyle.pitch / 2, y: 0, width: LassoStyle.pitch, height: bounds.height)
        }
    }
}

/// The colours a lasso selection can be given: the pen's palette only (no "+", no system picker),
/// in a bubble from the colour button. The selection's own colour (if it is one of them) is
/// shown chosen.
final class LassoColorsViewController: UIViewController {
    static let perRow = 8
    static let pad: CGFloat = 8
    private let colors: [SIMD3<Float>]
    private let chosen: Int?
    private(set) var dots: [ColorDotView] = []
    var onPick: ((SIMD3<Float>) -> Void)?

    init(colors: [SIMD3<Float>], current: LassoColor) {
        self.colors = colors
        if case .single(let rgb) = current {
            chosen = colors.firstIndex { simd_reduce_max(abs($0 - rgb)) < 1.0 / 255 }
        } else {
            chosen = nil
        }
        super.init(nibName: nil, bundle: nil)
        let columns = min(max(colors.count, 1), Self.perRow)
        let rows = (colors.count + Self.perRow - 1) / Self.perRow
        preferredContentSize = CGSize(width: CGFloat(columns) * LassoStyle.pitch + 2 * Self.pad,
                                      height: CGFloat(max(rows, 1)) * LassoStyle.pitch + 2 * Self.pad)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        for (i, rgb) in colors.enumerated() {
            let dot = ColorDotView()
            dot.color = rgb.uiColor
            dot.setChosen(i == chosen, animated: false)
            dot.accessibilityIdentifier = "lasso-palette-\(i)"
            dot.onTap = { [weak self] in self?.onPick?(rgb) }
            view.addSubview(dot)
            dots.append(dot)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inset = view.safeAreaInsets
        for (i, dot) in dots.enumerated() {
            let row = i / Self.perRow, column = i % Self.perRow
            dot.frame = CGRect(x: inset.left + Self.pad + CGFloat(column) * LassoStyle.pitch,
                               y: inset.top + Self.pad + CGFloat(row) * LassoStyle.pitch,
                               width: LassoStyle.pitch, height: LassoStyle.pitch)
        }
    }
}

/// The colour button's look when the selection has several colours, as Goodnotes (02): colours
/// round the dot, red at the bottom, then (clockwise) magenta, blue, cyan at the top, green,
/// yellow; brightest at the edge and whiter towards the middle.
enum RainbowDot {
    /// Clockwise from the top (degrees): the colour at the edge (0-255).
    static let stops: [(angle: Double, r: Double, g: Double, b: Double)] = [
        (0, 3, 230, 227), (10, 1, 234, 200), (20, 1, 234, 168), (30, 3, 233, 134), (40, 1, 236, 87),
        (50, 1, 236, 18), (60, 1, 234, 5), (70, 1, 234, 6), (80, 4, 234, 4), (90, 85, 232, 5),
        (100, 151, 233, 2), (110, 190, 231, 1), (120, 223, 227, 1), (130, 235, 205, 6), (140, 240, 173, 9),
        (150, 239, 143, 22), (160, 241, 110, 28), (170, 242, 58, 33), (180, 242, 24, 36), (190, 242, 22, 72),
        (200, 242, 21, 111), (210, 240, 20, 142), (220, 242, 21, 173), (230, 242, 22, 203), (240, 237, 21, 227),
        (250, 212, 29, 232), (260, 181, 38, 232), (270, 152, 46, 232), (280, 122, 54, 233), (290, 92, 60, 234),
        (300, 63, 66, 233), (310, 48, 93, 237), (320, 31, 122, 236), (330, 16, 149, 234), (340, 3, 178, 234),
        (350, 3, 206, 234),
    ]
    /// Out from the middle (of a dot 22.5 across, measured every 0.5): colour = edge colour x
    /// `keep` + white x `white`.
    static let measuredRadius: Double = 22.5
    static let profile: [(r: Double, keep: Double, white: Double)] = [
        (0, 0.002, 0.981), (1, 0.047, 0.907), (2, 0.083, 0.850), (3, 0.126, 0.788), (4, 0.170, 0.719),
        (5, 0.210, 0.663), (6, 0.258, 0.602), (7, 0.315, 0.534), (8, 0.369, 0.471), (9, 0.432, 0.405),
        (10, 0.467, 0.372), (11, 0.550, 0.297), (12, 0.623, 0.232), (13, 0.691, 0.175), (14, 0.751, 0.127),
        (15, 0.808, 0.086), (16, 0.861, 0.050), (17, 0.904, 0.027), (18, 0.940, 0.016), (19, 0.979, 0.005),
        (20, 1.023, -0.004),
    ]

    /// The colour (0-1) at `angle` degrees clockwise from the top, `fraction` of the way out.
    static func color(angle: Double, fraction: Double) -> SIMD3<Double> {
        let a = (angle.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let i = min(Int(a / 10), stops.count - 1)
        let s0 = stops[i], s1 = stops[(i + 1) % stops.count]
        let t = (a - s0.angle) / 10
        let edge = SIMD3(s0.r, s0.g, s0.b) * (1 - t) + SIMD3(s1.r, s1.g, s1.b) * t
        // The measured steps are 1 px of a dot 45 px (22.5 pt) across: half a point each.
        let r = min(max(fraction, 0), 1) * measuredRadius
        let j = min(Int(r), profile.count - 2)
        let u = min(r - Double(j), 1)
        let p0 = profile[j], p1 = profile[j + 1]
        let keep = p0.keep * (1 - u) + p1.keep * u, white = p0.white * (1 - u) + p1.white * u
        let c = edge * keep + SIMD3(repeating: 255) * white
        return simd_clamp(c / 255, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    /// The dot drawn `diameter` across (a square picture, transparent outside the circle).
    static func image(diameter: CGFloat, scale: CGFloat = UIScreen.main.scale) -> UIImage {
        let n = max(Int((diameter * scale).rounded()), 1)
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        let c = Double(n) / 2
        for y in 0..<n {
            for x in 0..<n {
                let dx = Double(x) + 0.5 - c, dy = Double(y) + 0.5 - c
                let r = (dx * dx + dy * dy).squareRoot()
                // Soft edge: one pixel.
                let cover = min(max(c - r + 0.5, 0), 1)
                guard cover > 0 else { continue }
                let angle = atan2(dx, -dy) * 180 / .pi
                let rgb = color(angle: angle, fraction: r / c)
                let k = (y * n + x) * 4
                // Premultiplied.
                pixels[k] = UInt8((rgb.x * cover * 255).rounded())
                pixels[k + 1] = UInt8((rgb.y * cover * 255).rounded())
                pixels[k + 2] = UInt8((rgb.z * cover * 255).rounded())
                pixels[k + 3] = UInt8((cover * 255).rounded())
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let made = pixels.withUnsafeMutableBytes { raw -> CGImage? in
            guard let context = CGContext(data: raw.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            return context.makeImage()
        }
        guard let made else { return UIImage() }
        return UIImage(cgImage: made, scale: scale, orientation: .up)
    }

    /// The colour button's (drawn once, as large as it grows).
    static let dot: UIImage = image(diameter: ColorDotView.peak.dot)
}
