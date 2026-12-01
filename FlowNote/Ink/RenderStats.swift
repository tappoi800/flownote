import QuartzCore
import os

/// CI only: when each frame of the note was handed to the screen, to count frames whose content
/// did not change on screen while it should have (scrolling, zooming, writing).
///
/// Off unless `start()` was called; the renderer then appends one time per presented frame.
enum RenderStats {
    private static var lock = os_unfair_lock()
    private static var times: [CFTimeInterval] = []
    private static var running = false

    static func start() {
        os_unfair_lock_lock(&lock)
        times.removeAll()
        running = true
        os_unfair_lock_unlock(&lock)
    }

    /// A frame was presented (any thread).
    static func presented() {
        os_unfair_lock_lock(&lock)
        if running { times.append(CACurrentMediaTime()) }
        os_unfair_lock_unlock(&lock)
    }

    /// Stops and returns the times recorded.
    static func stop() -> [CFTimeInterval] {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        running = false
        return times
    }

    /// Frames missing between `from` and `to`: presents more than 1.5 frames apart count the
    /// frames that should have been there; a gap at the start or the end counts too.
    static func dropped(_ times: [CFTimeInterval], from: CFTimeInterval, to: CFTimeInterval, frame: CFTimeInterval) -> (dropped: Int, longestMs: Double) {
        let inside = times.filter { $0 >= from && $0 <= to }
        let points = [from] + inside + [to]
        var dropped = 0
        var longest: CFTimeInterval = 0
        for i in 1..<points.count {
            let gap = points[i] - points[i - 1]
            longest = max(longest, gap)
            if gap > frame * 1.5 { dropped += Int((gap / frame).rounded()) - 1 }
        }
        return (dropped, longest * 1000)
    }
}
