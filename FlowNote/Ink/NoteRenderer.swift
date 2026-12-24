import Metal
import os
import QuartzCore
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

    /// Between `a` (f = 0) and `b` (f = 1).
    static func mix(_ a: CanvasTransform, _ b: CanvasTransform, _ f: CGFloat) -> CanvasTransform {
        CanvasTransform(origin: CGPoint(x: a.origin.x + (b.origin.x - a.origin.x) * f, y: a.origin.y + (b.origin.y - a.origin.y) * f),
                        scale: a.scale + (b.scale - a.scale) * f)
    }
}

/// A stroke as the render thread sees it: its own copy of the points, width and colour, taken on
/// the main thread. The main thread can go on editing its `InkStroke` meanwhile; the render
/// thread never reads it (`owner` only keeps its identity alive while the GPU copy exists).
struct RenderStroke {
    let owner: InkStroke
    let points: [CGPoint]
    let width: CGFloat
    let color: SIMD3<Float>
    let bounds: CGRect
    let style: LineStyle
    let phase: CGFloat
    let paints: Bool

    var id: ObjectIdentifier { ObjectIdentifier(owner) }

    /// A committed stroke (with its bounds, for culling).
    init(_ stroke: InkStroke) {
        owner = stroke
        points = stroke.points
        width = stroke.width
        color = stroke.color
        bounds = stroke.bounds
        style = stroke.style
        phase = stroke.phase
        paints = stroke.paints
    }

    /// The stroke being written, with the predicted points after it (no bounds needed).
    init(live stroke: InkStroke, prediction: [CGPoint]) {
        owner = stroke
        points = prediction.isEmpty ? stroke.points : stroke.points + prediction
        width = stroke.width
        color = stroke.color
        bounds = .null
        style = stroke.style
        phase = stroke.phase
        paints = stroke.paints
        clip = stroke.clip
    }

    /// Drawn only inside this rectangle (the page of a stroke being written), canvas units.
    var clip: CGRect?
}

struct RenderSelection {
    var strokes: [RenderStroke]
    var transform: CGAffineTransform
    var version: Int
}

/// One scroll / zoom position and the display time it was computed for (the main display link's
/// target time). The render thread draws the position for its own frame time from these.
struct TransformSample {
    var time: CFTimeInterval
    var transform: CanvasTransform
}

/// Things the render thread must do in order (tiles follow the page layout).
enum RenderCommand {
    /// A new page layout; `pageMap` (old index -> new index) keeps tiles of pages that stay,
    /// nil drops every tile (new width).
    case layout(PDFLayout, pageMap: [Int: Int]?)
    /// The pages' sizes changed (the width): the tiles and the ink on screen are shown stretched
    /// until new ones are there, once the width has settled (`pageMap`: old index -> new index).
    case stretch(PDFLayout, pageMap: [Int: Int], ink: LaidInk)
    /// Draw these tiles before any other; `done` runs on the main thread once they are ready.
    case prepare(region: CGRect, level: Int, done: () -> Void)
    /// `done` runs on the main thread after the next frame with everything handed over so far.
    case afterFrame(() -> Void)
    /// `done` runs on the main thread once a frame showing everything handed over so far is on
    /// screen with every visible PDF tile at the sharp level (nothing coarse, white or missing)
    /// and at the view's full resolution.
    case afterSharpFrame(() -> Void)
    /// The editor appeared (the display link runs) or went away (it stops).
    case running(Bool)
    /// The view is moving (scrolling, flung, bouncing, zooming): every display frame at 120 Hz
    /// until it stops; then the system may lower the rate again.
    case moving(Bool)
}

/// The ink as it was on the pages of a layout about to be replaced.
struct LaidInk {
    var strokes: [RenderStroke]
    var version: Int
    var elements: [RenderElement]
    /// The pages whose ink this is.
    var pages: Set<Int>
}

/// Ink kept from an earlier layout: drawn on the pages as they are now (each page's moved and
/// scaled with it) until that page's own has been laid out again.
struct StretchedInk {
    let store: InkGPUStore
    let elements: [RenderElement]
    let layout: PDFLayout
    /// Its pages: where they are now, by where they were.
    var pages: [Int: Int]
    /// The page (as it was) of each of the store's ranges and of each element.
    let rangePages: [Int]
    let elementPages: [Int]

    init(store: InkGPUStore, elements: [RenderElement], layout: PDFLayout, pages: [Int: Int]) {
        self.store = store
        self.elements = elements
        self.layout = layout
        self.pages = pages
        rangePages = store.ranges.map { layout.pageIndex(atY: $0.bounds.midY) }
        elementPages = elements.map { layout.pageIndex(atY: $0.element.bounds.midY) }
    }

    /// From page `old` as it was to where it is in `new` (nil: not one of this ink's pages now).
    func model(_ old: Int, in new: PDFLayout) -> CGAffineTransform? {
        guard let now = pages[old], layout.pages.indices.contains(old), new.pages.indices.contains(now) else { return nil }
        let a = layout.pages[old].frame, b = new.pages[now].frame
        guard a.width > 0 else { return nil }
        let k = b.width / a.width
        return CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: b.minX - a.minX * k, ty: b.minY - a.minY * k)
    }

    /// Pages inserted, moved or removed meanwhile (`pageMap`: old index -> new index).
    mutating func follow(_ pageMap: [Int: Int]) { pages = pages.compactMapValues { pageMap[$0] } }

    /// These pages have their own ink now.
    mutating func leave(_ done: Set<Int>) { pages = pages.filter { !done.contains($0.value) } }
}

/// Everything the render thread needs, as values. The main thread writes it under a lock it
/// only ever *tries* (it never waits for the render thread); the render thread takes it.
struct RenderState {
    var generation = 0
    var strokes: [RenderStroke] = []
    var strokesVersion = -1
    var editedStrokes = Set<ObjectIdentifier>()
    var fullRebuild = false
    var live: RenderStroke?
    /// A live stroke that ended without being kept (see `InkScene.retire`).
    var retiredLive: ObjectIdentifier?
    var selection: RenderSelection?
    /// Text boxes and pictures (committed and selected), drawn under the ink.
    var elements: [RenderElement] = []
    var samples: [TransformSample] = []
    /// The samples start anew: the position belongs to a new layout or size, handed over with it
    /// (nothing is drawn between it and the positions before).
    var placed = false
    /// The pages whose ink is in `strokes`.
    var inkPages = Set<Int>()
    var viewSize = CGSize.zero
    var screenScale: CGFloat = 2
    /// The pages' shadow (see `PageShadow`).
    var shadow = PageShadow.Settings.goodnotes
    var commands: [RenderCommand] = []
}

/// os_unfair_lock that the main thread can try without waiting.
final class UnfairLock {
    private let pointer: os_unfair_lock_t

    init() {
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    func lock() { os_unfair_lock_lock(pointer) }
    func unlock() { os_unfair_lock_unlock(pointer) }
    func tryLock() -> Bool { os_unfair_lock_trylock(pointer) }
}

/// The hand-over between the main thread and the render thread.
final class RenderMailbox {
    let lock = UnfairLock()
    var state = RenderState()
    /// Something new since the render thread last took the state.
    var changed = false
    /// The render thread's display link is paused (nothing to draw); the next change wakes it.
    var paused = false
}

/// The view the note is drawn into: a CAMetalLayer, filled by the render thread.
final class MetalCanvasView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
}

