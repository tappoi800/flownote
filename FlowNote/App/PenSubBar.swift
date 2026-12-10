import UIKit

/// A sub bar content that lays itself out for the width it is given (narrow windows): the sub
/// bar asks for its full width, then gives it at most that.
protocol SubBarFitting: UIView {
    /// The width with everything shown.
    var fullWidth: CGFloat { get }
    /// Lays itself out for at most `width`; returns the width it uses.
    func fit(width: CGFloat) -> CGFloat
    /// Called when `fullWidth` changes (a colour added or deleted): the sub bar lays out again.
    var onFullWidthChange: (() -> Void)? { get set }
}

/// The pen's sub bar, as Goodnotes (measured on its screenshots, 2 pixels a point): the pen
/// type button, the round options button, a line, the three widths, the colours, and the add
/// colour button. When narrow: the add button goes first, then the colours scroll, and when only
/// three colours are left the three widths become one button (three stacked bars) with a
/// dropdown.
final class PenBarView: UIView, SubBarFitting, UIPopoverPresentationControllerDelegate,
    UIColorPickerViewControllerDelegate, UIEditMenuInteractionDelegate {

    /// The chevron on the pen type button.
    static var penChevronColor: UIColor { ThemeColor.color("pen.chevron", ThemeColor.hex(0x7A6A5E)) }

    /// Positions (points from the bar's left), measured on Goodnotes: the pen type button 45.5
    /// wide, the options circle's centre 67.75, the line at 94, the widths' and colours'
    /// centres 44 apart, the first width 26.25 after the line.
    enum M {
        static let penType = CGSize(width: 46, height: 36)
        static let optionsCentre: CGFloat = 67.75
        static let options: CGFloat = 24
        static let line: CGFloat = 94
        static let lineToFirst: CGFloat = 26.25
        static let pitch: CGFloat = 44
        /// The pen type icon's centre, 15 from the button's left; the chevron's at 34.75, 1 below
        /// the middle.
        static let iconCentre: CGFloat = 15
        static let chevronCentre: CGFloat = 34.75
        /// Width marks: their line thickness is the pen's width (page units) times the tuning
        /// panel's ratio, kept between these.
        static let markThickness: ClosedRange<CGFloat> = 1...6
    }

    private let settings = PenSettings.shared
    /// The view controller popovers are presented from.
    private let presenter: () -> UIViewController?
    var onFullWidthChange: (() -> Void)?

    private let penType = UIButton(type: .custom)
    /// The pen type's icon: the theme's layers (in the pen's colour / their own colours), or an
    /// SF Symbol in the pen's colour.
    private var penLayers: [(view: UIImageView, render: Theme.Render)] = []
    private let penChevron = UIImageView(image: ChromeStyle.barChevron)
    private let options = UIButton(type: .system)
    private let line = UIView()
    private var widthButtons: [WidthSlotButton] = []
    private let stack = WidthStackButton()
    private let colorScroll = UIScrollView()
    private(set) var dots: [ColorDotView] = []
    private let addButton = UIButton(type: .system)
    private let addRing = CAShapeLayer()

    /// The add-colour ring: 20 pt across, 1.5 thick, its dashes (dash : gap = 3 : 2.5) fitted so
    /// the circle divides evenly (no short dash where it closes).
    static let addRingShape: (radius: CGFloat, width: CGFloat, dashes: [CGFloat]) = {
        let width: CGFloat = 1.5
        let radius = 10 - width / 2
        let around = 2 * .pi * radius
        let count = max((around / 5.5).rounded(), 1)
        let period = around / count
        return (radius, width, [period * 3 / 5.5, period * 2.5 / 5.5])
    }()
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)

    // Layout for the width given (`fit`).
    private var collapsed = false
    private var addShown = true
    private var shownColors = 0
    private var extra: CGFloat = 0
    private var scrollToSelected = true

    // The colour picker: the colour being edited (nil: adding one) and its dot, held at its
    // largest while the picker is open.
    private var pickingIndex: Int?
    private var adding = false
    private var heldDot: ColorDotView?
    // Moving an added colour: which, where the finger started, whether it has moved, where to.
    private var drag: (from: Int, startX: CGFloat, moved: Bool, to: Int)?
    private var menuIndex: Int?
    private var shownSelectedColor: Int

    init(presenter: @escaping () -> UIViewController?) {
        self.presenter = presenter
        shownSelectedColor = PenSettings.shared.selectedColor
        super.init(frame: .zero)
        penType.backgroundColor = ChromeStyle.penKind
        penType.layer.cornerRadius = 10
        penType.layer.cornerCurve = .continuous
        penType.accessibilityLabel = "ペンの種類"
        penType.accessibilityIdentifier = "penType"
        penChevron.isUserInteractionEnabled = false
        penType.addSubview(penChevron)
        buildPenIcon()
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changed, object: nil)
        penChevron.tintColor = Self.penChevronColor
        penType.addAction(UIAction { [weak self] _ in self?.openPlaceholder("ペンの種類（準備中）", from: self?.penType) }, for: .touchUpInside)

        options.setImage(ChromeStyle.barChevron, for: .normal)
        options.tintColor = UIColor(white: 0.35, alpha: 1)
        options.backgroundColor = ChromeStyle.optionsButton
        options.layer.cornerRadius = M.options / 2
        options.accessibilityLabel = "ペンの設定"
        options.accessibilityIdentifier = "penOptions"
        options.addAction(UIAction { [weak self] _ in self?.openPlaceholder("ペンの設定（準備中）", from: self?.options) }, for: .touchUpInside)

        line.backgroundColor = ChromeStyle.subBarLine

        for i in 0..<3 {
            let button = WidthSlotButton()
            button.accessibilityIdentifier = "penWidth-\(i)"
            button.accessibilityLabel = ["細い", "普通", "太い"][i]
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let button else { return }
                self?.widthTapped(i, from: button)
            }, for: .touchUpInside)
            widthButtons.append(button)
        }
        stack.accessibilityIdentifier = "penWidthStack"
        stack.accessibilityLabel = "ペンの太さ"
        stack.addAction(UIAction { [weak self] _ in self?.openDropdown() }, for: .touchUpInside)

        colorScroll.showsHorizontalScrollIndicator = false
        colorScroll.scrollsToTop = false
        colorScroll.clipsToBounds = false

        addButton.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .semibold)),
                           for: .normal)
        addButton.tintColor = UIColor(white: 96 / 255, alpha: 1)
        addButton.accessibilityLabel = "色を追加"
        addButton.accessibilityIdentifier = "addColor"
        // A 20 pt ring (outer edge) in the middle of the 28 pt button (the touch area stays).
        let ring = Self.addRingShape
        addRing.path = UIBezierPath(ovalIn: CGRect(x: 14 - ring.radius, y: 14 - ring.radius,
                                                   width: 2 * ring.radius, height: 2 * ring.radius)).cgPath
        addRing.fillColor = UIColor.clear.cgColor
        addRing.strokeColor = UIColor(white: 96 / 255, alpha: 1).cgColor
        addRing.lineWidth = ring.width
        addRing.lineDashPattern = ring.dashes.map { NSNumber(value: Double($0)) }
        addButton.layer.addSublayer(addRing)
        addButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.openPicker(editing: nil, from: self.addButton)
        }, for: .touchUpInside)

        let parts: [UIView] = [penType, options, line] + widthButtons.map { $0 as UIView } + [stack, colorScroll, addButton]
        parts.forEach(addSubview)
        addInteraction(editMenu)
        reload(animated: false)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: PenSettings.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: ChromeStyle.penIconRatioChanged, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func settingsChanged() { reload(animated: window != nil) }

    /// Shows the settings (the widths, their styles, the colours and which are selected).
    private func buildPenIcon() {
        penLayers.forEach { $0.view.removeFromSuperview() }
        penLayers = Theme.shared.layers("pen-type", size: CGSize(width: 24, height: 24)).map { layer in
            let view = UIImageView(image: layer.image)
            view.contentMode = .center
            view.isUserInteractionEnabled = false
            penType.insertSubview(view, belowSubview: penChevron)
            return (view, layer.render)
        }
        tintPenIcon()
        setNeedsLayout()
    }

    private func tintPenIcon() {
        for layer in penLayers {
            layer.view.tintColor = layer.render == .accent ? settings.color.uiColor : UIColor(white: 0.2, alpha: 1)
        }
    }

    /// A theme was read in or taken away: the pen type's icon and the chevrons again.
    @objc private func themeChanged() {
        buildPenIcon()
        penChevron.image = ChromeStyle.barChevron
        options.setImage(ChromeStyle.barChevron, for: .normal)
    }

    private func reload(animated: Bool) {
        for (i, button) in widthButtons.enumerated() {
            button.configure(slot: settings.slots[i], selected: i == settings.selectedSlot)
        }
        stack.selectedIndex = settings.selectedSlot
        tintPenIcon()
        if dots.count != settings.colors.count {
            // A colour added or deleted: the dots are made again.
            dots.forEach { $0.removeFromSuperview() }
            dots = settings.colors.indices.map { makeDot($0) }
            dots.forEach(colorScroll.addSubview)
            shownSelectedColor = settings.selectedColor
            scrollToSelected = true
            onFullWidthChange?()
            setNeedsLayout()
        }
        for (i, dot) in dots.enumerated() {
            dot.color = settings.colors[i].uiColor
            dot.setChosen(i == settings.selectedColor, animated: animated)
        }
        if shownSelectedColor != settings.selectedColor {
            shownSelectedColor = settings.selectedColor
            scrollToSelected = true
            setNeedsLayout()
        }
    }

    private func makeDot(_ index: Int) -> ColorDotView {
        let dot = ColorDotView()
        dot.accessibilityIdentifier = "penColor-\(index)"
        dot.setChosen(index == settings.selectedColor, animated: false)
        dot.onTap = { [weak self, weak dot] in
            guard let self, let dot, let i = self.dots.firstIndex(of: dot) else { return }
            if i == self.settings.selectedColor {
                // The selected colour again: its picker (the dot stays large while it is open).
                self.openPicker(editing: i, from: dot)
            } else {
                self.settings.selectColor(i)
            }
        }
        if index >= settings.addedColorsStart {
            // An added colour: hold it to move it among the added ones, or (without moving) to
            // delete it.
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(colorHeld(_:)))
            hold.minimumPressDuration = 0.45
            dot.addGestureRecognizer(hold)
        }
        return dot
    }

    /// The width marks' line thickness for a pen width (page units).
    static func markThickness(_ width: Float) -> CGFloat {
        let t = CGFloat(width) * ChromeStyle.penIconRatio
        return min(max(t, M.markThickness.lowerBound), M.markThickness.upperBound)
    }

    // MARK: Layout

    private var colorsLeft: CGFloat { M.line + extra + M.lineToFirst - M.pitch / 2 + (collapsed ? M.pitch : 3 * M.pitch) }

    var fullWidth: CGFloat {
        M.line + M.lineToFirst - M.pitch / 2 + 3 * M.pitch + CGFloat(dots.count + 1) * M.pitch
    }

    func fit(width: CGFloat) -> CGFloat {
        let n = dots.count
        let pitch = M.pitch
        let expandedLeft = M.line + M.lineToFirst - pitch / 2 + 3 * pitch
        let collapsedLeft = expandedLeft - 2 * pitch
        let used: CGFloat
        let old = (collapsed, addShown, shownColors, extra)
        if width >= fullWidth {
            (collapsed, addShown, shownColors, extra) = (false, true, n, 0)
            used = fullWidth
        } else if width >= fullWidth - pitch {
            (collapsed, addShown, shownColors, extra) = (false, false, n, 0)
            used = fullWidth - pitch
        } else {
            // The colours scroll; the space left over (less than one colour) goes before the
            // line, as Goodnotes.
            let k = Int(floor((width - expandedLeft) / pitch))
            if k >= 3 {
                (collapsed, addShown, shownColors) = (false, false, min(k, n))
                extra = max(0, width - expandedLeft - CGFloat(shownColors) * pitch)
            } else {
                let k = max(1, min(n, Int(floor((width - collapsedLeft) / pitch))))
                (collapsed, addShown, shownColors) = (true, false, k)
                extra = max(0, width - collapsedLeft - CGFloat(k) * pitch)
            }
            used = (collapsed ? collapsedLeft : expandedLeft) + extra + CGFloat(shownColors) * pitch
        }
        if old != (collapsed, addShown, shownColors, extra) {
            scrollToSelected = true
            setNeedsLayout()
        }
        return used
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard drag?.moved != true else { return }
        let cy = bounds.midY
        let pitch = M.pitch
        penType.frame = CGRect(x: 0, y: cy - M.penType.height / 2, width: M.penType.width, height: M.penType.height)
        // The icon is 24 x 24; its pen's centre is at (11.9, 12) in it.
        for layer in penLayers {
            layer.view.frame = CGRect(x: M.iconCentre - 11.9, y: (M.penType.height - 24) / 2, width: 24, height: 24)
        }
        penChevron.sizeToFit()
        penChevron.center = CGPoint(x: M.chevronCentre, y: M.penType.height / 2 + 1)
        options.frame = CGRect(x: M.optionsCentre - M.options / 2, y: cy - M.options / 2, width: M.options, height: M.options)
        let lineX = M.line + extra
        line.frame = CGRect(x: lineX - 0.25, y: cy - 12, width: 0.5, height: 24)
        let first = lineX + M.lineToFirst
        let box = ChromeStyle.widthBox
        for (i, button) in widthButtons.enumerated() {
            button.isHidden = collapsed
            button.frame = CGRect(x: first + CGFloat(i) * pitch - box / 2, y: cy - box / 2, width: box, height: box)
        }
        stack.isHidden = !collapsed
        stack.frame = CGRect(x: first - box / 2, y: cy - box / 2, width: box, height: box)
        let scrolls = shownColors < dots.count
        colorScroll.clipsToBounds = scrolls
        colorScroll.frame = CGRect(x: colorsLeft, y: 0, width: CGFloat(shownColors) * pitch, height: bounds.height)
        colorScroll.contentSize = CGSize(width: CGFloat(dots.count) * pitch, height: bounds.height)
        for (i, dot) in dots.enumerated() {
            dot.transform = .identity
            dot.frame = CGRect(x: CGFloat(i) * pitch, y: 0, width: pitch, height: bounds.height)
        }
        addButton.isHidden = !addShown
        addButton.frame = CGRect(x: colorScroll.frame.maxX + pitch / 2 - 14, y: cy - 14, width: 28, height: 28)
        if scrollToSelected {
            scrollToSelected = false
            if scrolls, dots.indices.contains(settings.selectedColor) {
                let target = dots[settings.selectedColor].frame
                colorScroll.scrollRectToVisible(target, animated: window != nil)
            } else {
                colorScroll.contentOffset = .zero
            }
        }
    }

    // MARK: Widths

    private func widthTapped(_ index: Int, from button: UIView) {
        if index == settings.selectedSlot {
            openStrokeSettings(from: button)
        } else {
            settings.selectSlot(index)
        }
    }

    /// Narrow: the three widths in a dropdown under the stacked bars. The selected one tapped
    /// again opens the stroke settings.
    private func openDropdown() {
        let dropdown = WidthDropdownViewController(settings: settings)
        dropdown.onTap = { [weak self, weak dropdown] i in
            guard let self else { return }
            if i == self.settings.selectedSlot {
                dropdown?.dismiss(animated: true) { [weak self] in
                    guard let self else { return }
                    self.openStrokeSettings(from: self.stack)
                }
            } else {
                self.settings.selectSlot(i)
            }
        }
        present(dropdown, from: stack)
    }

    func openStrokeSettings(from source: UIView) {
        present(StrokeSettingsViewController(settings: settings), from: source)
    }

    private func openPlaceholder(_ title: String, from source: UIView?) {
        guard let source else { return }
        present(PlaceholderViewController(title: title), from: source)
    }

    /// Every bubble from the pen bar (the colour editor, the pen's menus, stroke settings): the
    /// shared bubble's way in and out (`Bubble`).
    private func present(_ controller: UIViewController, from source: UIView) {
        guard let presenter = presenter() else { return }
        Bubble.present(controller, from: source, by: presenter, color: ChromeStyle.popover, delegate: self)
    }

    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController is ColorPickerBubble { pickerClosed() }
    }

    // MARK: Colours

    /// The system colour picker in a popover: editing a colour (`index`) or adding one (nil).
    func openPicker(editing index: Int?, from source: UIView) {
        guard let presenter = presenter(), presenter.presentedViewController == nil else { return }
        let picker = ClosingColorPicker()
        // The dot goes back the moment the picker starts closing (not after it has gone).
        // (Only the dot: a last colour may still come until the picker has gone.)
        picker.onClosing = { [weak self] in
            self?.heldDot?.holdAtPeak = false
            self?.heldDot = nil
        }
        picker.supportsAlpha = false
        picker.selectedColor = (index.map { settings.colors[$0] } ?? settings.color).uiColor
        picker.delegate = self
        pickingIndex = index
        adding = index == nil
        heldDot = index.map { dots[$0] }
        heldDot?.holdAtPeak = true
        present(ColorPickerBubble(picker), from: source)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        let rgb = SIMD3<Float>(rgbOf: color)
        if let i = pickingIndex {
            settings.setColor(i, to: rgb)
        } else if adding {
            // The first colour picked is added (and selected); the next ones change it.
            pickingIndex = settings.addColor(rgb)
        }
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        // Its own close button: the bubble around it closes too.
        if let bubble = viewController.parent, bubble.presentingViewController != nil, !bubble.isBeingDismissed {
            bubble.dismiss(animated: true)
        }
        pickerClosed()
    }

    private func pickerClosed() {
        heldDot?.holdAtPeak = false
        heldDot = nil
        pickingIndex = nil
        adding = false
    }

    /// An added colour held: moved among the added ones, or (not moved) its menu (delete).
    @objc private func colorHeld(_ gesture: UILongPressGestureRecognizer) {
        guard let dot = gesture.view as? ColorDotView, let index = dots.firstIndex(of: dot) else { return }
        let x = gesture.location(in: colorScroll).x
        let pitch = M.pitch
        let added = settings.addedColorsStart..<dots.count
        switch gesture.state {
        case .began:
            drag = (index, x, false, index)
            colorScroll.bringSubviewToFront(dot)
            UIView.animate(withDuration: 0.15) { dot.transform = CGAffineTransform(scaleX: 1.15, y: 1.15) }
        case .changed:
            guard var d = drag else { return }
            if !d.moved, abs(x - d.startX) > 6 { d.moved = true }
            guard d.moved else { drag = d; return }
            let centre = (CGFloat(d.from) + 0.5) * pitch + (x - d.startX)
            let lowest = (CGFloat(added.lowerBound) + 0.5) * pitch, highest = (CGFloat(added.upperBound - 1) + 0.5) * pitch
            dot.center.x = min(max(centre, lowest), highest)
            let to = min(max(Int((dot.center.x / pitch).rounded(.down)), added.lowerBound), added.upperBound - 1)
            if to != d.to {
                d.to = to
                let from = d.from
                UIView.animate(withDuration: 0.2) {
                    for (i, other) in self.dots.enumerated() where other !== dot {
                        var slot = i
                        if from < to, i > from, i <= to { slot = i - 1 }
                        if to < from, i >= to, i < from { slot = i + 1 }
                        other.center.x = (CGFloat(slot) + 0.5) * pitch
                    }
                }
            }
            drag = d
        case .ended:
            guard let d = drag else { return }
            drag = nil
            if d.moved {
                settings.moveColor(from: d.from, to: d.to)
                UIView.animate(withDuration: 0.2) {
                    self.setNeedsLayout()
                    self.layoutIfNeeded()
                }
            } else {
                UIView.animate(withDuration: 0.15) { dot.transform = .identity }
                menuIndex = index
                let point = convert(CGPoint(x: dot.bounds.midX, y: dot.bounds.midY - 14), from: dot)
                editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
            }
        default:
            drag = nil
            UIView.animate(withDuration: 0.2) {
                self.setNeedsLayout()
                self.layoutIfNeeded()
            }
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let index = menuIndex else { return nil }
        return UIMenu(children: [UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.settings.deleteColor(index)
        }])
    }

    // MARK: CI

    /// CI: a colour dot pressed and let go (as a quick tap), to record the animation.
    func demoTap(color index: Int) {
        guard dots.indices.contains(index) else { return }
        let dot = dots[index]
        dot.pressBegan()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { dot.pressEnded(inside: true) }
    }

    func demoOpenStrokeSettings(height: CGFloat? = nil) {
        openStrokeSettings(from: collapsed ? stack : widthButtons[settings.selectedSlot])
        guard let height, let shown = presenter()?.presentedViewController as? ScrollingPopoverController else { return }
        shown.preferredContentSize = CGSize(width: shown.designSize.width, height: height)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { shown.demoScrollToEnd() }
    }
    func demoOpenDropdown() { openDropdown() }
    /// CI: all three widths shown as the thickest mark of a style (look only; nothing is kept,
    /// and the next reload shows the settings again).
    func demoThickest(_ style: LineStyle) {
        for (i, button) in widthButtons.enumerated() {
            button.configure(slot: PenSlot(width: 1000, style: style), selected: i == settings.selectedSlot)
        }
    }
    func demoOpenPicker() { openPicker(editing: settings.selectedColor, from: dots[settings.selectedColor]) }
}

