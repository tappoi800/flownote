import UIKit
import XCTest
@testable import FlowNote

/// Closing tabs: which one goes, where the others are seen meanwhile. (The strip alone.)
final class TabClosingTests: XCTestCase {
    private var window: UIWindow!
    private var strip: TabStripView!
    private var ids: [UUID] = []
    private var closed: [UUID] = []
    private var selected = 0

    override func setUp() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 1032, height: 800)
        window.rootViewController = UIViewController()
        window.isHidden = false
        strip = TabStripView(frame: CGRect(x: 0, y: 0, width: 1032, height: ChromeStyle.tabStripHeight))
        window.rootViewController?.view.addSubview(strip)
        closed = []
        strip.onClose = { [unowned self] id in
            guard let i = ids.firstIndex(of: id) else { return XCTFail("a closed tab was pressed") }
            ids.remove(at: i)
            closed.append(id)
            if selected > i || selected == ids.count { selected -= 1 }
            show()
        }
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        strip = nil
    }

    private func show() { strip.setTabs(ids.indices.map { "ノート\($0)" }, ids: ids, selected: selected) }

    private func start(_ count: Int, selected: Int) {
        ids = (0..<count).map { _ in UUID() }
        self.selected = selected
        show()
    }

    private func settle() {
        let end = Date().addingTimeInterval(6)
        while strip.leavingForTesting > 0, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(strip.leavingForTesting, 0)
    }

    private func pressClose(seenAt x: CGFloat) { strip.tapForTesting(x: x + ChromeStyle.tabWidth - ChromeStyle.tabCloseCentre) }

    func testTheSpringIsAsMeasured() {
        XCTAssertEqual(TabSlide.left(after: 0), 1)
        XCTAssertEqual(TabSlide.left(after: 0.13), 0.24, accuracy: 0.02)
        XCTAssertEqual(TabSlide.left(after: 0.2), 0.08, accuracy: 0.01)
        XCTAssertEqual(TabSlide.left(after: 0.4), 0, accuracy: 0.005)
    }

    func testWhichTabIsGone() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(TabStripView.closed([a, b, c], [b, c]), 0)
        XCTAssertEqual(TabStripView.closed([a, b, c], [a, c]), 1)
        XCTAssertEqual(TabStripView.closed([a, b, c], [a, b]), 2)
        XCTAssertNil(TabStripView.closed([a, b, c], [c, a]), "moved too")
        XCTAssertNil(TabStripView.closed([a], []), "the last one")
        XCTAssertNil(TabStripView.closed([a, b], [a, b]))
    }

    /// The tabs go on from where they are seen, and a close mark works where it is seen.
    func testClosingOneAfterAnotherClosesTheTabsSeen() throws {
        start(5, selected: 0)
        let first = ids, before = strip.placesForTesting
        let W = ChromeStyle.tabWidth
        pressClose(seenAt: before[1])
        XCTAssertEqual(closed, [first[1]])
        XCTAssertEqual(strip.leavingForTesting, 1)
        // Nothing has moved yet: the others are seen where they were.
        for (place, was) in zip(strip.placesForTesting, [before[0], before[2], before[3], before[4]]) {
            XCTAssertEqual(place, was, accuracy: 0.5)
        }
        // The closing tab cannot be pressed.
        pressClose(seenAt: before[1])
        XCTAssertEqual(closed, [first[1]])
        // Midway: the third tab where it is seen now.
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        let midway = strip.placesForTesting
        pressClose(seenAt: midway[1])
        XCTAssertEqual(closed, [first[1], first[2]])
        XCTAssertEqual(strip.placesForTesting[1], midway[2], accuracy: 40, "on from where it was seen (a frame or two later)")
        settle()
        XCTAssertEqual(ids, [first[0], first[3], first[4]])
        for (i, place) in strip.placesForTesting.enumerated() { XCTAssertEqual(place, before[0] + CGFloat(i) * W, accuracy: 0.5) }
    }

    /// Scrolled to the end, the tabs on the left come to the right; the open tab closed too.
    func testClosingAtTheEndOfAScrolledStrip() {
        start(12, selected: 11)
        let first = ids, before = strip.placesForTesting
        pressClose(seenAt: before[11])
        XCTAssertEqual(closed, [first[11]])
        for (place, was) in zip(strip.placesForTesting, before) { XCTAssertEqual(place, was, accuracy: 0.5) }
        settle()
        XCTAssertEqual(strip.placesForTesting[10], before[11], accuracy: 0.5)
        XCTAssertEqual(strip.placesForTesting[9], before[10], accuracy: 0.5)
    }

    /// The open tab held at the strip's edge goes from there to its own place as another closes.
    func testAHeldOpenTabGoesToItsPlace() {
        start(12, selected: 0)
        strip.scrollTabs(to: 700)
        let before = strip.placesForTesting, first = ids
        pressClose(seenAt: before[6])
        XCTAssertEqual(closed, [first[6]])
        assertSeen(before, without: 6)
        settle()
        XCTAssertEqual(strip.offsetForTesting, 0)
        assertInRow()
        // The same tabs told again: the strip stays scrolled as it is.
        strip.scrollTabs(to: 300)
        show()
        XCTAssertEqual(strip.offsetForTesting, 300)
    }

    /// Just after closing: the tabs left are where they were, as worked out and on the screen.
    private func assertSeen(_ before: [CGFloat], without gone: Int? = nil, line: UInt = #line) {
        var was = before
        if let gone { was.remove(at: gone) }
        CATransaction.flush()
        let seen = strip.seenForTesting, places = strip.placesForTesting
        guard seen.count == was.count else { return XCTFail("\(seen.count) tabs", line: line) }
        for i in was.indices {
            // (Worked out a moment later on a slow machine: a little on its way.)
            let end = ChromeStyle.tabFlare + CGFloat(i) * ChromeStyle.tabWidth - strip.offsetForTesting
            let near = 25 + 0.15 * abs(end - was[i])
            XCTAssertEqual(places[i], was[i], accuracy: near, "tab \(i)", line: line)
            XCTAssertEqual(seen[i], was[i], accuracy: near, "tab \(i) on screen", line: line)
        }
    }

    /// Every tab at its own place, none over another.
    private func assertInRow(line: UInt = #line) {
        let places = strip.placesForTesting, seen = strip.seenForTesting
        for i in places.indices {
            XCTAssertEqual(places[i], ChromeStyle.tabFlare + CGFloat(i) * ChromeStyle.tabWidth - strip.offsetForTesting, accuracy: 0.5, line: line)
            XCTAssertEqual(seen[i], places[i], accuracy: 0.5, line: line)
        }
        if strip.offsetForTesting < 0 { XCTFail("scrolled too far", line: line) }
    }

    /// The strip so wide that `count` tabs scroll by `by` points.
    private func narrow(_ count: Int, by: CGFloat) {
        strip.layoutIfNeeded()
        let content = CGFloat(count) * ChromeStyle.tabWidth + 2 * ChromeStyle.tabFlare
        strip.frame.size.width += content - by - strip.ciScrollView.bounds.width
        strip.layoutIfNeeded()
        strip.scrollTabs(to: 10_000)
    }

    private func pause(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    /// Four tabs, scrolled by 98, the open first one held at the left edge: closed. Also a second
    /// after another tab was closed (its moves are over then, and not made again).
    func testClosingTheHeldOpenTab() {
        for afterAnother in [false, true] {
            start(afterAnother ? 5 : 4, selected: 0)
            narrow(4, by: 98)
            if afterAnother {
                strip.onClose?(ids[4])
                pause(1)
                strip.scrollTabs(to: 10_000)
            }
            XCTAssertEqual(ids.count, 4)
            XCTAssertEqual(strip.offsetForTesting, 98, accuracy: 0.5)
            let before = strip.placesForTesting
            XCTAssertEqual(strip.seenForTesting[0], before[0], accuracy: 0.5)
            XCTAssertEqual(before[0], ChromeStyle.tabFlare, accuracy: 0.5, "held at the left")
            strip.onClose?(ids[0])
            assertSeen(before, without: 0)
            settle()
            XCTAssertEqual(strip.offsetForTesting, 0, accuracy: 0.5)
            assertInRow()
            strip.frame.size.width = 1032
        }
    }

    /// The tab left of the open one closed, then (its moves over) the open one, held at the left:
    /// the moves before are not made once more, even with the first slide's animation gone.
    func testMovesThatAreOverAreNotMadeAgain() {
        start(5, selected: 1)
        narrow(4, by: 98)
        strip.scrollTabs(to: 98)
        strip.onClose?(ids[0])
        pause(0.3)
        func forget(_ layer: CALayer) {
            for key in layer.animationKeys() ?? [] where key.hasPrefix("tab-slide-") { layer.removeAnimation(forKey: key) }
            layer.sublayers?.forEach(forget)
        }
        forget(strip.layer)
        pause(0.7)
        strip.scrollTabs(to: 98)
        CATransaction.flush()
        let before = strip.seenForTesting
        XCTAssertEqual(before[0], ChromeStyle.tabFlare, accuracy: 0.5, "held at the left")
        XCTAssertEqual(before[1], ChromeStyle.tabFlare + 98, accuracy: 0.5)
        strip.onClose?(ids[0])
        assertSeen(before, without: 0)
        settle()
        assertInRow()
    }

    /// Held at the right edge; tabs on either side of a held one; one after another at all times.
    func testNothingJumpsWhateverIsClosed() {
        start(12, selected: 11)
        strip.scrollTabs(to: 0)
        var before = strip.placesForTesting
        strip.onClose?(ids[11])  // held at the right
        assertSeen(before, without: 11)
        settle()
        assertInRow()
        // On the left of the held open tab: it ends beside its neighbour, not over it.
        selected = 3
        show()
        strip.scrollTabs(to: 10_000)
        before = strip.placesForTesting
        strip.onClose?(ids[1])
        assertSeen(before, without: 1)
        settle()
        assertInRow()
        // One after another, at different times into the moves before.
        for wait in [0.05, 0.3, 0.65, 1, 1.6] {
            strip.scrollTabs(to: 10_000)
            pause(wait)
            before = strip.placesForTesting
            strip.onClose?(ids[2])
            assertSeen(before, without: 2)
        }
        settle()
        assertInRow()
    }

    /// Another tab opened while they move.
    func testOpeningAnotherWhileTheyMove() {
        start(12, selected: 0)
        strip.scrollTabs(to: 700)
        strip.onClose?(ids[5])
        pause(0.05)
        let before = strip.placesForTesting
        selected = 10
        show()
        assertSeen(before)
        settle()
        assertInRow()
        XCTAssertLessThanOrEqual(strip.placesForTesting[10] + ChromeStyle.tabWidth, strip.ciScrollView.bounds.width)
    }
}