/// The main thread's side of the renderer.
///
/// The note is drawn on its own thread (`RenderThread`), paced by a `CAMetalDisplayLink`: it
/// hands out a drawable for each display frame, so getting one never stops anything, and a wait
/// for the screen can only ever happen on the render thread. The main thread only receives pen
/// and touch input, moves the views, and hands over what to draw (`publish`): strokes as value
/// copies, the stroke being written, the scroll / zoom position with its display time, and the
/// page layout. It never waits for the render thread: the hand-over lock is only tried, and a
/// hand-over that finds it taken is done again a moment later.
final class NoteRenderer {
    let scene = InkScene()
    let view: MetalCanvasView
    private(set) var layout: PDFLayout?

    private let mailbox = RenderMailbox()
    private let core: RenderCore
    private let thread: RenderThread

    private var out = RenderState()
    private var committedElements: [InkStroke] = []
    private var newCommands: [RenderCommand] = []
    private var newSamples: [TransformSample] = []
    private var newEdited = Set<ObjectIdentifier>()
    private var newFullRebuild = false
    private var contentChanged = true
    private var lastSample: TransformSample?
    private var sampleMoving = false
    private var retryScheduled = false
    private var newPlace = false
    private var togetherDepth = 0
    private var heldBack = false

    init?() {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        view = MetalCanvasView()
        let layer = view.metalLayer
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        layer.presentsWithTransaction = false
        view.isOpaque = true
        view.backgroundColor = UIColor(red: CGFloat(RenderCore.deskColor.x), green: CGFloat(RenderCore.deskColor.y),
                                       blue: CGFloat(RenderCore.deskColor.z), alpha: 1)
        core = RenderCore(layer: layer, device: device, mailbox: mailbox)
        thread = RenderThread(core: core)
        thread.start()
        scene.onChange = { [weak self] in self?.setNeedsRender() }
    }

    deinit {
        thread.stop()
    }

    // MARK: Main thread API

    /// A new page layout (pages inserted, moved or removed: `pageMap` keeps their tiles; nil:
    /// new width, every tile drawn again).
    /// See `RenderCommand.stretch`.
    /// `inkPages`: the pages (of the layout until now) whose ink the scene has.
    func setLayout(_ layout: PDFLayout, stretchingFrom pageMap: [Int: Int], inkPages: Set<Int>) {
        self.layout = layout
        let strokes = scene.version == out.strokesVersion ? out.strokes : scene.strokes.map(RenderStroke.init)
        let elements = scene.strokes.compactMap { stroke in
            stroke.element.map { RenderElement(id: ObjectIdentifier(stroke), element: $0, transform: .identity, images: scene.images) }
        }
        newCommands.append(.stretch(layout, pageMap: pageMap, ink: LaidInk(strokes: strokes, version: scene.version,
                                                                         elements: elements, pages: inkPages)))
        setNeedsRender()
    }

    /// Everything handed over in `body` reaches the render thread as one state: a layout, the
    /// size, the position and the ink that belong together are drawn from the same frame on.
    func together(_ body: () -> Void) {
        togetherDepth += 1
        body()
        togetherDepth -= 1
        if togetherDepth == 0, heldBack {
            heldBack = false
            publish()
        }
    }

    /// The position that goes with a new layout or size (in the same `together`): the positions
    /// before it are forgotten, not gone on from.
    func place(_ transform: CanvasTransform) {
        let sample = TransformSample(time: CACurrentMediaTime(), transform: transform)
        lastSample = sample
        sampleMoving = false
        newSamples = [sample]
        newPlace = true
        setNeedsRender()
    }

    /// The pages whose ink is in the scene (goes with the next hand-over).
    func setInkPages(_ pages: Set<Int>) { out.inkPages = pages }

    func setLayout(_ layout: PDFLayout, pageMap: [Int: Int]?) {
        self.layout = layout
        newCommands.append(.layout(layout, pageMap: pageMap))
        setNeedsRender()
    }

    /// Draws the tiles of `region` first; `done` (main thread) once they are ready.
    func prepareTiles(region: CGRect, level: Int, done: @escaping () -> Void) {
        newCommands.append(.prepare(region: region, level: level, done: done))
        publish()
    }

    /// `done` (main thread) after the next frame showing everything handed over until now.
    func afterNextFrame(_ done: @escaping () -> Void) {
        newCommands.append(.afterFrame(done))
        setNeedsRender()
    }

    /// `done` (main thread) once a frame with everything handed over until now, every visible
    /// PDF tile sharp and at full resolution, is on screen (see `RenderCommand.afterSharpFrame`).
    func afterSharpFrame(_ done: @escaping () -> Void) {
        newCommands.append(.afterSharpFrame(done))
        setNeedsRender()
    }

    /// Leaving the note's tab: its PDF tiles go to the shelf (`TileShelf`) for when it is shown
    /// again. Runs on the render thread before it stops.
    func shelveTiles(noteID: UUID, pageIDs: [UUID]) {
        thread.async { [core] in core.shelve(noteID: noteID, pageIDs: pageIDs) }
    }

    /// The note shown again: its shelved tiles back (after the first layout).
    func restoreTiles(noteID: UUID, pageIDs: [UUID]) {
        thread.async { [core] in core.restore(noteID: noteID, pageIDs: pageIDs) }
    }

    /// CI: this renderer's frames are the ones `SwitchWatch` counts.
    var watchID: ObjectIdentifier { ObjectIdentifier(core) }

    /// The editor is on screen (frames are drawn) or not.
    func setRunning(_ running: Bool) {
        newCommands.append(.running(running))
        setNeedsRender()
    }

    /// The pages' shadow changed (tuning panel).
    func setShadow(_ shadow: PageShadow.Settings) {
        guard out.shadow != shadow else { return }
        out.shadow = shadow
        setNeedsRender()
    }

    func setViewSize(_ size: CGSize, scale: CGFloat) {
        guard out.viewSize != size || out.screenScale != scale else { return }
        out.viewSize = size
        out.screenScale = scale
        setNeedsRender()
    }

    /// The scroll / zoom position for the display frame at `time` (main display link, every tick).
    /// Handed over when it moved, and once more when it stops (so the render thread knows).
    /// True when it moved.
    @discardableResult
    func setTransform(_ transform: CanvasTransform, at time: CFTimeInterval) -> Bool {
        let moved = lastSample?.transform != transform
        guard moved || sampleMoving else { return false }
        sampleMoving = moved
        let sample = TransformSample(time: time, transform: transform)
        lastSample = sample
        newSamples.append(sample)
        publish()
        return moved
    }

    /// The view is moving or has stopped (see `RenderCommand.moving`).
    func setMoving(_ moving: Bool) {
        newCommands.append(.moving(moving))
        publish()
    }

    /// The display link's rate: fixed at 120 Hz while the view moves, 80-120 otherwise.
    static func frameRateRange(moving: Bool) -> CAFrameRateRange {
        moving ? CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
               : CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    }

    /// The latest position handed over (overlays, tests).
    var currentTransform: CanvasTransform? { lastSample?.transform }

    /// Something to draw changed (ink, selection, layout).
    func setNeedsRender() {
        contentChanged = true
        publish()
    }

