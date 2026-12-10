import UIKit

/// The app's colours. Each has a key the theme may set ("colors" in theme.json, "#RRGGBB" or
/// "#RRGGBBAA"); without a theme, FlowNote's own plain look.
enum ThemeColor {
    static func color(_ key: String, _ plain: UIColor) -> UIColor { Theme.shared.color(key) ?? plain }

    /// 0xRRGGBB, sRGB.
    static func hex(_ rgb: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: alpha)
    }
}
