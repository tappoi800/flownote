import UIKit

/// A labelled slider row: "title  [-----o----]  value".
final class TuningSlider: UIStackView {
    let slider = UISlider()
    private let valueLabel = UILabel()
    private let format: String
    var onChange: ((Float) -> Void)?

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
        slider.widthAnchor.constraint(equalToConstant: 170).isActive = true
        slider.accessibilityIdentifier = identifier
        slider.addTarget(self, action: #selector(changed), for: .valueChanged)
        [titleLabel, slider, valueLabel].forEach(addArrangedSubview)
        spacing = 8
        alignment = .center
        updateLabel()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func changed() {
        updateLabel()
        onChange?(slider.value)
    }

    private func updateLabel() {
        valueLabel.text = String(format: format, slider.value)
    }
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
