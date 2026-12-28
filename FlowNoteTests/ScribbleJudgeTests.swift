import UIKit
import XCTest
@testable import FlowNote

/// The new scratch-out rule (`ScribbleJudge`) answers as the rule it was ported from, on 387 made
/// up examples (`goshi-vectors.json`); so does the one before. "GOSHI ..." is printed.
final class ScribbleJudgeTests: XCTestCase {
    private struct Example: Decodable {
        struct Line: Decodable {
            let id: Int
            let p: [[Double]]
            let w: Double
            let t0: Double?, t1: Double?

            var stroke: ScribbleJudge.Stroke { .init(points: p.map { .init(x: $0[0], y: $0[1]) }, width: w, from: t0, to: t1) }
            var ink: InkStroke {
                let s = InkStroke(width: w)
                s.points = p.map { CGPoint(x: $0[0], y: $0[1]) }
                return s
            }
            /// On a page `frame` (canvas units).
            func drawn(on frame: CGRect) -> ScribbleJudge.Drawn {
                let k = Double(frame.width) / 1000, x = Double(frame.minX), y = Double(frame.minY)
                let points: [CGPoint] = p.map { (q: [Double]) -> CGPoint in CGPoint(x: x + q[0] * k, y: y + q[1] * k) }
                return .init(points: points, width: w * k, from: t0, to: t1)
            }
        }
        let name: String
        let scribble: Line
        let strokes: [Line]
        let new: [Int]
        let old: [Int]
    }

