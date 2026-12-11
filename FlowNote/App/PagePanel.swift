import UIKit

/// The look shared by the page list's screens (measured on Goodnotes' page list, 2 px = 1 pt).
enum PagePanelStyle {
    /// The panel: about 580 × 660, its corners rounded; nearly the whole window when it is small.
    static let size = CGSize(width: 580, height: 660)
    static let cornerRadius: CGFloat = 30
    static var background: UIColor { ThemeColor.color("panel.background", ThemeColor.hex(0xF3EEE8)) }
    /// The header: buttons centred 37.5 from the sides, everything centred 38 from the top.
    static let headerHeight: CGFloat = 76
    static let headerSide: CGFloat = 37.5
    /// The selection toolbar's buttons, and the current page's frame.
    static var toolBlue: UIColor { ThemeColor.color("panel.toolBlue", ThemeColor.hex(0xC2611A)) }
    static var frameBlue: UIColor { ThemeColor.color("panel.frameBlue", ThemeColor.hex(0xE07B1F)) }
    static var disabled: UIColor { ThemeColor.color("panel.disabled", ThemeColor.hex(0xA39689)) }
    static var trashRed: UIColor { ThemeColor.color("panel.trashRed", ThemeColor.hex(0xB23A2E)) }
    static var separator: UIColor { ThemeColor.color("panel.separator", ThemeColor.hex(0xD6CCC2)) }
    static var number: UIColor { ThemeColor.color("panel.number", ThemeColor.hex(0x4F4640)) }
    /// The grid, as Goodnotes in a 580 wide panel: every page fitted in a 157 × 171 box (a
    /// slide fills its width, a portrait page its height), 37 between boxes, 17.5 at the sides,
    /// a row every 264. A narrower panel scales all of it (the pictures keep the same share of
    /// the panel); two columns when three would make the boxes narrower than `minBoxWidth`.
    static let gridWidth: CGFloat = 580
    static let box = CGSize(width: 157, height: 171)
    static let columnGap: CGFloat = 37
    static let rowPitch: CGFloat = 264
    static let minBoxWidth: CGFloat = 114

    /// A page list / menu / panel icon: the theme's (one colour, or its own colours), else the
    /// SF Symbol for it (a name that is not one of ours is a system symbol).
    static func icon(_ name: String) -> UIImage? {
        Theme.shared.icon(name)
    }

    struct Grid {
        var count: Int
        var box: CGSize
        var gap: CGFloat
        var side: CGFloat
        var rowPitch: CGFloat
    }

    /// The grid for a panel this wide.
    static func grid(width: CGFloat) -> Grid {
        func grid(_ count: Int) -> Grid {
            let n = CGFloat(count)
            let used = n * box.width + (n - 1) * columnGap
            let side = (gridWidth - 3 * box.width - 2 * columnGap) / 2
            let scale = min(width / (used + 2 * side), 1)
            let boxWidth = floor(box.width * scale)
            let gap = floor(columnGap * scale)
            return Grid(count: count, box: CGSize(width: boxWidth, height: PageGridCell.boxHeight(width: boxWidth)), gap: gap,
                        side: floor((width - n * boxWidth - (n - 1) * gap) / 2), rowPitch: (rowPitch * scale).rounded())
        }
        let three = grid(3)
        return three.box.width >= minBoxWidth ? three : grid(2)
    }
}

// MARK: - Presentation: a panel in the middle of the window

/// Presents a screen as a rounded panel in the middle of the window that fades in where it is
/// (its size never changes, opening or closing), over a light dimming; a tap on the dimming
/// closes it.
final class PagePanelTransition: NSObject, UIViewControllerTransitioningDelegate {
    static let shared = PagePanelTransition()

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        PagePanelPresentation(presentedViewController: presented, presenting: presenting)
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PagePanelAnimator(presenting: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PagePanelAnimator(presenting: false)
    }
}

/// A panel screen with a size of its own (its `preferredContentSize` changes resize it, animated).
protocol SizedPanel: UIViewController {
    var panelSize: CGSize { get }
}

final class PagePanelPresentation: UIPresentationController {
    private let dimming = UIView()

