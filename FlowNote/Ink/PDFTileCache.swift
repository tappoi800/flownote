import CoreGraphics
import Metal
import UIKit

/// Renders PDF pages into 512x512 Metal textures ("tiles") on a background thread. Used from the
/// render thread only.
///
/// Level L has 2^L texels per canvas unit. For a frame the renderer asks for the level that
/// matches `zoom x screen scale` (rounded up). Tiles that are not ready yet are covered by coarser
/// levels, and tiles around the visible area are prepared ahead so fast scrolling does not show
/// white. Requests are re-prioritised every frame (visible area first), so tiles that scrolled out
/// of view are never rendered.
final class PDFTileCache {
    static let tileSize = 512
    static let maxTiles = 120
    static let levelRange = -3...5

    struct Key: Hashable {
        let page: Int
        let level: Int
        let x: Int
        let y: Int
    }

    struct DrawTile {
        let texture: MTLTexture
        let rect: CGRect      // canvas units, clipped to the page
        let uv: CGRect        // texture coordinates of `rect`
    }

    private let device: MTLDevice
    private let queue = DispatchQueue(label: "flownote.pdf-tiles", qos: .userInitiated)
    private var layout: PDFLayout?
    private var generation = 0
    private var tiles: [Key: (texture: MTLTexture, lastUsed: Int)] = [:]
    private var wanted: [Key] = []
    /// Tiles asked for ahead of time (`prepare`), drawn before anything else.
    private var pinned: [Key] = []
    private var preparations: [(keys: Set<Key>, done: () -> Void)] = []
    private var inFlight: Key?
    private var frame = 0

    /// The width changed: the tiles that were ready (on screen and around it), kept (their place on the page, in page
    /// widths) and drawn stretched to the new size under the fresh tiles until those cover the
    /// view, so the pages never go white. While the width keeps changing no tile is drawn
    /// (`settleTime` after the last change), only then the sharp ones.
    private struct Stale {
        let page: Int
        let level: Int
        let texture: MTLTexture
        let rect: CGRect  // in page widths from the page's top left
        let uv: CGRect
    }
    private var stale: [Stale] = []
    /// The last frame's visible tiles were all there at the level asked for (nothing coarse or
    /// missing on screen).
    private(set) var visibleComplete = false
    private var quietUntil: CFTimeInterval = 0
    static let settleTime: CFTimeInterval = 0.15
    static let maxStale = 160