/// The colour picker, telling when it starts closing (Done, or a tap outside): the delegate's
/// calls come only once it has gone.
final class ClosingColorPicker: UIColorPickerViewController {
    var onClosing: (() -> Void)?
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        onClosing?()
        onClosing = nil
    }
}

/// The colour picker inside a bubble of ours. (Presented itself, the system's picker never
/// showed with the bubbles' own way in: it is drawn by another process, and appears only through
/// the system's own presentation. Inside a controller of ours it moves as every other bubble.)
final class ColorPickerBubble: UIViewController {
    let picker: UIColorPickerViewController
    /// Its size before the picker has told its own (as measured in build 64).
    static let defaultSize = CGSize(width: 375, height: 520)

    init(_ picker: UIColorPickerViewController) {
        self.picker = picker
        super.init(nibName: nil, bundle: nil)
        let size = picker.preferredContentSize
        preferredContentSize = size.width > 0 && size.height > 0 ? size : Self.defaultSize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(picker)
        picker.view.frame = view.bounds
        picker.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(picker.view)
        picker.didMove(toParent: self)
    }

    override func preferredContentSizeDidChange(forChildContentContainer container: UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        let size = container.preferredContentSize
        if size.width > 0, size.height > 0 { preferredContentSize = size }
    }
}

