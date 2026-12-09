import XCTest
@testable import FlowNote

/// The pen's settings are kept on the device and read back as they were left.
final class PenSettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "PenSettingsTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testSettingsAreReadBackAsLeft() {
        let settings = PenSettings(defaults: defaults, remembers: true)
        settings.selectSlot(1)
        settings.setStyle(.dashed)
        settings.setWidth(4)
        settings.selectSlot(2)
        settings.setStyle(.dotted)
        settings.addColor(SIMD3(0.1, 0.2, 0.3))
        settings.addColor(SIMD3(0.4, 0.5, 0.6))
        settings.moveColor(from: 8, to: 7)
        settings.setEraserSize(2)
        settings.setTool(1)

        let read = PenSettings(defaults: defaults, remembers: true)
        XCTAssertEqual(read.slots, settings.slots)
        XCTAssertEqual(read.slots[1], PenSlot(width: 4, style: .dashed))
        XCTAssertEqual(read.selectedSlot, 2)
        XCTAssertEqual(read.colors, settings.colors)
        XCTAssertEqual(read.colors.count, 9)
        XCTAssertEqual(read.colors[7], SIMD3(0.4, 0.5, 0.6))
        XCTAssertEqual(read.selectedColor, settings.selectedColor)
        XCTAssertEqual(read.eraserSize, 2)
        XCTAssertEqual(read.tool, 1)
    }

    func testOldEraserSizesAreReadAsTheNearestOfTheThree() throws {
        // Kept by earlier versions: the size in page units (10, 16, 30 offered; anything 4-80 possible).
        for (old, step) in [(10, 0), (16, 1), (30, 2), (4, 0), (13.5, 1), (80, 2)] as [(Float, Int)] {
            defaults.removePersistentDomain(forName: suite)
            let json = #"{"widths":[1.2,2,3],"styles":[0,0,0],"selectedSlot":0,"colors":[],"selectedColor":2,"eraserSize":\#(old),"tool":1}"#
            defaults.set(Data(json.utf8), forKey: PenSettings.key)
            let read = PenSettings(defaults: defaults, remembers: true)
            XCTAssertEqual(read.eraserSize, step, "\(old)")
            XCTAssertEqual(read.eraserDiameter, PenSettings.eraserDiameters[step])
        }
        // The tuning slider's key from before that.
        defaults.removePersistentDomain(forName: suite)
        defaults.set(Float(30), forKey: "FlowNoteTuning.eraserSize")
        XCTAssertEqual(PenSettings(defaults: defaults, remembers: true).eraserSize, 2)
        XCTAssertEqual(PenSettings.eraserDiameters, [25, 50, 100])
    }

    func testNothingKeptWhenNotRemembering() {
        let settings = PenSettings(defaults: defaults, remembers: false)
        settings.selectSlot(2)
        XCTAssertNil(defaults.data(forKey: PenSettings.key))
        XCTAssertEqual(PenSettings(defaults: defaults, remembers: true).selectedSlot, 0)
    }

    func testBrokenOrUnknownDataFallsBack() {
        defaults.set(Data("not json".utf8), forKey: PenSettings.key)
        let broken = PenSettings(defaults: defaults, remembers: true)
        XCTAssertEqual(broken.slots.map(\.width), [1.2, 2.0, 3.0])
        XCTAssertEqual(broken.colors, PenSettings.builtInColors)

        // A style from a later version reads as solid; too few colours keep the first ones.
        let json = #"{"widths":[1,2,3],"styles":[0,9,2],"selectedSlot":1,"colors":[[1,0,0]],"selectedColor":5}"#
        defaults.set(Data(json.utf8), forKey: PenSettings.key)
        let later = PenSettings(defaults: defaults, remembers: true)
        XCTAssertEqual(later.slots.map(\.style), [.solid, .solid, .dotted])
        XCTAssertEqual(later.selectedSlot, 1)
        XCTAssertEqual(later.colors, PenSettings.builtInColors)
        XCTAssertEqual(later.selectedColor, 5)
    }
}
