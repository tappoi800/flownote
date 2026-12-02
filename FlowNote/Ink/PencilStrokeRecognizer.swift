import UIKit

/// Delivers Apple Pencil input (all coalesced samples, precise locations) for one stroke at a
/// time. It only accepts the touch types in `allowedTouchTypes` (Pencil by default), so finger
/// touches go to the scroll view's pan and pinch gestures.
final class PencilStrokeRecognizer: UIGestureRecognizer {
    enum Phase { case down, move, up, cancel }
    struct Sample {
        let location: CGPoint
        let time: TimeInterval
        /// Pressure, 0...1 (1 when unknown). Used only to tell a hook at the end from the stroke.
        var force: CGFloat = 1
    }

    /// Called with the samples of each touch event, in the coordinate space of `coordinateView`.
    var onInput: ((Phase, [Sample]) -> Void)?
    weak var coordinateView: UIView?
    private var tracked: UITouch?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    private func sample(_ touch: UITouch) -> Sample {
        let force = touch.maximumPossibleForce > 0 ? touch.force / touch.maximumPossibleForce : 1
        return Sample(location: touch.preciseLocation(in: coordinateView), time: touch.timestamp, force: force)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, let touch = touches.first else {
            touches.forEach { ignore($0, for: event) }
            return
        }
        tracked = touch
        onInput?(.down, [sample(touch)])
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        let samples = (event.coalescedTouches(for: touch) ?? [touch]).map(sample)
        onInput?(.move, samples)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        onInput?(.up, [sample(touch)])
        tracked = nil
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        onInput?(.cancel, [])
        tracked = nil
        state = .cancelled
    }

    override func reset() {
        super.reset()
        tracked = nil
    }
}