// MARK: - Colour dot

/// A colour, as Goodnotes: a dot 20 across; the selected one in a grey ring 30 across with a
/// white chevron (growing and shrinking with the dot). Pressed, it grows to its largest (ring
/// 40, dot 28) in 0.2 s, moving most at once and slowing to a stop; let go, it stays there 0.03 s and goes back in 0.23 s (slowing down). A quick tap
/// still grows all the way first; held, it stays large. The colour is chosen when the finger
/// lifts. The colour no longer selected loses its ring a moment later (0.04 s, in 0.16 s).
final class ColorDotView: UIControl {
    /// A theme was read in or taken away: the chevron again.
    @objc private func themeChanged() {
        chevron.image = ChromeStyle.dotChevron
        chevron.sizeToFit()
        setNeedsLayout()
    }

    static let peak = (ring: CGFloat(40), dot: CGFloat(28))
    static let selected = (ring: CGFloat(30), dot: CGFloat(20))
    static let plain = (ring: CGFloat(20), dot: CGFloat(20))
    static let growTime: TimeInterval = 0.2
    static let holdTime: TimeInterval = 0.03
    static let shrinkTime: TimeInterval = 0.23

    private let ring = UIView()
    private let dot = UIView()
    private let chevron = UIImageView(image: ChromeStyle.dotChevron)
    private(set) var chosen = false
    private var pressed = false
    private var pressStart: CFTimeInterval = 0
    private var animator: UIViewPropertyAnimator?
    private var pending: DispatchWorkItem?
    var onTap: (() -> Void)?
    var color: UIColor = .black { didSet { dot.backgroundColor = rainbow ? .clear : color } }
    /// Several colours at once (a lasso selection): the rainbow (`RainbowDot`) instead of `color`.
    var rainbow = false {
        didSet {
            guard rainbow != oldValue else { return }
            if rainbow, rainbowLayer.contents == nil { rainbowLayer.contents = RainbowDot.dot.cgImage }
            rainbowLayer.isHidden = !rainbow
            dot.backgroundColor = rainbow ? .clear : color
        }
    }
    private let rainbowLayer = CALayer()
    /// Held at its largest (its colour picker is open); let go, it goes back.
    var holdAtPeak = false {
        didSet { if oldValue, !holdAtPeak { settle(after: 0) } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        ring.backgroundColor = ChromeStyle.colorRing
        ring.bounds = CGRect(x: 0, y: 0, width: Self.peak.ring, height: Self.peak.ring)
        ring.layer.cornerRadius = Self.peak.ring / 2
        dot.bounds = CGRect(x: 0, y: 0, width: Self.peak.dot, height: Self.peak.dot)
        dot.layer.cornerRadius = Self.peak.dot / 2
        rainbowLayer.frame = dot.bounds
        rainbowLayer.contentsScale = UIScreen.main.scale
        rainbowLayer.cornerRadius = Self.peak.dot / 2
        rainbowLayer.masksToBounds = true
        rainbowLayer.isHidden = true
        dot.layer.addSublayer(rainbowLayer)
        // A faint shadow, as Goodnotes.
        for (v, opacity) in [(ring, Float(0.12)), (dot, Float(0.2))] {
            v.isUserInteractionEnabled = false
            v.layer.shadowColor = UIColor.black.cgColor
            v.layer.shadowOpacity = opacity
            v.layer.shadowRadius = 1.5
            v.layer.shadowOffset = CGSize(width: 0, height: 0.5)
            v.layer.shadowPath = UIBezierPath(ovalIn: v.bounds).cgPath
            addSubview(v)
        }
        chevron.tintColor = .white
        chevron.isUserInteractionEnabled = false
        chevron.isHidden = true
        addSubview(chevron)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changed, object: nil)
        apply(Self.plain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        ring.center = c
        dot.center = c
        chevron.center = CGPoint(x: c.x, y: c.y + 1)
    }

    private var rest: (ring: CGFloat, dot: CGFloat) { chosen ? Self.selected : Self.plain }

    /// Stops the running size animation where it is (shown size kept).
    private func stopAnimator() {
        if let animator, animator.state == .active { animator.stopAnimation(true) }
        animator = nil
    }

    private func apply(_ size: (ring: CGFloat, dot: CGFloat)) {
        ring.transform = CGAffineTransform(scaleX: size.ring / Self.peak.ring, y: size.ring / Self.peak.ring)
        dot.transform = CGAffineTransform(scaleX: size.dot / Self.peak.dot, y: size.dot / Self.peak.dot)
        // The chevron (drawn for a dot of 20) with the dot, about the dot's centre.
        let k = size.dot / Self.selected.dot
        chevron.transform = CGAffineTransform(translationX: 0, y: -1).scaledBy(x: k, y: k).translatedBy(x: 0, y: 1)
    }

    /// Selected or not (the chevron at once; the ring grows or shrinks).
    func setChosen(_ on: Bool, animated: Bool) {
        guard on != chosen else { return }
        chosen = on
        chevron.isHidden = !on
        // While pressed or held large, letting go settles it.
        guard !pressed, !holdAtPeak else { return }
        pending?.cancel()
        guard animated, window != nil else {
            stopAnimator()
            apply(rest)
            return
        }
        let target = rest
        let delay: TimeInterval = on ? 0 : 0.04
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.pressed, !self.holdAtPeak else { return }
            self.stopAnimator()
            let animator = UIViewPropertyAnimator(duration: on ? Self.shrinkTime : 0.16, curve: .easeOut) { self.apply(target) }
            animator.startAnimation()
            self.animator = animator
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        pressBegan()
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        let inside = touch.map { bounds.insetBy(dx: -8, dy: -8).contains($0.location(in: self)) } ?? false
        pressEnded(inside: inside)
    }

    override func cancelTracking(with event: UIEvent?) {
        pressed = false
        settle(after: 0)
    }

    func pressBegan() {
        pending?.cancel()
        stopAnimator()
        pressed = true
        pressStart = CACurrentMediaTime()
        // Fast from the touch, slowing to a stop.
        let timing = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.1, y: 0.8), controlPoint2: CGPoint(x: 0.3, y: 1))
        let animator = UIViewPropertyAnimator(duration: Self.growTime, timingParameters: timing)
        animator.addAnimations { [weak self] in self?.apply(Self.peak) }
        animator.startAnimation()
        self.animator = animator
    }

    func pressEnded(inside: Bool) {
        // Chosen (or its picker opened) while still pressed: then it settles to its new size.
        if inside { onTap?() }
        pressed = false
        guard inside else { return settle(after: 0) }
        let grown = CACurrentMediaTime() - pressStart
        settle(after: max(0, Self.growTime - grown) + Self.holdTime)
    }

    /// Back to its size at rest after `wait` (unless pressed again or held large meanwhile).
    private func settle(after wait: TimeInterval) {
        pending?.cancel()
        guard !holdAtPeak else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.pressed, !self.holdAtPeak else { return }
            self.stopAnimator()
            let target = self.rest
            let animator = UIViewPropertyAnimator(duration: Self.shrinkTime, curve: .easeOut) { self.apply(target) }
            animator.startAnimation()
            self.animator = animator
        }
        pending = work
        if wait > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
        } else {
            work.perform()
        }
    }
}