    /// Where the keyboard's top is in the container (nil: no keyboard).
    private var keyboardTop: CGFloat?

    /// The panel's frame in a container of this size (its safe area insets given): `size` (the
    /// screen's own, or the page list's), in the middle; lifted above the keyboard if it would
    /// be under it (never above the top).
    static func frame(in bounds: CGRect, safe: UIEdgeInsets, size: CGSize = PagePanelStyle.size,
                      keyboardTop: CGFloat? = nil) -> CGRect {
        let area = bounds.inset(by: safe)
        let margin: CGFloat = 24
        var frame: CGRect
        if area.width >= size.width + 2 * margin, area.height >= size.height + 2 * margin {
            frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height).integral
        } else {
            // A small window: nearly all of it (as tall as it needs, if it says).
            frame = area.insetBy(dx: 12, dy: 12)
            if size != PagePanelStyle.size, size.height < frame.height {
                frame = CGRect(x: frame.minX, y: area.midY - size.height / 2, width: frame.width, height: size.height).integral
            }
        }
        if let keyboardTop, frame.maxY > keyboardTop - margin {
            frame.origin.y = max(area.minY + 12, keyboardTop - margin - frame.height)
        }
        return frame
    }

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let container = containerView else { return .zero }
        // A screen that says its own size (the export screen) gets it; the others the page list's.
        let wanted = (presentedViewController as? SizedPanel)?.panelSize ?? PagePanelStyle.size
        return Self.frame(in: container.bounds, safe: container.safeAreaInsets, size: wanted, keyboardTop: keyboardTop)
    }

    override init(presentedViewController: UIViewController, presenting presentingViewController: UIViewController?) {
        super.init(presentedViewController: presentedViewController, presenting: presentingViewController)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    /// The screen's size changed (the export screen's options): the panel follows, animated.
    override func preferredContentSizeDidChange(forChildContentContainer container: UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        guard presentedViewController.isBeingPresented == false else { return }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            self.presentedView?.frame = self.frameOfPresentedViewInContainerView
            self.presentedView?.layoutIfNeeded()
        }
    }

    @objc private func keyboardChanged(_ note: Notification) {
        guard let container = containerView, let window = container.window else { return }
        var top: CGFloat?
        if note.name != UIResponder.keyboardWillHideNotification,
           let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
            // The keyboard's frame is in screen coordinates.
            let inWindow = window.convert(end, from: window.screen.coordinateSpace)
            let inContainer = container.convert(inWindow, from: window)
            if inContainer.minY < container.bounds.maxY, inContainer.width > 0 { top = inContainer.minY }
        }
        guard top != keyboardTop else { return }
        keyboardTop = top
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState]) {
            self.presentedView?.frame = self.frameOfPresentedViewInContainerView
            self.presentedView?.layoutIfNeeded()
        }
    }

    override func presentationTransitionWillBegin() {
        guard let container = containerView else { return }
        dimming.backgroundColor = UIColor(white: 0, alpha: 0.18)
        dimming.frame = container.bounds
        dimming.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimming.alpha = 0
        dimming.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapOutside)))
        container.insertSubview(dimming, at: 0)
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in self.dimming.alpha = 1 })
    }

    override func dismissalTransitionWillBegin() {
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in self.dimming.alpha = 0 })
    }

    override func containerViewDidLayoutSubviews() {
        super.containerViewDidLayoutSubviews()
        dimming.frame = containerView?.bounds ?? .zero
        presentedView?.frame = frameOfPresentedViewInContainerView
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        presentedView?.layer.cornerRadius = PagePanelStyle.cornerRadius
        presentedView?.layer.cornerCurve = .continuous
        presentedView?.clipsToBounds = true
    }

    @objc private func tapOutside() {
        // A screen that must be closed on purpose (the share sheet) stays.
        guard !presentedViewController.isModalInPresentation else { return }
        presentedViewController.dismiss(animated: true)
    }
}

