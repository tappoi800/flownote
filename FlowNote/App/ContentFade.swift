import UIKit

/// Home ⇄ note (a note tapped on the home screen, the home button): the screen left fades out
/// over the one coming, both where they are; the bars above (the tab strip) stay as they are.
/// As Goodnotes does it, measured on its video at 60 frames a second: 44 % of the way in the
/// first frame, then the rest over 0.30 s, quick at first and settling slowly.
///
/// The screen left is a picture of it laid over the new one, letting every touch through:
/// the new screen is there from the first frame and takes the pen at once.
enum ContentFade {
    static let firstFrame: CGFloat = 0.44
    static let duration: TimeInterval = 0.30
    static let controlPoint1 = CGPoint(x: 0.35, y: 0.50)
    static let controlPoint2 = CGPoint(x: 0.70, y: 0.95)

    /// Lays `picture` (the screen left, as it was) over `container` and fades it out; it is
    /// taken away at the end (or when `finish` is called on the returned animator).
    @discardableResult
    static func run(_ picture: UIView, over container: UIView) -> UIViewPropertyAnimator {
        picture.frame = container.bounds
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        picture.accessibilityIdentifier = "content-fade"
        container.addSubview(picture)
        picture.alpha = 1 - firstFrame
        let animator = UIViewPropertyAnimator(duration: duration,
                                              timingParameters: UICubicTimingParameters(controlPoint1: controlPoint1,
                                                                                        controlPoint2: controlPoint2))
        animator.addAnimations { picture.alpha = 0 }
        animator.addCompletion { _ in picture.removeFromSuperview() }
        animator.startAnimation()
        return animator
    }

    /// Ends a fade at once (another screen is coming).
    static func finish(_ animator: UIViewPropertyAnimator?) {
        guard let animator, animator.state == .active else { return }
        animator.stopAnimation(false)
        animator.finishAnimation(at: .end)
    }
}