    /// Tests: every state handed to the render thread, as it was handed over.
    static var publishedForTesting: ((RenderState) -> Void)?

    /// Hands what changed to the render thread. Never waits: if the render thread is taking the
    /// state at this very moment, it is tried again on the next main-queue turn.
    func publish() {
        guard togetherDepth == 0 else {
            heldBack = true
            return
        }
        if contentChanged {
            contentChanged = false
            out.generation &+= 1
            if scene.needsFullRebuild {
                scene.needsFullRebuild = false
                newFullRebuild = true
            }
            newEdited.formUnion(scene.takeEditedStrokes())
            if scene.version != out.strokesVersion {
                out.strokesVersion = scene.version
                out.strokes = scene.strokes.map(RenderStroke.init)
                committedElements = scene.strokes.filter(\.isElement)
            }
            // Text boxes and pictures: committed ones (but the one being written in), then the
            // selected ones where the selection has them now.
            let hidden = scene.hiddenElement
            var elements = committedElements.compactMap { stroke -> RenderElement? in
                guard let e = stroke.element, ObjectIdentifier(stroke) != hidden else { return nil }
                return RenderElement(id: ObjectIdentifier(stroke), element: e, transform: .identity, images: scene.images)
            }
            if let selection = scene.selection {
                for stroke in selection.strokes {
                    guard let e = stroke.element, ObjectIdentifier(stroke) != hidden else { continue }
                    elements.append(RenderElement(id: ObjectIdentifier(stroke), element: e, transform: selection.transform,
                                                  images: scene.images))
                }
            }
            out.elements = elements
            out.live = scene.live.map { RenderStroke(live: $0, prediction: scene.prediction) }
            out.retiredLive = scene.retiredLive
            if let selection = scene.selection {
                if out.selection?.version != selection.version {
                    out.selection = RenderSelection(strokes: selection.strokes.map(RenderStroke.init),
                                                    transform: selection.transform, version: selection.version)
                } else {
                    out.selection?.transform = selection.transform
                }
            } else {
                out.selection = nil
            }
        }
        guard mailbox.lock.tryLock() else {
            if !retryScheduled {
                retryScheduled = true
                DispatchQueue.main.async { [weak self] in
                    self?.retryScheduled = false
                    self?.publish()
                }
            }
            return
        }
        let shared = mailbox
        shared.state.generation = out.generation
        shared.state.strokes = out.strokes
        shared.state.strokesVersion = out.strokesVersion
        shared.state.live = out.live
        shared.state.retiredLive = out.retiredLive
        Self.publishedForTesting?(shared.state)
        shared.state.selection = out.selection
        shared.state.elements = out.elements
        shared.state.viewSize = out.viewSize
        shared.state.shadow = out.shadow
        shared.state.screenScale = out.screenScale
        shared.state.editedStrokes.formUnion(newEdited)
        shared.state.fullRebuild = shared.state.fullRebuild || newFullRebuild
        shared.state.commands += newCommands
        shared.state.inkPages = out.inkPages
        if newPlace {
            shared.state.samples.removeAll()
            shared.state.placed = true
        }
        shared.state.samples += newSamples
        if shared.state.samples.count > 8 { shared.state.samples.removeFirst(shared.state.samples.count - 8) }
        shared.changed = true
        let wake = shared.paused || !newCommands.isEmpty
        shared.paused = false
        shared.lock.unlock()
        newEdited.removeAll()
        newFullRebuild = false
        newCommands.removeAll()
        newSamples.removeAll()
        newPlace = false
        if wake { thread.wake() }
    }
}

/// The render thread: a run loop with the display link, the tile results and wake-ups.
final class RenderThread: Thread {
    private let core: RenderCore

    init(core: RenderCore) {
        self.core = core
        super.init()
        name = "FlowNote render"
        qualityOfService = .userInteractive
    }

    override func main() {
        let runLoop = RunLoop.current
        runLoop.add(Port(), forMode: .default)  // keeps the run loop alive between frames
        core.attach(to: self)
        while !isCancelled {
            _ = autoreleasepool { runLoop.run(mode: .default, before: .distantFuture) }
        }
        core.detach()
    }

    /// Runs `block` on the render thread soon (never waits).
    func async(_ block: @escaping () -> Void) {
        perform(#selector(run(_:)), on: self, with: BlockBox(block), waitUntilDone: false, modes: [RunLoop.Mode.default.rawValue])
    }

    @objc private func run(_ box: BlockBox) {
        box.block()
    }

    /// Something was handed over: take it now (and resume the display link if it was paused).
    func wake() {
        async { [core] in core.wake() }
    }

    func stop() {
        async { [weak self] in self?.cancel() }
    }
}

final class BlockBox: NSObject {
    let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
}

/// CI: what the frames after a tab switch showed. For each switch: whether the tab's last
/// picture was shown first, the tiles taken back from the shelf, the frames drawn under the
/// picture (until a sharp one), and the frames after it that were not sharp (tiles missing or
/// coarse, ink not all there, low resolution): those would be seen.
final class SwitchWatch {
    static let shared = SwitchWatch()
    private let lock = UnfairLock()
    private(set) var isOn = false
    private var watched: ObjectIdentifier?
    private var picture = false
    private var revealed = false
    private var restoredTiles = 0
    /// Tiles taken back, by renderer (they can come back before the switch is counted).
    private var restoredBy: [ObjectIdentifier: Int] = [:]
    private var framesUnder = 0
    private var framesAfter = 0
    private var notSharpAfter = 0

    /// A switch: frames of `renderer` are counted from now (main thread).
    func begin(_ renderer: ObjectIdentifier, picture: Bool) {
        lock.lock()
        isOn = true
        watched = renderer
        self.picture = picture
        revealed = !picture
        restoredTiles = restoredBy[renderer] ?? 0
        framesUnder = 0
        framesAfter = 0
        notSharpAfter = 0
        lock.unlock()
    }

    /// The picture was taken away: frames from now are seen (main thread).
    func reveal() {
        lock.lock()
        revealed = true
        lock.unlock()
    }

    func restored(_ count: Int, by renderer: ObjectIdentifier) {
        lock.lock()
        restoredBy[renderer, default: 0] += count
        if renderer == watched { restoredTiles += count }
        lock.unlock()
    }

    func frame(sharp: Bool, by renderer: ObjectIdentifier) {
        lock.lock()
        if renderer == watched {
            if revealed {
                framesAfter += 1
                if !sharp { notSharpAfter += 1 }
            } else {
                framesUnder += 1
            }
        }
        lock.unlock()
    }

    var summary: String {
        lock.lock()
        defer { lock.unlock() }
        return "picture \(picture ? "yes" : "no"), tiles back \(restoredTiles), frames under the picture \(framesUnder), "
            + "frames after \(framesAfter), not sharp after \(notSharpAfter)"
    }

