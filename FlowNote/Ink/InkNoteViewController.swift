import MetalKit
import PDFKit
import UIKit

/// The Ink version of the note: the bundled PDF in a zooming scroll view, with strokes modeled
/// by Google's Ink Stroke Modeler and drawn by FlowNote itself.
///
/// - Coordinate system: one canvas unit is one screen point when the page column fits the
///   window width (zoom 1.0), as in the PencilKit version.
/// - Pen: one constant-width black pen; pressure and tilt are ignored. Width is in page units
///   (1000 = width of the widest page), independent of the zoom at which it is written: zooming
///   in makes ink look thicker, zooming out thinner, like ink on paper.
/// - Rendering: PDF and ink are both drawn with Metal by `NoteRenderer`, in one pass with one
///   transform per frame, so they never drift apart. The UIScrollView is kept only for its finger
///   gestures and physics (pan, pinch, deceleration, rubber-band bounce): its content view is empty
///   and transparent, and every display-link tick reads where the content actually is on screen
///   (its presentation layer, so animations such as the zoom bounce are followed frame by frame).
///   Ink is rendered every frame at the current zoom and screen resolution; the stroke being
///   written and committed strokes use the same shader.
/// - Apple Pencil draws; fingers scroll and pinch-zoom only.
/// - Erasing (prototype UI): a scribble erases every stroke it touches or that lies mostly inside
///   the scribbled area; the eraser
///   tool cuts out the touched part of strokes (Goodnotes-style). Pen/eraser switch, undo/redo,
///   Apple Pencil double-tap toggles the tool. Tuning sliders in the bottom-left corner.
/// - Nothing is saved.
final class InkNoteViewController: UIViewController, UIScrollViewDelegate, UIPencilInteractionDelegate,
    UIGestureRecognizerDelegate {
    static let maxZoomFactor: CGFloat = 8
    /// Grid cell for scribble detection, in page units.
    static let scribbleCell: CGFloat = 8
    static let maxUndo = 200

    enum Tool { case pen, eraser, lasso }

    private let document = PDFLayout.bundledDocument()
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let metalView = MTKView()
    private lazy var renderer: NoteRenderer = {
        guard let renderer = NoteRenderer(view: metalView) else { fatalError("Metal is not available") }
        return renderer
    }()
    /// The ink model (strokes, live stroke, prediction) drawn by the renderer.
    private var inkView: InkScene { renderer.scene }
    private var displayLink: CADisplayLink?
    private var layout: PDFLayout?
    private var layoutWidth: CGFloat = 0

    private let modeler = InkModeler()
    private let input = PencilStrokeRecognizer(target: nil, action: nil)
    private var appliedDebugOptions = false

    // Tools and history
    private var tool: Tool = .pen
    private let toolSwitch = UISegmentedControl(items: ["ペン", "消しゴム", "投げ縄"])
    private var penColor = InkColors.all[0].rgb
    private var colorButtons: [UIButton] = []

    // Lasso: circle strokes, move them, put them down (nothing else for now)
    private let overlay = SelectionOverlay()
    private var selection: InkSelection? {
        didSet { inkView.selection = selection?.render }
    }
    private var lassoPoints: [CGPoint]?
    private var pencilMoving = false
    private var moveStart: (point: CGPoint, offset: CGPoint)?
    private let selectionPan = UIPanGestureRecognizer()
    private let tapToCommit = UITapGestureRecognizer()
    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private var undoStack: [[InkStroke]] = []
    private var redoStack: [[InkStroke]] = []
    private var eraserSnapshot: [InkStroke]?
    private var eraserChanged = false
    private var lastEraserCenter: CGPoint?
    private let eraserCursor = CAShapeLayer()

    // Tuning (page units: 1000 = width of the widest page)
    private let widthSlider = TuningSlider(title: "太さ", range: 0.5...8, value: 2, identifier: "penWidth")
    private let swingsSlider = TuningSlider(title: "ゴシゴシ折返し", range: 1...10, value: 3, format: "%.0f", identifier: "scribbleSwings")
    private let inkCrossSlider = TuningSlider(title: "インク横切り", range: 1...10, value: 3, format: "%.0f", identifier: "scribbleInkCrossings")
    private let eraserSizeSlider = TuningSlider(title: "消しゴム径", range: 4...80, value: 16, format: "%.0f", identifier: "eraserSize")
    private let eraseExtraSlider = TuningSlider(title: "消える区間", range: 0...40, value: 10, format: "%.0f", identifier: "eraseExtra")
    private let scribbleAreaSlider = TuningSlider(title: "範囲内の割合", range: 0.3...1, value: 0.6, format: "%.2f", identifier: "scribbleArea")

    private var screenScale: CGFloat { view.window?.screen.scale ?? traitCollection.displayScale }
    private var pixel: CGFloat { 1 / max(screenScale, 1) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5

        metalView.frame = view.bounds
        metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        metalView.isPaused = true
        metalView.enableSetNeedsDisplay = false
        metalView.isUserInteractionEnabled = false
        metalView.delegate = renderer
        renderer.transformProvider = { [weak self] in
            self?.canvasTransform() ?? CanvasTransform(origin: .zero, scale: 1)
        }
        view.addSubview(metalView)

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.alwaysBounceVertical = true
        scrollView.bouncesZoom = true
        scrollView.backgroundColor = .clear
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)
        eraserCursor.fillColor = UIColor.systemGray.withAlphaComponent(0.12).cgColor
        eraserCursor.strokeColor = UIColor.systemGray.cgColor
        eraserCursor.zPosition = 2
        eraserCursor.isHidden = true
        contentView.layer.addSublayer(eraserCursor)

        // Fingers scroll and zoom; the Pencil draws.
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.panGestureRecognizer.allowedTouchTypes = fingers
        input.coordinateView = contentView
        input.onInput = { [weak self] phase, samples in self?.handle(phase, samples) }
        if UserDefaults.standard.bool(forKey: "FlowNoteFingerDraws") {
            // CI only: a single finger draws (UI tests cannot use a Pencil); two fingers scroll.
            input.allowedTouchTypes = fingers + [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
        }
        scrollView.addGestureRecognizer(input)

        // Lasso lines above the content; controls are added above them.
        overlay.view.frame = view.bounds
        overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlay.view)

        // Fingers: a drag that starts on the selection moves it (any other drag scrolls as
        // before); a tap elsewhere puts it down.
        selectionPan.allowedTouchTypes = fingers
        selectionPan.maximumNumberOfTouches = 1
        selectionPan.delegate = self
        selectionPan.addTarget(self, action: #selector(selectionPanned(_:)))
        scrollView.addGestureRecognizer(selectionPan)
        scrollView.panGestureRecognizer.require(toFail: selectionPan)
        tapToCommit.allowedTouchTypes = fingers
        tapToCommit.addTarget(self, action: #selector(tappedCanvas(_:)))
        scrollView.addGestureRecognizer(tapToCommit)

        setUpControls()
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        view.addInteraction(pencil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startDisplayLink()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        displayLink?.invalidate()
        displayLink = nil
    }

    // MARK: - Frames

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    /// Draw a frame when something changed: ink, tiles, or where the content is on screen.
    @objc private func tick() {
        guard renderer.layout != nil else { return }
        if renderer.needsRender || renderer.lastTransform != canvasTransform() {
            metalView.draw()
        }
        updateOverlay()
    }

    private func updateOverlay() {
        let t = canvasTransform()
        overlay.update(lasso: lassoPoints, outline: selection?.shownOutline,
                       toScreen: { CGPoint(x: $0.x * t.scale + t.origin.x, y: $0.y * t.scale + t.origin.y) })
    }

    /// Where canvas (0, 0) is in the Metal view and the points per canvas unit, as currently shown
    /// on screen. Uses presentation layers, so zoom and scroll animations (including the bounce
    /// back after pinching past the minimum zoom) are followed frame by frame.
    private func canvasTransform() -> CanvasTransform {
        let content = contentView.layer.presentation() ?? contentView.layer
        let scroller = scrollView.layer.presentation() ?? scrollView.layer
        let scale = content.affineTransform().a
        // Top-left of the content in the scroll view's bounds coordinates.
        let topLeft = CGPoint(x: content.position.x - content.bounds.width * content.anchorPoint.x * scale,
                              y: content.position.y - content.bounds.height * content.anchorPoint.y * scale)
        let origin = CGPoint(x: topLeft.x - scroller.bounds.minX + scrollView.frame.minX - metalView.frame.minX,
                             y: topLeft.y - scroller.bounds.minY + scrollView.frame.minY - metalView.frame.minY)
        return CanvasTransform(origin: origin, scale: scale)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = scrollView.bounds.width
        if width > 0, abs(width - layoutWidth) > 0.01 {
            relayout(forWidth: width)
        }
        applyDebugOptionsIfNeeded()
    }

    // MARK: - Controls (prototype)

    private func setUpControls() {
        toolSwitch.selectedSegmentIndex = 0
        toolSwitch.addTarget(self, action: #selector(toolSwitched), for: .valueChanged)
        toolSwitch.accessibilityIdentifier = "toolSwitch"
        undoButton.setImage(UIImage(systemName: "arrow.uturn.backward"), for: .normal)
        undoButton.addTarget(self, action: #selector(undo), for: .touchUpInside)
        undoButton.accessibilityLabel = "取り消し"
        redoButton.setImage(UIImage(systemName: "arrow.uturn.forward"), for: .normal)
        redoButton.addTarget(self, action: #selector(redo), for: .touchUpInside)
        redoButton.accessibilityLabel = "やり直し"
        [undoButton, redoButton].forEach { $0.widthAnchor.constraint(equalToConstant: 36).isActive = true }
        updateHistoryButtons()

        for (index, color) in InkColors.all.enumerated() {
            let b = UIButton(type: .system)
            b.backgroundColor = color.ui
            b.layer.cornerRadius = 12
            b.layer.borderColor = UIColor.systemBlue.cgColor
            b.layer.borderWidth = index == 0 ? 3 : 0
            b.accessibilityLabel = color.name
            b.widthAnchor.constraint(equalToConstant: 24).isActive = true
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.selectPenColor(index) }, for: .touchUpInside)
            colorButtons.append(b)
        }
        let toolbar = makePanel([toolSwitch] + colorButtons + [undoButton, redoButton], axis: .horizontal)
        let tuning = makePanel([widthSlider, swingsSlider, inkCrossSlider, scribbleAreaSlider, eraserSizeSlider, eraseExtraSlider], axis: .vertical)
        view.addSubview(toolbar)
        view.addSubview(tuning)
        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            toolbar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            tuning.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            tuning.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }

    @objc private func toolSwitched() {
        tool = [Tool.pen, .eraser, .lasso][toolSwitch.selectedSegmentIndex]
    }

    private func toggleTool() {
        tool = tool == .pen ? .eraser : .pen
        toolSwitch.selectedSegmentIndex = tool == .eraser ? 1 : 0
    }

    private func selectPenColor(_ index: Int) {
        penColor = InkColors.all[index].rgb
        for (i, b) in colorButtons.enumerated() { b.layer.borderWidth = i == index ? 3 : 0 }
        if tool == .eraser || tool == .lasso {
            tool = .pen
            toolSwitch.selectedSegmentIndex = 0
        }
    }

    // Apple Pencil double-tap toggles pen / eraser.
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        toggleTool()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        toggleTool()
    }

    // MARK: - Undo / redo (snapshots of the stroke list; strokes are never mutated in place)

    private func pushUndo(_ snapshot: [InkStroke]) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxUndo { undoStack.removeFirst() }
        redoStack.removeAll()
        updateHistoryButtons()
    }

    @objc private func undo() {
        if selection != nil {
            cancelSelection()
            return
        }
        guard inkView.live == nil, let previous = undoStack.popLast() else { return }
        redoStack.append(inkView.strokes)
        inkView.strokes = previous
        inkView.setNeedsDisplay()
        updateHistoryButtons()
    }

    @objc private func redo() {
        if selection != nil { commitSelection() }
        guard inkView.live == nil, let next = redoStack.popLast() else { return }
        undoStack.append(inkView.strokes)
        inkView.strokes = next
        inkView.setNeedsDisplay()
        updateHistoryButtons()
    }

    private func updateHistoryButtons() {
        undoButton.isEnabled = !undoStack.isEmpty
        redoButton.isEnabled = !redoStack.isEmpty
    }

    // MARK: - Layout (fit-width = zoom 1.0)

    private func relayout(forWidth width: CGFloat) {
        if selection != nil { commitSelection() }
        let factor = layoutWidth > 0 ? width / layoutWidth : 1
        let zoom = scrollView.zoomScale
        let offsetInUnits = CGPoint(x: scrollView.contentOffset.x / zoom, y: scrollView.contentOffset.y / zoom)

        let newLayout = PDFLayout(document: document, width: width, pixel: pixel)
        layout = newLayout
        layoutWidth = width

        scrollView.zoomScale = 1
        contentView.frame = CGRect(origin: .zero, size: newLayout.contentSize)
        scrollView.contentSize = newLayout.contentSize

        renderer.layout = newLayout
        renderer.tiles.reset(layout: newLayout)

        if abs(factor - 1) > 0.0001 {
            // Window width changed (rotation, Split View): keep the ink on the same spot of the page.
            // Strokes are shared between the current list and the undo/redo snapshots: scale each once.
            var seen = Set<ObjectIdentifier>()
            let all = inkView.strokes + undoStack.flatMap { $0 } + redoStack.flatMap { $0 } + (eraserSnapshot ?? [])
            for stroke in all where seen.insert(ObjectIdentifier(stroke)).inserted {
                stroke.scale(by: factor)
            }
            inkView.strokesEditedInPlace()
        }

        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maxZoomFactor
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.zoomScale = snappedZoom(min(max(zoom, 1), Self.maxZoomFactor))
        let z = scrollView.zoomScale
        scrollView.contentOffset = snapped(CGPoint(x: offsetInUnits.x * factor * z, y: offsetInUnits.y * factor * z))
        renderer.setNeedsRender()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        let zoom = snappedZoom(scale)
        if abs(zoom - scrollView.zoomScale) > 0.000001 {
            scrollView.zoomScale = zoom
        }
        snapContentOffset()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { snapContentOffset() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        snapContentOffset()
    }

    private func snappedZoom(_ zoom: CGFloat) -> CGFloat {
        guard let layout else { return zoom }
        let widthInPixels = (layout.contentSize.width / pixel).rounded()
        let snapped = (zoom * widthInPixels).rounded() / widthInPixels
        return min(max(snapped, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
    }

    private func snapped(_ offset: CGPoint) -> CGPoint {
        let maxX = max(scrollView.contentSize.width - scrollView.bounds.width, 0)
        let maxY = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
        let p = pixel
        return CGPoint(
            x: (min(max(offset.x, 0), maxX) / p).rounded() * p,
            y: (min(max(offset.y, 0), maxY) / p).rounded() * p
        )
    }

    private func snapContentOffset() {
        let target = snapped(scrollView.contentOffset)
        if target != scrollView.contentOffset {
            scrollView.contentOffset = target
        }
    }

    // MARK: - Strokes

    /// Canvas units per page unit (1000 page units = width of the widest page).
    private var canvasUnitsPerPageUnit: CGFloat {
        (layout?.pages.map(\.frame.width).max() ?? scrollView.bounds.width) / 1000
    }

    private func handle(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        // A selection: the Pencil grabs it when touching it, and puts it down when touching elsewhere.
        if phase == .down, let first = samples.first, inkView.live == nil, eraserSnapshot == nil, lassoPoints == nil {
            if let selection, selection.contains(first.location, tolerance: touchTolerance) {
                moveStart = (first.location, selection.offset)
                pencilMoving = true
                return
            }
            if selection != nil { commitSelection() }
        }
        if pencilMoving {
            switch phase {
            case .move:
                if let last = samples.last { moveSelection(to: last.location) }
            case .up, .cancel:
                moveStart = nil
                pencilMoving = false
            case .down:
                break
            }
            return
        }
        if (tool == .lasso && inkView.live == nil && eraserSnapshot == nil) || lassoPoints != nil {
            handleLasso(phase, samples)
            return
        }
        if (tool == .eraser && inkView.live == nil) || eraserSnapshot != nil {
            handleEraser(phase, samples)
            return
        }
        switch phase {
        case .down:
            guard let first = samples.first else { return }
            let zoom = scrollView.zoomScale
            // Width in page units, converted to canvas units; not divided by the zoom.
            let stroke = InkStroke(width: CGFloat(widthSlider.value) * canvasUnitsPerPageUnit, color: penColor)
            inkView.live = stroke
            stroke.points += modeler.begin(at: first.location, time: first.time, unitsPerPoint: 1 / zoom)
            refreshLive(stroke, from: 0)
        case .move:
            guard let stroke = inkView.live else { return }
            let start = max(stroke.points.count - 1, 0)
            for sample in samples {
                stroke.points += modeler.move(to: sample.location, time: sample.time)
            }
            refreshLive(stroke, from: start)
        case .up:
            guard let stroke = inkView.live, let last = samples.last else { return }
            let start = max(stroke.points.count - 1, 0)
            stroke.points += modeler.end(at: last.location, time: last.time)
            if stroke.points.isEmpty { stroke.points = [last.location] }
            let dirty = Array(stroke.points[min(start, stroke.points.count - 1)...]) + inkView.prediction
            inkView.prediction = []
            inkView.live = nil
            let step = 2 * canvasUnitsPerPageUnit
            if tool == .pen, InkGeometry.isScribbleOverInk(stroke, others: inkView.strokes,
                                             minSwings: Int(swingsSlider.value.rounded()),
                                             minInkCrossings: Int(inkCrossSlider.value.rounded()), step: step) {
                // A scribble: erase the scribble itself, every stroke it touches, and every stroke
                // that lies mostly inside the scribbled area (its convex hull, widened by half the
                // pen width), so small untouched strokes of a character go too.
                let hull = InkGeometry.convexHull(stroke.points)
                // Widen the area by a quarter of the scribble's smaller extent, so the tops and
                // bottoms of characters that a flat, wavy scratch-out only partly covers go too.
                let extent = stroke.bounds
                let margin = stroke.width / 2 + min(extent.width, extent.height) * 0.25
                let minInside = CGFloat(scribbleAreaSlider.value)
                let targets = inkView.strokes.filter {
                    InkGeometry.touches(stroke, $0)
                        || InkGeometry.fractionInside($0, hull: hull, margin: margin) >= minInside
                }
                if !targets.isEmpty {
                    pushUndo(inkView.strokes)
                    let ids = Set(targets.map(ObjectIdentifier.init))
                    inkView.strokes.removeAll { ids.contains(ObjectIdentifier($0)) }
                }
                inkView.setNeedsDisplay()
                return
            }
            pushUndo(inkView.strokes)
            inkView.strokes.append(stroke)
            inkView.invalidate(dirty, width: stroke.width)
        case .cancel:
            if let stroke = inkView.live {
                let dirty = stroke.points + inkView.prediction
                inkView.live = nil
                inkView.prediction = []
                inkView.invalidate(dirty, width: stroke.width)
            }
        }
    }

    // MARK: - Lasso

    /// Touch slop in canvas units (constant on screen).
    private var touchTolerance: CGFloat { 16 / scrollView.zoomScale }

    private func handleLasso(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        switch phase {
        case .down:
            lassoPoints = samples.map(\.location)
        case .move:
            lassoPoints?.append(contentsOf: samples.map(\.location))
        case .up:
            var lasso = lassoPoints ?? []
            lasso.append(contentsOf: samples.map(\.location))
            lassoPoints = nil
            selectStrokes(in: lasso)
        case .cancel:
            lassoPoints = nil
        }
        updateOverlay()
    }

    /// Take the strokes inside (or touching) the lasso out of the list and hold them as the selection.
    private func selectStrokes(in lasso: [CGPoint]) {
        let picked = InkSelection.pick(inkView.strokes, lasso: lasso)
        guard !picked.isEmpty else { return }
        let snapshot = inkView.strokes
        let ids = Set(picked.map(ObjectIdentifier.init))
        inkView.strokes.removeAll { ids.contains(ObjectIdentifier($0)) }
        selection = InkSelection(strokes: picked, outline: lasso, snapshot: snapshot)
    }

    private func moveSelection(to point: CGPoint) {
        guard let selection, let moveStart else { return }
        selection.offset = CGPoint(x: moveStart.offset.x + point.x - moveStart.point.x,
                                   y: moveStart.offset.y + point.y - moveStart.point.y)
        inkView.selection = selection.render
        updateOverlay()
    }

    /// Put the selection down where it is: the move is baked into the points. Taking the
    /// selection, moving it and putting it down is one undo step.
    private func commitSelection() {
        guard let selection else { return }
        if selection.isMoved {
            pushUndo(selection.snapshot)
            inkView.strokes += selection.placedStrokes()
        } else {
            inkView.strokes = selection.snapshot
        }
        self.selection = nil
        moveStart = nil
        pencilMoving = false
        updateOverlay()
    }

    /// Undo while selected: back to how it was before the selection was taken.
    private func cancelSelection() {
        guard let selection else { return }
        inkView.strokes = selection.snapshot
        self.selection = nil
        moveStart = nil
        pencilMoving = false
        updateOverlay()
    }

    // MARK: - Finger gestures for the selection

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === selectionPan else { return true }
        // Only a drag that starts on the selection moves it; anything else scrolls as before.
        guard let selection else { return false }
        return selection.contains(gestureRecognizer.location(in: contentView), tolerance: touchTolerance)
    }

    @objc private func selectionPanned(_ pan: UIPanGestureRecognizer) {
        let p = pan.location(in: contentView)
        switch pan.state {
        case .began:
            if let selection { moveStart = (p, selection.offset) }
        case .changed:
            moveSelection(to: p)
        default:
            moveStart = nil
        }
    }

    @objc private func tappedCanvas(_ tap: UITapGestureRecognizer) {
        guard let selection else { return }
        if !selection.contains(tap.location(in: contentView), tolerance: touchTolerance) {
            commitSelection()
        }
    }

    // MARK: - Eraser

    private func handleEraser(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        let radius = CGFloat(eraserSizeSlider.value) / 2 * canvasUnitsPerPageUnit
        switch phase {
        case .down:
            guard let first = samples.first else { return }
            eraserSnapshot = inkView.strokes
            eraserChanged = false
            lastEraserCenter = first.location
            erase(at: first.location, radius: radius)
        case .move:
            for sample in samples {
                // Fill the gap between input samples so fast movements still erase continuously.
                let from = lastEraserCenter ?? sample.location
                let distance = hypot(sample.location.x - from.x, sample.location.y - from.y)
                let steps = max(Int((distance / max(radius / 2, 0.5)).rounded(.up)), 1)
                for k in 1...steps {
                    let t = CGFloat(k) / CGFloat(steps)
                    erase(at: CGPoint(x: from.x + (sample.location.x - from.x) * t,
                                      y: from.y + (sample.location.y - from.y) * t), radius: radius)
                }
                lastEraserCenter = sample.location
            }
        case .up, .cancel:
            if eraserChanged, let snapshot = eraserSnapshot {
                pushUndo(snapshot)
            }
            eraserSnapshot = nil
            lastEraserCenter = nil
            eraserCursor.isHidden = true
        }
    }

    private func erase(at center: CGPoint, radius: CGFloat) {
        let extra = CGFloat(eraseExtraSlider.value) * canvasUnitsPerPageUnit
        var result: [InkStroke] = []
        var changed = false
        var widest: CGFloat = 0
        for stroke in inkView.strokes {
            if let pieces = InkGeometry.erase(stroke, center: center, radius: radius, extra: extra) {
                result += pieces
                changed = true
                widest = max(widest, stroke.width)
            } else {
                result.append(stroke)
            }
        }
        if changed {
            inkView.strokes = result
            eraserChanged = true
            inkView.invalidate([center], width: 2 * (radius + extra + widest) + 2)
        }
        showEraserCursor(at: center, radius: radius)
    }

    private func showEraserCursor(at center: CGPoint, radius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        eraserCursor.isHidden = false
        eraserCursor.lineWidth = 1 / scrollView.zoomScale
        eraserCursor.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                     width: radius * 2, height: radius * 2), transform: nil)
        CATransaction.commit()
    }

    /// Redraw the new part of the live stroke, the old prediction and the new prediction.
    private func refreshLive(_ stroke: InkStroke, from start: Int) {
        let oldPrediction = inkView.prediction
        inkView.prediction = modeler.predict()
        let tail = stroke.points.isEmpty ? [] : Array(stroke.points[min(start, stroke.points.count - 1)...])
        inkView.invalidate(tail + oldPrediction + inkView.prediction, width: stroke.width)
    }

    // MARK: - CI only

    /// `-FlowNoteDemoInk YES` draws a sample stroke through the modeler at launch;
    /// `-FlowNoteZoom <factor>` starts zoomed in on page 1's top-left corner.
    private func applyDebugOptionsIfNeeded() {
        guard !appliedDebugOptions, let layout, let page = layout.pages.first?.frame else { return }
        appliedDebugOptions = true
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "FlowNoteDemoInk") {
            let points = (0...240).map { i -> CGPoint in
                let x = CGFloat(i)
                return CGPoint(x: page.minX + 220 + x, y: page.minY + 160 + sin(x / 9) * 20)
            }
            handle(.down, [.init(location: points[0], time: 0)])
            for (i, p) in points.enumerated().dropFirst() {
                handle(.move, [.init(location: p, time: Double(i) / 240)])
            }
            handle(.up, [.init(location: points.last!, time: Double(points.count) / 240)])
        }
        if defaults.bool(forKey: "FlowNoteDemoLasso") {
            // Two lasso moves in a row: a second stroke (a straight line under the wave) is drawn,
            // then the wave is lassoed and moved down-right and put down, then the line is lassoed
            // and moved down and put down. Both must end up moved, with nothing left behind.
            let line = (0...200).map { CGPoint(x: page.minX + 220 + CGFloat($0), y: page.minY + 260) }
            handle(.down, [.init(location: line[0], time: 30)])
            handle(.move, line.dropFirst().enumerated().map { .init(location: $1, time: 30 + Double($0 + 1) / 240) })
            handle(.up, [.init(location: line.last!, time: 31)])

            func lassoAndMove(_ rect: CGRect, by delta: CGPoint) {
                let lasso = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                             CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
                selectStrokes(in: lasso)
                guard let selection else { return }
                let start = CGPoint(x: rect.midX, y: rect.midY)
                moveStart = (start, selection.offset)
                moveSelection(to: CGPoint(x: start.x + delta.x, y: start.y + delta.y))
                commitSelection()
            }
            lassoAndMove(CGRect(x: page.minX + 200, y: page.minY + 125, width: 280, height: 70), by: CGPoint(x: 120, y: 250))
            lassoAndMove(CGRect(x: page.minX + 200, y: page.minY + 245, width: 260, height: 30), by: CGPoint(x: 0, y: 330))
        }
        if defaults.bool(forKey: "FlowNoteDemoScribble") {
            // A wavy scratch-out across the demo stroke: it must be detected and erase it.
            let points = (0...520).map { i -> CGPoint in
                let x = CGFloat(i) / 2
                return CGPoint(x: page.minX + 210 + x, y: page.minY + 160 + sin(x / 7) * 28)
            }
            handle(.down, [.init(location: points[0], time: 10)])
            for (i, p) in points.enumerated().dropFirst() {
                handle(.move, [.init(location: p, time: 10 + Double(i) / 240)])
            }
            handle(.up, [.init(location: points.last!, time: 10 + Double(points.count) / 240)])
        }
        let factor = defaults.double(forKey: "FlowNoteZoom")
        if factor > 1 {
            scrollView.zoomScale = snappedZoom(min(CGFloat(factor), Self.maxZoomFactor))
            let z = scrollView.zoomScale
            scrollView.contentOffset = snapped(CGPoint(x: (page.minX + 180) * z, y: (page.minY + 110) * z))
            renderer.setNeedsRender()
        }
    }
}