// MARK: - Widths

/// One of the three widths: a line 17 long, as thick as the pen's width (times the tuning
/// panel's ratio, kept between 1 and 6), dashed or dotted as that width's line style; the
/// selected one on a grey rounded box 37 across.
final class WidthSlotButton: UIControl {
    private let mark = CAShapeLayer()
    private var thickness: CGFloat = 1
    private var style = LineStyle.solid

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        mark.strokeColor = ChromeStyle.widthMark.cgColor
        mark.fillColor = nil
        mark.lineCap = .round
        layer.addSublayer(mark)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(slot: PenSlot, selected: Bool) {
        thickness = PenBarView.markThickness(slot.width)
        style = slot.style
        isSelected = selected
        backgroundColor = selected ? ChromeStyle.selectedBox : .clear
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.frame = bounds
        let drawn = Self.mark(style, thickness: thickness, in: bounds)
        mark.path = drawn.path
        mark.lineWidth = drawn.width
        mark.lineDashPattern = nil
        CATransaction.commit()
    }

    /// Smallest gap between dots (and between dashes) in the mark when it is crowded.
    static let minGap: CGFloat = 1.5
    static let dashMinGap: CGFloat = 2.5
    static let dashLength: CGFloat = 1.75

    /// The mark: a line `ChromeStyle.widthMarkLength` long (round ends included) across the
    /// middle; dashed and dotted ones as separate pieces (`pieces`), so none can go missing.
    static func mark(_ style: LineStyle, thickness t: CGFloat, in bounds: CGRect) -> (path: CGPath, width: CGFloat) {
        let L = ChromeStyle.widthMarkLength
        let left = bounds.midX - L / 2
        let path = UIBezierPath()
        guard let p = pieces(style, thickness: t, length: L) else {
            path.move(to: CGPoint(x: left + t / 2, y: bounds.midY))
            path.addLine(to: CGPoint(x: left + L - t / 2, y: bounds.midY))
            return (path.cgPath, t)
        }
        for i in 0..<p.count {
            let start = left + CGFloat(i) * (p.piece + p.gap)
            // Round ends add half the width at each end; a dot is a piece of length almost 0.
            let a = start + p.width / 2, b = max(start + p.piece - p.width / 2, a + 0.01)
            path.move(to: CGPoint(x: a, y: bounds.midY))
            path.addLine(to: CGPoint(x: b, y: bounds.midY))
        }
        return (path.cgPath, p.width)
    }

