import UIKit

/// The start of one tab's closing: every tab moved by it moves on the same spring from the same
/// moment (the moment the screen first shows it, known only afterwards).
final class TabSlide {
    /// A spring without bounce, 0.3 s (as `UIView.animate(springDuration: 0.3, bounce: 0)`): 76%
    /// of the way after 0.13 s, 92% after 0.2 s, still after 0.4 s.
    static let frequency = 2 * Double.pi / 0.3
    static let length: CFTimeInterval = 0.6

    /// How much of the way is left after `t` seconds.
    static func left(after t: CFTimeInterval) -> CGFloat {
        guard t > 0 else { return 1 }
        guard t < length else { return 0 }
        return CGFloat((1 + frequency * t) * exp(-frequency * t))
    }

    let name = "tab-slide-\(UUID().uuidString)"
    private let made = CACurrentMediaTime()
    private var began: CFTimeInterval?
    /// A layer with an animation of this name (put there as the closing starts).
    private weak var layer: CALayer?
    private var marked = false

    deinit { layer?.removeAnimation(forKey: name) }

    /// The closed tab fades on the same spring.
    func fade(_ layer: CALayer) {
        layer.opacity = 0
        mark(layer, "opacity", from: 1, to: 0)
    }

    /// Only tells when it started (no tab is closing with it).
    func mark(_ layer: CALayer) { mark(layer, "zPosition", from: 0, to: 0) }

    /// The animation stays on the layer when it is over: the start is read from it, maybe only
    /// then. (Gone, the slide counted as not begun, and its moves were made all over again when
    /// the next tab was closed: everything jumped.)
    private func mark(_ layer: CALayer, _ key: String, from: CGFloat, to: CGFloat) {
        self.layer = layer
        let spring = spring(key, from: from, to: to)
        spring.isRemovedOnCompletion = false
        layer.add(spring, forKey: name)
        marked = true
    }

    /// When it started (nil: not on screen yet).
    var start: CFTimeInterval? {
        if began == nil {
            if let animation = layer?.animation(forKey: name) {
                if animation.beginTime > 0 { began = animation.beginTime }
            } else if marked {
                began = made  // (gone from its layer: it had begun)
            }
            if began == nil, CACurrentMediaTime() - made > 2 {
                began = made  // (never shown: the app went away)
            }
        }
        return began
    }

    var left: CGFloat { start.map { Self.left(after: CACurrentMediaTime() - $0) } ?? 1 }
    var isDone: Bool { left == 0 }

    func spring(_ key: String, from: CGFloat, to: CGFloat) -> CASpringAnimation {
        let spring = CASpringAnimation(keyPath: key)
        spring.mass = 1
        spring.stiffness = CGFloat(Self.frequency * Self.frequency)
        spring.damping = CGFloat(2 * Self.frequency)
        spring.initialVelocity = 0
        spring.fromValue = from
        spring.toValue = to
        spring.fillMode = .backwards  // (never at the last place for a frame before it starts)
        spring.duration = Self.length
        spring.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        if let start { spring.beginTime = start }
        return spring
    }
}

/// The moves a tab is making: each closing adds one, over what is left of those before it, so a
/// tab goes on from where it is seen. The tab's own place is already the last one.
struct TabMoves {
    private var moves: [(slide: TabSlide, by: CGFloat)] = []

    /// From `by` points away (to the right) to its place.
    mutating func add(_ slide: TabSlide, by: CGFloat) {
        moves.removeAll { $0.slide.isDone }
        if abs(by) > 0.01 { moves.append((slide, by)) }
    }

    /// How far from its place it is seen now.
    var shift: CGFloat { moves.reduce(0) { $0 + $1.by * $1.slide.left } }

    /// These moves as seen from something that moves by `other`.
    func relative(to other: TabMoves) -> TabMoves {
        var result = self
        for move in other.moves {
            if let i = result.moves.firstIndex(where: { $0.slide === move.slide }) {
                result.moves[i].by -= move.by
            } else {
                result.moves.append((move.slide, -move.by))
            }
        }
        return result
    }

    /// Puts them on a layer (again, from where they are, when it had them).
    func play(on layer: CALayer) {
        for key in layer.animationKeys() ?? [] where key.hasPrefix("move-") { layer.removeAnimation(forKey: key) }
        for move in moves where !move.slide.isDone {
            let spring = move.slide.spring("position.x", from: move.by, to: 0)
            spring.isAdditive = true
            layer.add(spring, forKey: "move-" + move.slide.name)
        }
    }
}

/// One tab of the strip: its title and close mark; the open one in the tool bar's colour with its
/// menu's chevron.
final class StripTab: TabShapeView {
    enum Part { case select, menu, close }

    let key: UUID
    /// A part tapped.
    var onTap: ((StripTab, Part) -> Void)?
    private(set) var isOpen = false
    /// Its place among the tabs (the open one may be shown elsewhere, held at an edge).
    var natural: CGFloat = 0
    var moves = TabMoves()

    let chevron = UIButton(type: .system)
    private let select = UIButton(type: .custom)
    private let label = UILabel()
    private let close = UIButton(type: .system)
    private let line = UIView()
    private var openConstraints: [NSLayoutConstraint] = []
    private var closedConstraints: [NSLayoutConstraint] = []

