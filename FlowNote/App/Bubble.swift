import UIKit

/// Everything shown in a bubble (a popover with an arrow at what was tapped): the colour editor,
/// the pen's menus and stroke settings, a page's menu. One way in and out for all of them: the
/// bubble grows out of what was tapped and shrinks back into it (the system popover's motion),
/// and it stays a bubble in a narrow window too (never turned into a sheet).
enum Bubble {
    /// Presents `controller` in a bubble pointing at `rect` in `source` (its bounds if nil).
    /// `background`: a drawn bubble of its own (nil: the plain one in `color`).
    static func present(_ controller: UIViewController, from source: UIView, rect: CGRect? = nil,
                        by presenter: UIViewController, arrows: UIPopoverArrowDirection = [.up, .down],
                        color: UIColor? = nil, background: UIPopoverBackgroundView.Type? = nil,
                        delegate: UIPopoverPresentationControllerDelegate? = nil, animated: Bool = true) {
        guard presenter.presentedViewController == nil else { return }
        controller.modalPresentationStyle = .popover
        if let popover = controller.popoverPresentationController {
            popover.sourceView = source
            popover.sourceRect = rect ?? source.bounds
            popover.permittedArrowDirections = arrows
            if let background {
                popover.popoverBackgroundViewClass = background
            } else if let color {
                popover.backgroundColor = color
            }
            popover.delegate = delegate ?? StaysABubble.shared
        }
        presenter.present(controller, animated: animated)
    }

    /// Keeps a bubble a bubble (for presenters with no delegate of their own).
    final class StaysABubble: NSObject, UIPopoverPresentationControllerDelegate {
        static let shared = StaysABubble()

        func adaptivePresentationStyle(for controller: UIPresentationController,
                                       traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
    }
}