    var notSharp: Int {
        lock.lock()
        defer { lock.unlock() }
        return notSharpAfter + (picture ? 0 : 1)
    }
}

/// What the frame log learns about each render-thread frame.
struct RenderFrameRecord {
    var time: CFTimeInterval
    /// Time since the previous display-link frame (ms); more than one display frame = a frame
    /// the screen did not get.
    var gap: Double
    var drew: Bool
    var cpu: Double
    var tiles: Int
    /// Drawn at a new scroll / zoom position (the screen moved this frame).
    var moved = false
}

/// CI: frames drawn while the window's width changes, and those among them that showed pages
/// needing a PDF background without any PDF tile (white pages).
final class TileWatch {
    static let shared = TileWatch()
    private let lock = UnfairLock()
    private var on = false
    private var frames = 0
    private var white = 0

    var isOn: Bool {
        lock.lock()
        defer { lock.unlock() }
        return on
    }

    func start() {
        lock.lock()
        on = true
        frames = 0
        white = 0
        lock.unlock()
    }

    func record(tiles: Int, pagesNeedTiles: Bool) {
        lock.lock()
        if on {
            frames += 1
            if pagesNeedTiles && tiles == 0 { white += 1 }
        }
        lock.unlock()
    }

    var counts: (frames: Int, white: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (frames, white)
    }
}

/// The render thread's frame records, read by the frame log on the main thread (with `tryLock`
/// only: the main thread never waits for them).
final class RenderLog {
    static let shared = RenderLog()
    private let lock = UnfairLock()
    private var enabled = false
    private var frames: [RenderFrameRecord] = []
    private var gpu: [Double] = []

    func setEnabled(_ on: Bool) {
        lock.lock()
        enabled = on
        frames.removeAll()
        gpu.removeAll()
        lock.unlock()
    }

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    func add(_ record: RenderFrameRecord) {
        lock.lock()
        if enabled {
            frames.append(record)
            if frames.count > 600 { frames.removeFirst(frames.count - 600) }
        }
        lock.unlock()
    }

    func addGPU(_ ms: Double) {
        lock.lock()
        if enabled { gpu.append(ms) }
        lock.unlock()
    }

    /// Main thread: what was recorded since the last call (nil when the lock is busy right now).
    func take() -> (frames: [RenderFrameRecord], gpu: [Double])? {
        guard lock.tryLock() else { return nil }
        defer { lock.unlock() }
        let result = (frames, gpu)
        frames.removeAll(keepingCapacity: true)
        gpu.removeAll(keepingCapacity: true)
        return result
    }
}

/// Everything that runs on the render thread: takes the hand-over, keeps the strokes in a GPU
/// buffer and the PDF tiles, and draws one frame per display frame, within its deadline.
final class RenderCore: NSObject, CAMetalDisplayLinkDelegate {
    /// The desk around the pages: Goodnotes' light grey (245).
    static let deskColor = SIMD4<Float>(0.961, 0.961, 0.961, 1)

    private let layer: CAMetalLayer
    private let device: MTLDevice
    private let mailbox: RenderMailbox
    private weak var thread: RenderThread?
    private var resources: RendererResources?
    private var store: InkGPUStore
    /// Ink of earlier layouts on pages whose own is not there yet (oldest first), since when.
    private var stretched: [StretchedInk] = []
    private var stretchedAt: CFTimeInterval = 0
    /// Pages just got their own ink: all of it is drawn in the next frame (the stretched is gone).
    private var inkArrived = false
    private let tiles: PDFTileCache
    private let elementTextures: ElementTextures

    private var link: CAMetalDisplayLink?
    private var running = false
    /// The view is moving: the display link is held at 120 Hz.
    private var moving = false
    private var layout: PDFLayout?
    private var state = RenderState()
    private var history: [TransformSample] = []
    private var drawnGeneration = -1
    private var drawnTransform: CanvasTransform?
    private var needsDraw = true
    private var idleFrames = 0
    private var lastLinkTime: CFTimeInterval = 0
    private var frameInterval: CFTimeInterval = 1.0 / 120
    private var waitingForFrame: [() -> Void] = []
    private var waitingForSharp: [() -> Void] = []
    /// A sharp frame was presented: told on the next display frame (it is on screen by then).
    private var sharpShown: [() -> Void] = []
    /// A note shown again: its shelved tiles, taken back once the layout is there (tried for a
    /// moment: the tab left may still be putting them on the shelf).
    private var pendingRestore: (id: UUID, pageIDs: [UUID], until: CFTimeInterval)?
    private var selectionBuffer: MTLBuffer?
    private var selectionCount = 0
    /// Each selected stroke's segments in `selectionBuffer` (start, count, painted).
    private var selectionRanges: [(start: Int, count: Int, paints: Bool)] = []
    private var selectionVersion = -1

    init(layer: CAMetalLayer, device: MTLDevice, mailbox: RenderMailbox) {
        self.layer = layer
        self.device = device
        self.mailbox = mailbox
        store = InkGPUStore(device: device)
        tiles = PDFTileCache(device: device)
        elementTextures = ElementTextures(device: device)
        super.init()
    }

    // MARK: Thread

    func attach(to thread: RenderThread) {
        self.thread = thread
        resources = RendererResources.get(layer.pixelFormat)
        tiles.deliver = { [weak thread] block in thread?.async(block) }
        tiles.onTileReady = { [weak self] in
            self?.needsDraw = true
            self?.resume()
        }
        take()
    }

    func detach() {
        link?.invalidate()
        link = nil
    }

    /// Something was handed over.
    func wake() {
        take()
        resume()
    }

    private func resume() {
        guard running else { return }
        if link == nil {
            let link = CAMetalDisplayLink(metalLayer: layer)
            link.delegate = self
            link.preferredFrameRateRange = NoteRenderer.frameRateRange(moving: moving)
            link.preferredFrameLatency = 1
            link.add(to: .current, forMode: .default)
            self.link = link
            lastLinkTime = 0
        }
        if link?.isPaused == true {
            link?.isPaused = false
            lastLinkTime = 0
        }
        idleFrames = 0
    }

    // MARK: Hand-over

    /// Takes what the main thread handed over and applies it (layout and tile commands first).
    private func take() {
        mailbox.lock.lock()
        let taken = mailbox.state
        mailbox.state.commands.removeAll()
        mailbox.state.samples.removeAll()
        mailbox.state.editedStrokes.removeAll()
        mailbox.state.fullRebuild = false
        mailbox.state.placed = false
        mailbox.changed = false
        mailbox.lock.unlock()

        for command in taken.commands {
            switch command {
            case .layout(let layout, let pageMap):
                if self.layout != nil { pendingRestore = nil }
                self.layout = layout
                if let pageMap {
                    tiles.update(layout: layout, pageMap: pageMap)
                    for i in stretched.indices { stretched[i].follow(pageMap) }
                } else {
                    tiles.reset(layout: layout)
                    stretched.removeAll()
                }
            case .stretch(let layout, let pageMap, let ink):
                pendingRestore = nil
                stretch(ink, pageMap: pageMap, edited: state.editedStrokes.union(taken.editedStrokes),
                        rebuild: state.fullRebuild || taken.fullRebuild)
                self.layout = layout
                tiles.stretch(layout: layout, pageMap: pageMap)
            case .prepare(let region, let level, let done):
                tiles.prepare(region: region, level: level) { DispatchQueue.main.async(execute: done) }
            case .afterFrame(let done):
                waitingForFrame.append(done)
            case .afterSharpFrame(let done):
                waitingForSharp.append(done)
                needsDraw = true
            case .moving(let on):
                moving = on
                link?.preferredFrameRateRange = NoteRenderer.frameRateRange(moving: on)
            case .running(let on):
                running = on
                if on {
                    resume()
                } else {
                    link?.invalidate()
                    link = nil
                }
            }
        }
        tryRestore()
        if !stretched.isEmpty, !taken.inkPages.isEmpty {
            for i in stretched.indices {
                let before = stretched[i].pages.count
                stretched[i].leave(taken.inkPages)
                if stretched[i].pages.count != before { inkArrived = true }
            }
            stretched.removeAll { $0.pages.isEmpty }
        }
        if taken.placed { history.removeAll() }
        history += taken.samples
        if history.count > 8 { history.removeFirst(history.count - 8) }
        let edited = state.editedStrokes.union(taken.editedStrokes)
        let rebuild = state.fullRebuild || taken.fullRebuild
        state = taken
        state.editedStrokes = edited
        state.fullRebuild = rebuild
    }