final class PagePanelAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let presenting: Bool
    init(presenting: Bool) { self.presenting = presenting }

    func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval { presenting ? 0.25 : 0.2 }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        if presenting {
            guard let view = context.view(forKey: .to), let controller = context.viewController(forKey: .to) else {
                return context.completeTransition(false)
            }
            context.containerView.addSubview(view)
            view.frame = context.finalFrame(for: controller)
            view.layer.cornerRadius = PagePanelStyle.cornerRadius
            view.layer.cornerCurve = .continuous
            view.clipsToBounds = true
            view.alpha = 0
            // A fade only: the panel stays its size.
            UIView.animate(withDuration: transitionDuration(using: context), delay: 0,
                           options: [.curveEaseOut, .allowUserInteraction]) {
                view.alpha = 1
            } completion: { _ in
                context.completeTransition(!context.transitionWasCancelled)
            }
        } else {
            guard let view = context.view(forKey: .from) else { return context.completeTransition(false) }
            UIView.animate(withDuration: transitionDuration(using: context), delay: 0, options: [.curveEaseIn]) {
                view.alpha = 0
            } completion: { _ in
                context.completeTransition(!context.transitionWasCancelled)
            }
        }
    }
}

// MARK: - The confirmation dialog (shared)

/// A question with two buttons on a frosted card in the middle of the screen, as Goodnotes asks
/// before putting a page in the trash: a bold title, a grey line under it, "キャンセル" and the
/// action (red when it deletes). With no action, only an "OK" button (a notice).
final class ConfirmDialog: UIViewController {
    private let titleText: String
    private let message: String?
    private let action: String?
    private let destructive: Bool
    private let onConfirm: () -> Void
    private let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialLight))

    init(title: String, message: String?, action: String?, destructive: Bool = true, onConfirm: @escaping () -> Void = {}) {
        titleText = title
        self.message = message
        self.action = action
        self.destructive = destructive
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The two buttons, for tests and CI.
    private(set) var cancelButton: UIButton?
    private(set) var actionButton: UIButton?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0, alpha: 0.12)
        card.layer.cornerRadius = 32
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        view.addSubview(card)

        let title = UILabel()
        title.text = titleText
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.numberOfLines = 0
        let body = UILabel()
        body.text = message
        body.font = .systemFont(ofSize: 15)
        body.textColor = UIColor(white: 0.5, alpha: 1)
        body.numberOfLines = 0
        func button(_ text: String, colour: UIColor, bold: Bool) -> UIButton {
            var config = UIButton.Configuration.filled()
            config.baseBackgroundColor = UIColor(white: 0, alpha: 0.06)
            config.baseForegroundColor = colour
            config.cornerStyle = .capsule
            config.attributedTitle = AttributedString(text, attributes: AttributeContainer([
                .font: UIFont.systemFont(ofSize: 17, weight: bold ? .semibold : .regular)]))
            return UIButton(configuration: config)
        }
        let cancel = button(action == nil ? "OK" : "キャンセル", colour: .label, bold: action == nil)
        cancel.accessibilityIdentifier = "confirmCancel"
        cancel.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        var buttons = [cancel]
        cancelButton = cancel
        if let action {
            let go = button(action, colour: destructive ? .systemRed : PagePanelStyle.toolBlue, bold: true)
            go.accessibilityIdentifier = "confirmAction"
            go.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let run = self.onConfirm
                self.dismiss(animated: true, completion: run)
            }, for: .touchUpInside)
            buttons.append(go)
            actionButton = go
        }
        let row = UIStackView(arrangedSubviews: buttons)
        row.spacing = 8
        row.distribution = .fillEqually
        let column = UIStackView(arrangedSubviews: [title, body])
        column.axis = .vertical
        column.spacing = 6
        body.isHidden = message == nil
        // The text starts 28 in; the buttons span the card, 15 from its edges.
        for part in [column, row] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            card.contentView.addSubview(part)
        }
        card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 320),
            column.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 26),
            column.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 28),
            column.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -28),
            row.topAnchor.constraint(equalTo: column.bottomAnchor, constant: 22),
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 15),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -15),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -15),
            row.heightAnchor.constraint(equalToConstant: 46),
        ])
    }
}

// MARK: - Selection circles

