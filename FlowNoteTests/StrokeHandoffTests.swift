import UIKit
import XCTest
import Metal
@testable import FlowNote

/// A stroke just written is on every frame: from the first pen sample to the frame where it is
/// committed ink, every state the render thread can draw has it (as the stroke being written or
/// as committed ink), including when the pen lifts. All data here is generated.
final class StrokeHandoffTests: XCTestCase {
    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("StrokeHandoffTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteRenderer.publishedForTesting = nil
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ editor: InkNoteViewController, from a: CGPoint, to b: CGPoint, points: Int = 30) {
        editor.handle(.down, [.init(location: a, time: 1)])
        for i in 1...points {
            let t = CGFloat(i) / CGFloat(points)
            editor.handle(.move, [.init(location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sin(t * 9) * 6),
                                        time: 1 + Double(i) / 240)])
        }
        editor.handle(.up, [.init(location: b, time: 1.2)])
    }

    func testEveryHandedOverStateHasTheStrokeJustWritten() throws {
        let url = try library.createBlank(title: "線の受け渡し", pages: 2)
        let note = try library.open(url)
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()

        var states: [(live: ObjectIdentifier?, strokes: Set<ObjectIdentifier>, retired: ObjectIdentifier?)] = []
        NoteRenderer.publishedForTesting = { state in
            states.append((state.live?.id, Set(state.strokes.map(\.id)), state.retiredLive))
        }
        // Several characters' worth of strokes, the last of each ending in a hook.
        for k in 0..<12 {
            let x = CGFloat(120 + (k % 6) * 120), y = CGFloat(200 + (k / 6) * 120)
            states.removeAll()
            write(editor, from: CGPoint(x: x, y: y), to: CGPoint(x: x + 60, y: y + 50))
            let written = try XCTUnwrap(states.compactMap(\.live).first, "the stroke was handed over while written")
            for (i, state) in states.enumerated() where i >= states.firstIndex(where: { $0.live == written })! {
                XCTAssertTrue(state.live == written || state.strokes.contains(written),
                              "stroke \(k): a state without the stroke just written (\(i + 1) of \(states.count))")
            }
            let last = try XCTUnwrap(states.last)
            XCTAssertNil(last.live)
            XCTAssertTrue(last.strokes.contains(written), "stroke \(k) is committed ink after the pen lifted")
        }
        library.close(note)
    }

    func testAStrokeIsOnTheGPUInTheFrameItIsCommitted() {
        // A stroke or two (written, undone) never waits for a later frame, whatever the budget.
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let store = InkGPUStore(device: device)
        let first = (0..<400).map { i -> RenderStroke in
            let s = InkStroke(width: 2)
            s.points = (0..<50).map { CGPoint(x: Double($0), y: Double(i)) }
            return RenderStroke(s)
        }
        // A page arriving: spread over frames (no time to spend at all here).
        store.sync(first, version: 1, edited: [], fullRebuild: false, budget: 0)
        XCTAssertTrue(store.hasPending, "a large batch is spread over frames")
        while store.hasPending { store.sync(first, version: 1, edited: [], fullRebuild: false, budget: 0) }
        // Then one stroke written: on the GPU at once, even with no time to spend.
        let written = InkStroke(width: 2)
        written.points = [CGPoint(x: 1, y: 1), CGPoint(x: 40, y: 30)]
        let one = RenderStroke(written)
        store.sync(first + [one], version: 2, edited: [], fullRebuild: false, budget: 0)
        XCTAssertTrue(store.isOnGPU(one.id))
        XCTAssertFalse(store.hasPending)

        // A stroke written while a page's strokes are still waiting: it goes first.
        let page = (0..<400).map { i -> RenderStroke in
            let s = InkStroke(width: 2)
            s.points = (0..<50).map { CGPoint(x: Double($0), y: Double(1000 + i)) }
            return RenderStroke(s)
        }
        store.sync(first + [one] + page, version: 3, edited: [], fullRebuild: false, budget: 0)
        XCTAssertTrue(store.hasPending, "the page is still being put on the GPU")
        let next = InkStroke(width: 2)
        next.points = [CGPoint(x: 5, y: 5), CGPoint(x: 60, y: 40)]
        let two = RenderStroke(next)
        store.sync(first + [one] + page + [two], version: 4, edited: [], fullRebuild: false, budget: 0, urgent: [two.id])
        XCTAssertTrue(store.isOnGPU(two.id), "a stroke just written does not wait behind a page")
    }
}
