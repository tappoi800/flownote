import UIKit

/// Pen colours offered by the prototype UI.
/// The pen colours, as Goodnotes' seven (measured on its screenshots, 0-255): red (193, 39, 27),
/// blue (52, 120, 245), black (29, 27, 28), green (142, 195, 79), orange (232, 159, 67),
/// purple (118, 42, 133), pink (222, 114, 172).
enum InkColors {
    static let all: [(name: String, rgb: SIMD3<Float>, ui: UIColor)] = [
        color("赤", 193, 39, 27), color("青", 52, 120, 245), color("黒", 29, 27, 28), color("緑", 142, 195, 79),
        color("オレンジ", 232, 159, 67), color("紫", 118, 42, 133), color("ピンク", 222, 114, 172),
    ]
    /// The pen's colour at first: black.
    static let defaultIndex = 2
    static let red = 0

    private static func color(_ name: String, _ r: Float, _ g: Float, _ b: Float) -> (name: String, rgb: SIMD3<Float>, ui: UIColor) {
        (name, SIMD3(r / 255, g / 255, b / 255), UIColor(red: CGFloat(r / 255), green: CGFloat(g / 255), blue: CGFloat(b / 255), alpha: 1))
    }
}

/// A view that lets touches through except on its visible controls.
final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Screen-space chrome for the lasso: the dashed line while circling, the selection outline
/// (state A) or the frame with corner handles and a rotate-arrow handle (state B), the selection
/// menu and the paste button. Positions are recomputed every frame from canvas units with the
/// same transform the Metal renderer uses. Only the menu and paste buttons take touches.
final class SelectionOverlay {
    enum Action { case color(SIMD3<Float>), transform, cut, copy, duplicate, delete, paste }

    let view = PassthroughView()
    var onAction: ((Action) -> Void)?

    private let lassoLayer = CAShapeLayer()
    private let outlineLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let rotateIcon = UIImageView(image: UIImage(systemName: "arrow.clockwise.circle.fill"))
    private let menu = UIStackView()
    private let colorRow = UIStackView()
    private var menuPanel = UIView()  // replaced in init
    private let pasteButton = UIButton(type: .system)
    private var menuMode: InkSelection.Mode?

