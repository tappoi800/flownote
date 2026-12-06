import XCTest
@testable import FlowNote

/// The tabs come back however the app was closed: per window, and (a window iPadOS forgot)
/// from the last tabs any window remembered.
final class TabSessionStoreTests: XCTestCase {
    private let suite = "TabSessionStoreTests"
    private var store: TabSessionStore!

    override func setUp() {
        UserDefaults().removePersistentDomain(forName: suite)
        store = TabSessionStore(defaults: UserDefaults(suiteName: suite)!)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func testAWindowGetsItsOwnTabsBack() {
        store.save(Data("A".utf8), window: "a")
        store.save(Data("B".utf8), window: "b")
        XCTAssertEqual(store.load(window: "a", firstWindow: true), Data("A".utf8))
        XCTAssertEqual(store.load(window: "b", firstWindow: false), Data("B".utf8))
    }

    func testClosedFromTheAppSwitcherTheFirstWindowGetsTheLastTabs() {
        // iPadOS forgot the window (discarded): the next run's first window is a new one.
        store.save(Data("A".utf8), window: "a")
        store.save(Data("A2".utf8), window: "a")
        store.forget(window: "a")
        XCTAssertEqual(store.load(window: "new", firstWindow: true), Data("A2".utf8))
        // A window opened later in the same run starts empty.
        XCTAssertNil(store.load(window: "other", firstWindow: false))
    }
}
