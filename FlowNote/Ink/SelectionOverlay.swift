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

/// A view that lets touches through except on its visible controls.
final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Screen-space chrome for the lasso: the dashed line while circling, the selection outline
/// (state A) or frame with handles (state B), the selection menu and the paste button.
/// Positions are recomputed every frame from canvas units with the same transform the Metal
/// renderer uses.
final class SelectionOverlay {
    enum Action { case color(SIMD3<Float>), transform, cut, copy, duplicate, delete, paste }

    let view = PassthroughView()
    var onAction: ((Action) -> Void)?

    private let lassoLayer = CAShapeLayer()
    private let outlineLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let menu = UIStackView()
    private let colorRow = UIStackView()
    private var menuPanel = UIView()  // replaced in init
    private let pasteButton = UIButton(type: .system)
    private var menuMode: InkSelection.Mode?
    private var pastePoint: CGPoint?

    init() {
        for layer in [lassoLayer, outlineLayer] {
            layer.fillColor = nil
            layer.strokeColor = UIColor.systemBlue.cgColor
            layer.lineWidth = 1.5
            layer.lineDashPattern = [6, 4]
            view.layer.addSublayer(layer)
        }
        handlesLayer.fillColor = UIColor.white.cgColor
        handlesLayer.strokeColor = UIColor.systemBlue.cgColor
        handlesLayer.lineWidth = 1.5
        view.layer.addSublayer(handlesLayer)

        menu.axis = .horizontal
        menu.spacing = 2
        colorRow.axis = .horizontal
        colorRow.spacing = 10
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
        pasteButton.backgroundColor = .systemBackground
        pasteButton.layer.cornerRadius = 8
        pasteButton.layer.shadowOpacity = 0.2
        pasteButton.layer.shadowRadius = 6
        pasteButton.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        pasteButton.isHidden = true
        pasteButton.addAction(UIAction { [weak self] _ in self?.onAction?(.paste) }, for: .touchUpInside)
        view.addSubview(pasteButton)
    }

    private func button(_ title: String, _ action: Action) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        b.contentEdgeInsets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        b.addAction(UIAction { [weak self] _ in
            if case .color = action {
                self?.colorRow.isHidden.toggle()
            } else {
                self?.onAction?(action)
            }
        }, for: .touchUpInside)
        return b
    }

    private func rebuildMenu(for mode: InkSelection.Mode) {
        menu.arrangedSubviews.forEach { $0.removeFromSuperview() }
        colorRow.isHidden = true
        let items: [(String, Action)] = mode == .lasso
            ? [("色", .color(SIMD3(0, 0, 0))), ("変形", .transform), ("カット", .cut), ("複製", .duplicate), ("削除", .delete)]
            : [("カット", .cut), ("コピー", .copy), ("複製", .duplicate), ("削除", .delete)]
        for (title, action) in items { menu.addArrangedSubview(button(title, action)) }
        menuMode = mode
    }

    // MARK: - Paste

    func showPaste(at point: CGPoint) {
        pastePoint = point
        pasteButton.sizeToFit()
        let size = pasteButton.intrinsicContentSize
        pasteButton.frame = CGRect(x: point.x - size.width / 2, y: point.y - size.height - 16,
                                   width: size.width, height: size.height)
        pasteButton.isHidden = false
    }

    func hidePaste() {
        pasteButton.isHidden = true
        pastePoint = nil
    }

    var isPasteShown: Bool { !pasteButton.isHidden }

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
            let handles = UIBezierPath()
            let corners = selection.frameCorners.map(toScreen)
            for c in corners {
                handles.append(UIBezierPath(ovalIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)))
            }
            let rotate = toScreen(selection.rotationHandle(offset: handleOffset))
            let topMid = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
            handles.move(to: topMid)
            handles.addLine(to: rotate)
            handles.append(UIBezierPath(ovalIn: CGRect(x: rotate.x - 8, y: rotate.y - 8, width: 16, height: 16)))
            handlesLayer.path = handles.cgPath
            handlesLayer.isHidden = false
        } else {
            handlesLayer.isHidden = true
        }

        // Menu above the selection (below it if there is no room), kept on screen.
        var box = CGRect.null
        for p in shape { box = box.union(CGRect(origin: p, size: .zero)) }
        menuPanel.isHidden = false
        let size = menuPanel.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        var y = box.minY - size.height - (selection.mode == .block ? 44 : 14)
        if y < view.safeAreaInsets.top + 56 { y = box.maxY + 14 }
        let x = min(max(box.midX - size.width / 2, 8), max(view.bounds.width - size.width - 8, 8))
        menuPanel.frame = CGRect(x: x, y: min(y, view.bounds.height - size.height - 8), width: size.width, height: size.height)
    }
}
