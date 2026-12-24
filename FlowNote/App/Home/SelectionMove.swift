import UIKit

/// How far selection mode of a home list has come in: everything on screen follows from it.
struct SelectionLook: Equatable {
    /// 0: not choosing; 1: the bar all out, the rows moved, the circles shown.
    var chosen: CGFloat = 0
    /// The large title's height still there, between the title row and the bar.
    var title: CGFloat = 0

    /// How far the list is pushed down.
    var pushed: CGFloat { HomeSelectionBar.height * chosen + title }

    func toward(_ to: SelectionLook, _ part: CGFloat) -> SelectionLook {
        SelectionLook(chosen: chosen + (to.chosen - chosen) * part, title: title + (to.title - title) * part)
    }
}

/// On its way from one look to another (started again from what is seen when turned round).
struct SelectionMove {
    /// A spring without bounce, 0.25 s (as `UIView.animate(springDuration: 0.25, bounce: 0)`):
    /// quick from the first frame, soft at the end; still after `length`.
    static let frequency = 2 * Double.pi / 0.25
    static let length: CFTimeInterval = 0.42
    /// The same curve for the fades run by Core Animation (over `length`; 2% off at most).
    static var timing: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.3, 0.669, 0.019, 1) }
    var from: SelectionLook
    let to: SelectionLook
    var start: CFTimeInterval
    /// Its first frame was timed (`step`).
    var seen = false

    func look(at time: CFTimeInterval) -> SelectionLook { from.toward(to, Self.way(after: time - start)) }

    /// How much of the way is done after `t` seconds.
    static func way(after t: CFTimeInterval) -> CGFloat {
        guard t > 0 else { return 0 }
        guard t < length else { return 1 }
        return CGFloat(1 - (1 + frequency * t) * exp(-frequency * t))
    }
}

/// A cell of the home lists, as far into selection mode as `selection` says.
protocol HomeSelectingCell: UICollectionViewCell {
    func show(selection: CGFloat, selecting: Bool)
    func show(checked: Bool)
}

/// Calls `step` at every frame until stopped (the display link holds this, not the caller).
final class FrameTicker: NSObject {
    private var link: CADisplayLink?
    private let step: (CADisplayLink) -> Void

    init(_ step: @escaping (CADisplayLink) -> Void) {
        self.step = step
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) { step(link) }
}
