import UIKit

/// A labelled slider row: "title  [-----o----]  value".
final class TuningSlider: UIStackView {
    let slider = UISlider()
    private let valueLabel = UILabel()
    private let format: String
    private var identifier = ""
    var onChange: ((Float) -> Void)?

    /// Where a tuning value is kept (UserDefaults).
    static func key(_ identifier: String) -> String { "FlowNoteTuning." + identifier }

    var value: Float { slider.value }

    init(title: String, range: ClosedRange<Float>, value: Float, format: String = "%.1f", identifier: String) {
        self.format = format
        super.init(frame: .zero)
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.widthAnchor.constraint(equalToConstant: 96).isActive = true
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        valueLabel.textAlignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        slider.minimumValue = range.lowerBound
        slider.maximumValue = range.upperBound
        slider.value = value
        // Remembered across launches (what the person set last).
        if let saved = UserDefaults.standard.object(forKey: Self.key(identifier)) as? Float, range.contains(saved) {
            slider.value = saved
        }
        self.identifier = identifier
        // 170 wide; narrower when the panel is (a narrow window), down to 70.
        let width = slider.widthAnchor.constraint(equalToConstant: 170)
        width.priority = .defaultHigh
        width.isActive = true
        slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
        slider.accessibilityIdentifier = identifier
        slider.addTarget(self, action: #selector(changed), for: .valueChanged)
        [titleLabel, slider, valueLabel].forEach(addArrangedSubview)
        spacing = 8
        alignment = .center
        updateLabel()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows what was set last (it may have been in another tab).
    func reload() {
        guard let saved = UserDefaults.standard.object(forKey: Self.key(identifier)) as? Float else { return }
        slider.value = saved
        updateLabel()
    }

    @objc private func changed() {
        updateLabel()
        UserDefaults.standard.set(slider.value, forKey: Self.key(identifier))
        onChange?(slider.value)
    }

    private func updateLabel() {
        valueLabel.text = String(format: format, slider.value)
    }
}

/// A labelled on/off row: "title  [switch]".
final class TuningToggle: UIStackView {
    let toggle = UISwitch()
    var isOn: Bool { toggle.isOn }

    init(title: String, isOn: Bool, identifier: String, titleWidth: CGFloat = 96) {
        super.init(frame: .zero)
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.widthAnchor.constraint(equalToConstant: titleWidth).isActive = true
        toggle.isOn = UserDefaults.standard.object(forKey: TuningSlider.key(identifier)) as? Bool ?? isOn
        let key = TuningSlider.key(identifier)
        toggle.addAction(UIAction { action in
            UserDefaults.standard.set((action.sender as? UISwitch)?.isOn ?? isOn, forKey: key)
        }, for: .valueChanged)
        toggle.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
        toggle.accessibilityIdentifier = identifier
        [titleLabel, toggle].forEach(addArrangedSubview)
        spacing = 8
        alignment = .center
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// A line of small grey text between the rows.
func makeTuningNote(_ text: String) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = .systemFont(ofSize: 11)
    label.textColor = .secondaryLabel
    label.numberOfLines = 0
    return label
}

/// Builds a rounded translucent panel around a stack of views.
func makePanel(_ views: [UIView], axis: NSLayoutConstraint.Axis) -> UIView {
    let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    panel.layer.cornerRadius = 12
    panel.clipsToBounds = true
    let stack = UIStackView(arrangedSubviews: views)
    stack.axis = axis
    stack.spacing = axis == .vertical ? 4 : 8
    stack.alignment = axis == .vertical ? .leading : .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    panel.contentView.addSubview(stack)
    NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 12),
        stack.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -12),
        stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 6),
        stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -6),
    ])
    panel.translatesAutoresizingMaskIntoConstraints = false
    return panel
}

/// A tall panel of rows (the tuning panels): as tall as its rows when there is room, else as
/// tall as it may be (`maxHeight`, set by whoever places it) with the rows scrolling; as wide
/// as its rows, or narrower (the sliders get shorter) when `maxWidth` says so.
final class ScrollingPanel: UIVisualEffectView {
    let scroll = PanelScrollView()
    let stack: UIStackView

    init(_ views: [UIView]) {
        stack = UIStackView(arrangedSubviews: views)
        super.init(effect: UIBlurEffect(style: .systemThinMaterial))
        layer.cornerRadius = 12
        clipsToBounds = true
        stack.axis = .vertical
        stack.spacing = 4
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.delaysContentTouches = false
        scroll.alwaysBounceVertical = false
        scroll.showsHorizontalScrollIndicator = false
        contentView.addSubview(scroll)
        scroll.addSubview(stack)
        let natural = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        // As large as the rows, unless the place given is smaller.
        let fullHeight = scroll.heightAnchor.constraint(equalTo: scroll.contentLayoutGuide.heightAnchor)
        fullHeight.priority = UILayoutPriority(700)
        let fullWidth = widthAnchor.constraint(equalToConstant: natural.width + 24)
        fullWidth.priority = UILayoutPriority(700)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: contentView.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -6),
            // Scrolls up and down only.
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -24),
            fullHeight, fullWidth,
        ])
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Whether the rows scroll (not all shown).
    var scrolls: Bool { scroll.contentSize.height > scroll.bounds.height + 0.5 }

    /// CI: scrolled to the top or the end.
    func scroll(toEnd: Bool) {
        layoutIfNeeded()
        let y = toEnd ? max(0, scroll.contentSize.height - scroll.bounds.height) : 0
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
    }
}

/// Scrolls when dragged from a row's title, or from a switch; a slider keeps its drag.
final class PanelScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { !(view is UISlider) }
}
