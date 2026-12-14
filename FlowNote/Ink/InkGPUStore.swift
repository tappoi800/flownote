import Metal
import QuartzCore
import simd
import UIKit

/// Layout shared with InkShaders.metal (`Segment`).
struct GPUSegment {
    var ab: SIMD4<Float>  // a.xy, b.xy in canvas units
    var r: SIMD4<Float>   // r.x = radius in canvas units, r.yzw = colour
}

/// Keeps the committed strokes in one GPU buffer of segments (render thread only).
///
/// Zooming and scrolling never touch this buffer (only the uniforms change). Changes are applied
/// as a difference: new (or moved) strokes are appended, removed strokes are simply no longer
/// drawn (their segments stay in the buffer until it is compacted, which happens only when most
/// of it is unused). So loading or dropping a page, erasing or undo never re-encode the strokes
/// that stay. New strokes are appended within a time budget per frame: a page with many strokes
/// arriving at once is spread over a few frames instead of holding one up.
final class InkGPUStore {
    struct Range {
        let id: ObjectIdentifier
        let owner: InkStroke
        let start: Int
        let count: Int
        let bounds: CGRect
        let width: CGFloat
        /// Painted over (`InkStroke.paints`) or darkened.
        let paints: Bool
    }

    private let device: MTLDevice
    private(set) var buffer: MTLBuffer?
    private(set) var ranges: [Range] = []
    private var capacity = 0
    private var used = 0
    private var syncedVersion = -1
    /// Each stroke's place in the list (painted strokes cover the ones under them, so the ranges
    /// are drawn in the list's order, whatever order they reached the buffer in).
    private var order: [ObjectIdentifier: Int] = [:]
    /// Strokes of the current version not on the GPU yet (appended over the next frames).
    private var pending: [RenderStroke] = []

    var hasPending: Bool { !pending.isEmpty }

    /// A batch this small (a stroke just written, an undo) always goes to the GPU in the frame it
    /// arrives in; only larger ones (a page just loaded) are spread over frames.
    static let immediateStrokes = 32

    /// Whether this stroke is in the GPU buffer (drawn as committed ink this frame).
    func isOnGPU(_ id: ObjectIdentifier) -> Bool { onGPU.contains(id) }
    private var onGPU = Set<ObjectIdentifier>()

    init(device: MTLDevice) {
        self.device = device
    }

    static func segments(of stroke: RenderStroke) -> [GPUSegment] {
        // Dashed or dotted: each dash (a dot: one point) is its own run of capsules.
        if let pieces = InkGeometry.patternPieces(stroke.points, style: stroke.style, width: stroke.width, phase: stroke.phase) {
            return pieces.flatMap { segments(points: $0, width: stroke.width, color: stroke.color) }
        }
        return segments(points: stroke.points, width: stroke.width, color: stroke.color)
    }

