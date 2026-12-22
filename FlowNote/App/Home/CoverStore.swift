import ImageIO
import UIKit

/// The notes' covers for the lists: read and made small in the background when a cell needs one
/// (or is about to), and kept up to a limit; let go when memory is short. Main thread.
final class CoverStore {
    static let shared = CoverStore()
    /// Bytes of decoded covers kept (about 350 of them; every other one is read again when shown).
    static let limit = 96 * 1_048_576
    /// The longest side in pixels: the grid's box (160 points) on a 2x screen.
    static let side = 320

    private let cache = NSCache<NSString, UIImage>()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "flownote.covers"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private final class Work {
        let operation: Operation
        var wants: [Int: (UIImage?) -> Void] = [:]
        /// Read ahead of the scrolling (nobody shows it yet).
        var ahead = false
        init(_ operation: Operation) { self.operation = operation }
    }
    private var works: [String: Work] = [:]
    private var counter = 0

    /// Something asked for; `cancel` when it is not shown any more.
    final class Request {
        fileprivate let stop: () -> Void
        fileprivate init(_ stop: @escaping () -> Void) { self.stop = stop }
        func cancel() { stop() }
    }

    init(limit: Int = CoverStore.limit) {
        cache.totalCostLimit = limit
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
    }

    /// One cover as it is now: another one once its file changed.
    private func key(_ entry: NoteLibrary.Entry) -> String? { entry.cover.map { "\(entry.key)|\($0)" } }

    /// The cover if it is in memory.
    func kept(_ entry: NoteLibrary.Entry) -> UIImage? {
        key(entry).flatMap { cache.object(forKey: $0 as NSString) }
    }

    /// Reads the cover in the background; `done` (main thread) unless cancelled.
    func load(_ entry: NoteLibrary.Entry, done: @escaping (UIImage?) -> Void) -> Request? {
        guard let key = key(entry) else { return nil }
        let work = work(key, entry)
        counter += 1
        let number = counter
        work.wants[number] = done
        return Request { [weak self, weak work] in
            guard let self, let work else { return }
            work.wants[number] = nil
            self.dropIfUnwanted(key, work)
        }
    }

    /// The cells just ahead of the scrolling.
    func prepare(_ entries: [NoteLibrary.Entry]) {
        for entry in entries where kept(entry) == nil {
            if let key = key(entry) { work(key, entry).ahead = true }
        }
    }

    func stopPreparing(_ entries: [NoteLibrary.Entry]) {
        for entry in entries {
            guard let key = key(entry), let work = works[key] else { continue }
            work.ahead = false
            dropIfUnwanted(key, work)
        }
    }

    private func dropIfUnwanted(_ key: String, _ work: Work) {
        guard work.wants.isEmpty, !work.ahead, works[key] === work else { return }
        work.operation.cancel()
        works[key] = nil
    }

    private func work(_ key: String, _ entry: NoteLibrary.Entry) -> Work {
        if let work = works[key] { return work }
        let operation = BlockOperation()
        let work = Work(operation)
        works[key] = work
        let file = entry.thumbnailURL
        operation.addExecutionBlock { [weak operation, weak self] in
            guard operation?.isCancelled == false else { return }
            let image = autoreleasepool { Self.read(file) }
            DispatchQueue.main.async {
                guard let self else { return }
                if let image { self.cache.setObject(image, forKey: key as NSString, cost: Self.cost(image)) }
                guard self.works[key] === work else { return }
                self.works[key] = nil
                work.wants.sorted { $0.key < $1.key }.forEach { $0.value(image) }
            }
        }
        queue.addOperation(operation)
        return work
    }

    private static func cost(_ image: UIImage) -> Int {
        image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
    }

    /// A cover from its file, decoded and no bigger than it is shown (any thread).
    static func read(_ file: URL, side: Int = CoverStore.side) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
