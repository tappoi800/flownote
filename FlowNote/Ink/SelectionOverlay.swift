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
/// (state B), the button bar (`LassoBarView`) and the paste menu (the system's edit menu,
/// `UIEditMenuInteraction`). Positions are recomputed every frame from canvas units with the same
/// transform the Metal renderer uses. Only the bar and the menu take touches.
final class SelectionOverlay: NSObject, UIEditMenuInteractionDelegate {
    enum Action { case color(SIMD3<Float>), transform, cut, copy, duplicate, element, link, delete, paste }

    let view = PassthroughView()
    var onAction: ((Action) -> Void)?
    /// The colour button pressed (it is the view given): the palette is shown from it.
    var onColorButton: ((UIView) -> Void)?

    private let lassoLayer = CAShapeLayer()
    private let outlineLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    /// The text box being written in: its outline (as a block's frame, no handles).
    private let editingLayer = CAShapeLayer()
    private let rotateIcon = UIImageView(image: UIImage(systemName: "arrow.clockwise.circle.fill"))
    let bar = LassoBarView()
    /// The paste menu: the system's edit menu, out where the page was pressed.
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    private(set) var pasteMenuShown = false
    /// The selection the bar is out for (nil: hidden or going).
    private var barFor: Int?
    private var barMode: String?
    private var barColorKey: Int?
    private(set) var barBelow = false

    override init() {
        super.init()
        for layer in [lassoLayer, outlineLayer, editingLayer] {
            layer.fillColor = nil
            layer.strokeColor = LassoStyle.line.cgColor
            layer.lineWidth = LassoStyle.lineWidth
            layer.lineCap = .round
            layer.lineJoin = .round
            layer.isHidden = true
            view.layer.addSublayer(layer)
        }
        lassoLayer.lineDashPattern = LassoStyle.dash
        editingLayer.lineWidth = 1.5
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
            case .link: self.onAction?(.link)
            case .delete: self.onAction?(.delete)
            }
        }
        view.addSubview(bar)

        view.addInteraction(editMenu)
    }

    /// The bar's buttons for a selection: all of them, or (transforming) all but "transform".
    static func barItems(for mode: InkSelection.Mode) -> [LassoBarView.Item] {
        mode == .block ? LassoBarView.Item.lasso.filter { $0 != .transform } : LassoBarView.Item.lasso
    }

    /// A text box alone: its colour, copy, cut, duplicate, delete; pictures: no colour.
    static func barItems(for selection: InkSelection) -> [LassoBarView.Item] {
        if selection.isPicturesOnly { return [.copy, .cut, .duplicate, .delete] }
        if selection.isTextBox { return [.color, .copy, .cut, .duplicate, .link, .delete] }
        return barItems(for: selection.mode)
    }

    // MARK: - Paste menu

    /// The edit menu with ペースト at `point` (this overlay's view).
    func showPaste(at point: CGPoint) {
        pasteMenuShown = true
        let configuration = UIEditMenuConfiguration(identifier: "paste", sourcePoint: point)
        // The arrow points down at the point: the menu above it (below only without room).
        configuration.preferredArrowDirection = Self.pasteArrowForTesting ?? .down
        editMenu.presentEditMenu(with: configuration)
    }

    /// Tests: the direction asked for (nil: the app's own).
    static var pasteArrowForTesting: UIEditMenuArrowDirection?

    /// Tests: the outline drawn around the text box being written in (nil: none), in this view.
    var editingOutlineForTesting: CGRect? { editingLayer.isHidden ? nil : editingLayer.path?.boundingBoxOfPath }
    var outlineForTesting: CGRect? { outlineLayer.isHidden ? nil : outlineLayer.path?.boundingBoxOfPath }

    /// Tests: the edit menu's frame on screen in `target`'s coordinates (the system draws it in
    /// views of its own; found by their class names). Logs what it looked at when not found.
    func editMenuFrameForTesting(in target: UIView) -> CGRect? {
        var found = CGRect.null
        var names: [String] = []
        func look(_ v: UIView, depth: Int) {
            let name = String(describing: type(of: v))
            if depth < 4 { names.append(name) }
            let frame = v.convert(v.bounds, to: target)
            if !v.isHidden, v.alpha > 0.01, name.contains("EditMenu") || name.contains("Callout") || name.contains("ContextMenu") {
                print("PASTE MENU view \(name) at \(frame)")
                // The menu itself, not a container over the whole window.
                if frame.width < target.bounds.width * 0.6 {
                    found = found.union(frame)
                    return
                }
            }
            for s in v.subviews { look(s, depth: depth + 1) }
        }
        for w in view.window?.windowScene?.windows ?? [] where !w.isHidden { look(w, depth: 0) }
        if found.isNull { print("PASTE MENU not found among: \(Set(names).sorted())") }
        return found.isNull ? nil : found
    }

    func hidePaste() {
        guard pasteMenuShown else { return }
        pasteMenuShown = false
        editMenu.dismissMenu()
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        let paste = UIAction(title: "ペースト", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
            self?.pasteMenuShown = false
            self?.onAction?(.paste)
        }
        return UIMenu(children: [paste])
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                             animator: UIEditMenuInteractionAnimating) {
        pasteMenuShown = false
    }

    // MARK: - Per-frame update

    /// - Parameters:
    ///   - lasso: the lasso being drawn (canvas units), if any.
    ///   - toScreen: canvas units -> view points.
    ///   - handleOffset: rotation handle distance in canvas units.
    ///   - barHidden: the selection is being moved or changed (the bar comes back when it is let go).
    ///   - editing: the outline of the text box being written in (canvas units), if any.
    func update(lasso: [CGPoint]?, selection: InkSelection?, toScreen: (CGPoint) -> CGPoint, handleOffset: CGFloat,
                barHidden: Bool = false, editing: [CGPoint]? = nil) {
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

        if let editing, editing.count == 4 {
            let path = UIBezierPath()
            path.move(to: toScreen(editing[0]))
            editing.dropFirst().forEach { path.addLine(to: toScreen($0)) }
            path.close()
            editingLayer.path = path.cgPath
            editingLayer.isHidden = false
        } else {
            editingLayer.isHidden = true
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
            if selection.isTextBox {
                // A text box: a bar on each side (its width), turned with the box.
                let angle = atan2(corners[1].y - corners[0].y, corners[1].x - corners[0].x)
                for s in selection.sideHandles.map(toScreen) {
                    let bar = UIBezierPath(roundedRect: CGRect(x: -4, y: -11, width: 8, height: 22), cornerRadius: 4)
                    bar.apply(CGAffineTransform(rotationAngle: angle).concatenating(CGAffineTransform(translationX: s.x, y: s.y)))
                    handles.append(bar)
                }
            } else {
                for c in corners {
                    handles.append(UIBezierPath(ovalIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)))
                }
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
        let items = Self.barItems(for: selection)
        let itemsKey = items.map(\.rawValue).joined(separator: ",")
        if barMode != itemsKey {
            barMode = itemsKey
            bar.setItems(items)
        }
        if barColorKey != selection.render.version {
            barColorKey = selection.render.version
            if let color = LassoColor(selection.colors) { bar.setColor(color) }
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
