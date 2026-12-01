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

    private static var strokeGaps = 0
    private static var strokeFrames = 0

    static func start() {
        os_unfair_lock_lock(&lock)
        times.removeAll()
        strokeGaps = 0
        strokeFrames = 0
        cpu.removeAll()
        running = true
        os_unfair_lock_unlock(&lock)
    }

    static var isRunning: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return running
    }

    /// A drawn frame, checked for the strokes just written: `missing` of them were not on it
    /// (render thread).
    static func strokesChecked(missing: Int) {
        os_unfair_lock_lock(&lock)
        if running {
            strokeFrames += 1
            if missing > 0 { strokeGaps += 1 }
        }
        os_unfair_lock_unlock(&lock)
    }

    private static var cpu: [Double] = []

    /// The render thread's CPU time for a drawn frame (ms).
    static func drew(cpuMs: Double) {
        os_unfair_lock_lock(&lock)
        if running { cpu.append(cpuMs) }
        os_unfair_lock_unlock(&lock)
    }

    /// Median and longest render-thread CPU time per drawn frame (ms).
    static var renderCPU: (median: Double, max: Double) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let sorted = cpu.sorted()
        return (sorted.isEmpty ? 0 : sorted[sorted.count / 2], sorted.last ?? 0)
    }

    /// Frames checked, and frames on which a stroke just written was missing.
    static var strokeCheck: (frames: Int, gaps: Int) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return (strokeFrames, strokeGaps)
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
