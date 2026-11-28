import PencilKit
import UIKit

/// The whole app: the bundled PDF with a PencilKit canvas on top.
///
/// PKCanvasView is itself the zooming scroll view. That is what keeps the ink sharp at any
/// zoom (PencilKit re-renders strokes for the current zoom, like the Notes app). The PDF
/// pages are drawn in a separate view behind the transparent canvas and follow its
/// scroll position and zoom.
///
/// - Apple Pencil draws; fingers only scroll and pinch-zoom (`drawingPolicy = .pencilOnly`).
/// - Tools come from the standard PKToolPicker.
/// - Nothing is saved: the ink lives only as long as the window.
final class NoteViewController: UIViewController, PKCanvasViewDelegate {
    /// How far you can zoom in, relative to "page width fits the window".
    static let maxZoomFactor: CGFloat = 8

    private let layout = PDFLayout.bundled()
    private let canvasView = PKCanvasView()
    private let toolPicker = PKToolPicker()
    private lazy var pagesView = PDFPagesView(layout: layout)
    private let pagesContainer = UIView()

    /// Zoom scale at which the content width equals the window width. Changes on rotation
    /// and when the window is resized (Split View, Stage Manager).
    private var fitScale: CGFloat = 0
    private var appliedDebugOptions = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5

        canvasView.frame = view.bounds
        canvasView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvasView.delegate = self
        canvasView.drawingPolicy = .pencilOnly
        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.alwaysBounceVertical = true
        canvasView.showsHorizontalScrollIndicator = true
        canvasView.showsVerticalScrollIndicator = true
        canvasView.contentInsetAdjustmentBehavior = .never
        canvasView.tool = PKInkingTool(.pen, color: .black, width: 2)

        // The PDF sits in its own layer *behind* the transparent canvas (a sibling, not a
        // subview), so the ink is always on top. It follows the canvas's scroll and zoom.
        pagesContainer.frame = view.bounds
        pagesContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pagesContainer.clipsToBounds = true
        pagesContainer.isUserInteractionEnabled = false
        // Scale around the top-left corner so the transform maps unzoomed points to zoomed ones.
        pagesView.layer.anchorPoint = .zero
        pagesView.layer.position = .zero
        pagesContainer.addSubview(pagesView)
        view.addSubview(pagesContainer)
        view.addSubview(canvasView)

        toolPicker.addObserver(canvasView)
        toolPicker.setVisible(true, forFirstResponder: canvasView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        canvasView.becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateZoomRange()
        applyDebugOptionsIfNeeded()
    }

    // MARK: - Zoom

    private func updateZoomRange() {
        let width = canvasView.bounds.width
        guard width > 0 else { return }
        let newFit = width / layout.contentSize.width
        guard abs(newFit - fitScale) > 0.0001 else {
            syncContent()
            return
        }

        // Keep the same zoom relative to "fit width" across rotation / window resizing,
        // and keep the same spot of the document at the top of the window.
        let relativeZoom = fitScale > 0 ? canvasView.zoomScale / fitScale : 1
        let topInDocument = fitScale > 0 ? canvasView.contentOffset.y / canvasView.zoomScale : 0

        fitScale = newFit
        canvasView.minimumZoomScale = newFit
        canvasView.maximumZoomScale = newFit * Self.maxZoomFactor
        canvasView.zoomScale = newFit * min(max(relativeZoom, 1), Self.maxZoomFactor)
        syncContent()

        let maxY = max(canvasView.contentSize.height - canvasView.bounds.height, 0)
        canvasView.contentOffset = CGPoint(
            x: min(canvasView.contentOffset.x, max(canvasView.contentSize.width - canvasView.bounds.width, 0)),
            y: min(max(topInDocument * canvasView.zoomScale, 0), maxY)
        )
    }

    /// Make the scrollable area and the PDF pages match the current zoom.
    private func syncContent() {
        let zoom = canvasView.zoomScale
        let size = CGSize(width: layout.contentSize.width * zoom, height: layout.contentSize.height * zoom)
        if canvasView.contentSize != size {
            canvasView.contentSize = size
        }
        followCanvas()
    }

    /// Place the PDF exactly under the canvas content: same zoom, same scroll position.
    private func followCanvas() {
        let zoom = canvasView.zoomScale
        let offset = canvasView.contentOffset
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pagesView.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        pagesView.layer.position = CGPoint(x: -offset.x, y: -offset.y)
        CATransaction.commit()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        followCanvas()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        followCanvas()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        syncContent()
    }

    // MARK: - Checks used by CI (simulator screenshots); inert in normal use

    /// Launch arguments `-FlowNoteZoom <factor>` and `-FlowNoteDemoInk YES` let the CI job
    /// zoom in and add a few strokes, so a screenshot can show whether ink and PDF stay sharp.
    private func applyDebugOptionsIfNeeded() {
        guard !appliedDebugOptions, fitScale > 0 else { return }
        appliedDebugOptions = true
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "FlowNoteDemoInk") {
            canvasView.drawing = Self.demoDrawing(near: layout.pages.first?.frame ?? .zero)
        }
        let factor = defaults.double(forKey: "FlowNoteZoom")
        if factor > 1, let first = layout.pages.first?.frame {
            canvasView.zoomScale = fitScale * min(CGFloat(factor), Self.maxZoomFactor)
            syncContent()
            let zoom = canvasView.zoomScale
            canvasView.contentOffset = CGPoint(x: (first.minX + 195) * zoom, y: (first.minY + 150) * zoom)
        }
    }

    private static func demoDrawing(near page: CGRect) -> PKDrawing {
        let origin = CGPoint(x: page.minX + 60, y: page.minY + 120)
        func stroke(_ points: [CGPoint], color: UIColor, width: CGFloat) -> PKStroke {
            let strokePoints = points.enumerated().map { index, point in
                PKStrokePoint(
                    location: CGPoint(x: origin.x + point.x, y: origin.y + point.y),
                    timeOffset: TimeInterval(index) * 0.01,
                    size: CGSize(width: width, height: width),
                    opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
                )
            }
            return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: strokePoints, creationDate: Date()))
        }
        // Points about 1 pt apart, like real Pencil input.
        let redWave = (0..<200).map { i -> CGPoint in
            CGPoint(x: 140 + CGFloat(i), y: 60 + sin(CGFloat(i) / 8) * 18)
        }
        func line(_ y: CGFloat) -> [CGPoint] {
            (0..<200).map { i in CGPoint(x: 140 + CGFloat(i), y: y + sin(CGFloat(i) / 5) * 6) }
        }
        // Synthetic strokes thinner than about 2 pt are not rendered by PencilKit (seen in CI),
        // so the demo uses wider ones. Real Pencil input is not affected by this.
        return PKDrawing(strokes: [
            stroke(redWave, color: .systemRed, width: 2.5),
            stroke(line(100), color: .systemBlue, width: 2.5),
            stroke(line(140), color: .black, width: 4),
        ])
    }
}
