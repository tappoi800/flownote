import UIKit

/// A note → the home screen (the home button), as Goodnotes does it (measured on its video at
/// 60 frames a second): the home screen is underneath at full strength from the start, and the
/// whole note screen (the tab strip, the tool bar and the pages) lies over it and only fades,
/// nothing moving at all. Only the pen's colour strip goes in the very first frame.
///
/// The note screen is a picture of it (taken once the colour strip is gone) laid over the whole
/// window at a fixed place, letting every touch through; its opacity follows `opacities` at
/// `times` (seconds from the button pressed) on the render server, so a busy main thread does
/// not slow it down. Opening a note has no fade: it is there at once.
final class ContentFade {
    static let times: [Double] = [0, 0.017, 0.033, 0.050, 0.067, 0.100, 0.133, 0.167, 0.200, 0.233, 0.267, 0.300, 0.317]
    static let opacities: [Double] = [1, 1, 0.91, 0.85, 0.77, 0.63, 0.49, 0.36, 0.23, 0.13, 0.05, 0.01, 0]
    static var duration: Double { times.last ?? 0.317 }
    /// When the note screen is about half gone (the status bar turns dark then).
    static let halfGone: Double = 0.133

    private let picture: UIView
    /// Where the opacities are counted from (`CACurrentMediaTime`).
    let start: CFTimeInterval
    private var ends: [() -> Void] = []
    private(set) var isRunning = true

    /// Lays `picture` (the note screen, as it was) over `container` and fades it out, the
    /// opacities counted from `start` (`CACurrentMediaTime`, the button pressed).
    init(_ picture: UIView, over container: UIView, from start: CFTimeInterval) {
        self.picture = picture
        self.start = start
        picture.frame = container.bounds
        picture.autoresizingMask = []  // fixed where it was, whatever happens under it
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        picture.accessibilityIdentifier = "content-fade"
        container.addSubview(picture)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        // Counted from when it reaches the screen (no begin time: the render server's time it
        // was sent), from the second value (the frame before was the first). Not `timeOffset`:
        // that wraps round to the start at the end (a frame of the note at full strength).
        let skip = Self.times[1], length = Self.duration - skip
        fade.values = Array(Self.opacities.dropFirst())
        fade.keyTimes = Self.times.dropFirst().map { NSNumber(value: ($0 - skip) / length) }
        fade.calculationMode = .linear
        fade.duration = length
        fade.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.layer.opacity = 0
        picture.layer.add(fade, forKey: "fade")
        CATransaction.commit()
        let left = max(start + Self.duration - CACurrentMediaTime(), 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in self?.finish() }
    }

    /// Runs `body` when the fade has ended (at once if it has).
    func whenDone(_ body: @escaping () -> Void) {
        if isRunning { ends.append(body) } else { body() }
    }

    /// Ends the fade at once (it ran out, or another screen is coming).
    func finish() {
        guard isRunning else { return }
        isRunning = false
        picture.layer.removeAllAnimations()
        picture.removeFromSuperview()
        let ends = self.ends
        self.ends = []
        ends.forEach { $0() }
    }

    /// Seconds into the table now (the render server's clock), for CI.
    var elapsed: Double? {
        guard isRunning, let fade = picture.layer.animation(forKey: "fade"), fade.beginTime > 0 else { return nil }
        return picture.layer.convertTime(CACurrentMediaTime(), from: nil) - fade.beginTime + Self.times[1]
    }

    /// How much of the note screen shows now (the render server's value), for CI.
    var shown: CGFloat? {
        guard isRunning else { return nil }
        // Before the render server has it (the frame it was laid in), it shows as it was: 1.
        return CGFloat(picture.layer.presentation()?.opacity ?? 1)
    }
}
