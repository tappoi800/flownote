import Compression
import Foundation

/// The records of a zip. Within 4 GB and 65,534 files: the plain form. A number that does not fit
/// its field goes in the Zip64 form (its field full, the number beside it), as `Zip.index` reads.
extension Zip {
    /// From these on a number does not fit (tests lower them).
    struct Limits {
        var size: UInt64 = 0xffff_ffff
        var count = 0xffff
    }

    struct Record {
        let name: Data
        let method: UInt16
        let crc: UInt32
        let compressed: UInt64
        let size: UInt64
        /// Where its local header starts.
        let offset: UInt64
    }

    private static func field(_ value: UInt64, _ limits: Limits) -> Data {
        le32(value >= limits.size ? 0xffff_ffff : UInt32(value))
    }

    /// The header before a file's bytes. Its length depends on the name and the size only (the
    /// file's bytes are never more than its size: else it is stored).
    static func localHeader(_ record: Record, _ limits: Limits) -> Data {
        let big = record.size >= limits.size
        var out = le32(0x0403_4b50)
        out.append(le16(big ? 45 : 20)); out.append(le16(0x0800)); out.append(le16(record.method))
        out.append(le16(0)); out.append(le16(0x21))  // time, date (1980-01-01): reproducible
        out.append(le32(record.crc))
        out.append(le32(big ? 0xffff_ffff : UInt32(record.compressed)))
        out.append(le32(big ? 0xffff_ffff : UInt32(record.size)))
        out.append(le16(UInt16(truncatingIfNeeded: record.name.count))); out.append(le16(big ? 20 : 0))
        out.append(record.name)
        if big {
            out.append(le16(1)); out.append(le16(16))
            out.append(le64(record.size)); out.append(le64(record.compressed))
        }
        return out
    }

    /// The file's entry in the table of contents.
    static func centralHeader(_ record: Record, _ limits: Limits) -> Data {
        let beyond = [record.size, record.compressed, record.offset].filter { $0 >= limits.size }
        var out = le32(0x0201_4b50)
        let version: UInt16 = beyond.isEmpty ? 20 : 45
        out.append(le16(version)); out.append(le16(version)); out.append(le16(0x0800)); out.append(le16(record.method))
        out.append(le16(0)); out.append(le16(0x21))
        out.append(le32(record.crc)); out.append(field(record.compressed, limits)); out.append(field(record.size, limits))
        out.append(le16(UInt16(truncatingIfNeeded: record.name.count)))
        out.append(le16(beyond.isEmpty ? 0 : UInt16(4 + 8 * beyond.count))); out.append(le16(0))
        out.append(le16(0)); out.append(le16(0)); out.append(le32(0))
        out.append(field(record.offset, limits))
        out.append(record.name)
        if !beyond.isEmpty {
            out.append(le16(1)); out.append(le16(UInt16(8 * beyond.count)))
            for value in beyond { out.append(le64(value)) }
        }
        return out
    }

    /// What ends the zip, after the table of contents (`size` bytes from `offset`).
    static func endRecords(count: Int, size: UInt64, offset: UInt64, _ limits: Limits) -> Data {
        var out = Data()
        let big = count >= limits.count || size >= limits.size || offset >= limits.size
        if big {
            out.append(le32(0x0606_4b50)); out.append(le64(44))
            out.append(le16(45)); out.append(le16(45)); out.append(le32(0)); out.append(le32(0))
            out.append(le64(UInt64(count))); out.append(le64(UInt64(count)))
            out.append(le64(size)); out.append(le64(offset))
            // Where the record above is.
            out.append(le32(0x0706_4b50)); out.append(le32(0)); out.append(le64(offset + size)); out.append(le32(1))
        }
        let files: UInt16 = big ? 0xffff : UInt16(count)
        out.append(le32(0x0605_4b50))
        out.append(le16(0)); out.append(le16(0))
        out.append(le16(files)); out.append(le16(files))
        out.append(le32(big ? 0xffff_ffff : UInt32(size))); out.append(le32(big ? 0xffff_ffff : UInt32(offset)))
        out.append(le16(0))
        return out
    }
}

/// Writes a zip straight into a file, one entry after another, each read a piece at a time:
/// whatever its size, little of it is in memory.
final class ZipWriter {
    private let handle: FileHandle
    private let limits: Zip.Limits
    /// Called as bytes of the entries are taken in (how many just now); throws to stop.
    private let step: (Int) throws -> Void
    private var position: UInt64 = 0
    private var central = Data()
    private var count = 0

    private static let piece = 1 << 20
    /// Up to this size a file is packed in one go.
    private let small: UInt64

