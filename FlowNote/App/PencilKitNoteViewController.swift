import PDFKit
import PencilKit
import UIKit

/// PencilKit version of the note (kept for comparison with the Ink version): the bundled PDF
/// with a PencilKit canvas on top.
///
/// Coordinate system: one canvas unit is one screen point when the page column fits the window
/// width, so the resting zoom is exactly 1.0. PencilKit renders committed ink at the canvas
/// zoom; at 1.0 that is the screen's own resolution, so ink stays as crisp after the Pencil
/// lifts as it was while drawing. When the window width changes (rotation, Split View, Stage
/// Manager) the layout and the existing ink are rescaled so fit-width stays at zoom 1.0.
///
/// PKCanvasView is itself the zooming scroll view. The PDF pages are inserted at the very back
/// of the canvas's own zooming content view, so PDF and ink move together. Zoom and scroll
/// position are snapped to device pixels when a gesture ends.
///
/// - Apple Pencil draws; fingers only scroll and pinch-zoom (`drawingPolicy = .pencilOnly`).
/// - Default tool: monoline pen (constant width). Other tools come from the standard PKToolPicker.
/// - Nothing is saved: the ink lives only as long as the window.
final class PencilKitNoteViewController: UIViewController, PKCanvasViewDelegate {
    /// How far you can zoom in, relative to "page width fits the window".
    static let maxZoomFactor: CGFloat = 8
    static let defaultTool = PKInkingTool(.monoline, color: .black, width: 2)

    private let document = PDFLayout.bundledDocument()
    private let canvasView = PKCanvasView()
    private let toolPicker = PKToolPicker()
    private var layout: PDFLayout?
    private var pagesView: PDFPagesView?

    /// Window width the current layout was built for.
    private var layoutWidth: CGFloat = 0
    /// Zoom at which the page column fits the window width (1.0 except in legacy mode).
    private var fitScale: CGFloat = 1
    /// CI comparison only (`-FlowNoteLegacyUnits YES`): the previous coordinate system,
    /// 1 canvas unit = 1 PDF point, where fit-width is a zoom like 1.139 instead of 1.0.
    private let legacyUnits = UserDefaults.standard.bool(forKey: "FlowNoteLegacyUnits")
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
        view.addSubview(canvasView)

        toolPicker.selectedTool = Self.defaultTool
        canvasView.tool = Self.defaultTool
        toolPicker.addObserver(canvasView)
        toolPicker.setVisible(true, forFirstResponder: canvasView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        canvasView.becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Hide the tool palette while the Ink version is shown.
        canvasView.resignFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = canvasView.bounds.width
        if width > 0, abs(width - layoutWidth) > 0.01 {
            relayout(forWidth: width)
        }
        attachPagesView()
        applyDebugOptionsIfNeeded()
    }

    // MARK: - Layout in canvas units

    private func relayout(forWidth width: CGFloat) {
        let unitWidth = legacyUnits ? PDFLayout.naturalWidth(of: document) : width
        // How much one old canvas unit grows when the window width changes.
        let factor = (legacyUnits || layoutWidth == 0) ? 1 : width / layoutWidth
        let hadLayout = layout != nil
        let relativeZoom = hadLayout ? canvasView.zoomScale / fitScale : 1
        let offsetInUnits = hadLayout
            ? CGPoint(x: canvasView.contentOffset.x / canvasView.zoomScale, y: canvasView.contentOffset.y / canvasView.zoomScale)
            : .zero

        if abs(factor - 1) > 0.0001, !canvasView.drawing.strokes.isEmpty {
            // Rescale the existing ink into the new units. Undo history refers to the old
            // units, so it is cleared (only happens on rotation / window resizing).
            let undo = canvasView.undoManager
            undo?.disableUndoRegistration()
            canvasView.drawing = canvasView.drawing.transformed(using: CGAffineTransform(scaleX: factor, y: factor))
            undo?.enableUndoRegistration()
            undo?.removeAllActions()
        }

        let newLayout = PDFLayout(document: document, width: unitWidth, pixel: pixel)
        layout = newLayout
        layoutWidth = width
        fitScale = width / unitWidth

        pagesView?.removeFromSuperview()
        let pages = PDFPagesView(layout: newLayout)
        pages.frame = CGRect(origin: .zero, size: newLayout.contentSize)
        pagesView = pages

        canvasView.minimumZoomScale = fitScale
        canvasView.maximumZoomScale = fitScale * Self.maxZoomFactor
        canvasView.zoomScale = snappedZoom(fitScale * min(max(relativeZoom, 1), Self.maxZoomFactor))
        updateContentSize()
        let zoom = canvasView.zoomScale
        canvasView.contentOffset = snapped(CGPoint(x: offsetInUnits.x * factor * zoom, y: offsetInUnits.y * factor * zoom))
        note("relayout width=\(width) unitWidth=\(unitWidth) fit=\(fitScale) zoom=\(zoom) factor=\(factor)")
    }

    // MARK: - PDF inside the canvas content