    /// The mark's pieces (the icon only; strokes keep `LineStyle.pattern`), as seen (round ends
    /// included): n pieces and n - 1 equal gaps fill `length` exactly, a dash or a dot at each
    /// end. Dashed: 3 dashes (dash : gap = 3 : 2, a dash never shorter than the thickness), 2 when
    /// the gaps would be narrower than the line is thick. Dotted: 4 dots, 3 when crowded the same
    /// way. Never fewer: when even those do not fit, the gaps narrow (to `minGap`, `dashMinGap`)
    /// and the pieces (and the line drawing them) get thinner; a dash stays at least
    /// `dashLength` times as long as it is thick. Nil for a solid line.
    static func pieces(_ style: LineStyle, thickness t: CGFloat,
                       length L: CGFloat) -> (count: Int, piece: CGFloat, gap: CGFloat, width: CGFloat)? {
        func split(_ count: Int) -> (count: Int, piece: CGFloat, gap: CGFloat, width: CGFloat) {
            let n = CGFloat(count)
            if style == .dotted {
                var piece = t, gap = (L - n * piece) / (n - 1)
                if gap < minGap {
                    gap = minGap
                    piece = (L - (n - 1) * gap) / n
                }
                return (count, piece, gap, min(t, piece))
            }
            // A dash stays a dash: at least `dashLength` times as long as it is thick.
            var piece = max(3 * L / (5 * n - 2), dashLength * t), width = t
            var gap = (L - n * piece) / (n - 1)
            if gap < dashMinGap {
                gap = dashMinGap
                piece = (L - (n - 1) * gap) / n
                width = min(t, piece / dashLength)
            }
            return (count, piece, gap, width)
        }
        let (many, few) = style == .dotted ? (4, 3) : (3, 2)
        switch style {
        case .solid: return nil
        case .dashed, .dotted:
            let first = split(many)
            return first.gap < t || first.width < t ? split(few) : first
        }
    }
}

