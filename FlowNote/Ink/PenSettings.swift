import UIKit

/// How a stroke's line is drawn: solid, dashed or dotted.
enum LineStyle: Int, Codable, CaseIterable {
    case solid = 0, dashed = 1, dotted = 2

    var title: String {
        switch self {
        case .solid: return "実線"
        case .dashed: return "破線"
        case .dotted: return "点線"
        }
    }

    /// The pattern along the centre line, for a line `width` wide drawn with round ends: how
    /// long each drawn piece's centre line is, and how far its start is from the next one's.
    /// Dashed: dashes 3 widths long (round ends included) with 2 widths between them. Dotted:
    /// round dots one width across, their centres 2 widths apart. Solid: none.
    func pattern(width: CGFloat) -> (on: CGFloat, period: CGFloat)? {
        switch self {
        case .solid: return nil
        case .dashed: return (2 * width, 5 * width)
        case .dotted: return (0, 2 * width)
        }
    }
}

/// One of the pen's three widths: how wide (page units) and how the line is drawn.
struct PenSlot: Codable, Equatable {
    var width: Float
    var style: LineStyle
}

/// The pen's settings, the same in every window: the three widths (each with its line style),
/// the colours (the seven first ones, then the ones the person added) and which are selected.
/// Every change is announced (`changed`) so each window's sub bar follows.
final class PenSettings {
    static let shared = PenSettings()
    static let changed = Notification.Name("FlowNotePenSettingsChanged")

    /// Page units: the page's width is 1000; shown as millimetres of an A4 page (210 mm wide).
    static let millimetresPerUnit: Float = 210 / 1000
    /// The stroke settings' width slider: 0.1 to 2 mm, in steps of 0.05.
    static let millimetreRange: ClosedRange<Float> = 0.1...2.0
    static let millimetreStep: Float = 0.05

    /// The seven first colours (always there, in this order).
    static let builtInColors: [SIMD3<Float>] = InkColors.all.map(\.rgb)

    private(set) var slots: [PenSlot] = [PenSlot(width: 1.2, style: .solid), PenSlot(width: 2.0, style: .solid),
                                         PenSlot(width: 3.0, style: .solid)]
    private(set) var selectedSlot = 0
    private(set) var colors: [SIMD3<Float>] = PenSettings.builtInColors
    private(set) var selectedColor = InkColors.defaultIndex

    /// The selected width (page units), line style and colour.
    var width: Float { slots[selectedSlot].width }
    var style: LineStyle { slots[selectedSlot].style }
    var color: SIMD3<Float> { colors[min(selectedColor, colors.count - 1)] }
    /// Colours from this index on were added by the person (they can be moved and deleted).
    var addedColorsStart: Int { Self.builtInColors.count }

    func selectSlot(_ index: Int) {
        guard slots.indices.contains(index), index != selectedSlot else { return }
        selectedSlot = index
        announce()
    }

    /// The selected slot's line style or width (the stroke settings change only that slot).
    func setStyle(_ style: LineStyle) {
        guard slots[selectedSlot].style != style else { return }
        slots[selectedSlot].style = style
        announce()
    }

    func setWidth(_ width: Float) {
        guard slots[selectedSlot].width != width else { return }
        slots[selectedSlot].width = width
        announce()
    }

    func selectColor(_ index: Int) {
        guard colors.indices.contains(index), index != selectedColor else { return }
        selectedColor = index
        announce()
    }

    func setColor(_ index: Int, to color: SIMD3<Float>) {
        guard colors.indices.contains(index), colors[index] != color else { return }
        colors[index] = color
        announce()
    }

    /// Adds a colour at the end and selects it; returns its index.
    @discardableResult
    func addColor(_ color: SIMD3<Float>) -> Int {
        colors.append(color)
        selectedColor = colors.count - 1
        announce()
        return selectedColor
    }

    /// Deletes an added colour (the seven first ones stay). The selection follows its colour;
    /// if it was the deleted one, the colour before it is selected.
    func deleteColor(_ index: Int) {
        guard index >= addedColorsStart, colors.indices.contains(index) else { return }
        colors.remove(at: index)
        if selectedColor >= index { selectedColor = max(0, selectedColor - 1) }
        announce()
    }

    /// Moves an added colour to another place among the added ones; the selection follows.
    func moveColor(from: Int, to: Int) {
        let added = addedColorsStart..<colors.count
        guard added.contains(from), added.contains(to), from != to else { return }
        let selected = colors[selectedColor]
        let wasSelected = selectedColor == from
        let color = colors.remove(at: from)
        colors.insert(color, at: to)
        if wasSelected {
            selectedColor = to
        } else if let i = colors.firstIndex(of: selected) {
            selectedColor = i
        }
        announce()
    }

    static func millimetres(_ width: Float) -> Float { width * millimetresPerUnit }
    static func width(millimetres: Float) -> Float { millimetres / millimetresPerUnit }

    /// "0.4 mm", "0.25 mm": up to two decimals, no trailing zero.
    static func millimetreText(_ width: Float) -> String {
        var text = String(format: "%.2f", millimetres(width))
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + " mm"
    }

    private func announce() {
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

extension SIMD3 where Scalar == Float {
    var uiColor: UIColor { UIColor(red: CGFloat(x), green: CGFloat(y), blue: CGFloat(z), alpha: 1) }

    /// The colour's sRGB values (a picked colour may be wider than sRGB: clamped).
    init(rgbOf color: UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let srgb = color.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)
        if let c = srgb?.components, c.count >= 3 {
            (r, g, b) = (c[0], c[1], c[2])
        } else {
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
        }
        self.init(Float(Swift.min(Swift.max(r, 0), 1)), Float(Swift.min(Swift.max(g, 0), 1)), Float(Swift.min(Swift.max(b, 0), 1)))
    }
}
