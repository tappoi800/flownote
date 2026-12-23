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
    static let length: CFTimeInterval = 0.35
    var from: SelectionLook
    let to: SelectionLook
    var start: CFTimeInterval?

    func look(at time: CFTimeInterval) -> SelectionLook {
        from.toward(to, Self.ease(CGFloat((time - (start ?? time)) / Self.length)))
    }

    /// The standard ease in, ease out: the curve through (0.42, 0) and (0.58, 1).
    static func ease(_ x: CGFloat) -> CGFloat {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0..<20 {
            let t = (low + high) / 2, u = 1 - t
            if 3 * u * u * t * 0.42 + 3 * u * t * t * 0.58 + t * t * t < x { low = t } else { high = t }
        }
        let t = (low + high) / 2
        return t * t * (3 - 2 * t)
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