/// Narrow: the three widths as one button, three stacked bars (2, 4.75 and 7.75 thick, 16
/// long, as Goodnotes), the selected one black, the others light grey.
final class WidthStackButton: UIControl {
    private let bars = [CALayer(), CALayer(), CALayer()]
    var selectedIndex = 0 { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        bars.forEach(layer.addSublayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let heights: [CGFloat] = [2, 4.75, 7.75]
        let gap: CGFloat = 3.75
        var y = bounds.midY - (heights.reduce(0, +) + 2 * gap) / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.frame = CGRect(x: bounds.midX - 8, y: y, width: 16, height: heights[i])
            bar.cornerRadius = heights[i] / 2
            bar.backgroundColor = (i == selectedIndex ? UIColor.black : ChromeStyle.selectedBox).cgColor
            y += heights[i] + gap
        }
        CATransaction.commit()
    }
}

/// Narrow: the dropdown under the stacked bars, the three widths one under another.
/// A popover's contents, laid out for `designSize` inside a scroll view under the popover's
/// arrow: when the window leaves less room than that (a short or narrow window, landscape),
/// the popover is as large as fits and the contents scroll, all of them still reachable.
class ScrollingPopoverController: UIViewController {
    let content = UIView()
    private let scroll = PopoverScrollView()
    let designSize: CGSize