    /// The pages' sizes changed: the ink on them until now goes on being drawn, stretched.
    private func stretch(_ ink: LaidInk, pageMap: [Int: Int], edited: Set<ObjectIdentifier>, rebuild: Bool) {
        for i in stretched.indices { stretched[i].follow(pageMap) }
        needsDraw = true
        stretchedAt = CACurrentMediaTime()
        guard !ink.pages.isEmpty, let layout else { return }
        store.sync(ink.strokes, version: ink.version, edited: edited, fullRebuild: rebuild, budget: 1)
        var pages: [Int: Int] = [:]
        for page in ink.pages { pages[page] = pageMap[page] }
        for i in stretched.indices { stretched[i].leave(Set(pages.values)) }
        stretched.append(StretchedInk(store: store, elements: ink.elements, layout: layout, pages: pages))
        stretched.removeAll { $0.pages.isEmpty }
        store = InkGPUStore(device: device)
        // (A stroke just written is in the ink kept, too.)
        if state.live == nil { liveHold = LiveHold() }
    }

    // MARK: Tiles of notes left and shown again

    func shelve(noteID: UUID, pageIDs: [UUID]) {
        TileShelf.shared.put(tiles.shelve(pageIDs: pageIDs, limit: TileShelf.maxTilesPerNote), for: noteID)
    }

    func restore(noteID: UUID, pageIDs: [UUID]) {
        pendingRestore = (noteID, pageIDs, CACurrentMediaTime() + 0.3)
        tryRestore()
        resume()
    }

    private func tryRestore() {
        guard let pending = pendingRestore, let layout else { return }
        guard layout.pages.count == pending.pageIDs.count else {
            pendingRestore = nil
            return
        }
        if let shelved = TileShelf.shared.take(pending.id) {
            pendingRestore = nil
            let count = tiles.restore(shelved, pageIDs: pending.pageIDs)
            needsDraw = true
            SwitchWatch.shared.restored(count, by: ObjectIdentifier(self))
        } else if CACurrentMediaTime() > pending.until {
            pendingRestore = nil
        }
    }

    /// The scroll / zoom position for a frame displayed at `time`: between the two samples
    /// around it (one display frame behind the newest, so there is always a pair to go between
    /// and the motion is as even as the display, whatever the phase of the two display links).
    /// When positions come less often than display frames (UIKit moving the view at 60 Hz, say),
    /// it stays as far behind as they are apart, so every display frame still gets a position
    /// of its own between two of them.
    private func transform(at time: CFTimeInterval) -> CanvasTransform? {
        Self.position(history, at: time, frame: frameInterval)
    }

    /// See `transform(at:)`.
    static func position(_ history: [TransformSample], at time: CFTimeInterval, frame: CFTimeInterval) -> CanvasTransform? {
        guard let last = history.last else { return nil }
        let t = time - delay(history.map(\.time), frame: frame)
        if t >= last.time { return last.transform }
        for i in stride(from: history.count - 1, to: 0, by: -1) {
            let a = history[i - 1], b = history[i]
            if t >= a.time {
                let span = b.time - a.time
                return span > 0 ? CanvasTransform.mix(a.transform, b.transform, CGFloat((t - a.time) / span)) : b.transform
            }
        }
        return history.first?.transform
    }

    /// How far behind the newest position to draw: one display frame, or the usual spacing of
    /// the latest positions if they come further apart (at most 1/30 s). Pauses (the view still
    /// in between) do not count: a motion starting again is drawn one display frame behind.
    static func delay(_ times: [CFTimeInterval], frame: CFTimeInterval) -> CFTimeInterval {
        let spacings = zip(times.dropFirst(), times).map { $0 - $1 }.suffix(3).filter { $0 <= 1.0 / 20 }.sorted()
        guard spacings.count >= 2 else { return frame }
        return min(max(frame, spacings[spacings.count / 2]), 1.0 / 30)
    }

    // MARK: Frames

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let start = CACurrentMediaTime()
        let gap = lastLinkTime > 0 ? (update.targetTimestamp - lastLinkTime) : 0
        if gap > 0 { frameInterval = min(max(gap, 1.0 / 120), 1.0 / 60) * 0.2 + frameInterval * 0.8 }
        lastLinkTime = update.targetTimestamp
        if !sharpShown.isEmpty {
            let done = sharpShown
            sharpShown.removeAll()
            DispatchQueue.main.async { done.forEach { $0() } }
        }
        take()
        // Strokes reach the GPU a little per frame (a page with many strokes never holds a frame up).
        // A note just shown (or someone waiting for the frame with its ink) gets every stroke at
        // once; later, a page arriving while scrolling is spread over frames.
        let budget = drawnTransform == nil || inkArrived || !waitingForFrame.isEmpty || !waitingForSharp.isEmpty ? 1.0 : 0.003
        let inkChanged = store.sync(state.strokes, version: state.strokesVersion, edited: state.editedStrokes,
                                    fullRebuild: state.fullRebuild, budget: budget, urgent: urgent)
        inkArrived = false
        state.editedStrokes.removeAll()
        state.fullRebuild = false
        let gpu = store
        let holding = liveHold.update(live: state.live, strokes: state.strokes, retired: state.retiredLive,
                                      isOnGPU: { gpu.isOnGPU($0) }).redraw
        let transform = self.transform(at: update.targetTimestamp)
        let changed = needsDraw || inkChanged || holding || drawnGeneration != state.generation || drawnTransform != transform
        guard changed, let transform, layout != nil, state.viewSize.width > 0 else {
            idleFrames += 1
            RenderLog.shared.add(RenderFrameRecord(time: start, gap: gap * 1000, drew: false, cpu: 0, tiles: 0))
            if idleFrames > 30 { pauseIfIdle() }
            return
        }
        idleFrames = 0
        needsDraw = false
        drawnGeneration = state.generation
        let movedFrame = drawnTransform != transform
        drawnTransform = transform
        let tileCount = encode(drawable: update.drawable, transform: transform)
        if RenderStats.isRunning {
            RenderStats.drew(cpuMs: (CACurrentMediaTime() - start) * 1000)
            checkWrittenStrokesDrawn()
        }
        RenderLog.shared.add(RenderFrameRecord(time: start, gap: gap * 1000, drew: true,
                                               cpu: (CACurrentMediaTime() - start) * 1000, tiles: tileCount, moved: movedFrame))
        if !waitingForFrame.isEmpty, !store.hasPending {
            let done = waitingForFrame
            waitingForFrame.removeAll()
            DispatchQueue.main.async { done.forEach { $0() } }
        }
    }

