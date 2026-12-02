import QuartzCore
import XCTest
@testable import FlowNote

/// While the view moves, every 120 Hz display frame shows a position of its own, even when the
/// positions come at 60 Hz (iPadOS slowing the main display link, or UIKit moving the view at
/// 60 Hz); and both display links are held at 120 Hz while it moves.
final class MotionFrameRateTests: XCTestCase {
    private func samples(every interval: CFTimeInterval, count: Int, from y: CGFloat = 0, step: CGFloat = 4) -> [TransformSample] {
        (0..<count).map { i in
            TransformSample(time: 10 + Double(i) * interval, transform: CanvasTransform(origin: CGPoint(x: 0, y: y + CGFloat(i) * step), scale: 1))
        }
    }

    /// The positions drawn at each 120 Hz display frame between the first and last sample.
    private func drawn(_ history: [TransformSample]) -> [CGFloat] {
        let frame = 1.0 / 120
        var ys: [CGFloat] = []
        var time = history[history.count / 2].time
        while time <= history.last!.time + frame {
            // The render thread keeps the last 8 positions it was handed.
            let known = Array(history.filter { $0.time <= time }.suffix(8))
            if let t = NoteRenderer.position(known, at: time, frame: frame) { ys.append(t.origin.y) }
            time += frame
        }
        return ys
    }

    func testPositionsAt60HzStillMoveTheScreenEvery120HzFrame() {
        let ys = drawn(samples(every: 1.0 / 60, count: 16))
        XCTAssertGreaterThan(ys.count, 10)
        for (a, b) in zip(ys, ys.dropFirst()) {
            XCTAssertGreaterThan(b, a, "every display frame a new position: \(ys)")
        }
        // Evenly: each frame half a 60 Hz step.
        let steps = zip(ys.dropFirst(), ys).map { $0 - $1 }
        for step in steps.dropLast() { XCTAssertEqual(step, 2, accuracy: 0.01, "\(steps)") }
    }

    func testPositionsAt120HzAreOneFrameBehindAsBefore() {
        XCTAssertEqual(NoteRenderer.delay(samples(every: 1.0 / 120, count: 8).map(\.time), frame: 1.0 / 120), 1.0 / 120, accuracy: 1e-6)
        let ys = drawn(samples(every: 1.0 / 120, count: 16))
        for (a, b) in zip(ys, ys.dropFirst()) { XCTAssertGreaterThan(b, a) }
    }

    func testAPauseDoesNotDelayTheNextMotion() {
        // Still for a second, then moving again: drawn one display frame behind at once.
        var history = samples(every: 1.0 / 120, count: 3)
        history.append(TransformSample(time: history.last!.time + 1, transform: CanvasTransform(origin: CGPoint(x: 0, y: 100), scale: 1)))
        history.append(TransformSample(time: history.last!.time + 1.0 / 120, transform: CanvasTransform(origin: CGPoint(x: 0, y: 104), scale: 1)))
        XCTAssertEqual(NoteRenderer.delay(history.map(\.time), frame: 1.0 / 120), 1.0 / 120, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(NoteRenderer.delay(samples(every: 1.0 / 20, count: 6).map(\.time), frame: 1.0 / 120), 1.0 / 30)
    }

    func testBothDisplayLinksAreHeldAt120WhileMoving() {
        let main = InkNoteViewController.mainFrameRateRange(moving: true)
        let render = NoteRenderer.frameRateRange(moving: true)
        for range in [main, render] {
            XCTAssertEqual(range.minimum, 120)
            XCTAssertEqual(range.maximum, 120)
            XCTAssertEqual(range.preferred, 120)
        }
        // Still: the system may lower them again.
        XCTAssertLessThan(InkNoteViewController.mainFrameRateRange(moving: false).minimum, 120)
        XCTAssertLessThan(NoteRenderer.frameRateRange(moving: false).minimum, 120)
    }
}
