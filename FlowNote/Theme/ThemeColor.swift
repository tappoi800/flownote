import UIKit

/// The app's colours. Each has a key the theme may set ("colors" in theme.json, "#RRGGBB" or
/// "#RRGGBBAA"); without a theme, FlowNote's own plain look.
enum ThemeColor {
    /// The windows' tint: buttons, switches and alerts.
    static var tint: UIColor { color("app.tint", hex(0xC2611A)) }
    /// The "release to add a page" label (shown at 0.9).
    static var pullLabel: UIColor { color("pull.label", hex(0xC2611A)) }

    static func color(_ key: String, _ plain: UIColor) -> UIColor { Theme.shared.color(key) ?? plain }

    /// 0xRRGGBB, sRGB.
    static func hex(_ rgb: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: alpha)
    }
}