    init() {
        for layer in [lassoLayer, outlineLayer] {
            layer.fillColor = nil
            layer.strokeColor = UIColor.systemBlue.cgColor
            layer.lineWidth = 1.5
            layer.isHidden = true
            view.layer.addSublayer(layer)
        }
        lassoLayer.lineDashPattern = [6, 4]
        handlesLayer.fillColor = UIColor.white.cgColor
        handlesLayer.strokeColor = UIColor.systemBlue.cgColor
        handlesLayer.lineWidth = 1.5
        handlesLayer.isHidden = true
        view.layer.addSublayer(handlesLayer)

        rotateIcon.tintColor = .systemBlue
        rotateIcon.backgroundColor = .white
        rotateIcon.layer.cornerRadius = 13
        rotateIcon.frame = CGRect(x: 0, y: 0, width: 26, height: 26)
        rotateIcon.isUserInteractionEnabled = false
        rotateIcon.isHidden = true
        view.addSubview(rotateIcon)

        menu.axis = .horizontal
        menu.spacing = 2
        colorRow.axis = .horizontal
        colorRow.spacing = 12
        colorRow.isHidden = true
        for color in InkColors.all {
            let b = UIButton(type: .system)
            b.backgroundColor = color.ui
            b.layer.cornerRadius = 13
            b.accessibilityLabel = color.name
            b.widthAnchor.constraint(equalToConstant: 26).isActive = true
            b.heightAnchor.constraint(equalToConstant: 26).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.onAction?(.color(color.rgb)) }, for: .touchUpInside)
            colorRow.addArrangedSubview(b)
        }
        let column = UIStackView(arrangedSubviews: [menu, colorRow])
        column.axis = .vertical
        column.spacing = 6
        column.alignment = .center
        menuPanel = makePanel([column], axis: .vertical)
        menuPanel.translatesAutoresizingMaskIntoConstraints = true  // positioned by frame
        menuPanel.isHidden = true
        view.addSubview(menuPanel)

        pasteButton.setTitle("ペースト", for: .normal)
        pasteButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        pasteButton.backgroundColor = .systemBackground
        pasteButton.layer.cornerRadius = 8
        pasteButton.layer.shadowOpacity = 0.2
        pasteButton.layer.shadowRadius = 6
        pasteButton.isHidden = true
        pasteButton.accessibilityIdentifier = "paste"
        pasteButton.addAction(UIAction { [weak self] _ in self?.onAction?(.paste) }, for: .touchUpInside)
        view.addSubview(pasteButton)
    }

    private func rebuildMenu(for mode: InkSelection.Mode) {
        menu.arrangedSubviews.forEach { $0.removeFromSuperview() }
        colorRow.isHidden = true
        let items: [(String, Action?)] = mode == .lasso
            ? [("色", nil), ("変形", .transform), ("カット", .cut), ("複製", .duplicate), ("削除", .delete)]
            : [("カット", .cut), ("コピー", .copy), ("複製", .duplicate), ("削除", .delete)]
        for (title, action) in items {
            let b = UIButton(type: .system)
            b.setTitle(title, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            b.accessibilityIdentifier = "menu-\(title)"
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
            b.addAction(UIAction { [weak self] _ in
                if let action {
                    self?.onAction?(action)
                } else {
                    self?.colorRow.isHidden.toggle()  // "色" shows the colour choices
                }
            }, for: .touchUpInside)
            menu.addArrangedSubview(b)
        }
        menuMode = mode
    }

    // MARK: - Paste button

    func showPaste(at point: CGPoint) {
        let size = CGSize(width: 96, height: 36)
        pasteButton.frame = CGRect(x: point.x - size.width / 2, y: point.y - size.height - 16,
                                   width: size.width, height: size.height)
        pasteButton.isHidden = false
    }

    func hidePaste() {
        pasteButton.isHidden = true
    }

    // MARK: - Per-frame update

    /// - Parameters:
    ///   - lasso: the lasso being drawn (canvas units), if any.
    ///   - toScreen: canvas units -> view points.
    ///   - handleOffset: rotation handle distance in canvas units.
    func update(lasso: [CGPoint]?, selection: InkSelection?, toScreen: (CGPoint) -> CGPoint, handleOffset: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if let lasso, lasso.count > 1 {
            let path = UIBezierPath()
            path.move(to: toScreen(lasso[0]))
            lasso.dropFirst().forEach { path.addLine(to: toScreen($0)) }
            lassoLayer.path = path.cgPath
            lassoLayer.isHidden = false
        } else {
            lassoLayer.isHidden = true
        }

        guard let selection else {
            outlineLayer.isHidden = true
            handlesLayer.isHidden = true
            rotateIcon.isHidden = true
            menuPanel.isHidden = true
            menuMode = nil
            return
        }
        if menuMode != selection.mode { rebuildMenu(for: selection.mode) }

        let shape = selection.visualPoints.map(toScreen)
        let outline = UIBezierPath()
        if let first = shape.first {
            outline.move(to: first)
            shape.dropFirst().forEach { outline.addLine(to: $0) }
            outline.close()
        }
        outlineLayer.path = outline.cgPath
        outlineLayer.lineDashPattern = selection.mode == .lasso ? [6, 4] : nil
        outlineLayer.isHidden = false

        if selection.mode == .block {
            let corners = selection.frameCorners.map(toScreen)
            let rotate = toScreen(selection.rotationHandle(offset: handleOffset))
            let topMid = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
            let handles = UIBezierPath()
            handles.move(to: topMid)
            handles.addLine(to: rotate)
            for c in corners {
                handles.append(UIBezierPath(ovalIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)))
            }
            handlesLayer.path = handles.cgPath
            handlesLayer.isHidden = false
            rotateIcon.center = rotate
            rotateIcon.isHidden = false
        } else {
            handlesLayer.isHidden = true
            rotateIcon.isHidden = true
        }

        // Menu above the selection (below it if there is no room), kept on screen.
        var box = CGRect.null
        for p in shape { box = box.union(CGRect(origin: p, size: .zero)) }
        if selection.mode == .block {
            box = box.union(CGRect(origin: toScreen(selection.rotationHandle(offset: handleOffset)), size: .zero))
        }
        menuPanel.isHidden = false
        let size = menuPanel.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        var y = box.minY - size.height - 16
        if y < view.safeAreaInsets.top + 56 { y = box.maxY + 16 }
        let x = min(max(box.midX - size.width / 2, 8), max(view.bounds.width - size.width - 8, 8))
        menuPanel.frame = CGRect(x: x, y: min(y, view.bounds.height - size.height - 8), width: size.width, height: size.height)
    }
}