    init(key: UUID) {
        self.key = key
        super.init(frame: .zero)
        select.addAction(UIAction { [weak self] _ in self?.tap(.select) }, for: .touchUpInside)
        chevron.setImage(ChromeStyle.tabChevron, for: .normal)
        chevron.tintColor = .white
        chevron.accessibilityLabel = "タブのメニュー"
        chevron.accessibilityIdentifier = "tab-menu"
        chevron.addAction(UIAction { [weak self] _ in self?.tap(.menu) }, for: .touchUpInside)
        label.font = ChromeStyle.tabFont
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        close.setImage(ChromeStyle.tabCloseImage, for: .normal)
        close.accessibilityLabel = "タブを閉じる"
        close.addAction(UIAction { [weak self] _ in self?.tap(.close) }, for: .touchUpInside)
        line.backgroundColor = ChromeStyle.tabSeparator
        for v in [select, label, chevron, close, line] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            select.leadingAnchor.constraint(equalTo: leadingAnchor),
            select.trailingAnchor.constraint(equalTo: trailingAnchor),
            select.topAnchor.constraint(equalTo: topAnchor),
            select.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ChromeStyle.tabTitleInset),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -ChromeStyle.tabCloseCentre),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 32),
            close.heightAnchor.constraint(equalToConstant: 32),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -0.5),
            line.widthAnchor.constraint(equalToConstant: 0.5),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: ChromeStyle.tabSeparatorHeight),
            chevron.leadingAnchor.constraint(equalTo: label.trailingAnchor),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            chevron.widthAnchor.constraint(equalToConstant: ChromeStyle.tabChevronBox),
            chevron.heightAnchor.constraint(equalToConstant: 28),
        ])
        // Open: the chevron right after the title (the title cut short before it when long).
        openConstraints = [chevron.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -2)]
        closedConstraints = [label.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -6)]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func tap(_ part: Part) { onTap?(self, part) }

    /// `separated`: a thin line before it (none next to the open one).
    func style(_ title: String, index: Int, open: Bool, separated: Bool) {
        isOpen = open
        fill = open ? ChromeStyle.toolBar : nil
        accessibilityIdentifier = "tab-\(index)"
        select.accessibilityIdentifier = "tab-\(index)"
        select.accessibilityLabel = title
        if label.text != title { label.text = title }
        label.textColor = open ? .white : ChromeStyle.tabTitle
        close.tintColor = open ? ChromeStyle.openTabClose : ChromeStyle.tabClose
        chevron.isHidden = !open
        line.isHidden = !separated
        NSLayoutConstraint.deactivate(open ? closedConstraints : openConstraints)
        NSLayoutConstraint.activate(open ? openConstraints : closedConstraints)
    }

    /// What is at a point of the tab.
    func part(at point: CGPoint) -> Part {
        if close.frame.contains(point) { return .close }
        return isOpen && chevron.frame.contains(point) ? .menu : .select
    }

    /// The light where the close mark was pressed: at once at its brightest, white in the middle
    /// and thinner outwards (a Gaussian, 16 points), only over this tab.
    func addLight() {
        let box = UIView(frame: bounds)
        box.clipsToBounds = true
        box.isUserInteractionEnabled = false
        let radius: CGFloat = 52, deviation: CGFloat = 16, steps = 26
        let light = CAGradientLayer()
        light.type = .radial
        light.startPoint = CGPoint(x: 0.5, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 1)
        light.colors = (0...steps).map { i -> CGColor in
            let r = radius * CGFloat(i) / CGFloat(steps)
            return UIColor(white: 1, alpha: i == steps ? 0 : exp(-r * r / (2 * deviation * deviation))).cgColor
        }
        light.locations = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        light.frame = CGRect(x: bounds.width - ChromeStyle.tabCloseCentre - radius, y: bounds.height / 2 - radius,
                             width: 2 * radius, height: 2 * radius)
        box.layer.addSublayer(light)
        addSubview(box)
    }
}

/// A tab on its way out: it stays at the right edge of the tab on its left, goes under the one on
/// its right (cut at that one's edge) and fades.
struct LeavingTab {
    let tab: StripTab
    /// (nil: it stays where it is seen.)
    let left: StripTab?
    let right: StripTab?
    let slide: TabSlide
    /// What cuts it.
    let cut: UIView
}

/// While tabs move, a touch goes here: the tabs' views are already at their last places, so what
/// is under the finger is told from where the tabs are seen.
final class TabTouches: UIView {
    /// What is under a finger that just came down.
    var target: (tab: StripTab, part: StripTab.Part)?
    var onTap: ((StripTab, StripTab.Part) -> Void)?
    private var pressed: (tab: StripTab, part: StripTab.Part, at: CGPoint)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        pressed = target.map { ($0.tab, $0.part, touch.location(in: nil)) }
        target = nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { pressed = nil }
        guard let pressed, let p = touches.first?.location(in: nil),
              hypot(p.x - pressed.at.x, p.y - pressed.at.y) < 24 else { return }
        onTap?(pressed.tab, pressed.part)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { pressed = nil }
}