    init(_ file: URL, limits: Zip.Limits = Zip.Limits(), small: UInt64 = 8 << 20,
         step: @escaping (Int) throws -> Void = { _ in }) throws {
        self.limits = limits
        self.small = small
        self.step = step
        try Data().write(to: file)
        handle = try FileHandle(forWritingTo: file)
    }

    deinit { try? handle.close() }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        position += UInt64(data.count)
    }

    private func listed(_ record: Zip.Record) {
        central.append(Zip.centralHeader(record, limits))
        count += 1
    }

    func add(_ data: Data, path: String, compress: Bool = true) throws {
        try step(0)
        let (record, body) = Zip.pack(data, path: path, compress: compress, offset: position)
        try write(Zip.localHeader(record, limits))
        try write(body)
        listed(record)
        try step(data.count)
    }

    /// `compress` false: stored as it is (a file already compressed).
    func add(contentsOf file: URL, path: String, compress: Bool = true) throws {
        try step(0)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 0)
        if size <= small {
            return try autoreleasepool { try add(try input.readToEnd() ?? Data(), path: path, compress: compress) }
        }
        let start = position, name = Data(path.utf8)
        // The header's place first; its numbers are known at the end.
        try write(Zip.localHeader(Zip.Record(name: name, method: 0, crc: 0, compressed: 0, size: size, offset: start), limits))
        let body = position
        var told: UInt64 = 0
        var method: UInt16 = 8
        var crc: UInt32?
        if compress { crc = try deflate(input, size: size, told: &told) }
        if crc == nil {
            // It does not get smaller: as it is.
            method = 0
            try handle.truncate(atOffset: body)
            try handle.seek(toOffset: body)
            position = body
            try input.seek(toOffset: 0)
            crc = try copy(input, size: size, told: &told)
        }
        let end = position
        let record = Zip.Record(name: name, method: method, crc: crc ?? 0, compressed: end - body, size: size, offset: start)
        try handle.seek(toOffset: start)
        try handle.write(contentsOf: Zip.localHeader(record, limits))
        try handle.seek(toOffset: end)
        listed(record)
    }

    /// The table of contents: the zip is whole.
    func finish() throws {
        let offset = position
        try write(central)
        try write(Zip.endRecords(count: count, size: UInt64(central.count), offset: offset, limits))
        try handle.close()
    }

    private static let changed = NoteFileError.io("書き出している間に、ファイルが変わりました。もう一度お試しください")

    /// Tells of the bytes read up to `taken` (once each, though a file may be read twice).
    private func tell(_ taken: UInt64, _ told: inout UInt64) throws {
        let new = taken > told ? taken - told : 0
        told += new
        try step(Int(new))
    }

    private func copy(_ input: FileHandle, size: UInt64, told: inout UInt64) throws -> UInt32 {
        var crc = Zip.CRC()
        var taken: UInt64 = 0
        while taken < size {
            let read = try autoreleasepool { () throws -> Int in
                let data = try input.read(upToCount: Self.piece) ?? Data()
                crc.add(data)
                try write(data)
                return data.count
            }
            guard read > 0 else { throw Self.changed }
            taken += UInt64(read)
            try tell(taken, &told)
        }
        guard taken == size else { throw Self.changed }
        return crc.value
    }

    /// Raw deflate; nil when the file does not get smaller (told early for one that is already
    /// compressed).
    private func deflate(_ input: FileHandle, size: UInt64, told: inout UInt64) throws -> UInt32? {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        let room = Self.piece
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
        defer { out.deallocate() }
        var crc = Zip.CRC()
        var taken: UInt64 = 0, made: UInt64 = 0
        var ended = false
        while !ended {
            let read = try autoreleasepool { () throws -> Int in
                let data = try input.read(upToCount: room) ?? Data()
                crc.add(data)
                let last = data.isEmpty
                let flags = last ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws -> Void in
                    stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(out)
                    stream.pointee.src_size = raw.count
                    while true {
                        stream.pointee.dst_ptr = out
                        stream.pointee.dst_size = room
                        let status = compression_stream_process(stream, flags)
                        guard status != COMPRESSION_STATUS_ERROR else { throw NoteFileError.io("zipを作れません") }
                        let count = room - stream.pointee.dst_size
                        if count > 0 {
                            try write(Data(bytes: out, count: count))
                            made += UInt64(count)
                        }
                        if status == COMPRESSION_STATUS_END {
                            ended = true
                            return
                        }
                        // All taken in and nothing more to give: the next piece.
                        if !last, stream.pointee.src_size == 0, count < room { return }
                    }
                }
                return data.count
            }
            taken += UInt64(read)
            try tell(taken, &told)
            if made >= size || (taken >= 8 << 20 && made > taken / 100 * 99) { return nil }
        }
        guard taken == size else { throw Self.changed }
        return crc.value
    }
}
