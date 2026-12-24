import UIKit
import XCTest
@testable import FlowNote

/// The window's width changing little by little far down a long note: every frame drawn has a
/// layout, a size, a position and ink that belong together, and what is at the window's top stays
/// there. The note is made here.
final class ResizeTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!
    private var window: UIWindow!
    private let lock = NSLock()
    private var frames: [RenderCore.DrawnFrame] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ResizeTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        RenderCore.framesForTesting = nil
        window?.isHidden = true
        window = nil
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// 40 pages, each with a picture and two lines of ink.
    private func open(_ size: CGSize) throws -> InkNoteViewController {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            for i in 0..<40 {
                context.beginPage()
                UIColor(hue: CGFloat(i) / 40, saturation: 0.5, brightness: 0.9, alpha: 1).setFill()
                UIRectFill(CGRect(x: 40, y: 40, width: 515, height: 700))
            }
        }
        let note = try library.open(library.create(title: "幅", pdf: pdf))
        var ink: [Int: [PageStroke]] = [:]
        for page in 0..<40 {
            ink[page] = [PageStroke(p: [100, 100, 800, 300], w: 3, c: [0.1, 0.2, 0.8]), PageStroke(p: [100, 1200, 800, 900], w: 3, c: [0.8, 0.1, 0.1])]
        }
        note.apply(ink, origin: nil)
        let editor = InkNoteViewController(note: note)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = editor
        window.isHidden = false
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        return editor
    }

    /// The spot at the view's top left: the page, how far down it (page widths), how far across.
    private struct Spot { var page: Int, down: CGFloat, across: CGFloat }

    private func spot(_ pages: [CGRect], width: CGFloat, top: CGFloat, left: CGFloat) -> Spot {
        let i = pages.firstIndex { $0.maxY > top } ?? pages.count - 1
        return Spot(page: i, down: (top - pages[i].minY) / pages[i].width, across: left / width)
    }

    private func spot(_ editor: InkNoteViewController) -> Spot {
        let zoom = editor.zoomScaleNowForTesting, offset = editor.contentOffsetForTesting, pages = editor.pageFramesForTesting
        return spot(pages, width: pages[0].width, top: offset.y / zoom, left: offset.x / zoom)
    }

    /// Everything drawn since `watch`.
    private func watch() {
        lock.lock()
        frames = []
        lock.unlock()
        RenderCore.framesForTesting = { [weak self] frame in
            guard let self else { return }
            self.lock.lock()
            self.frames.append(frame)
            self.lock.unlock()
        }
    }

    private func check(_ start: Spot, zoom: CGFloat, atLeast: Int, _ name: String, line: UInt = #line) {
        lock.lock()
        let drawn = frames
        lock.unlock()
        XCTAssertGreaterThanOrEqual(drawn.count, atLeast, name, line: line)
        var worst: CGFloat = 0, apart = 0, elsewhere = 0, bare = 0
        for frame in drawn {
            if abs(frame.layout.contentSize.width - frame.viewSize.width) > 0.01 || abs(frame.transform.scale - zoom) > 0.002 { apart += 1 }
            let k = frame.transform.scale
            let now = spot(frame.layout.pages.map(\.frame), width: frame.layout.contentSize.width,
                           top: -frame.transform.origin.y / k, left: -frame.transform.origin.x / k)
            if now.page != start.page { elsewhere += 1 }
            let points = frame.layout.contentSize.width * k
            worst = max(worst, abs(now.down - start.down) * points, abs(now.across - start.across) * points)
            if !frame.inkPages.contains(start.page) || frame.tiles == 0 { bare += 1 }
        }
        print("RESIZE \(name): \(drawn.count) frames, \(Set(drawn.map(\.viewSize.width)).count) widths, \(apart) not of one set, "
              + "\(elsewhere) on another page, at most \(String(format: "%.2f", worst)) pt off, \(bare) without ink or PDF")
        XCTAssertEqual(apart, 0, "\(name): the layout, the size and the zoom of every frame belong together", line: line)
        XCTAssertEqual(elsewhere, 0, "\(name): never another page", line: line)
        XCTAssertLessThan(worst, 1.5, "\(name): the window's top stays where it was", line: line)
        XCTAssertEqual(bare, 0, "\(name): the ink and the PDF never go", line: line)
    }

    private func checkSettled(_ editor: InkNoteViewController, _ start: Spot, _ name: String, line: UInt = #line) {
        spin(1)
        let end = spot(editor)
        XCTAssertEqual(end.page, start.page, name, line: line)
        XCTAssertEqual(end.down, start.down, accuracy: 0.001, name, line: line)
        XCTAssertGreaterThan(editor.sceneStrokeCount, 0, "\(name): the ink laid out again", line: line)
        lock.lock()
        let last = frames.last
        lock.unlock()
        XCTAssertEqual(last?.stretched, false, "\(name): and drawn sharp", line: line)
        XCTAssertEqual(last?.texture.width ?? 0, (last?.viewSize.width ?? 0) * (window.screen.scale), accuracy: 1, name, line: line)
    }

    private func dragged(zoom: CGFloat, _ name: String) throws {
        let editor = try open(CGSize(width: 1000, height: 1300))
        editor.setZoomForTesting(zoom)
        let page = editor.pageFramesForTesting[30]
        editor.contentOffsetForTesting = CGPoint(x: zoom > 1 ? 200 : 0, y: ((page.minY + page.height * 0.2) * zoom).rounded())
        editor.settleForTesting()
        spin(1)
        let start = spot(editor)
        XCTAssertEqual(start.page, 30)
        watch()
        let widths = Array(stride(from: 995, through: 600, by: -13)) + Array(stride(from: 607, through: 1100, by: 17)) + [700, 1000]
        for width in widths {
            window.frame.size.width = CGFloat(width)
            window.layoutIfNeeded()
            spin(0.02)
        }
        checkSettled(editor, start, name)
        check(start, zoom: zoom, atLeast: widths.count / 2, name)
    }

    func testTheWidthDraggedKeepsEveryFrameInPlace() throws { try dragged(zoom: 1, "dragged") }

    func testZoomedInToo() throws { try dragged(zoom: 2, "dragged zoomed in") }

    /// Turned, or a bar opened beside it: the size changes inside an animation.
    func testAnAnimatedChangeKeepsEveryFrameInPlace() throws {
        let editor = try open(CGSize(width: 1000, height: 1300))
        editor.contentOffsetForTesting = CGPoint(x: 0, y: (editor.pageFramesForTesting[30].minY + 200).rounded())
        editor.settleForTesting()
        spin(1)
        let start = spot(editor)
        watch()
        for size in [CGSize(width: 1300, height: 1000), CGSize(width: 1000, height: 1300), CGSize(width: 680, height: 1300)] {
            UIView.animate(withDuration: 0.3) {
                self.window.frame.size = size
                self.window.layoutIfNeeded()
            }
            spin(0.5)
        }
        checkSettled(editor, start, "animated")
        check(start, zoom: 1, atLeast: 3, "animated")
    }

    /// At the note's end the pages cannot stay at the top while they get smaller; wide again, they are back.
    func testBackWhereItWasFromTheEnd() throws {
        let editor = try open(CGSize(width: 1000, height: 1300))
        editor.contentOffsetForTesting = CGPoint(x: 0, y: editor.maxContentOffsetForTesting.rounded(.down))
        let start = spot(editor)
        for width in [900, 700, 500, 650, 1000] {
            window.frame.size.width = CGFloat(width)
            window.layoutIfNeeded()
            spin(0.02)
            XCTAssertLessThanOrEqual(editor.contentOffsetForTesting.y, editor.maxContentOffsetForTesting + 0.5, "never the desk below the pages")
        }
        let end = spot(editor)
        XCTAssertEqual(end.page, start.page)
        XCTAssertEqual(end.down, start.down, accuracy: 0.001)
    }

    /// The pen coming down right after a resize: the page's ink is there to write on and saved.
    func testWritingRightAfterAResize() throws {
        let editor = try open(CGSize(width: 1000, height: 1300))
        window.frame.size.width = 700
        window.layoutIfNeeded()
        let page = editor.pageFramesForTesting[0]
        editor.setToolForTesting(.pen)
        for i in 0...30 {
            editor.handle(i == 0 ? .down : .move, [.init(location: CGPoint(x: page.minX + 200 + CGFloat(i) * 5, y: page.minY + 500), time: 1 + Double(i) / 240)])
        }
        editor.handle(.up, [.init(location: CGPoint(x: page.minX + 350, y: page.minY + 500), time: 1.2)])
        editor.finishLiftsForTesting()
        editor.syncForTesting()
        XCTAssertEqual(editor.note.cachedInk(0)?.count, 3, "the two lines and the one just written")
    }
}
