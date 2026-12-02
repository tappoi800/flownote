import UIKit
import XCTest
@testable import FlowNote

/// The hook at the end of a Pencil stroke (the flick as the tip leaves the glass): cut, while a
/// deliberate flick (し, は, よ) and ordinary strokes are kept. All strokes here are generated:
/// 240 samples a second, about a point apart, pressure 0...1.
final class PenHookTests: XCTestCase {
    typealias S = PenHookTrim.Sample
    private let defaults = PenHookTrim.Settings(strength: 0.5, forceRatio: 0.15, maxLength: 6, minAngle: 45 * .pi / 180)

    // MARK: Strokes

    /// Points along a path (each about 1 apart), with a pressure for each.
    private func samples(_ points: [CGPoint], force: (Int, Int) -> CGFloat, start: TimeInterval = 1) -> [S] {
        points.enumerated().map { i, p in S(point: p, time: start + Double(i) / 240, force: force(i, points.count)) }
    }

    private func line(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let n = max(1, Int(hypot(b.x - a.x, b.y - a.y).rounded()))
        return (1...n).map { i in
            let t = CGFloat(i) / CGFloat(n)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    /// An arc from `start` degrees to `end` degrees around `center`.
    private func arc(_ center: CGPoint, radius: CGFloat, from start: CGFloat, to end: CGFloat) -> [CGPoint] {
        let n = max(2, Int(abs(end - start) * .pi / 180 * radius))
        return (1...n).map { i in
            let a = (start + (end - start) * CGFloat(i) / CGFloat(n)) * .pi / 180
            return CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
        }
    }

    /// Right 100, pressure 0.5; then a hook turning down-left over about 4, pressure gone.
    private var hooked: [S] {
        let body = [CGPoint(x: 100, y: 100)] + line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100))
        let hook = [CGPoint(x: 200.5, y: 101.5), CGPoint(x: 199.5, y: 103), CGPoint(x: 198, y: 104)]
        let forces: [CGFloat] = [0.04, 0.02, 0]
        return samples(body + hook) { i, n in i < body.count ? 0.5 : forces[i - body.count] }
    }