/// The circle under a page in selection mode: not chosen, a pale ring (2 wide, 32 across) over
/// frosted glass that lets the page show through faintly; chosen, a filled disc (28 across) in a
/// faint ring of the same colour with a white check.
final class PageCheckCircle: UIView {
    static let size: CGFloat = 32
    /// The chosen disc; the glass's tint and the ring when not chosen.
    static var blue: UIColor { ThemeColor.color("check.fill", ThemeColor.hex(0xE07B1F)) }
    static var glassTint: UIColor { ThemeColor.color("check.glass", ThemeColor.hex(0xF4EFE8, alpha: 0.55)) }
    static var ringColor: UIColor { ThemeColor.color("check.ring", ThemeColor.hex(0xCFC3B8)) }
    private let glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialLight))
    private let tint = UIView()
    private let ring = CAShapeLayer()
    private let disc = CAShapeLayer()
    private let check = UIImageView()

    var isChecked = false { didSet { update() } }

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        isUserInteractionEnabled = false
        glass.frame = CGRect(x: 2, y: 2, width: 28, height: 28)
        glass.layer.cornerRadius = 14
        glass.clipsToBounds = true
        tint.frame = glass.bounds
        tint.backgroundColor = Self.glassTint
        glass.contentView.addSubview(tint)
        addSubview(glass)
        ring.fillColor = nil
        ring.lineWidth = 2
        layer.addSublayer(ring)
        disc.path = UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: 28, height: 28)).cgPath
        disc.fillColor = Self.blue.cgColor
        layer.addSublayer(disc)
        // The check: the theme's (drawn on the whole 32 × 32 circle), else an SF Symbol.
        check.frame = bounds
        check.contentMode = .center
        check.tintColor = .white
        check.image = Theme.shared.icon("check-mark", size: bounds.size)
        addSubview(check)
        ring.path = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 30, height: 30)).cgPath
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.isHidden = isChecked
        disc.isHidden = !isChecked
        check.isHidden = !isChecked
        ring.strokeColor = isChecked ? Self.blue.withAlphaComponent(0.15).cgColor
            : Self.ringColor.cgColor
        CATransaction.commit()
    }
}

// MARK: - A page's menu (its chevron)

/// The menu a page's chevron opens, as Goodnotes draws it: a light card (34 round) with an
/// arrow pointing at the chevron (`PageMenuBubble`), a white card inside it (25 round, 16 in),
/// rows 52 high with a 24 pt icon centred 29.5 from the inner card's left, the title (17 pt)
/// 56.5 from it, and a line between rows from the title to 20 from the right. Shown as a bubble
/// (`Bubble`): it grows out of the chevron and shrinks back into it.
/// A white card of rows (icon and title, hairlines between): the page menu's look, shared by
/// every list of actions in a bubble (the page menu, the add-page panel).
final class MenuCardView: UIView {
    struct Item {
        var title: String
        var icon: String
        var destructive = false
        var id: String? = nil
        /// Under the title, in the same row (it makes the row `detailHeight` taller).
        var detail: UIView? = nil
        var run: () -> Void
    }

    /// The height a row's `detail` adds.
    static let detailHeight: CGFloat = 30

    static let innerRadius: CGFloat = 25
    static var lineColor: UIColor { ThemeColor.color("menu.line", ThemeColor.hex(0xE6DED5)) }
    /// Measured on Goodnotes: icon centre 29.5 in, title from 56.5, hairline from 56 to 20 short
    /// of the right edge.
    static let iconCentre: CGFloat = 29.5
    static let titleX: CGFloat = 56.5

    let items: [Item]
    let rowHeight: CGFloat
    /// The icons' centre from the left (the home screen's bubble has them further in).
    let iconX: CGFloat
    /// A row was tapped (its index).
    var onChoose: ((Int) -> Void)?
    private var rows: [UIButton] = []
    private var lines: [UIView] = []

