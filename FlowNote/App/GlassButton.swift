import UIKit

/// A round header button: on iPadOS 26 Apple's Liquid Glass button (`.glass()`, or the tinted
/// `.prominentGlass()` for "done"); before that a plain round button of the same size. Shared
/// by the panels' headers: close (×), back (‹) and done (✓, coloured, grey while it cannot be
/// pressed).
final class GlassButton: UIButton {
    enum Kind {
        case close, back, done

        var symbol: String {
            switch self {
            case .close: return "xmark"
            case .back: return "chevron.left"
            case .done: return "checkmark"
            }
        }

        var label: String {
            switch self {
            case .close: return "閉じる"
            case .back: return "戻る"
            case .done: return "完了"
            }
        }
    }

    static let size: CGFloat = 44
    /// CI only (`-FlowNoteCIPlainGlass YES`): plain fills instead of Liquid Glass, to tell what
    /// the glass costs to draw from the rest.
    static let ciPlain = UserDefaults.standard.bool(forKey: "FlowNoteCIPlainGlass")
    /// The "done" button's fill (selection mode's check).
    static var blue: UIColor { ThemeColor.color("glass.done", ThemeColor.hex(0xD9771E)) }
    /// The done button while it cannot be pressed, and the plain (close / back) button's fill.
    static var disabledFill: UIColor { ThemeColor.color("glass.disabled", ThemeColor.hex(0xD6CCC2)) }
    static var plainFill: UIColor { ThemeColor.color("glass.plain", ThemeColor.hex(0xECE5DD)) }

    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        accessibilityLabel = kind.label
        let weight: UIImage.SymbolWeight = kind == .done ? .semibold : .medium
        let image = UIImage(systemName: kind.symbol,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: weight))
        var config: UIButton.Configuration
        if #available(iOS 26.0, *), !Self.ciPlain {
            config = kind == .done ? .prominentGlass() : .glass()
        } else {
            config = .filled()
        }
        config.image = image
        config.cornerStyle = .capsule
        config.contentInsets = .zero
        configuration = config
        configurationUpdateHandler = { button in
            guard let button = button as? GlassButton else { return }
            button.restyle()
        }
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The colours for the button's state: done is blue when it can be pressed, grey when not;
    /// close and back are black on glass (or on light grey before iPadOS 26).
    private func restyle() {
        guard var config = configuration else { return }
        let glass: Bool
        if #available(iOS 26.0, *), !Self.ciPlain { glass = true } else { glass = false }
        switch kind {
        case .done:
            let fill = isEnabled ? Self.blue : Self.disabledFill
            if glass {
                // (Only when it changes: a new tint asks for a new configuration.)
                if tintColor != fill { tintColor = fill }
            } else {
                config.baseBackgroundColor = fill
            }
            config.baseForegroundColor = .white
        case .close, .back:
            if !glass { config.baseBackgroundColor = Self.plainFill }
            config.baseForegroundColor = .black
        }
        // The system dims a disabled button's image; keep the white check legible on grey.
        config.imageColorTransformer = UIConfigurationColorTransformer { [kind] _ in
            kind == .done ? .white : .black
        }
        configuration = config
    }

    override var isEnabled: Bool { didSet { setNeedsUpdateConfiguration() } }
}