    init(designSize: CGSize) {
        self.designSize = designSize
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = designSize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ChromeStyle.popover
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.delaysContentTouches = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.accessibilityIdentifier = "popoverScroll"
        view.addSubview(scroll)
        scroll.addSubview(content)
    }

    /// The visible area (under the arrow) and the contents' size in it.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds.inset(by: view.safeAreaInsets)
        let size = Self.contentSize(design: designSize, visible: scroll.bounds.size)
        if content.frame.size != size {
            content.frame = CGRect(origin: .zero, size: size)
            scroll.contentSize = size
        }
        layoutContent(in: content.bounds)
    }

    /// The contents are at least their designed size and fill what is shown.
    static func contentSize(design: CGSize, visible: CGSize) -> CGSize {
        CGSize(width: max(design.width, visible.width), height: max(design.height, visible.height))
    }

    /// Whether the contents scroll (shown smaller than designed).
    var scrolls: Bool { scroll.contentSize.height > scroll.bounds.height + 0.5 || scroll.contentSize.width > scroll.bounds.width + 0.5 }

    func layoutContent(in bounds: CGRect) {}

    /// CI: scrolled to the end (the slider shown).
    func demoScrollToEnd() {
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)), animated: false)
    }
}

/// Scrolls also when dragged from a button (not from the slider, which keeps its drag).
private final class PopoverScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { !(view is TaperedSlider) }
}

final class WidthDropdownViewController: ScrollingPopoverController {
    private let settings: PenSettings
    private var buttons: [WidthSlotButton] = []
    var onTap: ((Int) -> Void)?

    init(settings: PenSettings) {
        self.settings = settings
        super.init(designSize: CGSize(width: 60, height: 3 * ChromeStyle.pitch + 16))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        for i in 0..<3 {
            let button = WidthSlotButton()
            button.accessibilityIdentifier = "penWidthMenu-\(i)"
            button.addAction(UIAction { [weak self] _ in self?.onTap?(i) }, for: .touchUpInside)
            content.addSubview(button)
            buttons.append(button)
        }
        update()
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: PenSettings.changed, object: nil)
    }

    @objc private func update() {
        for (i, button) in buttons.enumerated() {
            button.configure(slot: settings.slots[i], selected: i == settings.selectedSlot)
        }
    }

    override func layoutContent(in bounds: CGRect) {
        let box = ChromeStyle.widthBox
        let top: CGFloat = 8
        for (i, button) in buttons.enumerated() {
            button.frame = CGRect(x: bounds.midX - box / 2, y: top + CGFloat(i) * ChromeStyle.pitch + (ChromeStyle.pitch - box) / 2,
                                  width: box, height: box)
        }
    }
}

// MARK: - Stroke settings

/// The selected width's stroke settings, as Goodnotes (about 320 x 280): a round adjust button
/// (look only) and the title; solid / dashed / dotted, the selected one on a white card; the
/// pen's width in millimetres with a slider that gets thicker to the right.
final class StrokeSettingsViewController: ScrollingPopoverController {
    private let settings: PenSettings
    private let adjust = UIButton(type: .custom)
    private let titleLabel = UILabel()
    private var cards: [UIControl] = []
    private let widthTitle = UILabel()
    private let widthValue = UILabel()
    private let slider = TaperedSlider()

    init(settings: PenSettings) {
        self.settings = settings
        super.init(designSize: CGSize(width: 320, height: 280))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        adjust.backgroundColor = .white
        adjust.layer.cornerRadius = 22
        adjust.layer.shadowColor = UIColor.black.cgColor
        adjust.layer.shadowOpacity = 0.12
        adjust.layer.shadowRadius = 3
        adjust.layer.shadowOffset = CGSize(width: 0, height: 1)
        adjust.setImage(UIImage(systemName: "switch.2", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
                        for: .normal)
        adjust.tintColor = .black
        adjust.accessibilityLabel = "調整"
        titleLabel.text = "ストローク設定"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        for style in LineStyle.allCases {
            let card = StyleCard(style: style)
            card.accessibilityIdentifier = "lineStyle-\(style.rawValue)"
            card.addAction(UIAction { [weak self] _ in self?.settings.setStyle(style) }, for: .touchUpInside)
            cards.append(card)
        }
        widthTitle.text = "ペンの太さ"
        widthTitle.font = .systemFont(ofSize: 15)
        widthTitle.textColor = UIColor(white: 150 / 255, alpha: 1)
        widthValue.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        slider.range = PenSettings.millimetreRange
        slider.step = PenSettings.millimetreStep
        slider.accessibilityIdentifier = "strokeWidth"
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.settings.setWidth(PenSettings.width(millimetres: self.slider.value))
        }, for: .valueChanged)
        let parts: [UIView] = [adjust, titleLabel] + cards.map { $0 as UIView } + [widthTitle, widthValue, slider]
        parts.forEach(content.addSubview)
        update()
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: PenSettings.changed, object: nil)
    }

    @objc private func update() {
        for (i, card) in cards.enumerated() { card.isSelected = settings.style.rawValue == i }
        widthValue.text = PenSettings.millimetreText(settings.width)
        if !slider.isTracking { slider.value = PenSettings.millimetres(settings.width) }
    }

    override func layoutContent(in bounds: CGRect) {
        // Positions measured on Goodnotes (from the popover's top left, under its arrow).
        let top: CGFloat = 0
        let w = bounds.width
        adjust.frame = CGRect(x: 31.5 - 22, y: top + 31 - 22, width: 44, height: 44)
        titleLabel.frame = CGRect(x: 60, y: top + 31 - 12, width: w - 120, height: 24)
        for (i, card) in cards.enumerated() {
            let cx = w / 2 + CGFloat(i - 1) * 98.75
            card.frame = CGRect(x: cx - 41.5, y: top + 76.5, width: 83, height: 93.5)
        }
        widthTitle.frame = CGRect(x: 27.5, y: top + 207.5 - 10, width: 200, height: 20)
        widthValue.frame = CGRect(x: 31, y: top + 246.5 - 10, width: 76, height: 20)
        slider.frame = CGRect(x: 110, y: top + 246.5 - 22, width: w - 110 - 22.5, height: 44)
    }
}

