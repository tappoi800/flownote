import XCTest
@testable import FlowNote

/// The pen's popovers fit any window: shown smaller than designed, their contents scroll.
final class PopoverFitTests: XCTestCase {
    func testContentsKeepTheirSizeWhenShownSmaller() {
        let design = CGSize(width: 320, height: 280)
        XCTAssertEqual(ScrollingPopoverController.contentSize(design: design, visible: CGSize(width: 320, height: 150)), design)
        XCTAssertEqual(ScrollingPopoverController.contentSize(design: design, visible: CGSize(width: 200, height: 120)), design)
        XCTAssertEqual(ScrollingPopoverController.contentSize(design: design, visible: CGSize(width: 340, height: 300)),
                       CGSize(width: 340, height: 300))
    }

    func testStrokeSettingsScrollToTheSliderInAShortPopover() {
        let controller = StrokeSettingsViewController(settings: PenSettings(defaults: UserDefaults(suiteName: "PopoverFitTests")!, remembers: false))
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 150)
        controller.view.layoutIfNeeded()
        XCTAssertTrue(controller.scrolls)
        let slider = controller.view.findSubview { $0.accessibilityIdentifier == "strokeWidth" }
        XCTAssertNotNil(slider)
        XCTAssertLessThanOrEqual(slider!.frame.maxY, controller.designSize.height)

        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 280)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.scrolls)
    }
}

private extension UIView {
    func findSubview(_ match: (UIView) -> Bool) -> UIView? {
        for v in subviews {
            if match(v) { return v }
            if let found = v.findSubview(match) { return found }
        }
        return nil
    }
}