    /// Waiting for the width to settle before drawing tiles (frames keep coming meanwhile).
    var isSettling: Bool { CACurrentMediaTime() < quietUntil }
    /// Tests: the old tiles still shown stretched.
    var staleCount: Int { stale.count }
    /// Called on the owning (render) thread when a tile has been rendered.
    var onTileReady: (() -> Void)?
    /// Runs a block on the owning thread: every method of the cache is called on one thread
    /// (the render thread), and finished tiles come back to it through this.
    var deliver: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }

    init(device: MTLDevice) {
        self.device = device
    }

    /// Pages were inserted, moved or removed (sizes unchanged): tiles of pages that stay are kept
    /// under their new index (`pageMap`: old index -> new index); nothing is drawn again.
    func update(layout: PDFLayout, pageMap: [Int: Int]) {
        self.layout = layout
        generation += 1  // a tile being drawn for an old index is dropped
        inFlight = nil
        var kept: [Key: (texture: MTLTexture, lastUsed: Int)] = [:]
        for (key, tile) in tiles {
            guard let page = pageMap[key.page] else { continue }
            kept[Key(page: page, level: key.level, x: key.x, y: key.y)] = tile
        }
        tiles = kept
        wanted.removeAll()
        pinned.removeAll()
        let pending = preparations
        preparations.removeAll()
        for preparation in pending { preparation.done() }  // never leave a caller waiting
    }

    /// The pages' sizes changed (the window's width): new tiles at the new size, the old ones
    /// shown stretched meanwhile (`pageMap`: old index -> new index).
    func stretch(layout new: PDFLayout, pageMap: [Int: Int]) {
        var shown: [Stale] = []
        if let old = layout {
            // Every tile ready (those on screen and those prepared around it: pages coming into
            // view as the pages get narrower are not white either).
            for (key, tile) in tiles where old.pages.indices.contains(key.page) {
                let page = old.pages[key.page]
                let extent = Self.tileExtent(key.level)
                let full = CGRect(x: page.frame.minX + CGFloat(key.x) * extent, y: page.frame.minY + CGFloat(key.y) * extent,
                                  width: extent, height: extent)
                let rect = full.intersection(page.frame)
                guard !rect.isNull, rect.width > 0, rect.height > 0, page.frame.width > 0 else { continue }
                let w = page.frame.width
                shown.append(Stale(page: key.page, level: key.level, texture: tile.texture,
                                   rect: CGRect(x: (rect.minX - page.frame.minX) / w, y: (rect.minY - page.frame.minY) / w,
                                                width: rect.width / w, height: rect.height / w),
                                   uv: CGRect(x: (rect.minX - full.minX) / extent, y: (rect.minY - full.minY) / extent,
                                              width: rect.width / extent, height: rect.height / extent)))
            }
        }
        // Those already stretched stay under the ones just on screen.
        var kept = (stale + shown.sorted { $0.level < $1.level }).compactMap { s in
            pageMap[s.page].map { Stale(page: $0, level: s.level, texture: s.texture, rect: s.rect, uv: s.uv) }
        }
        if kept.count > Self.maxStale { kept.removeFirst(kept.count - Self.maxStale) }
        reset(layout: new)
        stale = kept
        quietUntil = CACurrentMediaTime() + Self.settleTime
    }

    /// Leaving the note (its tab): the tiles drawn last (those on screen at every level drawn,
    /// then the most recently used others), at most `limit`, by page ID, to be taken back when
    /// the note is shown again (`restore`).
    func shelve(pageIDs: [UUID], limit: Int) -> [ShelvedTile] {
        guard let layout else { return [] }
        let recent = tiles.sorted { $0.value.lastUsed > $1.value.lastUsed }
        var out: [ShelvedTile] = []
        for (key, tile) in recent where out.count < limit {
            guard layout.pages.indices.contains(key.page), pageIDs.indices.contains(key.page) else { continue }
            out.append(ShelvedTile(pageID: pageIDs[key.page], level: key.level, x: key.x, y: key.y,
                                   texture: tile.texture, pageSize: layout.pages[key.page].frame.size))
        }
        return out
    }

    /// The note shown again: its shelved tiles back in place. Pages of the same size take them as
    /// they were (sharp, nothing drawn again); pages of another size (the window's width changed
    /// meanwhile) show them stretched until new ones are drawn. Returns how many came back.
    @discardableResult
    func restore(_ shelved: [ShelvedTile], pageIDs: [UUID]) -> Int {
        guard let layout else { return 0 }
        let index = Dictionary(pageIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var count = 0
        for item in shelved {
            guard let i = index[item.pageID], layout.pages.indices.contains(i) else { continue }
            let page = layout.pages[i]
            if abs(page.frame.width - item.pageSize.width) < 0.01, abs(page.frame.height - item.pageSize.height) < 0.01 {
                let key = Key(page: i, level: item.level, x: item.x, y: item.y)
                if tiles[key] == nil { tiles[key] = (item.texture, frame) }
            } else {
                let w = item.pageSize.width
                let extent = Self.tileExtent(item.level)
                let full = CGRect(x: CGFloat(item.x) * extent, y: CGFloat(item.y) * extent, width: extent, height: extent)
                let rect = full.intersection(CGRect(origin: .zero, size: item.pageSize))
                guard w > 0, !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
                stale.insert(Stale(page: i, level: item.level, texture: item.texture,
                                   rect: CGRect(x: rect.minX / w, y: rect.minY / w, width: rect.width / w, height: rect.height / w),
                                   uv: CGRect(x: (rect.minX - full.minX) / extent, y: (rect.minY - full.minY) / extent,
                                              width: rect.width / extent, height: rect.height / extent)), at: 0)
            }
            count += 1
        }
        return count
    }

    func reset(layout: PDFLayout) {
        stale.removeAll()
        self.layout = layout
        generation += 1
        tiles.removeAll()
        wanted.removeAll()
        inFlight = nil
    }

    static func level(forPixelsPerUnit pixels: CGFloat) -> Int {
        let level = Int(log2(max(pixels, 0.001)).rounded(.up))
        return min(max(level, levelRange.lowerBound), levelRange.upperBound)
    }

    private static func tileExtent(_ level: Int) -> CGFloat {
        CGFloat(tileSize) / pow(2, CGFloat(level))
    }

    /// Tile keys of `page` at `level` that intersect `region` (canvas units).
    private func keys(page index: Int, frame: CGRect, level: Int, region: CGRect) -> [Key] {
        let area = frame.intersection(region)
        guard !area.isNull, area.width > 0, area.height > 0 else { return [] }
        let extent = Self.tileExtent(level)
        let x0 = Int(((area.minX - frame.minX) / extent).rounded(.down))
        let x1 = Int(((area.maxX - frame.minX) / extent).rounded(.up))
        let y0 = Int(((area.minY - frame.minY) / extent).rounded(.down))
        let y1 = Int(((area.maxY - frame.minY) / extent).rounded(.up))
        var out: [Key] = []
        for y in y0..<max(y1, y0 + 1) {
            for x in x0..<max(x1, x0 + 1) {
                out.append(Key(page: index, level: level, x: x, y: y))
            }
        }
        return out
    }

    /// Tiles to draw for this frame, coarse levels first; also schedules missing tiles.
    func tilesToDraw(visible: CGRect, prefetch: CGRect, level: Int) -> [DrawTile] {
        guard let layout else { return [] }
        frame += 1
        let coarse = max(level - 2, Self.levelRange.lowerBound)

        // Priorities: visible at the target level, then coarse around, then target level around.
        var request: [Key] = []
        var seen = Set<Key>()
        func add(_ keys: [Key]) {
            for key in keys where tiles[key] == nil && seen.insert(key).inserted { request.append(key) }
        }
        for (i, page) in layout.pages.enumerated() where page.needsTiles && page.frame.intersects(prefetch) {
            add(keys(page: i, frame: page.frame, level: level, region: visible))
        }
        for (i, page) in layout.pages.enumerated() where page.needsTiles && page.frame.intersects(prefetch) {
            add(keys(page: i, frame: page.frame, level: coarse, region: prefetch))
        }
        for (i, page) in layout.pages.enumerated() where page.needsTiles && page.frame.intersects(prefetch) {
            add(keys(page: i, frame: page.frame, level: level, region: prefetch))
        }
        visibleComplete = !layout.pages.indices.contains { i in
            let page = layout.pages[i]
            return page.needsTiles && page.frame.intersects(visible)
                && keys(page: i, frame: page.frame, level: level, region: visible).contains { tiles[$0] == nil }
        }
        wanted = request
        startNextTile()

        // Draw list: the old tiles stretched (if the width changed), then every cached tile of
        // the levels up to the target that covers the visible area.
        var out: [DrawTile] = []
        var covered = true
        if !stale.isEmpty {
            for s in stale where layout.pages.indices.contains(s.page) {
                let page = layout.pages[s.page]
                let w = page.frame.width
                let rect = CGRect(x: page.frame.minX + s.rect.minX * w, y: page.frame.minY + s.rect.minY * w,
                                  width: s.rect.width * w, height: s.rect.height * w)
                if rect.intersects(visible) { out.append(DrawTile(texture: s.texture, rect: rect, uv: s.uv)) }
            }
            // Dropped once fresh tiles cover the view (the coarse level is enough).
            for (i, page) in layout.pages.enumerated() where page.needsTiles && page.frame.intersects(visible) {
                if keys(page: i, frame: page.frame, level: coarse, region: visible).contains(where: { tiles[$0] == nil }) {
                    covered = false
                    break
                }
            }
        }
        for drawLevel in Set([coarse, level - 1, level]).sorted() where drawLevel >= Self.levelRange.lowerBound {
            for (i, page) in layout.pages.enumerated() where page.needsTiles && page.frame.intersects(visible) {
                for key in keys(page: i, frame: page.frame, level: drawLevel, region: visible) {
                    guard let tile = tiles[key] else { continue }
                    tiles[key] = (tile.texture, frame)
                    let extent = Self.tileExtent(drawLevel)
                    let full = CGRect(x: page.frame.minX + CGFloat(key.x) * extent,
                                      y: page.frame.minY + CGFloat(key.y) * extent,
                                      width: extent, height: extent)
                    let rect = full.intersection(page.frame)
                    guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
                    let uv = CGRect(x: (rect.minX - full.minX) / extent, y: (rect.minY - full.minY) / extent,
                                    width: rect.width / extent, height: rect.height / extent)
                    out.append(DrawTile(texture: tile.texture, rect: rect, uv: uv))
                }
            }
        }
        if !stale.isEmpty, covered, !isSettling { stale.removeAll() }
        evictIfNeeded()
        return out
    }

    private func evictIfNeeded() {
        guard tiles.count > Self.maxTiles else { return }
        let victims = tiles.filter { $0.value.lastUsed < frame }
            .sorted { $0.value.lastUsed < $1.value.lastUsed }
            .prefix(tiles.count - Self.maxTiles)
        for (key, _) in victims { tiles[key] = nil }
    }

    /// One tile at a time on the background queue; the next one is picked from the latest
    /// priorities when the previous one finishes.
    /// Draws the tiles of `region` (canvas units) at `level` before any other tile, and calls
    /// `done` once they are all ready (right away when they already are). Pages without a
    /// background to draw have no tiles.
    func prepare(region: CGRect, level: Int, done: @escaping () -> Void) {
        guard let layout else { return done() }
        var missing = Set<Key>()
        for (i, page) in layout.pages.enumerated() where page.needsTiles && page.frame.intersects(region) {
            for key in keys(page: i, frame: page.frame, level: level, region: region) where tiles[key] == nil {
                missing.insert(key)
            }
        }
        guard !missing.isEmpty else { return done() }
        pinned += missing.sorted { ($0.page, $0.y, $0.x) < ($1.page, $1.y, $1.x) }
        preparations.append((missing, done))
        startNextTile()
    }

    private func finishPreparations() {
        pinned.removeAll { tiles[$0] != nil }
        let ready = preparations.filter { $0.keys.allSatisfy { tiles[$0] != nil } }
        preparations.removeAll { $0.keys.allSatisfy { tiles[$0] != nil } }
        for preparation in ready { preparation.done() }
    }

    private func startNextTile() {
        guard inFlight == nil, let layout,
              let key = pinned.first(where: { tiles[$0] == nil }) ?? (isSettling ? nil : wanted.first(where: { tiles[$0] == nil }))
        else { return }
        inFlight = key
        let page = layout.pages[key.page]
        let generation = self.generation
        let device = self.device
        let deliver = self.deliver
        queue.async { [weak self] in
            let texture = Self.render(key: key, page: page, device: device)
            deliver {
                guard let self, self.generation == generation else { return }
                self.inFlight = nil
                if let texture {
                    self.tiles[key] = (texture, self.frame)
                    self.onTileReady?()
                }
                self.finishPreparations()
                self.startNextTile()
            }
        }
    }

    private static func render(key: Key, page: PDFLayout.Page, device: MTLDevice) -> MTLTexture? {
        let size = tileSize
        let density = pow(2, CGFloat(key.level))
        let extent = tileExtent(key.level)
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.interpolationQuality = .high

        // Page-local canvas units, y down, with the tile's top-left at the origin.
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: density, y: -density)
        ctx.translateBy(x: -CGFloat(key.x) * extent, y: -CGFloat(key.y) * extent)
        // Page points, y down.
        let k = page.frame.width / page.pointSize.width
        ctx.scaleBy(x: k, y: k)
        PageArt.draw(paper: page.paper, pdf: page.ref, fitPDF: page.fitPDF, size: page.pointSize, overlay: page.overlay, in: ctx)

        guard let data = ctx.data else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: data, bytesPerRow: size * 4)
        return texture
    }
}