    init(items: [Item], rowHeight: CGFloat, iconX: CGFloat = MenuCardView.iconCentre,
         destructiveColor: UIColor = PagePanelStyle.trashRed) {
        self.items = items
        self.rowHeight = rowHeight
        self.iconX = iconX
        super.init(frame: .zero)
        backgroundColor = .white
        layer.cornerRadius = Self.innerRadius
        clipsToBounds = true
        for (i, item) in items.enumerated() {
            let color = item.destructive ? destructiveColor : UIColor.black
            let row = UIButton(type: .custom)
            row.accessibilityLabel = item.title
            row.accessibilityIdentifier = item.id ?? "pageMenu.\(item.icon)"
            let icon = UIImageView(image: PagePanelStyle.icon(item.icon))
            icon.tintColor = color
            icon.contentMode = .center  // a theme's 24 pt icon fills it; an SF Symbol keeps its size
            icon.frame = CGRect(x: iconX - 12, y: (rowHeight - 1) / 2 - 12 + (item.detail == nil ? 0 : Self.detailTitleShift), width: 24, height: 24)
            icon.isUserInteractionEnabled = false
            row.addSubview(icon)
            let title = UILabel()
            title.text = item.title
            title.font = .systemFont(ofSize: 17)
            title.textColor = color
            title.isUserInteractionEnabled = false
            title.tag = 1
            row.addSubview(title)
            if let detail = item.detail {
                detail.tag = 2
                row.addSubview(detail)
            }
            row.addAction(UIAction { [weak self] _ in self?.onChoose?(i) }, for: .touchUpInside)
            row.addAction(UIAction { [weak row] _ in row?.backgroundColor = UIColor(white: 0, alpha: 0.06) },
                          for: [.touchDown, .touchDragEnter])
            row.addAction(UIAction { [weak row] _ in row?.backgroundColor = .clear },
                          for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
            addSubview(row)
            rows.append(row)
            if i < items.count - 1 {
                let line = UIView()
                line.backgroundColor = Self.lineColor
                addSubview(line)
                lines.append(line)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Rows and the hairlines between them, without the card's padding.
    static func height(rows: Int, rowHeight: CGFloat) -> CGFloat { CGFloat(rows) * rowHeight - 1 }

    /// The same for rows of which some have a detail under their title.
    static func height(items: [Item], rowHeight: CGFloat) -> CGFloat {
        height(rows: items.count, rowHeight: rowHeight) + CGFloat(items.filter { $0.detail != nil }.count) * detailHeight
    }

    /// A row with a detail: its title (and icon) moved by this from the plain row's middle (up).
    static let detailTitleShift: CGFloat = -4

    override func layoutSubviews() {
        super.layoutSubviews()
        var y: CGFloat = 0
        for (i, row) in rows.enumerated() {
            let extra = items[i].detail == nil ? 0 : Self.detailHeight
            row.frame = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight - 1 + extra)
            let shift = extra > 0 ? Self.detailTitleShift : 0
            row.viewWithTag(1)?.frame = CGRect(x: Self.titleX, y: shift, width: bounds.width - Self.titleX - 20, height: rowHeight - 1)
            row.viewWithTag(2)?.frame = CGRect(x: Self.titleX, y: rowHeight - 1 - 12, width: bounds.width - Self.titleX - 14, height: Self.detailHeight)
            y += rowHeight + extra
            if i < lines.count { lines[i].frame = CGRect(x: 56, y: y - 1, width: bounds.width - 56 - 20, height: 1) }
        }
    }
}

/// A page's menu (its chevron in the page list): the shared card of rows in a bubble beside the
/// chevron. A row closes the menu, then does its thing.
final class PageMenu: UIViewController {
    typealias Item = MenuCardView.Item

    static let width: CGFloat = 280
    static let padding: CGFloat = 16
    static let rowHeight: CGFloat = 52
    /// From the chevron's centre to the arrow's tip.
    static let reach: CGFloat = 22.5

    private let items: [Item]
    private lazy var card = MenuCardView(items: items, rowHeight: Self.rowHeight)

    init(items: [Item]) {
        self.items = items
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: Self.width,
                                      height: MenuCardView.height(rows: items.count, rowHeight: Self.rowHeight) + 2 * Self.padding)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows the menu beside `chevron` (right, or left when there is no room), its arrow's tip
    /// `reach` from the chevron's centre.
    static func show(_ items: [Item], from chevron: UIView, by presenter: UIViewController) {
        let menu = PageMenu(items: items)
        let rect = CGRect(x: chevron.bounds.midX - reach, y: chevron.bounds.midY - 0.5, width: 2 * reach, height: 1)
        Bubble.present(menu, from: chevron, rect: rect, by: presenter, arrows: [.left, .right],
                       background: PageMenuBubble.self)
    }

    /// Shows the menu under `button` (a tool bar button), its arrow pointing up at it.
    @discardableResult
    static func show(_ items: [Item], below button: UIView, by presenter: UIViewController) -> UIViewController {
        let menu = PageMenu(items: items)
        Bubble.present(menu, from: button, by: presenter, arrows: [.up], background: PageMenuBubble.self)
        return menu
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(card)
        card.onChoose = { [weak self] i in
            guard let self else { return }
            let run = self.items[i].run
            self.dismiss(animated: true) { run() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        card.frame = view.bounds.insetBy(dx: Self.padding, dy: Self.padding)
    }
}

/// The page menu's bubble: a light card (34 round) with a rounded arrow 13 deep and 30
/// wide, and a large soft shadow (as measured on Goodnotes).
final class PageMenuBubble: UIPopoverBackgroundView {
    static let radius: CGFloat = 34
    static var color: UIColor { ThemeColor.color("menu.bubble", ThemeColor.hex(0xF3EEE8)) }
    private let card = CAShapeLayer()
    private let arrow = CAShapeLayer()
    private var offset: CGFloat = 0
    private var direction: UIPopoverArrowDirection = .left

    override class func arrowHeight() -> CGFloat { 13 }
    override class func arrowBase() -> CGFloat { 30 }
    override class func contentViewInsets() -> UIEdgeInsets { .zero }
    override class var wantsDefaultContentAppearance: Bool { false }

    override var arrowOffset: CGFloat {
        get { offset }
        set { offset = newValue; setNeedsLayout() }
    }
    override var arrowDirection: UIPopoverArrowDirection {
        get { direction }
        set { direction = newValue; setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        card.fillColor = Self.color.cgColor
        arrow.fillColor = Self.color.cgColor
        layer.addSublayer(card)
        layer.addSublayer(arrow)
        // No shadow of its own: the popover's own light shadow (as every other bubble, and as
        // Goodnotes) is drawn beside it already.
    }

    // UIKit gives a drawn bubble a dark shadow of its own (fully opaque, 23 across): the grey
    // blur darkening the chevron and the pages around it. Taken off whenever it is set.
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowOpacity = 0
        drawBubble()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        layer.shadowOpacity = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func drawBubble() {
        let depth = Self.arrowHeight(), base = Self.arrowBase()
        var body = bounds
        switch direction {
        case .left: body.origin.x += depth; body.size.width -= depth
        case .right: body.size.width -= depth
        case .up: body.origin.y += depth; body.size.height -= depth
        case .down: body.size.height -= depth
        default: break
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.path = UIBezierPath(roundedRect: body, cornerRadius: Self.radius).cgPath
        // The arrow, drawn pointing left around (0, 0) and turned to its side; its base 1 into
        // the card (same colour: no seam).
        let path = UIBezierPath()
        path.move(to: CGPoint(x: depth + 1, y: -base / 2))
        path.addCurve(to: CGPoint(x: 2, y: -2), controlPoint1: CGPoint(x: depth - 5, y: -9), controlPoint2: CGPoint(x: 3, y: -4))
        path.addQuadCurve(to: CGPoint(x: 2, y: 2), controlPoint: .zero)
        path.addCurve(to: CGPoint(x: depth + 1, y: base / 2), controlPoint1: CGPoint(x: 3, y: 4), controlPoint2: CGPoint(x: depth - 5, y: 9))
        path.close()
        let tip: CGPoint, angle: CGFloat
        switch direction {
        case .right: tip = CGPoint(x: bounds.maxX, y: bounds.midY + offset); angle = .pi
        case .up: tip = CGPoint(x: bounds.midX + offset, y: 0); angle = .pi / 2
        case .down: tip = CGPoint(x: bounds.midX + offset, y: bounds.maxY); angle = -.pi / 2
        default: tip = CGPoint(x: 0, y: bounds.midY + offset); angle = 0
        }
        path.apply(CGAffineTransform(rotationAngle: angle))
        path.apply(CGAffineTransform(translationX: tip.x, y: tip.y))
        arrow.path = path.cgPath
        CATransaction.commit()
    }
}