/// A line style's card: a blue preview of the line and its name; selected, a white card.
final class StyleCard: UIControl {
    /// The line drawn in the card to show its style.
    static var previewColor: UIColor { ThemeColor.color("pen.preview", ThemeColor.hex(0xD9771E)) }
    private let preview = CAShapeLayer()
    private let label = UILabel()
    override var isSelected: Bool { didSet { backgroundColor = isSelected ? .white : .clear } }

    init(style: LineStyle) {
        super.init(frame: .zero)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        label.text = style.title
        label.font = .systemFont(ofSize: 15)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        addSubview(label)
        preview.strokeColor = Self.previewColor.cgColor
        preview.lineWidth = 1.5
        // Within 16.5: three dashes, or five dots.
        switch style {
        case .solid: break
        case .dashed: preview.lineDashPattern = [4.5, 1.5]
        case .dotted:
            preview.lineCap = .round
            preview.lineDashPattern = [0.001, 3.75]
        }
        layer.addSublayer(preview)
        accessibilityLabel = style.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The line at 33.5 from the card's top, the name's centre at 70.
        let dotted = preview.lineCap == .round
        let inset: CGFloat = dotted ? 0.75 : 0
        let path = UIBezierPath()
        path.move(to: CGPoint(x: bounds.midX - 8.25 + inset, y: 33.5))
        path.addLine(to: CGPoint(x: bounds.midX + 8.25 - inset, y: 33.5))
        preview.path = path.cgPath
        label.frame = CGRect(x: 0, y: 70 - 10, width: bounds.width, height: 20)
    }
}

/// The width slider: a black wedge from thin (left) to thick (right, round end), a white knob
/// with a dot. Its value moves in steps.
final class TaperedSlider: UIControl {
    var range: ClosedRange<Float> = 0...1
    var step: Float = 0.05
    var value: Float = 0 { didSet { setNeedsLayout() } }
    private let wedge = CAShapeLayer()
    private let knob = UIView()
    private let knobDot = UIView()
    static let knobSize: CGFloat = 28

    override init(frame: CGRect) {
        super.init(frame: frame)
        wedge.fillColor = UIColor.black.cgColor
        layer.addSublayer(wedge)
        knob.backgroundColor = .white
        knob.layer.cornerRadius = Self.knobSize / 2
        knob.layer.shadowColor = UIColor.black.cgColor
        knob.layer.shadowOpacity = 0.2
        knob.layer.shadowRadius = 3
        knob.layer.shadowOffset = CGSize(width: 0, height: 1)
        knob.isUserInteractionEnabled = false
        knobDot.backgroundColor = .black
        knobDot.layer.cornerRadius = 2
        knobDot.frame = CGRect(x: Self.knobSize / 2 - 2, y: Self.knobSize / 2 - 2, width: 4, height: 4)
        knob.addSubview(knobDot)
        addSubview(knob)
        accessibilityTraits = .adjustable
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var fraction: CGFloat {
        CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound)).clamped
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cy = bounds.midY
        let thick: CGFloat = 9, thin: CGFloat = 1
        let right = bounds.width - thick / 2
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: cy - thin / 2))
        path.addLine(to: CGPoint(x: right, y: cy - thick / 2))
        path.addArc(withCenter: CGPoint(x: right, y: cy), radius: thick / 2, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: 0, y: cy + thin / 2))
        path.close()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wedge.path = path.cgPath
        CATransaction.commit()
        let x = Self.knobSize / 2 + fraction * (bounds.width - Self.knobSize)
        knob.bounds = CGRect(x: 0, y: 0, width: Self.knobSize, height: Self.knobSize)
        knob.center = CGPoint(x: x, y: cy)
        accessibilityValue = String(format: "%.2f mm", value)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        move(to: touch)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        move(to: touch)
        return true
    }

    private func move(to touch: UITouch) {
        let usable = max(1, bounds.width - Self.knobSize)
        let f = Float(((touch.location(in: self).x - Self.knobSize / 2) / usable).clamped)
        var v = range.lowerBound + f * (range.upperBound - range.lowerBound)
        v = (v / step).rounded() * step
        v = min(max(v, range.lowerBound), range.upperBound)
        guard v != value else { return }
        value = v
        sendActions(for: .valueChanged)
    }

    override func accessibilityIncrement() {
        value = min(range.upperBound, value + step)
        sendActions(for: .valueChanged)
    }

    override func accessibilityDecrement() {
        value = max(range.lowerBound, value - step)
        sendActions(for: .valueChanged)
    }
}

private extension CGFloat {
    var clamped: CGFloat { Swift.min(Swift.max(self, 0), 1) }
}

/// A screen to come (the pen type, the pen options): a popover with its name only.
final class PlaceholderViewController: ScrollingPopoverController {
    private let text: String
    private let label = UILabel()

    init(title: String) {
        text = title
        super.init(designSize: CGSize(width: 320, height: 220))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        label.text = text
        label.textColor = .secondaryLabel
        label.font = .systemFont(ofSize: 15)
        label.textAlignment = .center
        content.addSubview(label)
    }

    override func layoutContent(in bounds: CGRect) {
        label.frame = bounds
    }
}
