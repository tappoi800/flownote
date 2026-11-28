import PDFKit
import UIKit

/// The Ink version of the note: the bundled PDF in a zooming scroll view, with strokes modeled
/// by Google's Ink Stroke Modeler and drawn by FlowNote itself.
///
/// - Coordinate system: one canvas unit is one screen point when the page column fits the
///   window width (zoom 1.0), as in the PencilKit version.
/// - Pen: one constant-width black pen; pressure and tilt are ignored. The width slider sets the
///   width as it looks on screen while writing (stored as width / zoom in canvas units).
/// - Ink is drawn by `InkOverlayView` in screen space at the screen's resolution, with the same
///   code for the stroke being written and for committed strokes.
/// - Apple Pencil draws; fingers scroll and pinch-zoom only.
/// - No palette, eraser or undo in this version, and nothing is saved.
final class InkNoteViewController: UIViewController, UIScrollViewDelegate {
    static let maxZoomFactor: CGFloat = 8
    static let widthRange: ClosedRange<Float> = 0.5...8
    static let defaultWidth: Float = 2

    private let document = PDFLayout.bundledDocument()
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let overlay = InkOverlayView()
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

        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlay)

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
            widthLabel.widthAnchor.constraint(equalToConstant: 64),
            widthSlider.widthAnchor.constraint(equalToConstant: 200),
            panel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            panel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }

    @objc private func widthChanged() {
        widthLabel.text = String(format: "%.1f pt", widthSlider.value)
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
            overlay.strokes.forEach { $0.scale(by: factor) }
        }

        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maxZoomFactor
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.zoomScale = snappedZoom(min(max(zoom, 1), Self.maxZoomFactor))
        let z = scrollView.zoomScale
        scrollView.contentOffset = snapped(CGPoint(x: offsetInUnits.x * factor * z, y: offsetInUnits.y * factor * z))
        overlay.follow(zoom: z, offset: scrollView.contentOffset)
        overlay.setNeedsDisplay()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        overlay.follow(zoom: scrollView.zoomScale, offset: scrollView.contentOffset)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        overlay.follow(zoom: scrollView.zoomScale, offset: scrollView.contentOffset)
    }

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

    private func handle(_ phase: PencilStrokeRecognizer.Phase, _ samples: [PencilStrokeRecognizer.Sample]) {
        switch phase {
        case .down:
            guard let first = samples.first else { return }
            let zoom = scrollView.zoomScale
            // The slider value is the on-screen width at the moment of writing.
            let stroke = InkStroke(width: CGFloat(widthSlider.value) / zoom)
            overlay.live = stroke
            stroke.points += modeler.begin(at: first.location, time: first.time, unitsPerPoint: 1 / zoom)
            refreshLive(stroke, from: 0)
        case .move:
            guard let stroke = overlay.live else { return }
            let start = max(stroke.points.count - 1, 0)
            for sample in samples {
                stroke.points += modeler.move(to: sample.location, time: sample.time)
            }
            refreshLive(stroke, from: start)
        case .up:
            guard let stroke = overlay.live, let last = samples.last else { return }
            let start = max(stroke.points.count - 1, 0)
            stroke.points += modeler.end(at: last.location, time: last.time)
            if stroke.points.isEmpty { stroke.points = [last.location] }
            let dirty = Array(stroke.points[min(start, stroke.points.count - 1)...]) + overlay.prediction
            overlay.prediction = []
            overlay.live = nil
            overlay.strokes.append(stroke)
            overlay.invalidate(dirty, width: stroke.width)
        case .cancel:
            if let stroke = overlay.live {
                let dirty = stroke.points + overlay.prediction
                overlay.live = nil
                overlay.prediction = []
                overlay.invalidate(dirty, width: stroke.width)
            }
        }
    }

    /// Redraw the new part of the live stroke, the old prediction and the new prediction.
    private func refreshLive(_ stroke: InkStroke, from start: Int) {
        let oldPrediction = overlay.prediction
        overlay.prediction = modeler.predict()
        let tail = stroke.points.isEmpty ? [] : Array(stroke.points[min(start, stroke.points.count - 1)...])
        overlay.invalidate(tail + oldPrediction + overlay.prediction, width: stroke.width)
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
            overlay.follow(zoom: z, offset: scrollView.contentOffset)
        }
    }
}
