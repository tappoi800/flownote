import UIKit

/// Everything shown in a bubble (a popover with an arrow at what was tapped): the colour editor,
/// the pen's menus and stroke settings, a page's menu. One way in and out for all of them: the
/// bubble grows out of its arrow's tip (what was tapped) and shrinks back into it, however it
/// closes (a tap outside, a choice in it, its own Done); and it stays a bubble in a narrow window
/// too (never turned into a sheet).
enum Bubble {
    static let openDuration: TimeInterval = 0.32
    static let closeDuration: TimeInterval = 0.2
    /// How small it starts and ends (of its full size).
    static let startScale: CGFloat = 0.1

    /// Presents `controller` in a bubble pointing at `rect` in `source` (its bounds if nil).
    /// `background`: a drawn bubble of its own (nil: the plain one in `color`).
    static func present(_ controller: UIViewController, from source: UIView, rect: CGRect? = nil,
                        by presenter: UIViewController, arrows: UIPopoverArrowDirection = [.up, .down],
                        color: UIColor? = nil, background: UIPopoverBackgroundView.Type? = nil,
                        delegate: UIPopoverPresentationControllerDelegate? = nil) {
        guard presenter.presentedViewController == nil else { return }
        controller.modalPresentationStyle = .popover
        controller.transitioningDelegate = Transition.shared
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
        presenter.present(controller, animated: true)
        if UserDefaults.standard.string(forKey: "FlowNoteDemoTabs") != nil, let window = presenter.view.window {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { saveViews(of: window) }
        }
    }

    /// CI only: the views on screen once a bubble is open (which ones cast shadows, which are
    /// hidden), saved as Documents/bubble-views.txt.
    static func saveViews(of window: UIWindow) {
        var lines: [String] = []
        func visit(_ view: UIView, _ depth: Int) {
            let name = String(describing: type(of: view))
            let layer = view.layer
            let marks = [layer.shadowOpacity > 0 ? "shadow \(layer.shadowOpacity) r\(layer.shadowRadius) path \(layer.shadowPath != nil)" : nil,
                         view.alpha < 1 ? "alpha \(view.alpha)" : nil, view.isHidden ? "hidden" : nil,
                         view.transform.isIdentity ? nil : "transform \(view.transform)"].compactMap { $0 }
            if depth < 4 || !marks.isEmpty || name.contains("Popover") || name.contains("Color") || name.contains("Bubble") {
                lines.append(String(repeating: "  ", count: depth) + "\(name) \(view.frame) \(marks.joined(separator: ", "))")
            }
            for sub in layer.sublayers ?? [] where !(sub.delegate is UIView) && sub.shadowOpacity > 0 {
                lines.append(String(repeating: "  ", count: depth + 1) + "layer \(type(of: sub)) \(sub.frame) shadow \(sub.shadowOpacity) r\(sub.shadowRadius)")
            }
            if depth < 14 { view.subviews.forEach { visit($0, depth + 1) } }
        }
        visit(window, 0)
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("bubble-views.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Keeps a bubble a bubble (for presenters with no delegate of their own).
    final class StaysABubble: NSObject, UIPopoverPresentationControllerDelegate {
        static let shared = StaysABubble()

        func adaptivePresentationStyle(for controller: UIPresentationController,
                                       traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
    }

    /// The way in and out, for every bubble.
    final class Transition: NSObject, UIViewControllerTransitioningDelegate {
        static let shared = Transition()

        func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                                 source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            Animator(opening: true)
        }

        func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            Animator(opening: false)
        }
    }

    /// The tip of a bubble's arrow (where it grows from), in `container`'s coordinates.
    static func tip(of controller: UIViewController, in container: UIView) -> CGPoint? {
        guard let popover = controller.popoverPresentationController, let source = popover.sourceView else { return nil }
        let rect = source.convert(popover.sourceRect, to: container)
        switch popover.arrowDirection {
        case .left: return CGPoint(x: rect.maxX, y: rect.midY)
        case .right: return CGPoint(x: rect.minX, y: rect.midY)
        case .up: return CGPoint(x: rect.midX, y: rect.maxY)
        case .down: return CGPoint(x: rect.midX, y: rect.minY)
        default: return CGPoint(x: rect.midX, y: rect.midY)
        }
    }

    /// A view shrunk to `scale` towards `point` (in its superview's coordinates).
    static func shrunk(_ view: UIView, to scale: CGFloat, towards point: CGPoint) -> CGAffineTransform {
        let d = CGPoint(x: point.x - view.center.x, y: point.y - view.center.y)
        return CGAffineTransform(translationX: d.x, y: d.y).scaledBy(x: scale, y: scale).translatedBy(x: -d.x, y: -d.y)
    }

    final class Animator: NSObject, UIViewControllerAnimatedTransitioning {
        let opening: Bool
        init(opening: Bool) { self.opening = opening }

        func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval {
            opening ? Bubble.openDuration : Bubble.closeDuration
        }

        func animateTransition(using context: UIViewControllerContextTransitioning) {
            let key: UITransitionContextViewControllerKey = opening ? .to : .from
            guard let controller = context.viewController(forKey: key) else { return context.completeTransition(false) }
            let container = context.containerView
            // The bubble as a whole (its arrow and card): the popover's own view when there is one.
            // (Some controllers, the colour editor, give only their own view, already inside the
            // bubble: the outermost view under the container is the one that moves.)
            let given = context.view(forKey: opening ? .to : .from) ?? controller.view!
            var view = given
            while let parent = view.superview, parent !== container { view = parent }
            if view is UIWindow { view = given }
            if opening {
                if view.superview == nil {
                    container.addSubview(view)
                    let final = context.finalFrame(for: controller)
                    if !final.isEmpty, view === controller.view { view.frame = final }
                }
                container.layoutIfNeeded()
            }
            let point = view.superview.flatMap { Bubble.tip(of: controller, in: $0) } ?? view.center
            let small = Bubble.shrunk(view, to: Bubble.startScale, towards: point)
            if opening {
                view.transform = small
                view.alpha = 0
                UIView.animate(withDuration: Bubble.openDuration, delay: 0, usingSpringWithDamping: 0.82,
                               initialSpringVelocity: 0, options: [.allowUserInteraction]) {
                    view.transform = .identity
                    view.alpha = 1
                } completion: { _ in
                    context.completeTransition(!context.transitionWasCancelled)
                }
            } else {
                UIView.animate(withDuration: Bubble.closeDuration, delay: 0, options: [.curveEaseIn]) {
                    view.transform = small
                    view.alpha = 0
                } completion: { _ in
                    let done = !context.transitionWasCancelled
                    if done { view.removeFromSuperview() } else { view.transform = .identity; view.alpha = 1 }
                    context.completeTransition(done)
                }
            }
        }
    }
}