    /// Strokes just written, drawn directly until they are on the GPU (see `LiveHold`).
    private var liveHold = LiveHold()
    /// Ended strokes drawn directly this frame (their committed copy is not on the GPU yet).
    private var heldStrokes: [RenderStroke] { liveHold.held }
    /// Strokes written lately: they go to the GPU before anything else waiting.
    private var urgent: Set<ObjectIdentifier> { liveHold.recent }

    // MARK: CI: no frame without a stroke just written

    private var recentLive: [ObjectIdentifier] = []
    private var lastFrameLive: ObjectIdentifier?

    /// Checks the frame just drawn: every stroke written lately is on it (as the stroke being
    /// written, or in the GPU buffer as committed ink) unless it was dropped on purpose or has
    /// since left the note (erased, undone).
    private func checkWrittenStrokesDrawn() {
        if let id = state.live?.id, recentLive.last != id {
            recentLive.append(id)
            if recentLive.count > 8 { recentLive.removeFirst() }
        }
        let committed = Set(state.strokes.suffix(64).map(\.id))
        var missing = 0
        recentLive.removeAll { id in
            if state.live?.id == id || store.isOnGPU(id) || state.retiredLive == id
                || heldStrokes.contains(where: { $0.id == id }) { return false }
            if committed.contains(id) || id == lastFrameLive {
                missing += 1  // in the note (or ending just now) but not on this frame
                return false
            }
            return true  // erased or undone since: no longer expected
        }
        RenderStats.strokesChecked(missing: missing)
        lastFrameLive = state.live?.id
    }

    /// Nothing changed for a while: the display link stops until something is handed over.
    private func pauseIfIdle() {
        mailbox.lock.lock()
        let idle = !mailbox.changed
        if idle { mailbox.paused = true }
        mailbox.lock.unlock()
        if idle { link?.isPaused = true }
    }

    /// Tests: each frame is drawn into a texture they can read (instead of the drawable, which
    /// cannot be read), handed over once the GPU has finished it (on a Metal thread).
    static var captureForTesting: ((MTLTexture) -> Void)?
    /// Tests: what each frame did with the text boxes and pictures (render thread).
    static var elementLogForTesting: ((String) -> Void)?

    /// Tests: what a frame was drawn with.
    struct DrawnFrame {
        let layout: PDFLayout
        let viewSize: CGSize
        let transform: CanvasTransform
        let texture: CGSize
        let tiles: Int
        /// The pages ink was drawn on, and whether any of it was kept from an earlier layout.
        let inkPages: Set<Int>
        let stretched: Bool
    }
    /// Tests: every frame drawn (render thread).
    static var framesForTesting: ((DrawnFrame) -> Void)?