/// A tile kept for a note whose tab was left (see `PDFTileCache.shelve`).
struct ShelvedTile {
    let pageID: UUID
    let level: Int
    let x: Int
    let y: Int
    let texture: MTLTexture
    /// The page's size (canvas units) when the tile was drawn.
    let pageSize: CGSize
}

/// The PDF tiles of notes whose tabs were left, so a tab shown again has its pictures at once
/// instead of drawing them all again. The most recently left notes are kept, at most
/// `maxNotes` notes and `maxTiles` tiles (512x512, 1 MB each) in all; the oldest go first, and
/// all of them when the system is short of memory. Used from the render threads (locked).
final class TileShelf {
    static let shared = TileShelf()
    static let maxNotes = 4
    static let maxTiles = 128
    /// Tiles kept for one note (those on screen come first; a 13-inch screen needs about 40).
    static let maxTilesPerNote = 64

    private let lock = NSLock()
    private var notes: [(id: UUID, tiles: [ShelvedTile])] = []

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: nil) { [weak self] _ in self?.removeAll() }
    }

    func put(_ tiles: [ShelvedTile], for id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        notes.removeAll { $0.id == id }
        guard !tiles.isEmpty else { return }
        notes.append((id, Array(tiles.prefix(Self.maxTilesPerNote))))
        while notes.count > Self.maxNotes || (notes.count > 1 && notes.reduce(0, { $0 + $1.tiles.count }) > Self.maxTiles) {
            notes.removeFirst()
        }
    }

    /// The note's tiles, taken off the shelf (nil: none kept).
    func take(_ id: UUID) -> [ShelvedTile]? {
        lock.lock()
        defer { lock.unlock() }
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return nil }
        return notes.remove(at: i).tiles
    }

    func remove(_ id: UUID) {
        lock.lock()
        notes.removeAll { $0.id == id }
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        notes.removeAll()
        lock.unlock()
    }

    /// Tests / CI: tiles kept for the note.
    func count(_ id: UUID) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return notes.first { $0.id == id }?.tiles.count ?? 0
    }
}