    /// し: down 80, then round to the right and up, the pressure fading over the last 25.
    private var shi: [S] {
        let down = [CGPoint(x: 100, y: 100)] + line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 180))
        let round = arc(CGPoint(x: 115, y: 180), radius: 15, from: 180, to: 90)
        let up = line(from: CGPoint(x: 115, y: 195), to: CGPoint(x: 135, y: 180))
        let points = down + round + up
        return samples(points) { i, n in i < n - 25 ? 0.5 : 0.5 * CGFloat(n - 1 - i) / 24 }
    }

    /// よ's last stroke: down 60, a loop to the left and a flick up-left, the pressure fading
    /// over the flick.
    private var yo: [S] {
        let down = [CGPoint(x: 100, y: 100)] + line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 160))
        let round = arc(CGPoint(x: 92, y: 160), radius: 8, from: 0, to: 120)
        let last = round.last!
        let flick = line(from: last, to: CGPoint(x: last.x - 10, y: last.y - 12))
        let points = down + round + flick
        return samples(points) { i, n in i < n - flick.count ? 0.5 : 0.5 * CGFloat(n - 1 - i) / CGFloat(flick.count) }
    }

    /// は's flick at the bottom of its long stroke: down, a short turn up-right, fading.
    private var ha: [S] {
        let down = [CGPoint(x: 100, y: 100)] + line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 190))
        let flick = line(from: CGPoint(x: 100, y: 190), to: CGPoint(x: 108, y: 180))
        let points = down + flick
        return samples(points) { i, n in i < n - flick.count - 4 ? 0.5 : 0.5 * CGFloat(n - 1 - i) / CGFloat(flick.count + 4) }
    }

    /// A straight line, steady pressure; lifting reports no pressure at the same place.
    private var plain: [S] {
        let points = [CGPoint(x: 100, y: 100)] + line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 130)) + [CGPoint(x: 180, y: 130)]
        return samples(points) { i, n in i == n - 1 ? 0 : 0.45 }
    }

    // MARK: Telling them apart

    func testTheHookIsCutAndNothingElse() {
        let kept = PenHookTrim.kept(hooked, defaults)
        XCTAssertEqual(kept, 0..<(hooked.count - 3), "the three samples of the hook")
    }

    func testDeliberateFlicksAreKept() {
        XCTAssertEqual(PenHookTrim.kept(shi, defaults), shi.indices, "し")
        XCTAssertEqual(PenHookTrim.kept(yo, defaults), yo.indices, "よ")
        XCTAssertEqual(PenHookTrim.kept(ha, defaults), ha.indices, "は")
        // Even at full strength.
        var strongest = defaults
        strongest.strength = 1
        XCTAssertEqual(PenHookTrim.kept(shi, strongest), shi.indices, "し at full strength")
        XCTAssertEqual(PenHookTrim.kept(yo, strongest), yo.indices, "よ at full strength")
        XCTAssertEqual(PenHookTrim.kept(ha, strongest), ha.indices, "は at full strength")
    }

    func testOrdinaryStrokesAreKept() {
        XCTAssertEqual(PenHookTrim.kept(plain, defaults), plain.indices)
        // No pressure reported (a finger, older input): nothing is cut.
        let noForce = hooked.map { S(point: $0.point, time: $0.time, force: 1) }
        XCTAssertEqual(PenHookTrim.kept(noForce, defaults), noForce.indices)
    }

    func testAHookAtTheStartIsCutToo() {
        // Touching down: a skid of about 3 to the left with no pressure, then the stroke.
        let skid = [CGPoint(x: 97, y: 103), CGPoint(x: 98.5, y: 101.5)]
        let body = [CGPoint(x: 100, y: 100)] + line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 180))
        let stroke = samples(skid + body) { i, _ in i < skid.count ? 0.02 : 0.5 }
        XCTAssertEqual(PenHookTrim.kept(stroke, defaults), skid.count..<stroke.count)
    }

    func testStrengthZeroCutsNothingAndStrongerCutsMore() {
        var off = defaults
        off.strength = 0
        XCTAssertEqual(PenHookTrim.kept(hooked, off), hooked.indices)
        // A gentle 30° turn: kept at the default strength, cut at full strength.
        let body = [CGPoint(x: 100, y: 100)] + line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100))
        let turn = [CGPoint(x: 201.7, y: 101), CGPoint(x: 203.4, y: 102), CGPoint(x: 205.2, y: 103)]
        let gentle = samples(body + turn) { i, _ in i < body.count ? 0.5 : 0.01 }
        XCTAssertEqual(PenHookTrim.kept(gentle, defaults), gentle.indices)
        var strongest = defaults
        strongest.strength = 1
        XCTAssertEqual(PenHookTrim.kept(gentle, strongest), 0..<body.count)
    }

    // MARK: In the editor

    private var root: URL!
    private var library: NoteLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PenHookTests-\(UUID().uuidString)")
        library = NoteLibrary(root: root)
    }

    override func tearDownWithError() throws {
        NoteRenderer.publishedForTesting = nil
        NoteDocument.saveQueue.sync {}
        try? FileManager.default.removeItem(at: root)
    }

    private func editor() throws -> (InkNoteViewController, NoteDocument) {
        let note = try library.open(try library.createBlank(title: "ヒゲ", pages: 1))
        let editor = InkNoteViewController(note: note)
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        return (editor, note)
    }

    /// Writes `stroke` (two samples an event, the last one as the lift) and returns the
    /// prediction shown just before lifting.
    @discardableResult
    private func write(_ stroke: [S], into editor: InkNoteViewController, at offset: CGPoint = .zero) -> [CGPoint] {
        func sample(_ s: S) -> PencilStrokeRecognizer.Sample {
            .init(location: CGPoint(x: s.point.x + offset.x, y: s.point.y + offset.y), time: s.time, force: s.force)
        }
        editor.handle(.down, [sample(stroke[0])])
        var i = 1
        while i < stroke.count - 1 {
            editor.handle(.move, stroke[i..<min(i + 2, stroke.count - 1)].map(sample))
            i += 2
        }
        let prediction = editor.predictionForTesting
        editor.handle(.up, [sample(stroke[stroke.count - 1])])
        editor.finishLiftsForTesting()  // what was worked out off the main thread
        return prediction
    }

    /// What the stroke would be without any of this: every sample through the modeler.
    private func modeled(_ stroke: [S], zoom: CGFloat, at offset: CGPoint = .zero) -> [CGPoint] {
        let modeler = InkModeler()
        func p(_ s: S) -> CGPoint { CGPoint(x: s.point.x + offset.x, y: s.point.y + offset.y) }
        var points = modeler.begin(at: p(stroke[0]), time: stroke[0].time, unitsPerPoint: 1 / zoom)
        for s in stroke.dropFirst().dropLast() { points += modeler.move(to: p(s), time: s.time) }
        points += modeler.end(at: p(stroke[stroke.count - 1]), time: stroke[stroke.count - 1].time)
        return points
    }

    func testAtZeroEveryStrokeIsExactlyAsBefore() throws {
        let (editor, note) = try editor()
        editor.setHookTrimForTesting(strength: 0)
        let zoom = editor.zoomScaleForTesting
        for (k, stroke) in [hooked, shi, yo, ha, plain].enumerated() {
            let offset = CGPoint(x: CGFloat(k) * 150, y: 100)
            write(stroke, into: editor, at: offset)
            XCTAssertEqual(editor.committedPointsForTesting.last, modeled(stroke, zoom: zoom, at: offset), "stroke \(k)")
        }
        XCTAssertTrue(editor.hookLog.isEmpty)
        library.close(note)
    }

    func testTheHookIsGoneFromTheInkAndTheFlicksAreNot() throws {
        let (editor, note) = try editor()
        editor.setHookTrimForTesting(strength: 0.5)
        let zoom = editor.zoomScaleForTesting
        // The hook: the ink is the stroke modeled without it, ending where the pen was before it.
        write(hooked, into: editor)
        let ink = try XCTUnwrap(editor.committedPointsForTesting.last)
        XCTAssertEqual(ink, modeled(Array(hooked.dropLast(3)), zoom: zoom))
        let end = try XCTUnwrap(ink.last)
        XCTAssertEqual(end.x, 200, accuracy: 0.5)
        XCTAssertEqual(end.y, 100, accuracy: 0.01)
        XCTAssertLessThanOrEqual(ink.map(\.y).max() ?? 0, 100.01, "nothing of the hook left")
        // The flicks and the plain line: exactly as before.
        for (k, stroke) in [shi, yo, ha, plain].enumerated() {
            let offset = CGPoint(x: CGFloat(k + 1) * 150, y: 100)
            write(stroke, into: editor, at: offset)
            XCTAssertEqual(editor.committedPointsForTesting.last, modeled(stroke, zoom: zoom, at: offset), "stroke \(k)")
        }
        XCTAssertEqual(editor.hookLog.count, 1)
        library.close(note)
    }

    func testEveryStateHasTheStrokeWhenTheHookIsCut() throws {
        // The hand-over: from the first sample to the lift, every state the renderer can draw has
        // the stroke (being written, or as ink), and the ink is already without the hook.
        let (editor, note) = try editor()
        editor.setHookTrimForTesting(strength: 0.5)
        var states: [(live: ObjectIdentifier?, strokes: Set<ObjectIdentifier>)] = []
        NoteRenderer.publishedForTesting = { state in states.append((state.live?.id, Set(state.strokes.map(\.id)))) }
        for k in 0..<6 {
            states.removeAll()
            write(hooked, into: editor, at: CGPoint(x: CGFloat(k % 3) * 200, y: CGFloat(k / 3) * 100))
            let written = try XCTUnwrap(states.compactMap(\.live).first)
            let first = try XCTUnwrap(states.firstIndex(where: { $0.live == written }))
            for (i, state) in states.enumerated() where i >= first {
                XCTAssertTrue(state.live == written || state.strokes.contains(written), "stroke \(k), state \(i + 1) of \(states.count)")
            }
            XCTAssertNil(states.last?.live)
            XCTAssertTrue(states.last?.strokes.contains(written) ?? false)
            // Ink without the hook from the first state it is ink in: never drawn with it.
            let ink = try XCTUnwrap(editor.committedPointsForTesting.last)
            XCTAssertLessThanOrEqual(ink.map(\.y).max() ?? 0, CGFloat(k / 3) * 100 + 100.01)
        }
        XCTAssertEqual(editor.hookLog.count, 6)
        library.close(note)
    }

    func testCuttingIsQuickForALongStroke() throws {
        // Ten seconds of writing in one stroke (2400 samples), ending in a hook: lifting the
        // pen with the hook cut against lifting it with nothing cut (strength 0).
        var points: [CGPoint] = [CGPoint(x: 100, y: 300)]
        for i in 1..<2400 { points.append(CGPoint(x: 100 + CGFloat(i % 600), y: 300 + CGFloat(i / 600) * 20 + sin(CGFloat(i) / 9) * 6)) }
        let body = samples(points) { _, _ in 0.5 }
        let last = points[points.count - 1]
        let hook = samples([CGPoint(x: last.x + 0.5, y: last.y + 1.5), CGPoint(x: last.x - 0.5, y: last.y + 3),
                            CGPoint(x: last.x - 2, y: last.y + 4)], force: { i, _ in [0.04, 0.02, 0][i] },
                           start: body[body.count - 1].time + 1.0 / 240)
        let stroke = body + hook
        func sample(_ s: S) -> PencilStrokeRecognizer.Sample { .init(location: s.point, time: s.time, force: s.force) }
        func lift(strength: Float) throws -> TimeInterval {
            let (editor, note) = try editor()
            defer { library.close(note) }
            editor.setHookTrimForTesting(strength: strength)
            var worst: TimeInterval = 0
            for _ in 0..<3 {
                editor.handle(.down, [sample(stroke[0])])
                for s in stroke.dropFirst().dropLast() { editor.handle(.move, [sample(s)]) }
                let start = CACurrentMediaTime()
                editor.handle(.up, [sample(stroke[stroke.count - 1])])
                worst = max(worst, CACurrentMediaTime() - start)
                let off = CACurrentMediaTime()
                editor.finishLiftsForTesting()
                print(String(format: "PENHOOK off the main thread and applied: %.2f ms", (CACurrentMediaTime() - off) * 1000))
                print("PENHOOK lift parts (strength \(strength)): " + editor.liftTimings.sorted { $0.key < $1.key }
                    .map { String(format: "%@ %.2f", $0.key, $0.value) }.joined(separator: ", "))
            }
            if strength > 0 { XCTAssertEqual(editor.hookLog.last?["cutEnd"], 3) }
            return worst
        }
        let before = try lift(strength: 0), cut = try lift(strength: 0.5)
        print(String(format: "PENHOOK lift with a 2400-sample stroke, main thread, worst of 3: %.2f ms without cutting, %.2f ms with the hook cut", before * 1000, cut * 1000))
        // A frame at 120 Hz: lifting the pen never holds the main thread longer.
        XCTAssertLessThan(before, 0.0083, "lifting the pen (nothing cut)")
        XCTAssertLessThan(cut, 0.0083, "lifting the pen (hook cut)")
    }

    func testUndoRightAfterLiftingWaitsForTheScratchOutTestWithoutBlocking() throws {
        // Undo pressed while the scratch-out test of the stroke just written is still running:
        // it returns at once and undoes the stroke when the test is done.
        let (editor, note) = try editor()
        func sample(_ s: S) -> PencilStrokeRecognizer.Sample { .init(location: s.point, time: s.time, force: s.force) }
        editor.handle(.down, [sample(plain[0])])
        for s in plain.dropFirst().dropLast() { editor.handle(.move, [sample(s)]) }
        editor.handle(.up, [sample(plain[plain.count - 1])])
        XCTAssertTrue(editor.hasPendingLifts)
        editor.undo()
        XCTAssertEqual(editor.sceneStrokeCount, 1, "not yet: the test for the stroke is still running")
        editor.finishLiftsForTesting()
        XCTAssertFalse(editor.hasPendingLifts)
        XCTAssertEqual(editor.sceneStrokeCount, 0, "undone once the test was done")
        library.close(note)
    }

    // MARK: Where the hook comes from

    func testWhereTheHookComesFrom() throws {
        // Measured, not judged: printed for the CI log.
        let (editor, note) = try editor()
        editor.setHookTrimForTesting(strength: 0)
        let zoom = editor.zoomScaleForTesting
        // 1. The modeler alone: a straight stroke with no hook, stopping suddenly. Does the
        //    catch-up at the end bend it or carry it past where the pen was?
        let straight = samples([CGPoint(x: 100, y: 100)] + line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100))) { _, _ in 0.5 }
        let ink = modeled(straight, zoom: zoom)
        let bend = ink.map { abs($0.y - 100) }.max() ?? 0
        let past = (ink.map(\.x).max() ?? 0) - 200
        // 2. The hand's flick: the raw hook, does it reach the ink?
        let withHook = modeled(hooked, zoom: zoom)
        let reach = withHook.last.map { hypot($0.x - 200, $0.y - 100) } ?? 0
        // 3. The prediction just before lifting: how far past the pen does it go? (It is
        //    dropped when the pen lifts; it is never ink.)
        let prediction = write(straight, into: editor)
        let ahead = (prediction.map(\.x).max() ?? 200) - 200
        print(String(format: "PENHOOK modeler alone: bend %.3f, past the end %.3f | the ink ends %.2f from where the hook began (the raw hook ends 4.5 away) | prediction before lift %.2f past the pen",
                     bend, past, reach, ahead))
        library.close(note)
    }
}
