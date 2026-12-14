import UIKit

/// The text sub bar's SF Symbols (the owner chooses them from the candidates drawn on the
/// simulator; one place to change).
enum TextBarSymbols {
    static let bold = "bold"
    static let italic = "italic"
    static let alignLeft = "text.alignleft"
    static let alignCenter = "text.aligncenter"
    static let alignRight = "text.alignright"
    static let smaller = "minus"
    static let larger = "plus"
    static let font = "textformat"
}

/// The text tool's sub bar: the text's colour (the pen's colours), its size (− number +), the
/// font (the system's font picker), bold, italic, and left / centre / right alignment.
final class TextBarView: UIStackView {
    var onChange: ((TextStyleChange) -> Void)?
    /// The font button was pressed (the picker is shown from it).
    var onFont: ((UIView) -> Void)?

    private let colorRow = UIStackView()
    private let sizeLabel = UILabel()
    private let fontButton = UIButton(type: .system)
    private let boldButton = UIButton(type: .system)
    private let italicButton = UIButton(type: .system)
    private let alignButtons = [UIButton(type: .system), UIButton(type: .system), UIButton(type: .system)]
    /// What is shown (size in points).
    private var shown = TextRun.defaultStyle

    init() {
        super.init(frame: .zero)
        axis = .horizontal
        alignment = .center
        spacing = 0
        colorRow.axis = .horizontal
        colorRow.alignment = .center
        addArrangedSubview(colorRow)
        addArrangedSubview(SubBarItems.spacer(12))

        let smaller = iconButton(TextBarSymbols.smaller, id: "textSmaller") { [weak self] in self?.onChange?(.size(-1)) }
        let larger = iconButton(TextBarSymbols.larger, id: "textLarger") { [weak self] in self?.onChange?(.size(1)) }
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        sizeLabel.textAlignment = .center
        sizeLabel.accessibilityIdentifier = "textSize"
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        addArrangedSubview(SubBarItems.slot(smaller, width: 40))
        addArrangedSubview(sizeLabel)
        addArrangedSubview(SubBarItems.slot(larger, width: 40))
        addArrangedSubview(SubBarItems.spacer(8))

        configure(fontButton, TextBarSymbols.font, id: "textFont")
        fontButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onFont?(self.fontButton)
        }, for: .touchUpInside)
        addArrangedSubview(SubBarItems.slot(fontButton))
        configure(boldButton, TextBarSymbols.bold, id: "textBold")
        boldButton.addAction(UIAction { [weak self] _ in self?.onChange?(.bold) }, for: .touchUpInside)
        addArrangedSubview(SubBarItems.slot(boldButton))
        configure(italicButton, TextBarSymbols.italic, id: "textItalic")
        italicButton.addAction(UIAction { [weak self] _ in self?.onChange?(.italic) }, for: .touchUpInside)
        addArrangedSubview(SubBarItems.slot(italicButton))
        addArrangedSubview(SubBarItems.spacer(8))
        let names = [TextBarSymbols.alignLeft, TextBarSymbols.alignCenter, TextBarSymbols.alignRight]
        for (i, button) in alignButtons.enumerated() {
            configure(button, names[i], id: "textAlign-\(i)")
            button.addAction(UIAction { [weak self] _ in self?.onChange?(.align(i)) }, for: .touchUpInside)
            addArrangedSubview(SubBarItems.slot(button))
        }
        reloadColors()
        NotificationCenter.default.addObserver(self, selector: #selector(penSettingsChanged), name: PenSettings.changed, object: nil)
        show(shown)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure(_ button: UIButton, _ symbol: String, id: String) {
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)),
                        for: .normal)
        button.tintColor = ChromeStyle.historyMarkEnabled
        button.accessibilityIdentifier = id
        button.layer.cornerRadius = 8
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 36),
                                     button.heightAnchor.constraint(equalToConstant: ChromeStyle.controlHeight)])
    }

    private func iconButton(_ symbol: String, id: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        configure(button, symbol, id: id)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    /// The pen's colours (added or changed there, they show here too).
    @objc private func penSettingsChanged() {
        reloadColors()
        show(shown)
    }

    private func reloadColors() {
        colorRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, color) in PenSettings.shared.colors.enumerated() {
            let dot = UIButton(type: .custom)
            dot.backgroundColor = UIColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1)
            dot.layer.cornerRadius = 11
            dot.accessibilityIdentifier = "textColor-\(i)"
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 22), dot.heightAnchor.constraint(equalToConstant: 22)])
            dot.addAction(UIAction { [weak self] _ in self?.onChange?(.color(color)) }, for: .touchUpInside)
            colorRow.addArrangedSubview(SubBarItems.slot(dot))
        }
    }

    /// Shows the look of what the changes go to (size in points).
    func show(_ style: TextRun) {
        shown = style
        sizeLabel.text = "\(Int(CGFloat(style.size).rounded()))"
        let selected = UIColor(white: 0, alpha: 0.09)
        boldButton.backgroundColor = style.bold ? selected : .clear
        italicButton.backgroundColor = style.italic ? selected : .clear
        for (i, b) in alignButtons.enumerated() { b.backgroundColor = (style.align ?? 0) == i ? selected : .clear }
        let colors = PenSettings.shared.colors
        for (i, slot) in colorRow.arrangedSubviews.enumerated() {
            guard let dot = slot.subviews.first, i < colors.count else { continue }
            let c = colors[i]
            let same = style.c.count >= 3 && abs(style.c[0] - c.x) < 0.01 && abs(style.c[1] - c.y) < 0.01 && abs(style.c[2] - c.z) < 0.01
            dot.layer.borderWidth = same ? 2.5 : 0
            dot.layer.borderColor = UIColor.white.cgColor
            dot.layer.shadowOpacity = same ? 0.35 : 0
            dot.layer.shadowRadius = 1.5
            dot.layer.shadowOffset = .zero
        }
    }
}
