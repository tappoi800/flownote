import CoreGraphics
import Metal
import UIKit

/// A text box or picture as the render thread draws it: the element (canvas units) and, while
/// it is selected, the selection's transform on top.
struct RenderElement {
    let id: ObjectIdentifier
    let element: PageElement
    let transform: CGAffineTransform
    let images: NoteImages?

    /// Corners where it is drawn (top-left, top-right, bottom-right, bottom-left), canvas units.
    var corners: [CGPoint] { element.corners.map { $0.applying(transform) } }
}

/// The elements' pictures on the GPU (render thread only): each element drawn once into a
/// texture at a power-of-two resolution for the zoom (at most 4096 pixels a side), kept while
/// it is drawn and for a while after.
final class ElementTextures {
    private struct Key: Hashable {
        let id: ObjectIdentifier
        /// The element's contents (a window width change scales elements in place).
        let content: Int
        let level: Int
    }

    private let device: MTLDevice
    private var textures: [Key: (texture: MTLTexture, used: Int)] = [:]
    private var frame = 0

    init(device: MTLDevice) {
        self.device = device
    }

    /// Called once per frame before `texture(for:)`.
    func beginFrame() {
        frame &+= 1
        if textures.count > 64 || frame % 120 == 0 {
            textures = textures.filter { frame - $0.value.used < 240 }
        }
    }

    /// The element drawn for `pixelsPerUnit` (drawable pixels per canvas unit, the transform's
    /// scale included).
    func texture(for element: RenderElement, pixelsPerUnit: CGFloat) -> MTLTexture? {
        let level = Int(ceil(log2(max(pixelsPerUnit, 1 / 64))))
        let key = Key(id: element.id, content: element.element.hashValue, level: level)
        if let kept = textures[key] {
            textures[key] = (kept.texture, frame)
            return kept.texture
        }
        // Another level kept: used meanwhile when this one cannot be made.
        guard let made = Self.draw(element, scale: pow(2, CGFloat(level)), device: device) else {
            return textures.first { $0.key.id == element.id }?.value.texture
        }
        textures[key] = (made, frame)
        return made
    }

    private static func draw(_ element: RenderElement, scale wanted: CGFloat, device: MTLDevice) -> MTLTexture? {
        guard let (bytes, w, h) = bitmap(element.element, images: element.images, scale: wanted) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: w * 4)
        return texture
    }

    /// The element drawn into BGRA premultiplied pixels (top row first) at `wanted` pixels per unit.
    static func bitmap(_ element: PageElement, images: NoteImages?, scale wanted: CGFloat) -> (bytes: [UInt8], width: Int, height: Int)? {
        let size = element.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(wanted, 4096 / max(size.width, size.height))
        let w = max(Int((size.width * scale).rounded(.up)), 1), h = max(Int((size.height * scale).rounded(.up)), 1)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let cg = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            // y down, in the element's units.
            cg.translateBy(x: 0, y: CGFloat(h))
            cg.scaleBy(x: CGFloat(w) / size.width, y: -CGFloat(h) / size.height)
            ElementArt.drawLocal(element, images: images, pixelsPerUnit: scale, in: cg)
            return true
        }
        guard drawn else { return nil }
        if let log = RenderCore.elementLogForTesting {
            var inked = 0
            for i in stride(from: 3, to: bytes.count, by: 4) where bytes[i] > 0 { inked += 1 }
            log("element texture made \(w)x\(h) size=\(size) pixels with ink=\(inked) text=\"\(element.string)\"")
        }
        return (bytes, w, h)
    }
}

/// What the lasso and block selection copied or cut ("コピー", "カット"), shared by every note
/// and window: pasted with the paste menu into this note or another one. Kept in memory while
/// the app runs. Strokes are centred on (0, 0) in the canvas units of the editor that copied
/// them (`unitsPerPoint` canvas units per PDF point then), and scaled to the editor pasting them;
/// the pictures' files go with them, so another note gets its own copy.
final class InkClipboard {
    static let shared = InkClipboard()

    private var strokes: [InkStroke] = []
    private var unitsPerPoint: CGFloat = 1
    private var pictures: [String: Data] = [:]

    var isEmpty: Bool { strokes.isEmpty }

    func set(_ strokes: [InkStroke], unitsPerPoint: CGFloat, images: NoteImages?) {
        self.strokes = strokes
        self.unitsPerPoint = max(unitsPerPoint, 0.0001)
        var pictures: [String: Data] = [:]
        for file in Set(strokes.compactMap(\.element?.image)) {
            if let data = images?.data(file) { pictures[file] = data }
        }
        self.pictures = pictures
    }

    /// Copies for an editor at `unitsPerPoint`, the pictures added to its note.
    func strokes(unitsPerPoint target: CGFloat, images: NoteImages?) -> [InkStroke] {
        for data in pictures.values { _ = images?.add(data) }
        let k = target / unitsPerPoint
        let scale = CGAffineTransform(scaleX: k, y: k)
        return strokes.map { $0.transformed(scale) }
    }

    /// Tests: nothing copied.
    func clear() {
        strokes = []
        pictures = [:]
    }
}