    private static func read(_ name: String) -> [Example] {
        guard let url = Bundle(for: ScribbleJudgeTests.self).url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Example].self, from: data)) ?? []
    }
    private static let examples = read("goshi-vectors")
    /// Dots and small circles on lines and where two cross, and scratch-outs meant to erase them.
    private static let dots = read("goshi-origin-vectors")

    private let ruleKey = TuningSlider.key("scribbleNewRule"), swingsKey = TuningSlider.key("scribbleSwings")
    private let dotKey = TuningSlider.key("scribbleDotSize")
    private var savedRule: Any?, savedSwings: Any?, savedDot: Any?

    override func setUp() {
        savedRule = UserDefaults.standard.object(forKey: ruleKey)
        savedSwings = UserDefaults.standard.object(forKey: swingsKey)
        savedDot = UserDefaults.standard.object(forKey: dotKey)
        UserDefaults.standard.removeObject(forKey: dotKey)
        UserDefaults.standard.removeObject(forKey: ruleKey)
        UserDefaults.standard.removeObject(forKey: swingsKey)
    }

    override func tearDown() {
        UserDefaults.standard.set(savedRule, forKey: ruleKey)
        UserDefaults.standard.set(savedSwings, forKey: swingsKey)
        UserDefaults.standard.set(savedDot, forKey: dotKey)
    }

    // MARK: The rule

    func testTheNewRuleAnswersAsTheOneItWasPortedFrom() {
        XCTAssertEqual(Self.examples.count, 387)
        var same = 0, worst = 0.0, total = 0.0
        for e in Self.examples {
            let s = e.scribble.stroke, others = e.strokes.map(\.stroke)
            let start = CACurrentMediaTime()
            let answer = ScribbleJudge.judge(s, others: others)
            let ms = (CACurrentMediaTime() - start) * 1000
            worst = max(worst, ms)
            total += ms
            let ids = answer.erased.map { e.strokes[$0].id }
            if Set(ids) == Set(e.new), ids.count == Set(ids).count { same += 1 } else {
                XCTFail("GOSHI new differs: \(e.name): \(ids.sorted()), not \(e.new.sorted())")
            }
        }
        print("GOSHI new: \(same) of \(Self.examples.count) the same; \(String(format: "%.3f", total / 387)) ms each, at most \(String(format: "%.2f", worst)) ms")
    }

    func testDotsAndSmallCirclesOnLinesKeepThem() {
        XCTAssertEqual(Self.dots.count, 108)
        XCTAssertEqual(InkNoteViewController.scribbleDotSide, 26, accuracy: 1e-9)
        let page = CGRect(x: 12, y: 48_213.5, width: 1032, height: 1459.3)
        var same = 0, onOneLine = 0
        for e in Self.dots {
            let s = e.scribble.stroke, others = e.strokes.map(\.stroke)
            let ids = Set(ScribbleJudge.judge(s, others: others).erased.map { e.strokes[$0].id })
            let drawn = ScribbleJudge.judge(e.scribble.drawn(on: page), others: e.strokes.map { $0.drawn(on: page) }, on: .init(frame: page),
                                            dotSide: InkNoteViewController.scribbleDotSide)
            let onPage = Set(drawn.erased.map { e.strokes[$0].id })
            if ids == Set(e.new), onPage == ids { same += 1 } else {
                XCTFail("GOSHI dots differ: \(e.name): \(ids.sorted()), on a page \(onPage.sorted()), not \(e.new.sorted())")
            }
            // A dot on one line: with the size at 0 the line goes, as it did.
            if e.strokes.count == 1 {
                onOneLine += 1
                XCTAssertEqual(ids, [], e.name)
                XCTAssertEqual(ScribbleJudge.judge(s, others: others, dotSide: 0).erased, [0], e.name)
            }
        }
        XCTAssertEqual(onOneLine, 36)
        print("GOSHI dots: \(same) of \(Self.dots.count) the same")
    }

    func testTheRuleBeforeAnswersAsItsCopy() {
        var same = 0
        for e in Self.examples {
            let others = e.strokes.map(\.ink), s = e.scribble.ink
            let found = InkGeometry.scribbleTargets(s, raw: s.points, others: others, minSwings: 4, minInkPasses: 5, minCoverage: 0.7, step: 2,
                                                    duration: (e.scribble.t1 ?? 0) - (e.scribble.t0 ?? 0), minSwingsPerSecond: 3, maxSpacing: 0.6,
                                                    scribbleByTurns: true) ?? []
            var ids = Set<Int>()
            for (line, ink) in zip(e.strokes, others) where found.contains(where: { $0 === ink }) { ids.insert(line.id) }
            if ids == Set(e.old) { same += 1 } else { XCTFail("GOSHI old differs: \(e.name): \(ids.sorted()), not \(e.old.sorted())") }
        }
        print("GOSHI old: \(same) of \(Self.examples.count) the same")
    }

    /// One example is on an edge of the rule itself: moving its points by 1e-9 changes which of
    /// them are thinned out, and the answer, in the rule as written too. Its place on a page does.
    private static let onAnEdge = 366

    func testThePagesSizeAndPlaceDoNotMatter() {
        for frame in [CGRect(x: 0, y: 0, width: 700, height: 990), CGRect(x: 12, y: 48_213.5, width: 1032, height: 1459.3),
                      CGRect(x: 333.3, y: 901.7, width: 412.7, height: 300), CGRect(x: 0, y: 5000, width: 2731, height: 3862)] {
            var same = 0
            for (i, e) in Self.examples.enumerated() where i != Self.onAnEdge {
                let answer = ScribbleJudge.judge(e.scribble.drawn(on: frame), others: e.strokes.map { $0.drawn(on: frame) }, on: .init(frame: frame))
                let ids = Set(answer.erased.map { e.strokes[$0].id })
                if ids == Set(e.new) { same += 1 } else { XCTFail("GOSHI \(frame): \(e.name): \(ids.sorted()), not \(e.new.sorted())") }
            }
            print("GOSHI page \(frame.width) wide at \(frame.minY): \(same) of \(Self.examples.count - 1) the same")
        }
    }

    func testDotsRepeatedPointsAndBrokenStrokesAreTaken() throws {
        let e = try XCTUnwrap(Self.examples.first { $0.new.count > 1 })
        var others = e.strokes.map(\.stroke)
        let p = others[0].points[0]
        others.insert(.init(points: [p], width: 1, from: nil, to: nil), at: 1)
        others.append(.init(points: [p, p, p], width: 1, from: 1, to: 1))
        others.append(.init(points: [], width: 1, from: nil, to: nil))
        others.append(.init(points: [.init(x: .nan, y: 0), p], width: 1, from: nil, to: nil))
        var s = e.scribble.stroke
        s.points = s.points.flatMap { [$0, $0] }
        let erased = ScribbleJudge.judge(s, others: others).erased
        XCTAssertFalse(erased.isEmpty)
        XCTAssertFalse(erased.contains(others.count - 1) || erased.contains(others.count - 2))
        // Scratch-outs with nothing in them, or nothing under them.
        for points in [[], [p], [p, p], [ScribbleJudge.Point(x: .infinity, y: 0), p]] {
            XCTAssertEqual(ScribbleJudge.judge(.init(points: points, width: 1, from: 0, to: 1), others: others).erased, [])
        }
        XCTAssertEqual(ScribbleJudge.judge(s, others: []).erased, [])
    }

    /// The whole page scratched out, 200 strokes on it.
    func testAWholePageIsQuick() {
        let source = Self.examples.flatMap(\.strokes)
        let others: [ScribbleJudge.Stroke] = (0..<200).map { i in
            var s = source[i * 7 % source.count].stroke
            let p = s.points[0]
            let dx: Double = 60 + Double(i % 10) * 95 - p.x, dy: Double = 60 + Double(i / 10) * 65 - p.y
            s.points = s.points.map { ScribbleJudge.Point(x: $0.x + dx, y: $0.y + dy) }
            s.from = nil
            s.to = nil
            return s
        }
        for gap in [28.0, 9] {
            var points: [ScribbleJudge.Point] = []
            var i = 0
            while Double(i) * gap < 1300 {
                for k in 0...60 {
                    let u = Double(k) / 60
                    let along: Double = i % 2 == 0 ? u : 1 - u
                    let y: Double = 40 + (Double(i) + u) * gap
                    points.append(ScribbleJudge.Point(x: 20 + along * 960, y: y))
                }
                i += 1
            }
            var times: [Double] = [], erased = 0
            for _ in 0..<5 {
                let start = CACurrentMediaTime()
                erased = ScribbleJudge.judge(.init(points: points, width: 1.4, from: 0, to: 4), others: others).erased.count
                times.append((CACurrentMediaTime() - start) * 1000)
            }
            print("GOSHI whole page, swings \(gap) apart: \(times.map { String(format: "%.1f", $0) }.joined(separator: " ")) ms, erased \(erased)")
            XCTAssertEqual(erased, 200)
        }
    }

    // MARK: In the editor

    private func withEditor(_ body: (InkNoteViewController) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ScribbleJudgeTests-\(UUID().uuidString)")
        let library = NoteLibrary(root: root)
        defer {
            NoteDocument.saveQueue.sync {}
            try? FileManager.default.removeItem(at: root)
        }
        let editor = InkNoteViewController(note: try library.open(try library.createBlank(title: "判定", pages: 1)))
        editor.view.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        editor.view.layoutIfNeeded()
        editor.settleForTesting()
        time = 1
        try body(editor)
    }

    private var time = 1.0
    private func write(_ editor: InkNoteViewController, _ points: [CGPoint]) {
        editor.handle(.down, [.init(location: points[0], time: time)])
        for p in points.dropFirst().dropLast() {
            time += 1.0 / 240
            editor.handle(.move, [.init(location: p, time: time)])
        }
        time += 1.0 / 240
        editor.handle(.up, [.init(location: points[points.count - 1], time: time)])
        time += 2
        editor.finishLiftsForTesting()
        editor.syncToNote()
    }

    private func writeLines(_ editor: InkNoteViewController) {
        let ys: [Double] = [294, 300, 306]
        for y in ys {
            var points: [CGPoint] = []
            for k in 0...40 { points.append(CGPoint(x: 200 + Double(k), y: y)) }
            write(editor, points)
        }
    }

    private func scratch(_ editor: InkNoteViewController) {
        var points: [CGPoint] = []
        for i in 0..<8 {
            for k in 0...30 {
                let down = Double(k)
                let x: Double = 196 + (Double(i) + down / 30) * 6
                let y: Double = i % 2 == 0 ? 285 + down : 315 - down
                points.append(CGPoint(x: x, y: y))
            }
        }
        write(editor, points)
    }

    func testTheSwitchChoosesTheRuleFromTheNextStroke() throws {
        // The rule before asks for 10 swings here: it keeps this scratch-out, the new one does not ask it.
        UserDefaults.standard.set(Float(10), forKey: swingsKey)
        XCTAssertTrue(InkNoteViewController.usesNewScribbleRule, "on at first")
        try withEditor { editor in
            UserDefaults.standard.set(false, forKey: ruleKey)
            writeLines(editor)
            scratch(editor)
            XCTAssertEqual(editor.sceneStrokeCount, 4, "off: the rule before, with the value set for it")
            editor.undo()
            XCTAssertEqual(editor.sceneStrokeCount, 3)
            UserDefaults.standard.set(true, forKey: ruleKey)
            scratch(editor)
            XCTAssertEqual(editor.sceneStrokeCount, 0, "on: the new rule")
            XCTAssertTrue(try XCTUnwrap(editor.scribbleNotesForTesting.last).hasPrefix("判定 新しい"))
        }
        UserDefaults.standard.removeObject(forKey: swingsKey)
        UserDefaults.standard.set(false, forKey: ruleKey)
        try withEditor { editor in
            writeLines(editor)
            scratch(editor)
            XCTAssertEqual(editor.sceneStrokeCount, 0, "off: the rule before erases as it did")
            XCTAssertTrue(try XCTUnwrap(editor.scribbleNotesForTesting.last).hasPrefix("判定 前の"))
        }
    }

    func testOnlyTheRowsOfTheRuleInUseAreShown() throws {
        UserDefaults.standard.set(Float(7), forKey: swingsKey)
        try withEditor { editor in
            func find(_ id: String, in view: UIView) -> UIView? {
                if view.accessibilityIdentifier == id { return view }
                for v in view.subviews { if let found = find(id, in: v) { return found } }
                return nil
            }
            func isShown(_ id: String) throws -> Bool {
                let row = try XCTUnwrap(find(id, in: editor.view)?.superview, id)
                return !row.isHidden
            }
            func check(new: Bool, _ when: String) throws {
                XCTAssertEqual(try isShown("scribbleDotSize"), new, when)
                for id in ["scribbleSwings", "scribbleInkCrossings", "scribbleSpeed", "scribbleDensity", "scribbleArea", "scribbleTurns"] {
                    XCTAssertEqual(try isShown(id), !new, "\(id), \(when)")
                }
                XCTAssertTrue(try isShown("eraseExtra"), when)
                XCTAssertTrue(try isShown("scribbleNewRule"), when)
            }
            try check(new: true, "at first")
            let toggle = try XCTUnwrap(find("scribbleNewRule", in: editor.view) as? UISwitch)
            toggle.isOn = false
            toggle.sendActions(for: .valueChanged)
            try check(new: false, "switched off")
            XCTAssertEqual((find("scribbleSwings", in: editor.view) as? UISlider)?.value, 7, "its value is kept")
            // Switched in another tab, then the panel opened here.
            UserDefaults.standard.set(true, forKey: ruleKey)
            UserDefaults.standard.set(Float(3), forKey: dotKey)
            let button = try XCTUnwrap(find("tuningButton", in: editor.view) as? UIButton)
            button.sendActions(for: .touchUpInside)
            try check(new: true, "opened")
            XCTAssertEqual((find("scribbleDotSize", in: editor.view) as? UISlider)?.value, 3)
            XCTAssertEqual(InkNoteViewController.scribbleDotSide, 3 / 0.21, accuracy: 1e-6)
        }
    }

    func testOneUndoBringsEverythingBackWithItsTimes() throws {
        try withEditor { editor in
            writeLines(editor)
            let points = editor.committedPointsForTesting, times = editor.committedTimesForTesting
            XCTAssertEqual(points.count, 3)
            XCTAssertTrue(times.allSatisfy { $0 != nil })
            for zoom in [1.0, 2.5] {
                editor.setZoomForTesting(zoom)
                scratch(editor)
                XCTAssertEqual(editor.sceneStrokeCount, 0, "zoom \(zoom)")
                let note = try XCTUnwrap(editor.scribbleNotesForTesting.last)
                print("GOSHI log: \(note)")
                XCTAssertTrue(note.contains("消した線 3本"), note)
                editor.undo()
                XCTAssertEqual(editor.sceneStrokeCount, 3, "one undo, zoom \(zoom)")
                XCTAssertTrue(try XCTUnwrap(editor.scribbleNotesForTesting.last).hasPrefix("間違いかも"))
                for (a, b) in zip(points, editor.committedPointsForTesting) {
                    XCTAssertEqual(a.count, b.count)
                    for (p, q) in zip(a, b) { XCTAssertLessThan(hypot(p.x - q.x, p.y - q.y), 0.01) }
                }
                XCTAssertEqual(editor.committedTimesForTesting.map { $0?.from }, times.map { $0?.from }, "still known when they were written")
            }
        }
    }
}