    static func segments(points: [CGPoint], width: CGFloat, color: SIMD3<Float>) -> [GPUSegment] {
        // r.x = radius, r.yzw = colour
        let r = SIMD4<Float>(Float(width / 2), color.x, color.y, color.z)
        guard let first = points.first else { return [] }
        if points.count == 1 {
            return [GPUSegment(ab: SIMD4(Float(first.x), Float(first.y), Float(first.x), Float(first.y)), r: r)]
        }
        var out: [GPUSegment] = []
        out.reserveCapacity(points.count - 1)
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            out.append(GPUSegment(ab: SIMD4(Float(a.x), Float(a.y), Float(b.x), Float(b.y)), r: r))
        }
        return out
    }

    /// Brings the GPU copy up to date with `strokes` (spending at most `budget` seconds appending).
    /// Returns true when what is drawn changed (strokes added or taken away).
    @discardableResult
    /// `urgent`: strokes just written; they go to the GPU first (within the first 16 appended,
    /// so always in this frame), before a page's strokes still waiting.
    func sync(_ strokes: [RenderStroke], version: Int, edited: Set<ObjectIdentifier>, fullRebuild: Bool,
              budget: CFTimeInterval, urgent: Set<ObjectIdentifier> = []) -> Bool {
        let deadline = CACurrentMediaTime() + budget
        var changed = false
        if version != syncedVersion || fullRebuild {
            changed = true
            syncedVersion = version
            order = Dictionary(strokes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            if fullRebuild {
                rebuild(strokes)
                pending.removeAll()
                onGPU = Set(ranges.map(\.id))
                return true
            }
            let present = Set(strokes.map(\.id))
            var kept = Set<ObjectIdentifier>()
            ranges = ranges.filter { range in
                guard present.contains(range.id), !edited.contains(range.id) else { return false }
                kept.insert(range.id)
                return true
            }
            pending = strokes.filter { !kept.contains($0.id) }
            if !urgent.isEmpty, pending.count > 1 {
                pending = pending.filter { urgent.contains($0.id) } + pending.filter { !urgent.contains($0.id) }
            }
            // Compact only when most of the buffer is no longer drawn.
            let live = ranges.reduce(0) { $0 + $1.count }
            if used > 200_000, live < used / 4 {
                rebuild(strokes)
                pending.removeAll()
                onGPU = Set(ranges.map(\.id))
                return true
            }
        }
        var appended = 0
        let all = pending.count <= Self.immediateStrokes
        for stroke in pending {
            append(stroke)
            appended += 1
            if !all, appended % 16 == 0, CACurrentMediaTime() > deadline { break }
        }
        pending.removeFirst(appended)
        if changed || appended > 0 {
            onGPU = Set(ranges.map(\.id))
            sortRanges()
        }
        return changed || appended > 0
    }

    /// Ranges in the strokes' order (appended ones may have come in another order: undo, pages
    /// loading over several frames).
    private func sortRanges() {
        var sorted = true
        var last = Int.min
        for range in ranges {
            let place = order[range.id] ?? Int.max
            if place < last { sorted = false; break }
            last = place
        }
        guard !sorted else { return }
        ranges.sort { (order[$0.id] ?? Int.max) < (order[$1.id] ?? Int.max) }
    }

    private func append(_ stroke: RenderStroke) {
        let segments = Self.segments(of: stroke)
        guard !segments.isEmpty else { return }
        if used + segments.count > capacity {
            grow(to: max(capacity * 2, used + segments.count, 4096))
        }
        write(segments, at: used)
        ranges.append(Range(id: stroke.id, owner: stroke.owner, start: used, count: segments.count,
                            bounds: stroke.bounds, width: stroke.width, paints: stroke.paints))
        used += segments.count
    }

    private func rebuild(_ strokes: [RenderStroke]) {
        var all: [GPUSegment] = []
        var newRanges: [Range] = []
        for stroke in strokes {
            let segments = Self.segments(of: stroke)
            guard !segments.isEmpty else { continue }
            newRanges.append(Range(id: stroke.id, owner: stroke.owner, start: all.count, count: segments.count,
                                   bounds: stroke.bounds, width: stroke.width, paints: stroke.paints))
            all += segments
        }
        capacity = max(all.count * 3 / 2, 4096)
        buffer = device.makeBuffer(length: capacity * MemoryLayout<GPUSegment>.stride, options: .storageModeShared)
        used = 0
        write(all, at: 0)
        used = all.count
        ranges = newRanges
    }

    /// A larger buffer with the existing segments copied over (the old one stays alive for
    /// frames in flight).
    private func grow(to newCapacity: Int) {
        let stride = MemoryLayout<GPUSegment>.stride
        guard let newBuffer = device.makeBuffer(length: newCapacity * stride, options: .storageModeShared) else { return }
        if let buffer, used > 0 {
            newBuffer.contents().copyMemory(from: buffer.contents(), byteCount: used * stride)
        }
        buffer = newBuffer
        capacity = newCapacity
    }

    private func write(_ segments: [GPUSegment], at index: Int) {
        guard let buffer, !segments.isEmpty else { return }
        let stride = MemoryLayout<GPUSegment>.stride
        segments.withUnsafeBytes { bytes in
            buffer.contents().advanced(by: index * stride).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
    }
}
