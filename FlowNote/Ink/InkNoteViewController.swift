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
/// - Ink is drawn by `InkCanvasView` inside the zooming content, above the PDF, so it always moves
///   with the PDF (also during zoom animations and the bounce back). When a zoom ends or the
///   visible area moves out of the drawn region, it is redrawn at the screen's resolution for the
///   current zoom. The stroke being written and committed strokes use the same drawing code.
/// - Apple Pencil draws; fingers scroll and pinch-zoom only.
/// - No palette, eraser or undo in this version, and nothing is saved.
final class InkNoteViewController: UIViewController, UIScrollViewDelegate {
    static let maxZoomFactor: CGFloat = 8
    /// Pen width in page units (1000 = width of the widest page).
    static let widthRange: ClosedRange<Float> = 0.5...8
    static let defaultWidth: Float = 2

    private let document = PDFLayout.bundledDocument()
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let inkView = InkCanvasView()
    private var pagesView: PDFPagesView?
    private var layout: PDFLayout?
    private var layoutWidth: CGFloat = 0

    private let modeler = InkModeler()
    private let input = PencilStrokeRecognizer(target: nil, action: nil)
    private let widthSlider = UISlider()
    private let widthLabel = UILabel()
    private var appliedDebugOptions = false

    private var screenScale: CGFloat { view.window?.screen.scale ?? traitCollection.displayScale }
    private var pixel: CGFloat { 1 / max(screenScale, 1) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.alwaysBounceVertical = true
        scrollView.bouncesZoom = true
        scrollView.backgroundColor = .clear
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)
        contentView.addSubview(inkView)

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

        setUpWidthControl()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = scrollView.bounds.width
        if width > 0, abs(width - layoutWidth) > 0.01 {
            relayout(forWidth: width)
        }
        applyDebugOptionsIfNeeded()
    }

    // MARK: - Width slider

    private func setUpWidthControl() {
        widthSlider.minimumValue = Self.widthRange.lowerBound
        widthSlider.maximumValue = Self.widthRange.upperBound
        widthSlider.value = Self.defaultWidth
        widthSlider.addTarget(self, action: #selector(widthChanged), for: .valueChanged)
        widthSlider.accessibilityIdentifier = "penWidth"
        widthLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        widthLabel.textAlignment = .right
        widthChanged()

        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        panel.layer.cornerRadius = 12
        panel.clipsToBounds = true
        let stack = UIStackView(arrangedSubviews: [widthLabel, widthSlider])
        stack.spacing = 10
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(stack)
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -6),
            widthLabel.widthAnchor.constraint(equalToConstant: 40),
            widthSlider.widthAnchor.constraint(equalToConstant: 200),
            panel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            panel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }

    @objc private func widthChanged() {
        widthLabel.text = String(format: "%.1f", widthSlider.value)
    }

    // MARK: - Layout (fit-width = zoom 1.0)

    private func relayout(forWidth width: CGFloat) {
        let factor = layoutWidth > 0 ? width / layoutWidth : 1
        let zoom = scrollView.zoomScale
        let offsetInUnits = CGPoint(x: scrollView.contentOffset.x / zoom, y: scrollView.contentOffset.y / zoom)

        let newLayout = PDFLayout(document: document, width: width, pixel: pixel)
        layout = newLayout
        layoutWidth = width

        scrollView.zoomScale = 1
        contentView.frame = CGRect(origin: .zero, size: newLayout.contentSize)
        scrollView.contentSize = newLayout.contentSize

        pagesView?.removeFromSuperview()
        let pages = PDFPagesView(layout: newLayout)
        pages.frame = contentView.bounds
        contentView.insertSubview(pages, at: 0)
        pagesView = pages

        if abs(factor - 1) > 0.0001 {
            // Window width changed (rotation, Split View): keep the ink on the same spot of the page.
            inkView.strokes.forEach { $0.scale(by: factor) }
        }

        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maxZoomFactor
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.zoomScale = snappedZoom(min(max(zoom, 1), Self.maxZoomFactor))
        let z = scrollView.zoomScale
        scrollView.contentOffset = snapped(CGPoint(x: offsetInUnits.x * factor * z, y: offsetInUnits.y * factor * z))
        contentView.bringSubviewToFront(inkView)
        redrawInkSharp()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    // MARK: - Ink region

    /// The visible area in canvas units.
    private var visibleRegion: CGRect {
        contentView.convert(scrollView.bounds, from: scrollView)
    }

    /// Redraw the ink at the screen's resolution for the current zoom, covering the visible area
    /// plus a margin for scrolling.
    private func redrawInkSharp() {
        let visible = visibleRegion
        let region = visible.insetBy(dx: -visible.width * 0.25, dy: -visible.height * 0.25)
        configureInk(region: region, scale: screenScale * scrollView.zoomScale)
    }

    /// While a pinch is in progress the ink is scaled with the content; cover enough area for
    /// zooming out (and the bounce back), at fit-width resolution. Sharpened when the zoom ends.
    private func redrawInkForZooming() {
        let visible = visibleRegion
        let size = CGSize(width: scrollView.bounds.width / 0.6, height: scrollView.bounds.height / 0.6)
        let region = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                            width: size.width, height: size.height)
        configureInk(region: region.union(visible), scale: screenScale)
    }

    private func configureInk(region: CGRect, scale: CGFloat) {
        // Clip to the document and align the region to the bitmap's pixels.
        let clipped = region.intersection(contentView.bounds)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return }
        let x0 = (clipped.minX * scale).rounded(.down) / scale
        let y0 = (clipped.minY * scale).rounded(.down) / scale
        let x1 = (clipped.maxX * scale).rounded(.up) / scale
        let y1 = (clipped.maxY * scale).rounded(.up) / scale
        inkView.configure(region: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), scale: scale)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !scrollView.isZooming, !scrollView.isZoomBouncing, layout != nil else { return }
        if !inkView.frame.contains(visibleRegion.insetBy(dx: 1, dy: 1)) {
            redrawInkSharp()
        }
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        redrawInkForZooming()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        let zoom = snappedZoom(scale)
        if abs(zoom - scrollView.zoomScale) > 0.000001 {
            scrollView.zoomScale = zoom
        }
        snapContentOffset()
        redrawInkWhenSettled()
    }

    /// Sharpen once any bounce animation has finished (the ink keeps moving with the PDF meanwhile).
    private func redrawInkWhenSettled() {
        if scrollView.isZoomBouncing || scrollView.isZooming {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.redrawInkWhenSettled() }
        } else {
            redrawInkSharp()
        }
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
        switch phase {
        case .down:
            guard let first = samples.first else { return }
            let zoom = scrollView.zoomScale
            // Width in page units, converted to canvas units; not divided by the zoom.
            let stroke = InkStroke(width: CGFloat(widthSlider.value) * canvasUnitsPerPageUnit)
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
        let factor = defaults.double(forKey: "FlowNoteZoom")
        if factor > 1 {
            scrollView.zoomScale = snappedZoom(min(CGFloat(factor), Self.maxZoomFactor))
            let z = scrollView.zoomScale
            scrollView.contentOffset = snapped(CGPoint(x: (page.minX + 180) * z, y: (page.minY + 110) * z))
            redrawInkSharp()
        }
    }
}
