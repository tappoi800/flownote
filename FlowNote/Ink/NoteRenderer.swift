import MetalKit
import simd
import UIKit

/// Layout shared with InkShaders.metal (`Uniforms`).
struct RenderUniforms {
    var viewportPx: SIMD2<Float>
    var originPx: SIMD2<Float>
    var scalePx: Float
    var radiusScale: Float = 1
    var m0 = SIMD2<Float>(1, 0)
    var m1 = SIMD2<Float>(0, 1)
    var m2 = SIMD2<Float>(0, 0)

    mutating func setModel(_ t: CGAffineTransform) {
        m0 = SIMD2(Float(t.a), Float(t.b))
        m1 = SIMD2(Float(t.c), Float(t.d))
        m2 = SIMD2(Float(t.tx), Float(t.ty))
        radiusScale = Float(sqrt(abs(t.a * t.d - t.b * t.c)))
    }
}

/// Layout shared with InkShaders.metal (`QuadVertex`).
struct QuadVertex {
    var positionPx: SIMD2<Float>
    var uv: SIMD2<Float>
}

/// Where canvas (0, 0) is on screen and how many points one canvas unit takes, for one frame.
struct CanvasTransform: Equatable {
    var origin: CGPoint
    var scale: CGFloat
}

/// Draws one frame of the note with Metal: desk, white pages, PDF tiles, then ink.
///
/// PDF and ink are drawn in the same pass with the same transform, so they can never drift apart,
/// whatever the scroll view is doing (pinching, decelerating, bouncing). Ink is rendered every
/// frame at the current zoom and the screen's resolution; committed strokes stay in a GPU buffer
/// and only the transform changes when zooming or scrolling. Only pages and strokes whose bounds
/// intersect the visible area are drawn.
final class NoteRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let scene = InkScene()
    let tiles: PDFTileCache
    var layout: PDFLayout?
    /// Supplies the transform for the frame being drawn (read from the scroll view's on-screen state).
    var transformProvider: (() -> CanvasTransform)?

    private let queue: MTLCommandQueue
    private let inkPipeline: MTLRenderPipelineState
    private let tilePipeline: MTLRenderPipelineState
    private let solidPipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let store: InkGPUStore
    private var selectionBuffer: MTLBuffer?
    private var selectionCount = 0
    private var selectionVersion = -1
    private(set) var needsRender = true
    /// Frame log: the last draw's wait for a drawable (ms), tiles drawn, and the GPU time of the
    /// last finished frame (ms, written from Metal's completion thread).
    private(set) var lastDrawableWait: Double = 0
    private(set) var lastTileCount = 0
    private let gpuLock = NSLock()
    private var gpuTimes: [Double] = []

    /// Frames handed to the screen that it has not shown yet (when each was handed over).
    private var waitingToShow: [CFTimeInterval] = []

    /// A drawable is free now, so drawing does not stop the main thread to wait for one.
    ///
    /// The layer has 3 drawables: one on screen and the frames waiting to be shown. When 2 are
    /// waiting, asking for another blocks until the screen lets one go (8–16 ms). The main thread
    /// then misses the next tick, its own screen update comes late, the screen lets go later
    /// still, and frames alternate 8 / 17 ms for as long as it lasts (seen on device in builds
    /// 29–31). Skipping that tick instead lets the queue drain; the frame waiting is shown anyway.
    var canDrawWithoutWaiting: Bool {
        gpuLock.lock()
        defer { gpuLock.unlock() }
        // A frame the screen never reports (view off screen...) stops counting after 0.1 s.
        let now = CACurrentMediaTime()
        waitingToShow.removeAll { now - $0 > 0.1 }
        return waitingToShow.count < 2
    }

    /// GPU times (ms) of frames finished since the last call.
    func takeGPUTimes() -> [Double] {
        gpuLock.lock()
        defer { gpuLock.unlock() }
        let times = gpuTimes
        gpuTimes.removeAll(keepingCapacity: true)
        return times
    }
    private(set) var lastTransform: CanvasTransform?

    static let deskColor = SIMD4<Float>(0.898, 0.898, 0.918, 1)

    init?(view: MTKView) {
        guard let shared = RendererResources.get(view.colorPixelFormat) else { return nil }
        device = shared.device
        queue = shared.queue
        store = InkGPUStore(device: device)
        tiles = PDFTileCache(device: device)
        inkPipeline = shared.ink
        tilePipeline = shared.tile
        solidPipeline = shared.solid
        sampler = shared.sampler
        super.init()

        view.device = device
        view.clearColor = MTLClearColor(red: Double(Self.deskColor.x), green: Double(Self.deskColor.y),
                                        blue: Double(Self.deskColor.z), alpha: 1)
        scene.onChange = { [weak self] in self?.needsRender = true }
        tiles.onTileReady = { [weak self] in self?.needsRender = true }
    }

    func setNeedsRender() {
        needsRender = true
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsRender = true
    }

    func draw(in view: MTKView) {
        needsRender = false
        let waitStart = CACurrentMediaTime()
        let pass = view.currentRenderPassDescriptor
        lastDrawableWait = (CACurrentMediaTime() - waitStart) * 1000
        guard let transform = transformProvider?(),
              let pass,
              let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        lastTransform = transform

        let screenScale = view.contentScaleFactor
        let pixelsPerUnit = transform.scale * screenScale
        var uniforms = RenderUniforms(
            viewportPx: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            originPx: SIMD2(Float(transform.origin.x * screenScale), Float(transform.origin.y * screenScale)),
            scalePx: Float(pixelsPerUnit)
        )

        // Visible area in canvas units, and a larger area to prepare ahead.
        let bounds = view.bounds
        let visible = CGRect(x: (bounds.minX - transform.origin.x) / transform.scale,
                             y: (bounds.minY - transform.origin.y) / transform.scale,
                             width: bounds.width / transform.scale,
                             height: bounds.height / transform.scale)
        let prefetch = visible.insetBy(dx: -visible.width * 0.5, dy: -visible.height * 0.5)

        func quad(_ rect: CGRect, uv: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [QuadVertex] {
            func px(_ x: CGFloat, _ y: CGFloat) -> SIMD2<Float> {
                SIMD2(Float(x * pixelsPerUnit + transform.origin.x * screenScale),
                      Float(y * pixelsPerUnit + transform.origin.y * screenScale))
            }
            return [
                QuadVertex(positionPx: px(rect.minX, rect.minY), uv: SIMD2(Float(uv.minX), Float(uv.minY))),
                QuadVertex(positionPx: px(rect.minX, rect.maxY), uv: SIMD2(Float(uv.minX), Float(uv.maxY))),
                QuadVertex(positionPx: px(rect.maxX, rect.minY), uv: SIMD2(Float(uv.maxX), Float(uv.minY))),
                QuadVertex(positionPx: px(rect.maxX, rect.maxY), uv: SIMD2(Float(uv.maxX), Float(uv.maxY))),
            ]
        }

        // Pages: white paper, then the PDF tiles.
        if let layout {
            encoder.setRenderPipelineState(solidPipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            var white = SIMD4<Float>(1, 1, 1, 1)
            encoder.setFragmentBytes(&white, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            for page in layout.pages where page.frame.intersects(visible) {
                var vertices = quad(page.frame)
                encoder.setVertexBytes(&vertices, length: MemoryLayout<QuadVertex>.stride * 4, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }

            let level = PDFTileCache.level(forPixelsPerUnit: pixelsPerUnit)
            let drawList = tiles.tilesToDraw(visible: visible, prefetch: prefetch, level: level)
            lastTileCount = drawList.count
            encoder.setRenderPipelineState(tilePipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            encoder.setFragmentSamplerState(sampler, index: 0)
            for tile in drawList {
                var vertices = quad(tile.rect, uv: tile.uv)
                encoder.setVertexBytes(&vertices, length: MemoryLayout<QuadVertex>.stride * 4, index: 0)
                encoder.setFragmentTexture(tile.texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        // Ink: committed strokes from the GPU buffer, then the stroke being written, same shader.
        store.sync(with: scene)
        encoder.setRenderPipelineState(inkPipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
        if let buffer = store.buffer {
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            let stride = MemoryLayout<GPUSegment>.stride
            for range in store.ranges {
                let margin = range.stroke.width
                guard range.stroke.bounds.insetBy(dx: -margin, dy: -margin).intersects(visible) else { continue }
                // Point the shader at this stroke's segments (works on every GPU, unlike baseInstance).
                encoder.setVertexBufferOffset(range.start * stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
            }
        }
        // The lasso selection, with its move / scale / rotation applied by the shader.
        if let selection = scene.selection {
            if selection.version != selectionVersion {
                selectionVersion = selection.version
                let segments = selection.strokes.flatMap { InkGPUStore.segments(of: $0) }
                selectionCount = segments.count
                selectionBuffer = segments.isEmpty ? nil : device.makeBuffer(
                    bytes: segments, length: segments.count * MemoryLayout<GPUSegment>.stride, options: .storageModeShared)
            }
            if let selectionBuffer, selectionCount > 0 {
                var selectionUniforms = uniforms
                selectionUniforms.setModel(selection.transform)
                encoder.setVertexBytes(&selectionUniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
                encoder.setVertexBuffer(selectionBuffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: selectionCount)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            }
        }
        if let live = scene.live {
            let segments = InkGPUStore.segments(of: live, extra: scene.prediction)
            if !segments.isEmpty,
               let buffer = device.makeBuffer(bytes: segments, length: segments.count * MemoryLayout<GPUSegment>.stride,
                                              options: .storageModeShared) {
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: segments.count)
            }
        }

        encoder.endEncoding()
        // The simulator SDK has no presented handler (and no real screen to wait for).
        #if !targetEnvironment(simulator)
        let handedOver = CACurrentMediaTime()
        gpuLock.lock()
        waitingToShow.append(handedOver)
        gpuLock.unlock()
        drawable.addPresentedHandler { [weak self] _ in
            guard let self else { return }
            self.gpuLock.lock()
            if let index = self.waitingToShow.firstIndex(of: handedOver) { self.waitingToShow.remove(at: index) }
            self.gpuLock.unlock()
        }
        #endif
        commands.present(drawable)
        if FrameLog.shared.isRunning {
            commands.addCompletedHandler { [weak self] buffer in
                guard let self, buffer.gpuEndTime > buffer.gpuStartTime else { return }
                self.gpuLock.lock()
                self.gpuTimes.append((buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
                self.gpuLock.unlock()
            }
        }
        commands.commit()
        RenderStats.presented()
    }
}

/// The Metal device, command queue, shaders and pipelines, made once per app run and shared by
/// every editor (building pipelines is the slow part of showing the first note).
/// `warmUp` makes them in the background while the library is on screen.
final class RendererResources {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let ink: MTLRenderPipelineState
    let tile: MTLRenderPipelineState
    let solid: MTLRenderPipelineState
    let sampler: MTLSamplerState

    private static let lock = NSLock()
    private static var cache: [MTLPixelFormat: RendererResources] = [:]

    static func get(_ format: MTLPixelFormat) -> RendererResources? {
        lock.lock()
        defer { lock.unlock() }
        if let made = cache[format] { return made }
        let made = RendererResources(format: format)
        cache[format] = made
        return made
    }

    /// Builds the resources for the editor's pixel format off the main thread.
    static func warmUp() {
        DispatchQueue.global(qos: .userInitiated).async {
            OpenTimings.measure("0 warm-up: Metal shaders and pipelines") { _ = get(.bgra8Unorm) }
        }
    }

    private init?(format: MTLPixelFormat) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, configure: (MTLRenderPipelineColorAttachmentDescriptor) -> Void) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            configure(d.colorAttachments[0])
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let ink = pipeline("ink_vertex", "ink_fragment", configure: { c in
                  // MIN blending of (1 - coverage): black ink, overlaps never darken.
                  c.isBlendingEnabled = true
                  c.rgbBlendOperation = .min
                  c.alphaBlendOperation = .min
              }),
              let tile = pipeline("quad_vertex", "tile_fragment", configure: { _ in }),
              let solid = pipeline("quad_vertex", "solid_fragment", configure: { _ in })
        else { return nil }
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s) else { return nil }
        self.device = device
        self.queue = queue
        self.ink = ink
        self.tile = tile
        self.solid = solid
        self.sampler = sampler
    }
}
