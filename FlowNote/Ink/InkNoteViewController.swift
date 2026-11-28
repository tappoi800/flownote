import PDFKit
import UIKit

/// One stroke: the modeled points and the shape layer that draws them.
///
/// The same layer draws the stroke while it is being written and after the Pencil lifts; only
/// the provisional prediction at the tip is dropped at the end. Nothing is re-rendered at a
/// different resolution when the stroke is committed, so it looks exactly the same.
final class InkStroke {
    var points: [CGPoint] = []
    let layer = CAShapeLayer()

    init(lineWidth: CGFloat, contentsScale: CGFloat) {
        layer.strokeColor = UIColor.black.cgColor
        layer.fillColor = nil
        layer.lineWidth = lineWidth
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.contentsScale = contentsScale
    }

    func redraw(predicted: [CGPoint] = []) {
        let all = points + predicted
        let path = CGMutablePath()
        if let first = all.first {
            path.move(to: first)
            if all.count == 1 {
                path.addLine(to: first) // a dot, drawn by the round cap
            } else {
                path.addLines(between: all)
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.path = path
        CATransaction.commit()
    }
}

/// The Ink version of the note: the bundled PDF in a zooming scroll view, with strokes modeled
/// by Google's Ink Stroke Modeler and drawn by FlowNote itself.
///
/// - Coordinate system: one canvas unit is one screen point when the page column fits the
///   window width (zoom 1.0), as in the PencilKit version.
/// - Pen: one constant-width black pen (2 units); pressure and tilt are ignored.
/// - Ink is drawn with CAShapeLayers (vector paths) above the PDF inside the zoomed content.
///   They are rasterized at `screen scale x zoom`; after each zoom gesture the layers are
///   re-rasterized at the new zoom, so ink stays sharp when zoomed in.
/// - Apple Pencil draws; fingers scroll and pinch-zoom only.
/// - No palette, eraser or undo in this version, and nothing is saved.
final class InkNoteViewController: UIViewController, UIScrollViewDelegate {
    static let maxZoomFactor: CGFloat = 8
    static let lineWidth: CGFloat = 2

    private let document = PDFLayout.bundledDocument()
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let inkLayer = CALayer()
    private var pagesView: PDFPagesView?
    private var layout: PDFLayout?
    private var layoutWidth: CGFloat = 0

    private var strokes: [InkStroke] = []
    private var activeStroke: InkStroke?
    private let modeler = InkModeler()
    private let input = PencilStrokeRecognizer(target: nil, action: nil)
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
        inkLayer.zPosition = 1 // above the PDF pages
        contentView.layer.addSublayer(inkLayer)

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
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = scrollView.bounds.width
        if width > 0, abs(width - layoutWidth) > 0.01 {
            relayout(forWidth: width)
        }
        applyDebugOptionsIfNeeded()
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
        inkLayer.frame = contentView.bounds
        scrollView.contentSize = newLayout.contentSize

        pagesView?.removeFromSuperview()
        let pages = PDFPagesView(layout: newLayout)
        pages.frame = contentView.bounds
        contentView.insertSubview(pages, at: 0)
        pagesView = pages

        if abs(factor - 1) > 0.0001 {
            // Window width changed (rotation, Split View): keep the ink on the same spot of the page.
            for stroke in strokes {
                stroke.points = stroke.points.map { CGPoint(x: $0.x * factor, y: $0.y * factor) }
                stroke.layer.lineWidth *= factor
                stroke.redraw()
            }
        }

        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maxZoomFactor
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.zoomScale = snappedZoom(min(max(zoom, 1), Self.maxZoomFactor))
        let z = scrollView.zoomScale
        scrollView.contentOffset = snapped(CGPoint(x: offsetInUnits.x * factor * z, y: offsetInUnits.y * factor * z))
        rasterizeInkForCurrentZoom()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        let zoom = snappedZoom(scale)
        if abs(zoom - scrollView.zoomScale) > 0.000001 {
            scrollView.zoomScale = zoom
        }
        snapContentOffset()
        rasterizeInkForCurrentZoom()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { snapContentOffset() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        snapContentOffset()
    }

    /// Re-rasterize every stroke at the current zoom so it is drawn at the screen's resolution.
    private func rasterizeInkForCurrentZoom() {
        let scale = screenScale * scrollView.zoomScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for stroke in strokes where stroke.layer.contentsScale != scale {
            stroke.layer.contentsScale = scale
            stroke.layer.setNeedsDisplay()
        }
        activeStroke?.layer.contentsScale = scale
        CATransaction.commit()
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
            let stroke = InkStroke(lineWidth: Self.lineWidth, contentsScale: screenScale * scrollView.zoomScale)
            inkLayer.addSublayer(stroke.layer)
            activeStroke = stroke
            stroke.points += modeler.begin(at: first.location, time: first.time, unitsPerPoint: 1 / scrollView.zoomScale)
            stroke.redraw(predicted: modeler.predict())
        case .move:
            guard let stroke = activeStroke else { return }
            for sample in samples {
                stroke.points += modeler.move(to: sample.location, time: sample.time)
            }
            stroke.redraw(predicted: modeler.predict())
        case .up:
            guard let stroke = activeStroke, let last = samples.last else { return }
            stroke.points += modeler.end(at: last.location, time: last.time)
            if stroke.points.isEmpty { stroke.points = [last.location] }
            stroke.redraw()
            strokes.append(stroke)
            activeStroke = nil
        case .cancel:
            activeStroke?.layer.removeFromSuperlayer()
            activeStroke = nil
        }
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
            rasterizeInkForCurrentZoom()
        }
    }
}
