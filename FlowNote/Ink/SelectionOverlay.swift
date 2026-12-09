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

/// Screen-space chrome for the lasso: the dashed line while circling, the selection's outline
/// (the lasso closed, state A) or the frame with corner handles and a rotate-arrow handle
/// (state B), the button bar (`LassoBarView`) and the paste button. Positions are recomputed every
/// frame from canvas units with the same transform the Metal renderer uses. Only the bar and the
/// paste button take touches.
final class SelectionOverlay {
    enum Action { case color(SIMD3<Float>), transform, cut, copy, duplicate, element, delete, paste }

    let view = PassthroughView()
    var onAction: ((Action) -> Void)?
    /// The colour button pressed (it is the view given): the palette is shown from it.
    var onColorButton: ((UIView) -> Void)?

    private let lassoLayer = CAShapeLayer()
    private let outlineLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let rotateIcon = UIImageView(image: UIImage(systemName: "arrow.clockwise.circle.fill"))
    let bar = LassoBarView()
    private let pasteButton = UIButton(type: .system)
    /// The selection the bar is out for (nil: hidden or going).
    private var barFor: Int?
    private var barMode: InkSelection.Mode?
    private var barColorKey: Int?
    private(set) var barBelow = false

    init() {
        for layer in [lassoLayer, outlineLayer] {
            layer.fillColor = nil
            layer.strokeColor = LassoStyle.line.cgColor
            layer.lineWidth = LassoStyle.lineWidth
            layer.lineCap = .round
            layer.lineJoin = .round
            layer.isHidden = true
            view.layer.addSublayer(layer)
        }
        lassoLayer.lineDashPattern = LassoStyle.dash
        handlesLayer.fillColor = UIColor.white.cgColor
        handlesLayer.strokeColor = LassoStyle.line.cgColor
        handlesLayer.lineWidth = 1.5
        handlesLayer.isHidden = true
        view.layer.addSublayer(handlesLayer)

        rotateIcon.tintColor = LassoStyle.line
        rotateIcon.backgroundColor = .white
        rotateIcon.layer.cornerRadius = 13
        rotateIcon.frame = CGRect(x: 0, y: 0, width: 26, height: 26)
        rotateIcon.isUserInteractionEnabled = false
        rotateIcon.isHidden = true
        view.addSubview(rotateIcon)

        bar.isHidden = true
        bar.onItem = { [weak self] item, source in
            guard let self else { return }
            switch item {
            case .color: self.onColorButton?(source)
            case .transform: self.onAction?(.transform)
            case .copy: self.onAction?(.copy)
            case .cut: self.onAction?(.cut)
            case .duplicate: self.onAction?(.duplicate)
            case .element: self.onAction?(.element)
            case .delete: self.onAction?(.delete)
            }
        }
        view.addSubview(bar)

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

    /// The bar's buttons for a selection: all of them, or (transforming) all but "transform".
    static func barItems(for mode: InkSelection.Mode) -> [LassoBarView.Item] {
        mode == .block ? LassoBarView.Item.allCases.filter { $0 != .transform } : LassoBarView.Item.allCases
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
    ///   - barHidden: the selection is being moved or changed (the bar comes back when it is let go).
    func update(lasso: [CGPoint]?, selection: InkSelection?, toScreen: (CGPoint) -> CGPoint, handleOffset: CGFloat,
                barHidden: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The bar's way in and out runs after the frame's changes (none animate inside them).
        var then: (() -> Void)?
        defer {
            CATransaction.commit()
            then?()
        }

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
            then = hideBar()
            return
        }

        let shape = selection.visualPoints.map(toScreen)
        let outline = UIBezierPath()
        if let first = shape.first {
            outline.move(to: first)
            shape.dropFirst().forEach { outline.addLine(to: $0) }
            outline.close()
        }
        outlineLayer.path = outline.cgPath
        outlineLayer.lineDashPattern = selection.mode == .lasso ? LassoStyle.dash : nil
        outlineLayer.lineWidth = selection.mode == .lasso ? LassoStyle.lineWidth : 1.5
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

        guard !barHidden else {
            then = hideBar()
            return
        }
        // The bar: its buttons for the mode, its colour for the strokes, then where it goes.
        if barMode != selection.mode {
            barMode = selection.mode
            bar.setItems(Self.barItems(for: selection.mode))
        }
        if barColorKey != selection.render.version {
            barColorKey = selection.render.version
            if let color = LassoColor(selection.strokes.map(\.color)) { bar.setColor(color) }
        }
        var box = CGRect.null
        for p in shape { box = box.union(CGRect(origin: p, size: .zero)) }
        if selection.mode == .block {
            box = box.union(CGRect(origin: toScreen(selection.rotationHandle(offset: handleOffset)), size: .zero))
        }
        let place = LassoStyle.place(bar.intrinsicContentSize, around: box, in: view.bounds)
        barBelow = place.below
        bar.bounds = CGRect(origin: .zero, size: place.frame.size)
        bar.center = CGPoint(x: place.frame.midX, y: place.frame.midY)
        if barFor != selection.id { then = showBar(for: selection.id) }
    }

    /// The bar's frame as placed (nil when it is not out).
    var barFrame: CGRect? { barFor == nil ? nil : CGRect(x: bar.center.x - bar.bounds.width / 2, y: bar.center.y - bar.bounds.height / 2,
                                                         width: bar.bounds.width, height: bar.bounds.height) }

    /// Out for selection `id`: returns its way in (run once the frame's changes are in).
    private func showBar(for id: Int) -> () -> Void {
        barFor = id
        bar.layer.removeAllAnimations()
        bar.isHidden = false
        bar.alpha = 0
        // Grows a little out of the side next to the selection.
        let k = LassoStyle.shownFrom
        let shift = (barBelow ? -1 : 1) * bar.bounds.height * (1 - k) / 2
        bar.transform = CGAffineTransform(translationX: 0, y: shift).scaledBy(x: k, y: k)
        return { [bar] in
            UIView.animate(withDuration: LassoStyle.showDuration, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                bar.alpha = 1
                bar.transform = .identity
            }
        }
    }

    /// Going: returns its way out (nil when it is not out).
    private func hideBar() -> (() -> Void)? {
        guard barFor != nil else { return nil }
        barFor = nil
        barMode = nil
        barColorKey = nil
        return { [weak self, bar] in
            UIView.animate(withDuration: LassoStyle.hideDuration, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
                bar.alpha = 0
            } completion: { _ in
                if self?.barFor == nil { bar.isHidden = true }
            }
        }
    }
}
