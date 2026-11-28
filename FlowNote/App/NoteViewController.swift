import PencilKit
import UIKit

/// The whole app: the bundled PDF with a PencilKit canvas on top.
///
/// PKCanvasView is itself the zooming scroll view. That is what keeps the ink sharp at any
/// zoom (PencilKit re-renders strokes for the current zoom, like the Notes app). The PDF
/// pages are inserted at the very back of the canvas's own zooming content view, so PDF and
/// ink share one coordinate system and UIScrollView moves them together — including during
/// the rubber-band bounce. Nothing has to "follow" the canvas.
///
/// Zoom and scroll position are snapped to device pixels when a gesture ends, so the
/// content does not rest on half pixels.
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

    /// Zoom scale at which the content width equals the window width. Changes on rotation
    /// and when the window is resized (Split View, Stage Manager).
    private var fitScale: CGFloat = 0
    private var appliedDebugOptions = false
    private var diagnostics: [String] = []

    private var pixel: CGFloat {
        let scale = view.window?.screen.scale ?? traitCollection.displayScale
        return 1 / max(scale, 1)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5

        canvasView.frame = view.bounds
        canvasView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvasView.delegate = self
        canvasView.drawingPolicy = UserDefaults.standard.bool(forKey: "FlowNoteFingerDraws") ? .anyInput : .pencilOnly
        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.alwaysBounceVertical = true
        canvasView.contentInsetAdjustmentBehavior = .never
        canvasView.tool = PKInkingTool(.pen, color: .black, width: 2)
        view.addSubview(canvasView)

        pagesView.frame = CGRect(origin: .zero, size: layout.contentSize)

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
        attachPagesView()
        applyDebugOptionsIfNeeded()
    }

    // MARK: - PDF inside the canvas content

    /// The view that the canvas scales when zooming (the one ink is drawn in).
    private func zoomContentView() -> UIView? {
        let selector = #selector(UIScrollViewDelegate.viewForZooming(in:))
        if canvasView.responds(to: selector),
           let view = canvasView.perform(selector, with: canvasView)?.takeUnretainedValue() as? UIView,
           view !== pagesView {
            note("zoom view via viewForZooming: \(type(of: view))")
            return view
        }
        // Fallback: the subview the scroll view has scaled to the current zoom.
        let zoom = canvasView.zoomScale
        if abs(zoom - 1) > 0.001,
           let view = canvasView.subviews.first(where: { abs($0.transform.a - zoom) < 0.0001 && $0 !== pagesView }) {
            note("zoom view via transform match: \(type(of: view))")
            return view
        }
        return nil
    }

    private func attachPagesView() {
        if let parent = pagesView.superview {
            if parent.subviews.first !== pagesView {
                parent.sendSubviewToBack(pagesView)
            }
            return
        }
        guard let content = zoomContentView() else {
            note("zoom content view not found yet")
            return
        }
        content.insertSubview(pagesView, at: 0)
        note("pages view inserted; content subviews: \(content.subviews.map { String(describing: type(of: $0)) })")
    }

    // MARK: - Zoom

    private func updateZoomRange() {
        let width = canvasView.bounds.width
        guard width > 0 else { return }
        let newFit = width / layout.contentSize.width
        guard abs(newFit - fitScale) > 0.0001 else { return }

        // Keep the same zoom relative to "fit width" across rotation / window resizing,
        // and keep the same spot of the document at the top of the window.
        let relativeZoom = fitScale > 0 ? canvasView.zoomScale / fitScale : 1
        let topInDocument = fitScale > 0 ? canvasView.contentOffset.y / canvasView.zoomScale : 0

        fitScale = newFit
        canvasView.minimumZoomScale = newFit
        canvasView.maximumZoomScale = newFit * Self.maxZoomFactor
        canvasView.zoomScale = snappedZoom(newFit * min(max(relativeZoom, 1), Self.maxZoomFactor))
        updateContentSize()
        canvasView.contentOffset = snapped(CGPoint(x: canvasView.contentOffset.x, y: topInDocument * canvasView.zoomScale))
    }

    /// A zoom at which the whole-point content width is a whole number of device pixels,
    /// kept inside the allowed range.
    private func snappedZoom(_ zoom: CGFloat) -> CGFloat {
        let widthInPixels = layout.contentSize.width / pixel
        let snapped = (zoom * widthInPixels).rounded() / widthInPixels
        return min(max(snapped, canvasView.minimumZoomScale), canvasView.maximumZoomScale)
    }

    /// Offset rounded to device pixels and clamped to the scrollable range.
    private func snapped(_ offset: CGPoint) -> CGPoint {
        let maxX = max(canvasView.contentSize.width - canvasView.bounds.width, 0)
        let maxY = max(canvasView.contentSize.height - canvasView.bounds.height, 0)
        let p = pixel
        return CGPoint(
            x: (min(max(offset.x, 0), maxX) / p).rounded() * p,
            y: (min(max(offset.y, 0), maxY) / p).rounded() * p
        )
    }

    /// Only touch contentSize when it really changes; resetting it re-lays-out the canvas.
    private func updateContentSize() {
        let zoom = canvasView.zoomScale
        let size = CGSize(width: layout.contentSize.width * zoom, height: layout.contentSize.height * zoom)
        let current = canvasView.contentSize
        if abs(current.width - size.width) > 0.5 || abs(current.height - size.height) > 0.5 {
            canvasView.contentSize = size
        }
    }

    private func snapContentOffset() {
        let target = snapped(canvasView.contentOffset)
        if target != canvasView.contentOffset {
            canvasView.contentOffset = target
        }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        let zoom = snappedZoom(scale)
        if abs(zoom - canvasView.zoomScale) > 0.00001 {
            canvasView.zoomScale = zoom
        }
        updateContentSize()
        snapContentOffset()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { snapContentOffset() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        snapContentOffset()
    }

    // MARK: - Checks used by CI (simulator screenshots / UI tests); inert in normal use

    /// Launch arguments used only by CI:
    /// - `-FlowNoteDemoInk YES`: add sample strokes, including one tracing the edge of page 1,
    ///   so a screenshot shows whether ink and PDF line up.
    /// - `-FlowNoteZoom <factor>`: start zoomed in on the top-left corner of page 1.
    /// - `-FlowNoteFingerDraws YES`: let a finger draw, so UI tests can make a real stroke.
    /// - `-FlowNoteDiagnostics YES`: write layout notes to Documents/flownote-diagnostics.txt.
    private func applyDebugOptionsIfNeeded() {
        guard !appliedDebugOptions, fitScale > 0 else { return }
        appliedDebugOptions = true
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "FlowNoteFingerDraws") {
            // A wide pen: on the CI simulator, synthetic strokes around 2 pt wide do not render.
            toolPicker.selectedTool = PKInkingTool(.pen, color: .black, width: 8)
            canvasView.tool = toolPicker.selectedTool
        }
        if defaults.bool(forKey: "FlowNoteDemoInk"), let first = layout.pages.first?.frame {
            canvasView.drawing = Self.demoDrawing(page: first)
        }
        let factor = defaults.double(forKey: "FlowNoteZoom")
        if factor > 1, let first = layout.pages.first?.frame {
            canvasView.zoomScale = snappedZoom(fitScale * min(CGFloat(factor), Self.maxZoomFactor))
            updateContentSize()
            let zoom = canvasView.zoomScale
            canvasView.contentOffset = snapped(CGPoint(x: (first.minX - 12) * zoom, y: (first.minY - 12) * zoom))
        }
        attachPagesView()
        if defaults.bool(forKey: "FlowNoteDiagnostics") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.writeDiagnostics() }
        }
    }

    private func note(_ line: String) {
        if UserDefaults.standard.bool(forKey: "FlowNoteDiagnostics") { diagnostics.append(line) }
    }

    private func writeDiagnostics() {
        var lines = diagnostics
        lines.append("zoom=\(canvasView.zoomScale) fit=\(fitScale) offset=\(canvasView.contentOffset) contentSize=\(canvasView.contentSize) pixel=\(pixel)")
        lines.append("pagesView.superview=\(pagesView.superview.map { String(describing: type(of: $0)) } ?? "nil")")
        func dump(_ v: UIView, _ depth: Int) {
            guard depth < 4 else { return }
            lines.append(String(repeating: "  ", count: depth) + "\(type(of: v)) frame=\(v.frame) bounds=\(v.bounds) transform.a=\(v.transform.a) layer=\(type(of: v.layer))")
            v.subviews.forEach { dump($0, depth + 1) }
        }
        dump(canvasView, 0)
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("flownote-diagnostics.txt"), atomically: true, encoding: .utf8)
    }

    private static func demoDrawing(page: CGRect) -> PKDrawing {
        func stroke(_ points: [CGPoint], color: UIColor, width: CGFloat) -> PKStroke {
            let strokePoints = points.enumerated().map { index, point in
                PKStrokePoint(
                    location: point,
                    timeOffset: TimeInterval(index) * 0.01,
                    size: CGSize(width: width, height: width),
                    opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
                )
            }
            return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: strokePoints, creationDate: Date()))
        }
        // Trace the page edge with points about 1 pt apart, like real Pencil input.
        func edge(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
            let n = max(Int(hypot(b.x - a.x, b.y - a.y)), 1)
            return (0...n).map { i in
                let t = CGFloat(i) / CGFloat(n)
                return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
        }
        let corners = [
            CGPoint(x: page.minX, y: page.minY), CGPoint(x: page.maxX, y: page.minY),
            CGPoint(x: page.maxX, y: page.maxY), CGPoint(x: page.minX, y: page.maxY),
            CGPoint(x: page.minX, y: page.minY),
        ]
        let border = zip(corners, corners.dropFirst()).flatMap { edge(from: $0, to: $1) }
        // Synthetic strokes thinner than about 2 pt are not rendered by PencilKit (seen in CI),
        // so the demo uses wider ones. Real Pencil input is not affected by this.
        func wave(_ y: CGFloat, amplitude: CGFloat, period: CGFloat) -> [CGPoint] {
            (0..<200).map { i in
                CGPoint(x: page.minX + 200 + CGFloat(i), y: page.minY + y + sin(CGFloat(i) / period) * amplitude)
            }
        }
        return PKDrawing(strokes: [
            stroke(border, color: .systemRed, width: 2.5),
            stroke(wave(120, amplitude: 18, period: 8), color: .systemRed, width: 2.5),
            stroke(wave(160, amplitude: 6, period: 5), color: .systemBlue, width: 2.5),
            stroke(wave(200, amplitude: 6, period: 5), color: .black, width: 4),
        ])
    }
}
