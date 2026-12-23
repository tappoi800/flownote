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

    /// The open tab held at the strip's edge stays there while another one closes.
    func testAHeldOpenTabStaysAtItsEdge() {
        start(12, selected: 0)
        strip.scrollTabs(to: 700)
        let before = strip.placesForTesting, first = ids
        pressClose(seenAt: before[6])
        XCTAssertEqual(closed, [first[6]])
        XCTAssertEqual(strip.placesForTesting[0], before[0], accuracy: 0.5)
        settle()
        XCTAssertEqual(strip.placesForTesting[0], before[0], accuracy: 0.5)
        XCTAssertEqual(strip.placesForTesting[6], before[6], accuracy: 0.5, "the next one is under the finger")
        // The same tabs told again: the strip does not jump back to the open one.
        show()
        XCTAssertEqual(strip.placesForTesting[6], before[6], accuracy: 0.5)
    }
}
