import Metal
import simd
import UIKit

/// Layout shared with InkShaders.metal (`Segment`).
struct GPUSegment {
    var ab: SIMD4<Float>  // a.xy, b.xy in canvas units
    var r: SIMD4<Float>   // r.x = radius in canvas units, r.yzw = colour
}

/// Keeps the committed strokes in one GPU buffer of segments.
///
/// Zooming and scrolling never touch this buffer (only the uniforms change). Changes are applied
/// as a difference: new (or moved) strokes are appended, removed strokes are simply no longer
/// drawn (their segments stay in the buffer until it is compacted, which happens only when most
/// of it is unused). So loading or dropping a page, erasing or undo never re-encode the strokes
/// that stay.
final class InkGPUStore {
    struct Range {
        let stroke: InkStroke
        let start: Int
        let count: Int
    }

    private let device: MTLDevice
    private(set) var buffer: MTLBuffer?
    private(set) var ranges: [Range] = []
    private var capacity = 0
    private var used = 0
    private var syncedVersion = -1

    init(device: MTLDevice) {
        self.device = device
    }

    static func segments(of stroke: InkStroke, extra: [CGPoint] = []) -> [GPUSegment] {
        let points = stroke.points + extra
        // r.x = radius, r.yzw = colour
        let r = SIMD4<Float>(Float(stroke.width / 2), stroke.color.x, stroke.color.y, stroke.color.z)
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

    /// Bring the GPU copy up to date with the scene.
    func sync(with scene: InkScene) {
        guard scene.version != syncedVersion || scene.needsFullRebuild else { return }
        syncedVersion = scene.version
        let strokes = scene.strokes
        let edited = scene.takeEditedStrokes()
        if scene.needsFullRebuild {
            scene.needsFullRebuild = false
            rebuild(strokes)
            return
        }
        let present = Set(strokes.map(ObjectIdentifier.init))
        var kept = Set<ObjectIdentifier>()
        ranges = ranges.filter { range in
            let id = ObjectIdentifier(range.stroke)
            guard present.contains(id), !edited.contains(id) else { return false }
            kept.insert(id)
            return true
        }
        for stroke in strokes where !kept.contains(ObjectIdentifier(stroke)) { append(stroke) }
        // Compact only when most of the buffer is no longer drawn.
        let live = ranges.reduce(0) { $0 + $1.count }
        if used > 200_000, live < used / 4 { rebuild(strokes) }
    }

    private func append(_ stroke: InkStroke) {
        let segments = Self.segments(of: stroke)
        guard !segments.isEmpty else { return }
        if used + segments.count > capacity {
            grow(to: max(capacity * 2, used + segments.count, 4096))
        }
        write(segments, at: used)
        ranges.append(Range(stroke: stroke, start: used, count: segments.count))
        used += segments.count
    }

    private func rebuild(_ strokes: [InkStroke]) {
        var all: [GPUSegment] = []
        var newRanges: [Range] = []
        for stroke in strokes {
            let segments = Self.segments(of: stroke)
            guard !segments.isEmpty else { continue }
            newRanges.append(Range(stroke: stroke, start: all.count, count: segments.count))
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
