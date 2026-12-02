import CoreGraphics
import Foundation
import Metal

/// The soft shadow under each page, as in Goodnotes: the page's rectangle moved down a little,
/// blurred with a real Gaussian blur, in black at a low opacity. Strongest under the bottom edge,
/// faint at the sides and the top, as a sheet of paper resting just above the desk.
///
/// Its size is in screen points: it looks the same whatever the zoom (as in Goodnotes).
///
/// A Gaussian blur of a rectangle is the product of the blurs of its two sides (the kernel and
/// the rectangle are both separable), so it is made once: a blurred square, at a high
/// resolution, measured in units of the blur (sigma). Each page's shadow is that image cut in
/// nine: the corners as they are, the edges stretched along the page, scaled by sigma. That is
/// the blur of the whole page, at any size, any sigma and any opacity, with no blur computed
/// while drawing.
enum PageShadow {
    struct Settings: Equatable {
        /// Black at this opacity under the page's middle (0 = no shadow).
        var opacity: CGFloat
        /// The blur's standard deviation, screen points.
        var sigma: CGFloat
        /// How far down the shadow is moved, screen points.
        var offset: CGFloat

        /// Measured on Goodnotes screenshots (iPad, 2 pixels a point): see `PageShadowTests`.
        static let goodnotes = Settings(opacity: 0.29, sigma: 2.9, offset: 2.0)
    }

    /// How far the shadow reaches from the moved rectangle's edge, in sigmas (beyond it the
    /// shadow is under 1/2000 of its strength).
    static let reach: CGFloat = 3.5
    /// Texture pixels per sigma.
    static let pixelsPerSigma = 24

    /// The blurred square's edge profile, along one axis: texture pixel `i` (of `size`) ->
    /// coverage 0...1. The square spans the middle half of the texture. Computed by convolving
    /// the square with a sampled Gaussian kernel (a real blur, not an approximation).
    static func profile() -> [Float] {
        let size = Int(4 * reach) * pixelsPerSigma
        let sigma = Double(pixelsPerSigma)
        let radius = Int(ceil(reach * 1.5 * CGFloat(sigma)))
        var kernel = (-radius...radius).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let total = kernel.reduce(0, +)
        kernel = kernel.map { $0 / total }
        let lo = size / 4, hi = size - size / 4  // the square: [lo, hi)
        return (0..<size).map { i -> Float in
            var sum = 0.0
            for (k, w) in kernel.enumerated() {
                let j = i + k - radius
                if j >= lo && j < hi { sum += w }
            }
            return Float(sum)
        }
    }

    /// The blurred square (one channel, coverage 0...255): the outer product of the profile.
    static func image() -> (size: Int, bytes: [UInt8]) {
        let p = profile()
        let n = p.count
        var bytes = [UInt8](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n { bytes[y * n + x] = UInt8(max(0, min(255, (p[x] * p[y] * 255).rounded()))) }
        }
        return (n, bytes)
    }

    static func makeTexture(_ device: MTLDevice) -> MTLTexture? {
        let (n, bytes) = image()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: n, height: n, mipmapped: false)
        d.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n)
        }
        return texture
    }

    /// The nine (eight: the middle is under the page) pieces of `page`'s shadow: rectangles in
    /// the page's units with the part of the texture each shows. `unitsPerPoint` converts the
    /// shadow's screen points to those units (1 / zoom).
    static func pieces(of page: CGRect, settings: Settings, unitsPerPoint: CGFloat) -> [(rect: CGRect, uv: CGRect)] {
        guard settings.opacity > 0, settings.sigma > 0 else { return [] }
        let m = reach * settings.sigma * unitsPerPoint  // half of a corner's side
        let r = page.offsetBy(dx: 0, dy: settings.offset * unitsPerPoint)
        guard r.width > 2 * m, r.height > 2 * m else { return [] }
        // Texture: the square's edge is at 1/4 (and 3/4); a corner piece is [0, 1/2].
        let xs: [CGFloat] = [r.minX - m, r.minX + m, r.maxX - m, r.maxX + m]
        let ys: [CGFloat] = [r.minY - m, r.minY + m, r.maxY - m, r.maxY + m]
        let us: [CGFloat] = [0, 0.5, 0.5, 1]
        var out: [(CGRect, CGRect)] = []
        for row in 0..<3 {
            for column in 0..<3 where !(row == 1 && column == 1) {
                let rect = CGRect(x: xs[column], y: ys[row], width: xs[column + 1] - xs[column], height: ys[row + 1] - ys[row])
                let uv = CGRect(x: us[column], y: us[row], width: us[column + 1] - us[column], height: us[row + 1] - us[row])
                out.append((rect, uv))
            }
        }
        return out
    }

    /// The shadow's strength (0...1, before the opacity) at `point` near `page`: the same blur,
    /// computed directly (tests compare it with the pieces and with Goodnotes).
    static func coverage(at point: CGPoint, page: CGRect, settings: Settings, unitsPerPoint: CGFloat) -> CGFloat {
        let r = page.offsetBy(dx: 0, dy: settings.offset * unitsPerPoint)
        let s = settings.sigma * unitsPerPoint
        func blurredBox(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            (erf((b - v) / (s * sqrt(2))) - erf((a - v) / (s * sqrt(2)))) / 2
        }
        return blurredBox(point.x, r.minX, r.maxX) * blurredBox(point.y, r.minY, r.maxY)
    }
}
