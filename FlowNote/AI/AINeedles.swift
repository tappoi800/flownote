import Foundation

/// Words looked for in much text at once: normalised (`SearchIndex.normalize`), as UTF-8, letter for
/// letter. Which of them are somewhere is a mask, a bit a word (up to 64 words). Never changes: any
/// thread, several at once.
final class AINeedles {
    struct Needle {
        fileprivate let bytes: UnsafeMutablePointer<UInt8>
        fileprivate let count: Int
        /// By the byte at the word's end: how far to go on.
        fileprivate let shift: UnsafeMutablePointer<Int>

        /// Where it is first, from `from` on.
        func find(in text: UnsafeRawBufferPointer, from: Int = 0) -> Int? {
            guard let base = text.baseAddress, from + count <= text.count else { return nil }
            let last = bytes[count - 1]
            var at = from + count - 1
            while at < text.count {
                let byte = base.load(fromByteOffset: at, as: UInt8.self)
                if byte == last, memcmp(base + (at - count + 1), bytes, count - 1) == 0 { return at - count + 1 }
                at += shift[Int(byte)]
            }
            return nil
        }
    }

    let all: [Needle]

    /// `keys`: none empty.
    init(_ keys: [String]) {
        all = keys.prefix(64).map { key in
            let text = Array(key.utf8)
            let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: text.count)
            bytes.initialize(from: text, count: text.count)
            let shift = UnsafeMutablePointer<Int>.allocate(capacity: 256)
            shift.initialize(repeating: text.count, count: 256)
            for index in 0..<(text.count - 1) { shift[Int(text[index])] = text.count - 1 - index }
            return Needle(bytes: bytes, count: text.count, shift: shift)
        }
    }

    deinit {
        for needle in all {
            needle.bytes.deallocate()
            needle.shift.deallocate()
        }
    }

    func mask(_ text: UnsafeRawBufferPointer) -> UInt64 {
        var mask: UInt64 = 0
        var bit: UInt64 = 1
        for needle in all {
            if needle.find(in: text) != nil { mask |= bit }
            bit <<= 1
        }
        return mask
    }

    func mask(_ text: String) -> UInt64 {
        var text = text
        return text.withUTF8 { mask(UnsafeRawBufferPointer($0)) }
    }

    /// Of a text in parts (a byte 1 between them, `LibraryText.text`): the words of the whole, and
    /// the different sets of words that two parts side by side have (a page has up to two parts).
    func masks(inParts whole: String) -> (all: UInt64, pairs: Set<UInt64>) {
        var whole = whole
        return whole.withUTF8 { buffer -> (all: UInt64, pairs: Set<UInt64>) in
            let text = UnsafeRawBufferPointer(buffer)
            let found = mask(text)
            guard found.nonzeroBitCount > 1 else { return (found, found == 0 ? [] : [found]) }
            var cuts: [Int] = []
            for (index, byte) in text.enumerated() where byte == 1 { cuts.append(index) }
            var parts = [UInt64](repeating: 0, count: cuts.count + 1)
            for (number, needle) in all.enumerated() where found & (1 << UInt64(number)) != 0 {
                var from = 0, part = 0
                while let place = needle.find(in: text, from: from) {
                    while part < cuts.count, cuts[part] < place { part += 1 }
                    parts[part] |= 1 << UInt64(number)
                    guard part < cuts.count else { break }
                    from = cuts[part] + 1
                }
            }
            var pairs = Set<UInt64>()
            for index in parts.indices {
                let pair = parts[index] | (index + 1 < parts.count ? parts[index + 1] : 0)
                if pair != 0 { pairs.insert(pair) }
            }
            return (found, pairs)
        }
    }

    /// `body` for 0..<count, several at once; the results in order.
    static func together<T>(_ count: Int, _ body: (Int) -> T) -> [T] {
        guard count > 0 else { return [] }
        var results = [T?](repeating: nil, count: count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let result = autoreleasepool { body(index) }
            lock.lock()
            results[index] = result
            lock.unlock()
        }
        return results.compactMap { $0 }
    }

    /// 0..<count in pieces, a few for each core.
    static func pieces(_ count: Int) -> [Range<Int>] {
        let size = max(1, count / (ProcessInfo.processInfo.activeProcessorCount * 4))
        return stride(from: 0, to: count, by: size).map { $0..<min($0 + size, count) }
    }
}