    /// The view that the canvas scales when zooming: a plain UIView holding PencilKit's
    /// attachment view (found by inspecting the hierarchy on iOS 26).
    private func zoomContentView() -> UIView? {
        let plain = canvasView.subviews.filter { type(of: $0) == UIView.self }
        return plain.first { candidate in
            candidate.subviews.contains { String(describing: type(of: $0)).contains("Attachment") }
        } ?? plain.first
    }

    private func attachPagesView() {
        guard let pagesView else { return }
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
        note("pages view inserted into \(type(of: content)); siblings: \(content.subviews.map { String(describing: type(of: $0)) })")
    }

    // MARK: - Zoom

    /// A zoom at which the content width is a whole number of device pixels, inside the allowed
    /// range. Fit-width (1.0) maps to itself.
    private func snappedZoom(_ zoom: CGFloat) -> CGFloat {
        guard let layout else { return zoom }
        let widthInPixels = (layout.contentSize.width / pixel).rounded()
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
        guard let layout else { return }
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
        // Settle on a pixel-aligned zoom; PencilKit then re-renders the ink at this zoom.
        let zoom = snappedZoom(scale)
        if abs(zoom - canvasView.zoomScale) > 0.000001 {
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
    /// - `-FlowNoteDemoInk YES`: add sample strokes, including one tracing the edge of page 1.
    /// - `-FlowNoteZoom <factor>`: start zoomed in (relative to fit-width) on page 1's top-left corner.
    /// - `-FlowNoteFingerDraws YES`: let a finger draw, so UI tests can make a real stroke.
    /// - `-FlowNoteLegacyUnits YES`: the old coordinate system, for before/after comparison.
    /// - `-FlowNoteDiagnostics YES`: write layout notes to Documents/flownote-diagnostics.txt.
    private func applyDebugOptionsIfNeeded() {
        guard !appliedDebugOptions, let layout else { return }
        appliedDebugOptions = true
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "FlowNoteFingerDraws") {
            // A wide pen: on the CI simulator, synthetic strokes around 2 pt wide do not render.
            let wide = PKInkingTool(.monoline, color: .black, width: 8)
            toolPicker.selectedTool = wide
            canvasView.tool = wide
        }
        if defaults.bool(forKey: "FlowNoteDemoInk"), let first = layout.pages.first?.frame {
            canvasView.drawing = Self.demoDrawing(page: first, unit: layout.scale)
        }
        let factor = defaults.double(forKey: "FlowNoteZoom")
        if factor > 1, let first = layout.pages.first?.frame {
            canvasView.zoomScale = snappedZoom(fitScale * min(CGFloat(factor), Self.maxZoomFactor))
            updateContentSize()
            let zoom = canvasView.zoomScale
            canvasView.contentOffset = snapped(CGPoint(x: (first.minX - 12) * zoom, y: (first.minY - 12) * zoom))
        }
        if defaults.bool(forKey: "FlowNoteDiagnostics") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.writeDiagnostics() }
        }
    }

    private func note(_ line: String) {
        if UserDefaults.standard.bool(forKey: "FlowNoteDiagnostics") { diagnostics.append(line) }
    }

    private func writeDiagnostics() {
        var lines = diagnostics
        lines.append("zoom=\(canvasView.zoomScale) fit=\(fitScale) offset=\(canvasView.contentOffset) contentSize=\(canvasView.contentSize) pixel=\(pixel) tool=\(String(describing: canvasView.tool))")
        lines.append("pagesView.superview=\(pagesView?.superview.map { String(describing: type(of: $0)) } ?? "nil")")
        func dump(_ v: UIView, _ depth: Int) {
            guard depth < 3 else { return }
            lines.append(String(repeating: "  ", count: depth) + "\(type(of: v)) frame=\(v.frame) bounds=\(v.bounds) transform.a=\(v.transform.a)")
            v.subviews.forEach { dump($0, depth + 1) }
        }
        dump(canvasView, 0)
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("flownote-diagnostics.txt"), atomically: true, encoding: .utf8)
    }

    /// Sample strokes on page 1. Sizes are given in PDF points and converted with `unit`
    /// (canvas units per PDF point), so the strokes cover the same part of the page in both
    /// coordinate systems.
    private static func demoDrawing(page: CGRect, unit: CGFloat) -> PKDrawing {
        func stroke(_ points: [CGPoint], color: UIColor, width: CGFloat) -> PKStroke {
            let strokePoints = points.enumerated().map { index, point in
                PKStrokePoint(
                    location: point,
                    timeOffset: TimeInterval(index) * 0.01,
                    size: CGSize(width: width * unit, height: width * unit),
                    opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
                )
            }
            return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: strokePoints, creationDate: Date()))
        }
        // Trace the page edge with points about 1 unit apart, like real Pencil input.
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
            (0..<Int(200 * unit)).map { i in
                let x = CGFloat(i) / unit
                return CGPoint(x: page.minX + (200 + x) * unit, y: page.minY + (y + sin(x / period) * amplitude) * unit)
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
