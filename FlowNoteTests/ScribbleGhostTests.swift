import UIKit
import XCTest
@testable import FlowNote

/// After a scratch-out erases a stroke, the scratch-out itself is on no frame either: it goes
/// from the screen in the same frame as what it erased. Frames are replayed here with
/// `LiveHold` (what the render thread draws directly besides the GPU buffer) and a GPU buffer
/// that takes a committed stroke one frame after it arrives; "the screen" is what the last
/// frame drawn shows (a frame not drawn leaves the screen as it was). All data is generated.
final class ScribbleGhostTests: XCTestCase {
    /// One frame on the render thread: the state it took, what is on the GPU, what is drawn.
    private struct Screen {
        var hold = LiveHold()
        var gpu: Set<ObjectIdentifier> = []
        var arrived: Set<ObjectIdentifier> = []
        /// Ids drawn on the screen now.
        var shown: Set<ObjectIdentifier> = []

        mutating func frame(live: RenderStroke?, strokes: [RenderStroke], retired: ObjectIdentifier?) {
            let ids = Set(strokes.map(\.id))
            // The GPU buffer follows the list: strokes that left go; those that arrived last frame are put on.
            let before = gpu
            gpu = gpu.intersection(ids).union(arrived.intersection(ids))
            arrived = ids.subtracting(gpu)
            let gpuNow = gpu
            let (held, redraw) = hold.update(live: live, strokes: strokes, retired: retired, isOnGPU: { gpuNow.contains($0) })
            let changed = redraw || gpu != before || ids != lastIDs || live?.id != lastLive
            lastIDs = ids
            lastLive = live?.id
            if changed { shown = gpu.union(held.map(\.id)).union(live.map { [$0.id] } ?? []) }
        }
        private var lastIDs: Set<ObjectIdentifier> = []
        private var lastLive: ObjectIdentifier?
    }

    private func stroke(_ points: [CGPoint]) -> InkStroke {
        let s = InkStroke(width: 2)
        s.points = points
        return s
    }

