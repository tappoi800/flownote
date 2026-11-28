import UIKit

/// Pen colours offered by the prototype UI.
enum InkColors {
    static let all: [(name: String, rgb: SIMD3<Float>, ui: UIColor)] = [
        ("黒", SIMD3(0, 0, 0), .black),
        ("青", SIMD3(0.05, 0.33, 0.85), UIColor(red: 0.05, green: 0.33, blue: 0.85, alpha: 1)),
        ("赤", SIMD3(0.86, 0.12, 0.12), UIColor(red: 0.86, green: 0.12, blue: 0.12, alpha: 1)),
        ("緑", SIMD3(0.08, 0.55, 0.25), UIColor(red: 0.08, green: 0.55, blue: 0.25, alpha: 1)),
    ]
}

/// Screen-space dashed lines for the lasso: the line being drawn, and the outline of the
/// selection. Positions are recomputed every frame from canvas units with the same transform the
/// Metal renderer uses. Touches pass through.
final class SelectionOverlay {
    let view = UIView()
    private let lassoLayer = CAShapeLayer()
    private let outlineLayer = CAShapeLayer()

    init() {
        view.isUserInteractionEnabled = false
        for layer in [lassoLayer, outlineLayer] {
            layer.fillColor = nil
            layer.strokeColor = UIColor.systemBlue.cgColor
            layer.lineWidth = 1.5
            layer.lineDashPattern = [6, 4]
            layer.isHidden = true
            view.layer.addSublayer(layer)
        }
    }

    func update(lasso: [CGPoint]?, outline: [CGPoint]?, toScreen: (CGPoint) -> CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        set(lassoLayer, lasso, closed: false, toScreen)
        set(outlineLayer, outline, closed: true, toScreen)
        CATransaction.commit()
    }

    private func set(_ layer: CAShapeLayer, _ points: [CGPoint]?, closed: Bool, _ toScreen: (CGPoint) -> CGPoint) {
        guard let points, points.count > 1 else {
            layer.isHidden = true
            return
        }
        let path = UIBezierPath()
        path.move(to: toScreen(points[0]))
        points.dropFirst().forEach { path.addLine(to: toScreen($0)) }
        if closed { path.close() }
        layer.path = path.cgPath
        layer.isHidden = false
    }
}
