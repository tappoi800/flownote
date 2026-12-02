import CoreGraphics
import Foundation

/// Swift wrapper around Google's Ink Stroke Modeler (C bridge in ThirdParty/InkBridge).
///
/// Feed raw input with `begin` / `update`; it returns smoothed points that are final, and
/// `predict()` returns the provisional "catch-up" from the last modeled point to the latest
/// raw input (hides the smoothing latency). If the modeler reports an error, the raw points
/// are used so drawing never stops.
final class InkModeler {
    private let handle = fn_ink_create()
    private var buffer = [FNInkPoint](repeating: FNInkPoint(), count: 4096)
    private var startTime: TimeInterval = 0
    private var lastTime: Double = 0
    private var savedLastTime: Double = 0
    private var healthy = true

    deinit { fn_ink_destroy(handle) }

    /// Starts a stroke. `unitsPerPoint` converts the modeler's tuning (screen points) to the
    /// caller's units: 1 / zoom for canvas units.
    func begin(at point: CGPoint, time: TimeInterval, unitsPerPoint: CGFloat) -> [CGPoint] {
        startTime = time
        lastTime = 0
        healthy = fn_ink_begin(handle, Float(unitsPerPoint)) == 0
        return feed(FNInkPhaseDown, point, time)
    }

    func move(to point: CGPoint, time: TimeInterval) -> [CGPoint] {
        feed(FNInkPhaseMove, point, time)
    }

    func end(at point: CGPoint, time: TimeInterval) -> [CGPoint] {
        feed(FNInkPhaseUp, point, time)
    }

    /// Saves the state; `restore()` goes back to it, dropping the input fed since. False when
    /// the modeler is not in use (an error: raw points are passed through, nothing to restore).
    var canRestore: Bool { healthy }

    func save() {
        guard healthy else { return }
        fn_ink_save(handle)
        savedLastTime = lastTime
    }

    func restore() {
        guard healthy else { return }
        fn_ink_restore(handle)
        lastTime = savedLastTime
    }

    func predict() -> [CGPoint] {
        guard healthy else { return [] }
        let count = buffer.withUnsafeMutableBufferPointer {
            fn_ink_predict(handle, $0.baseAddress, Int32($0.count))
        }
        return points(count)
    }

    private func feed(_ phase: FNInkPhase, _ point: CGPoint, _ time: TimeInterval) -> [CGPoint] {
        // The modeler needs strictly increasing time; touch timestamps can repeat at the end.
        let t = max(time - startTime, lastTime + 0.0001)
        lastTime = t
        guard healthy else { return [point] }
        let count = buffer.withUnsafeMutableBufferPointer {
            fn_ink_update(handle, phase, Float(point.x), Float(point.y), t, $0.baseAddress, Int32($0.count))
        }
        if count < 0 {
            healthy = false
            return [point]
        }
        return points(count)
    }

    private func points(_ count: Int32) -> [CGPoint] {
        guard count > 0 else { return [] }
        return buffer[0..<Int(count)].map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
    }
}