    /// Encodes and presents one frame; returns the number of tiles drawn.
    private func encode(drawable: CAMetalDrawable, transform: CanvasTransform) -> Int {
        guard let resources, let layout else { return 0 }
        let scale = state.screenScale
        let size = CGSize(width: (state.viewSize.width * scale).rounded(), height: (state.viewSize.height * scale).rounded())
        if layer.drawableSize != size { layer.drawableSize = size }  // takes effect from the next drawable
        var texture = drawable.texture
        let capture = Self.captureForTesting
        if capture != nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: texture.width,
                                                             height: texture.height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .shared
            if let readable = device.makeTexture(descriptor: d) { texture = readable }
        }
        // A drawable of the old size (a note just shown gets one at the layer's first size, often
        // 1x): this frame is coarse, so the next is drawn again at the right size — nothing else
        // may change to ask for it (until then the ink stayed coarse until the first scroll).
        if CGFloat(texture.width) != size.width || CGFloat(texture.height) != size.height { needsDraw = true }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(Self.deskColor.x), green: Double(Self.deskColor.y),
                                                            blue: Double(Self.deskColor.z), alpha: 1)
        guard let commands = resources.queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return 0 }

        // The drawable may still have the old size for a frame after a resize: the layer shows it
        // stretched to the new one, so the whole view is drawn into it, squeezed the other way.
        let drawableScale = CGFloat(texture.width) / max(state.viewSize.width, 1)
        let fits = CGFloat(texture.width) == size.width && CGFloat(texture.height) == size.height
        let drawnHeight = fits ? CGFloat(texture.height) : state.viewSize.height * drawableScale
        let squeeze = CGFloat(texture.height) / max(drawnHeight, 1)
        let pixelsPerUnit = transform.scale * drawableScale
        var uniforms = RenderUniforms(
            viewportPx: SIMD2(Float(texture.width), Float(drawnHeight)),
            originPx: SIMD2(Float(transform.origin.x * drawableScale), Float(transform.origin.y * drawableScale)),
            scalePx: Float(pixelsPerUnit)
        )

        // Visible area in canvas units, and a larger area to prepare ahead.
        let bounds = CGRect(origin: .zero, size: state.viewSize)
        let visible = CGRect(x: (bounds.minX - transform.origin.x) / transform.scale,
                             y: (bounds.minY - transform.origin.y) / transform.scale,
                             width: bounds.width / transform.scale,
                             height: bounds.height / transform.scale)
        let prefetch = visible.insetBy(dx: -visible.width * 0.5, dy: -visible.height * 0.5)

        func quad(_ rect: CGRect, uv: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [QuadVertex] {
            func px(_ x: CGFloat, _ y: CGFloat) -> SIMD2<Float> {
                SIMD2(Float(x * pixelsPerUnit + transform.origin.x * drawableScale),
                      Float(y * pixelsPerUnit + transform.origin.y * drawableScale))
            }
            return [
                QuadVertex(positionPx: px(rect.minX, rect.minY), uv: SIMD2(Float(uv.minX), Float(uv.minY))),
                QuadVertex(positionPx: px(rect.minX, rect.maxY), uv: SIMD2(Float(uv.minX), Float(uv.maxY))),
                QuadVertex(positionPx: px(rect.maxX, rect.minY), uv: SIMD2(Float(uv.maxX), Float(uv.minY))),
                QuadVertex(positionPx: px(rect.maxX, rect.maxY), uv: SIMD2(Float(uv.maxX), Float(uv.maxY))),
            ]
        }

        // The pages' shadows on the desk (pieces of one blurred square; see `PageShadow`).
        let shadow = state.shadow
        let unitsPerPoint = 1 / max(transform.scale, 0.0001)
        func drawShadows(near area: CGRect) {
            guard shadow.opacity > 0 else { return }
            let reach = (PageShadow.reach * shadow.sigma + shadow.offset) * unitsPerPoint
            encoder.setRenderPipelineState(resources.shadow)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            encoder.setFragmentSamplerState(resources.sampler, index: 0)
            encoder.setFragmentTexture(resources.shadowTexture, index: 0)
            var opacity = Float(shadow.opacity)
            encoder.setFragmentBytes(&opacity, length: MemoryLayout<Float>.stride, index: 0)
            for page in layout.pages where page.frame.insetBy(dx: -reach, dy: -reach).intersects(area) {
                for piece in PageShadow.pieces(of: page.frame, settings: shadow, unitsPerPoint: unitsPerPoint)
                where piece.rect.intersects(area) {
                    var vertices = quad(piece.rect, uv: piece.uv)
                    encoder.setVertexBytes(&vertices, length: MemoryLayout<QuadVertex>.stride * 4, index: 0)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
            }
        }
        drawShadows(near: visible)

        // Pages: white paper, then the PDF tiles.
        encoder.setRenderPipelineState(resources.solid)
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
        // The width changing: frames keep coming until it has settled, then the sharp tiles.
        if tiles.isSettling { needsDraw = true }
        if TileWatch.shared.isOn {
            TileWatch.shared.record(tiles: drawList.count,
                                    pagesNeedTiles: layout.pages.contains { $0.needsTiles && $0.frame.intersects(visible) })
        }
        encoder.setRenderPipelineState(resources.tile)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
        encoder.setFragmentSamplerState(resources.sampler, index: 0)
        for tile in drawList {
            var vertices = quad(tile.rect, uv: tile.uv)
            encoder.setVertexBytes(&vertices, length: MemoryLayout<QuadVertex>.stride * 4, index: 0)
            encoder.setFragmentTexture(tile.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        // Ink kept from before the width changed, on the pages that do not have theirs yet.
        var stretchedShown = false
        for old in stretched {
            for (page, now) in old.pages where layout.pages.indices.contains(now) && layout.pages[now].frame.intersects(visible) {
                if old.rangePages.contains(page) || old.elementPages.contains(page) { stretchedShown = true }
            }
        }
        // (Pages far from the screen are not laid out again: what is left of it goes.)
        if !stretched.isEmpty, !stretchedShown, CACurrentMediaTime() - stretchedAt > 2 { stretched.removeAll() }
        var elements = state.elements
        for old in stretched {
            for (item, page) in zip(old.elements, old.elementPages) {
                guard let model = old.model(page, in: layout) else { continue }
                elements.append(RenderElement(id: item.id, element: item.element, transform: item.transform.concatenating(model),
                                              images: item.images))
            }
        }

        // Text boxes and pictures, over the page and under the ink: pictures first.
        Self.elementLogForTesting?("frame elements=\(state.elements.count) generation=\(state.generation)")
        if !elements.isEmpty {
            elementTextures.beginFrame()
            encoder.setRenderPipelineState(resources.element)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            encoder.setFragmentSamplerState(resources.sampler, index: 0)
            let ordered = elements.filter { $0.element.isImage } + elements.filter { $0.element.isText }
            let log = Self.elementLogForTesting
            for item in ordered {
                let corners = item.corners
                var box = CGRect.null
                for c in corners { box = box.union(CGRect(origin: c, size: .zero)) }
                guard box.intersects(visible) else {
                    log?("element off screen box=\(box) visible=\(visible)")
                    continue
                }
                let t = item.transform
                let k = sqrt(abs(t.a * t.d - t.b * t.c))
                guard let texture = elementTextures.texture(for: item, pixelsPerUnit: pixelsPerUnit * k) else {
                    log?("element no texture size=\(item.element.size) text=\(item.element.string.count)")
                    continue
                }
                log?("element drawn box=\(box) texture=\(texture.width)x\(texture.height) text=\(item.element.string.count) "
                     + "selected=\(t != .identity)")
                func px(_ p: CGPoint) -> SIMD2<Float> {
                    SIMD2(Float(p.x * pixelsPerUnit + transform.origin.x * drawableScale),
                          Float(p.y * pixelsPerUnit + transform.origin.y * drawableScale))
                }
                // Triangle strip: top-left, bottom-left, top-right, bottom-right.
                var vertices = [QuadVertex(positionPx: px(corners[0]), uv: SIMD2(0, 0)),
                                QuadVertex(positionPx: px(corners[3]), uv: SIMD2(0, 1)),
                                QuadVertex(positionPx: px(corners[1]), uv: SIMD2(1, 0)),
                                QuadVertex(positionPx: px(corners[2]), uv: SIMD2(1, 1))]
                encoder.setVertexBytes(&vertices, length: MemoryLayout<QuadVertex>.stride * 4, index: 0)
                encoder.setFragmentTexture(texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        // Ink: committed strokes from the GPU buffer, then the selection, then the stroke being written.
        // One stroke: darkened in one draw, or painted in two (see InkShaders.metal).
        var inkPipeline: MTLRenderPipelineState?
        func use(_ pipeline: MTLRenderPipelineState) {
            if inkPipeline !== pipeline {
                encoder.setRenderPipelineState(pipeline)
                inkPipeline = pipeline
            }
        }
        func drawStroke(_ count: Int, paints: Bool) {
            if paints {
                use(resources.inkCover)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
                use(resources.inkPaint)
            } else {
                use(resources.ink)
            }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        use(resources.ink)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
        let stride = MemoryLayout<GPUSegment>.stride
        for old in stretched {
            guard let buffer = old.store.buffer else { continue }
            var placed = uniforms
            var page = -1
            var model: CGAffineTransform?
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            for (range, own) in zip(old.store.ranges, old.rangePages) {
                if own != page {
                    page = own
                    model = old.model(own, in: layout)
                    if let model {
                        placed.setModel(model)
                        encoder.setVertexBytes(&placed, length: MemoryLayout<RenderUniforms>.stride, index: 1)
                    }
                }
                guard let model, range.bounds.insetBy(dx: -range.width, dy: -range.width).applying(model).intersects(visible) else { continue }
                encoder.setVertexBufferOffset(range.start * stride, index: 0)
                drawStroke(range.count, paints: range.paints)
            }
        }
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
        if let buffer = store.buffer {
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            for range in store.ranges {
                let margin = range.width
                guard range.bounds.insetBy(dx: -margin, dy: -margin).intersects(visible) else { continue }
                // Point the shader at this stroke's segments (works on every GPU, unlike baseInstance).
                encoder.setVertexBufferOffset(range.start * stride, index: 0)
                drawStroke(range.count, paints: range.paints)
            }
        }
        if let selection = state.selection {
            if selection.version != selectionVersion {
                selectionVersion = selection.version
                var segments: [GPUSegment] = []
                selectionRanges = []
                for stroke in selection.strokes {
                    let own = InkGPUStore.segments(of: stroke)
                    guard !own.isEmpty else { continue }
                    selectionRanges.append((segments.count, own.count, stroke.paints))
                    segments += own
                }
                selectionCount = segments.count
                selectionBuffer = segments.isEmpty ? nil : device.makeBuffer(
                    bytes: segments, length: segments.count * MemoryLayout<GPUSegment>.stride, options: .storageModeShared)
            }
            if let selectionBuffer, selectionCount > 0 {
                var selectionUniforms = uniforms
                selectionUniforms.setModel(selection.transform)
                encoder.setVertexBytes(&selectionUniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
                encoder.setVertexBuffer(selectionBuffer, offset: 0, index: 0)
                for range in selectionRanges {
                    encoder.setVertexBufferOffset(range.start * stride, index: 0)
                    drawStroke(range.count, paints: range.paints)
                }
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            }
        }
        for live in heldStrokes + (state.live.map { [$0] } ?? []) {
            let segments = InkGPUStore.segments(of: live)
            if !segments.isEmpty,
               let buffer = device.makeBuffer(bytes: segments, length: segments.count * MemoryLayout<GPUSegment>.stride,
                                              options: .storageModeShared) {
                // A stroke being written shows only on its page (off it, it is not drawn).
                if let clip = live.clip {
                    let w = texture.width, h = texture.height
                    let x0 = max(0, min(w, Int((clip.minX * pixelsPerUnit + transform.origin.x * drawableScale).rounded())))
                    let y0 = max(0, min(h, Int(((clip.minY * pixelsPerUnit + transform.origin.y * drawableScale) * squeeze).rounded())))
                    let x1 = max(x0, min(w, Int((clip.maxX * pixelsPerUnit + transform.origin.x * drawableScale).rounded())))
                    let y1 = max(y0, min(h, Int(((clip.maxY * pixelsPerUnit + transform.origin.y * drawableScale) * squeeze).rounded())))
                    guard x1 > x0, y1 > y0 else { continue }
                    encoder.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                }
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                drawStroke(segments.count, paints: live.paints)
                if live.clip != nil {
                    encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: texture.width, height: texture.height))
                }
            }
        }

        // Ink shows only on its page: the desk is drawn again over everything outside the pages
        // (the gaps between them, the sides of narrower pages).
        let outside = layout.outsidePages(in: visible.insetBy(dx: -2, dy: -2))
        if !outside.isEmpty {
            encoder.setRenderPipelineState(resources.solid)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            var desk = Self.deskColor
            encoder.setFragmentBytes(&desk, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            for rect in outside {
                var vertices = quad(rect)
                encoder.setVertexBytes(&vertices, length: MemoryLayout<QuadVertex>.stride * 4, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            // The shadows again, only there (the desk drawn over the ink covered them).
            let width = texture.width, height = texture.height
            for rect in outside {
                let x0 = Int((rect.minX * pixelsPerUnit + transform.origin.x * drawableScale).rounded(.down))
                let y0 = Int(((rect.minY * pixelsPerUnit + transform.origin.y * drawableScale) * squeeze).rounded(.down))
                let x1 = Int((rect.maxX * pixelsPerUnit + transform.origin.x * drawableScale).rounded(.up))
                let y1 = Int(((rect.maxY * pixelsPerUnit + transform.origin.y * drawableScale) * squeeze).rounded(.up))
                let cx0 = max(0, min(width, x0)), cy0 = max(0, min(height, y0))
                let cx1 = max(cx0, min(width, x1)), cy1 = max(cy0, min(height, y1))
                guard cx1 > cx0, cy1 > cy0 else { continue }
                encoder.setScissorRect(MTLScissorRect(x: cx0, y: cy0, width: cx1 - cx0, height: cy1 - cy0))
                drawShadows(near: rect)
            }
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
        }

        encoder.endEncoding()
        if RenderLog.shared.isEnabled {
            commands.addCompletedHandler { buffer in
                guard buffer.gpuEndTime > buffer.gpuStartTime else { return }
                RenderLog.shared.addGPU((buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
            }
        }
        // Sharp: every visible tile at the level asked for, all the ink, the full resolution.
        let fullSize = fits
        let sharp = tiles.visibleComplete && !store.hasPending && !stretchedShown && fullSize
        if let tell = Self.framesForTesting {
            var pages = Set(store.ranges.map { layout.pageIndex(atY: $0.bounds.midY) })
            for old in stretched { pages.formUnion(Set(old.rangePages).compactMap { old.pages[$0] }) }
            tell(DrawnFrame(layout: layout, viewSize: state.viewSize, transform: transform,
                            texture: CGSize(width: texture.width, height: texture.height), tiles: drawList.count,
                            inkPages: pages, stretched: stretchedShown))
        }
        if !waitingForSharp.isEmpty {
            if sharp {
                let done = waitingForSharp
                waitingForSharp.removeAll()
                sharpShown += done
            } else {
                needsDraw = true  // drawn again until it is (tiles arriving, the drawable's size)
            }
        }
        if SwitchWatch.shared.isOn { SwitchWatch.shared.frame(sharp: tiles.visibleComplete && fullSize, by: ObjectIdentifier(self)) }
        if let capture, texture !== drawable.texture {
            let drawn = texture
            commands.addCompletedHandler { _ in capture(drawn) }
        }
        commands.present(drawable)
        commands.commit()
        RenderStats.presented()
        return drawList.count
    }
}

/// The Metal device, command queue, shaders and pipelines, made once per app run and shared by
/// every editor (building pipelines is the slow part of showing the first note).
/// `warmUp` makes them in the background while the library is on screen.
final class RendererResources {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let ink: MTLRenderPipelineState
    /// Painted ink: coverage into alpha, then the colour by it (see InkShaders.metal).
    let inkCover: MTLRenderPipelineState
    let inkPaint: MTLRenderPipelineState
    let tile: MTLRenderPipelineState
    /// Text boxes and pictures: their texture over the page (premultiplied), alpha kept at 1.
    let element: MTLRenderPipelineState
    let solid: MTLRenderPipelineState
    let shadow: MTLRenderPipelineState
    /// The blurred square every page's shadow is cut from (made once; see `PageShadow`).
    let shadowTexture: MTLTexture
    let sampler: MTLSamplerState

    private static let lock = NSLock()
    private static var cache: [MTLPixelFormat: RendererResources] = [:]

    /// Render thread (and the warm-up): may wait for the warm-up to finish making them.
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
              let inkCover = pipeline("ink_vertex", "ink_cover_fragment", configure: { c in
                  c.writeMask = .alpha
                  c.isBlendingEnabled = true
                  c.rgbBlendOperation = .min
                  c.alphaBlendOperation = .min
              }),
              let inkPaint = pipeline("ink_vertex", "ink_paint_fragment", configure: { c in
                  c.isBlendingEnabled = true
                  c.rgbBlendOperation = .add
                  c.sourceRGBBlendFactor = .oneMinusDestinationAlpha
                  c.destinationRGBBlendFactor = .destinationAlpha
                  c.alphaBlendOperation = .add
                  c.sourceAlphaBlendFactor = .one
                  c.destinationAlphaBlendFactor = .zero
              }),
              let tile = pipeline("quad_vertex", "tile_fragment", configure: { _ in }),
              let element = pipeline("quad_vertex", "element_fragment", configure: { c in
                  c.isBlendingEnabled = true
                  c.rgbBlendOperation = .add
                  c.sourceRGBBlendFactor = .one
                  c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                  c.alphaBlendOperation = .add
                  c.sourceAlphaBlendFactor = .zero
                  c.destinationAlphaBlendFactor = .one
              }),
              let solid = pipeline("quad_vertex", "solid_fragment", configure: { _ in }),
              let shadow = pipeline("quad_vertex", "shadow_fragment", configure: { c in
                  c.isBlendingEnabled = true
                  c.sourceRGBBlendFactor = .sourceAlpha
                  c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                  c.sourceAlphaBlendFactor = .zero
                  c.destinationAlphaBlendFactor = .one
              }),
              let shadowTexture = PageShadow.makeTexture(device)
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
        self.inkCover = inkCover
        self.inkPaint = inkPaint
        self.tile = tile
        self.element = element
        self.solid = solid
        self.shadow = shadow
        self.shadowTexture = shadowTexture
        self.sampler = sampler
    }
}