    func testAScribbleDroppedOnPurposeLeavesTheScreenInTheSameFrame() {
        let beta = RenderStroke(stroke([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)]))
        let scribbleInk = stroke([CGPoint(x: 0, y: -10), CGPoint(x: 5, y: 10), CGPoint(x: 10, y: -10)])
        let scribble = RenderStroke(scribbleInk)
        var screen = Screen()
        screen.frame(live: nil, strokes: [beta], retired: nil)
        screen.frame(live: nil, strokes: [beta], retired: nil)
        XCTAssertEqual(screen.shown, [beta.id])
        // Written.
        for _ in 0..<3 { screen.frame(live: scribble, strokes: [beta], retired: nil) }
        // Lifted: committed as it is; the very next state (the scratch-out test is back) erases
        // β and drops the scribble on purpose. Whether or not the render thread saw the lift.
        screen.frame(live: nil, strokes: [beta, scribble], retired: nil)
        XCTAssertTrue(screen.shown.contains(scribble.id), "never a frame without the stroke just written")
        screen.frame(live: nil, strokes: [], retired: scribble.id)
        XCTAssertEqual(screen.shown, [], "β and the scribble go in the same frame")
        for i in 0..<10 {
            screen.frame(live: nil, strokes: [], retired: scribble.id)
            XCTAssertEqual(screen.shown, [], "frame \(i + 1) after")
        }
    }

    func testAScribbleGoneBeforeTheRenderThreadSawItCommittedLeavesTheScreen() {
        // The lift and the erase handed over together (the render thread never saw the scribble
        // as ink), and not marked as dropped: it is drawn at most two frames more, then the
        // frame is drawn again without it (it was not: the last frame stayed on screen).
        let beta = RenderStroke(stroke([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)]))
        let scribble = RenderStroke(stroke([CGPoint(x: 0, y: -10), CGPoint(x: 5, y: 10)]))
        var screen = Screen()
        screen.frame(live: nil, strokes: [beta], retired: nil)
        screen.frame(live: scribble, strokes: [beta], retired: nil)
        screen.frame(live: nil, strokes: [], retired: nil)
        for _ in 0..<5 { screen.frame(live: nil, strokes: [], retired: nil) }
        XCTAssertEqual(screen.shown, [], "the scribble is not left on the screen")
    }

    func testAStrokeKeptIsOnEveryFrame() {
        let line = RenderStroke(stroke([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)]))
        var screen = Screen()
        screen.frame(live: line, strokes: [], retired: nil)
        for i in 0..<6 {
            screen.frame(live: nil, strokes: [line], retired: nil)
            XCTAssertEqual(screen.shown, [line.id], "frame \(i + 1) after lifting")
        }
    }

    // MARK: In the editor

    func testScribbleErasesAndIsOnNoFrameAfter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ScribbleGhostTests-\(UUID().uuidString)")
        let library = NoteLibrary(root: root)
        defer {
            NoteRenderer.publishedForTesting = nil
            NoteDocument.saveQueue.sync {}
            try? FileManager.default.removeItem(at: root)
        }
        let note = try library.open(try library.createBlank(title: "ゴシゴシ", pages: 1))
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()

        var states: [(live: RenderStroke?, strokes: [RenderStroke], retired: ObjectIdentifier?)] = []
        NoteRenderer.publishedForTesting = { states.append(($0.live, $0.strokes, $0.retiredLive)) }
        // β: a short line.
        var t = 1.0
        func write(_ points: [CGPoint]) {
            editor.handle(.down, [.init(location: points[0], time: t)])
            for p in points.dropFirst().dropLast() {
                t += 1.0 / 240
                editor.handle(.move, [.init(location: p, time: t)])
            }
            t += 1.0 / 240
            editor.handle(.up, [.init(location: points[points.count - 1], time: t)])
            t += 0.5
        }
        write((0...40).map { CGPoint(x: 200 + CGFloat($0), y: 300) })
        editor.finishLiftsForTesting()
        XCTAssertEqual(editor.sceneStrokeCount, 1)
        // The scratch-out: 20 quick swings across β, 2.5 apart.
        var zigzag: [CGPoint] = []
        for i in 0..<20 {
            let x0 = 195 + CGFloat(i) * 2.5
            let down = i % 2 == 0
            for k in 0...30 {
                let y = down ? 285 + CGFloat(k) : 315 - CGFloat(k)
                zigzag.append(CGPoint(x: x0 + 2.5 * CGFloat(k) / 30, y: y))
            }
        }
        let first = states.count
        write(zigzag)
        editor.finishLiftsForTesting()
        XCTAssertEqual(editor.sceneStrokeCount, 0, "β erased, the scratch-out not kept")

        // The states from the scratch-out on, frame by frame.
        let written = states[first...].compactMap { $0.live?.id }.first
        let scribbleID = try XCTUnwrap(written)
        let erasedAt = try XCTUnwrap(states.indices.last(where: { $0 >= first && !states[$0].strokes.isEmpty }).map { $0 + 1 })
        XCTAssertLessThan(erasedAt, states.count)
        XCTAssertEqual(states[erasedAt].retired, scribbleID, "dropped on purpose in the hand-over that erases β")
        var screen = Screen()
        for (i, state) in states.enumerated() {
            screen.frame(live: state.live, strokes: state.strokes, retired: state.retired)
            if i >= erasedAt {
                XCTAssertFalse(screen.shown.contains(scribbleID), "the scratch-out on the screen, state \(i + 1) of \(states.count)")
                XCTAssertTrue(screen.shown.isEmpty, "β gone too, state \(i + 1)")
            }
        }
        for i in 0..<10 {
            screen.frame(live: nil, strokes: [], retired: states.last?.retired)
            XCTAssertTrue(screen.shown.isEmpty, "frame \(i + 1) after the last state")
        }
        library.close(note)
    }
}
