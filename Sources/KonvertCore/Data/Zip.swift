import Compression
import Foundation

/// A minimal ZIP container for XLSX: deflate via Apple's Compression framework (COMPRESSION_ZLIB is raw DEFLATE, as
/// ZIP wants it), CRC-32 of our own. No ZIP64, no encryption: a part over 4 GB is refused. General archives go through
/// bsdtar/ditto (`ArchiveConverter`), never through this.
enum CRC32 {
    /// Slicing-by-8 tables, 8 × 256 entries.
    private static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 8 * 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            table[i] = c
        }
        for i in 0..<256 {
            for k in 1..<8 {
                let previous = table[(k - 1) * 256 + i]
                table[k * 256 + i] = (previous >> 8) ^ table[Int(previous & 0xFF)]
            }
        }
        return table
    }()

    static func update(_ crc: UInt32, _ bytes: UnsafeRawBufferPointer) -> UInt32 {
        guard var p = bytes.baseAddress, !bytes.isEmpty else { return crc }
        var c = ~crc
        var n = bytes.count
        table.withUnsafeBufferPointer { t in
            while n >= 8 {
                let one: UInt32 = UInt32(littleEndian: p.loadUnaligned(as: UInt32.self)) ^ c
                let two: UInt32 = UInt32(littleEndian: p.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                let a: UInt32 = t[1792 + Int(one & 0xFF)] ^ t[1536 + Int((one >> 8) & 0xFF)]
                let b: UInt32 = t[1280 + Int((one >> 16) & 0xFF)] ^ t[1024 + Int(one >> 24)]
                let d: UInt32 = t[768 + Int(two & 0xFF)] ^ t[512 + Int((two >> 8) & 0xFF)]
                let e: UInt32 = t[256 + Int((two >> 16) & 0xFF)] ^ t[Int(two >> 24)]
                c = a ^ b ^ d ^ e
                p += 8
                n -= 8
            }
            while n > 0 {
                c = t[Int((c ^ UInt32(p.load(as: UInt8.self))) & 0xFF)] ^ (c >> 8)
                p += 1
                n -= 1
            }
        }
        return ~c
    }

    static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { update(0, $0) }
    }
}

/// Streaming raw DEFLATE (encode or decode) over `compression_stream`.
final class DeflateStream {
    private let stream: UnsafeMutablePointer<compression_stream>
    private let buffer: UnsafeMutablePointer<UInt8>
    private let bufferSize = 1 << 20
    private var finished = false

    init(encode: Bool) throws {
        stream = .allocate(capacity: 1)
        buffer = .allocate(capacity: bufferSize)
        let status = compression_stream_init(stream, encode ? COMPRESSION_STREAM_ENCODE : COMPRESSION_STREAM_DECODE,
                                             COMPRESSION_ZLIB)
        guard status == COMPRESSION_STATUS_OK else {
            stream.deallocate()
            buffer.deallocate()
            throw ConversionError.encodeFailed("deflate stream")
        }
    }

    deinit {
        compression_stream_destroy(stream)
        stream.deallocate()
        buffer.deallocate()
    }

    /// Feeds `input` (all of it) and hands every produced chunk to `output`. With `final`, flushes the end of stream.
    /// Returns true once the stream ended (decode: the deflate data is complete).
    @discardableResult
    func process(_ input: UnsafeRawBufferPointer, final: Bool, output: (UnsafeRawBufferPointer) throws -> Void) throws -> Bool {
        guard !finished else { return true }
        var dummy: UInt8 = 0
        return try withUnsafeMutablePointer(to: &dummy) { dummyPointer in
            stream.pointee.src_ptr = UnsafePointer(input.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? UnsafePointer(dummyPointer))
            stream.pointee.src_size = input.count
            let flags = final ? Int32(bitPattern: COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = bufferSize
                let unread = stream.pointee.src_size
                let status = compression_stream_process(stream, flags)
                let produced = bufferSize - stream.pointee.dst_size
                if produced > 0 { try output(UnsafeRawBufferPointer(start: buffer, count: produced)) }
                switch status {
                case COMPRESSION_STATUS_END:
                    finished = true
                    return true
                case COMPRESSION_STATUS_OK:
                    // No progress at all: truncated data while finalizing, or simply waiting for more input.
                    if produced == 0, stream.pointee.src_size == unread {
                        if final { throw ConversionError.unreadable("truncated deflate data") }
                        return false
                    }
                    // More output pending (the buffer filled up), or more input to consume, or finalizing.
                    if stream.pointee.dst_size == 0 || stream.pointee.src_size > 0 || final { continue }
                    return false
                default:
                    throw ConversionError.encodeFailed("deflate data")
                }
            }
        }
    }
}

/// Writes a ZIP file entry by entry. Each entry is deflated as it streams in; its local header gets the CRC and
/// sizes patched in afterwards (no data descriptors, which some readers dislike).
final class ZipWriter {
    private struct Entry {
        let name: [UInt8]
        let flags: UInt16
        let crc: UInt32
        let compressedSize: UInt32
        let size: UInt32
        let offset: UInt32
    }

    private let handle: FileHandle
    private var offset: UInt64 = 0
    private var entries: [Entry] = []
    private var pending = Data()
    private let dosTime: UInt16
    private let dosDate: UInt16

    init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw ConversionError.encodeFailed(url.lastPathComponent)
        }
        handle = try FileHandle(forWritingTo: url)
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let hour: Int = parts.hour ?? 0, minute: Int = parts.minute ?? 0, second: Int = parts.second ?? 0
        let year: Int = max((parts.year ?? 1980) - 1980, 0), month: Int = parts.month ?? 1, day: Int = parts.day ?? 1
        dosTime = UInt16(truncatingIfNeeded: (hour << 11) | (minute << 5) | (second / 2))
        dosDate = UInt16(truncatingIfNeeded: (year << 9) | (month << 5) | day)
    }

    /// One entry; `body` writes its uncompressed bytes through the sink.
    func addEntry(_ name: String, _ body: (EntrySink) throws -> Void) throws {
        let nameBytes = Array(name.utf8)
        let start = offset
        guard start <= UInt64(UInt32.max) else { throw ConversionError.unsupported("an XLSX over 4 GB") }
        var header = Data()
        header.appendLE(UInt32(0x0403_4B50))
        // Bit 11: the name is UTF-8 (XLSX part names are ASCII; set for completeness).
        let flags: UInt16 = nameBytes.contains { $0 >= 0x80 } ? 0x0800 : 0
        header.appendLE(UInt16(20)) // version needed
        header.appendLE(flags)
        header.appendLE(UInt16(8)) // deflate
        header.appendLE(dosTime)
        header.appendLE(dosDate)
        header.appendLE(UInt32(0)) // crc, patched
        header.appendLE(UInt32(0)) // compressed size, patched
        header.appendLE(UInt32(0)) // size, patched
        header.appendLE(UInt16(nameBytes.count))
        header.appendLE(UInt16(0)) // extra
        header.append(contentsOf: nameBytes)
        try emit(header)

        let sink = try EntrySink(writer: self)
        try body(sink)
        try sink.close()
        guard sink.size <= UInt64(UInt32.max), sink.compressedSize <= UInt64(UInt32.max) else {
            throw ConversionError.unsupported("an XLSX part over 4 GB")
        }
        try flush()
        try handle.seek(toOffset: start + 14)
        var patch = Data()
        patch.appendLE(sink.crc)
        patch.appendLE(UInt32(sink.compressedSize))
        patch.appendLE(UInt32(sink.size))
        try handle.write(contentsOf: patch)
        try handle.seekToEnd()
        entries.append(Entry(name: nameBytes, flags: flags, crc: sink.crc, compressedSize: UInt32(sink.compressedSize),
                             size: UInt32(sink.size), offset: UInt32(start)))
    }

    func add(_ name: String, _ text: String) throws {
        try addEntry(name) { try $0.write(Data(text.utf8)) }
    }

    /// Central directory and end record, then closes the file.
    func finish() throws {
        let directoryStart = offset
        for entry in entries {
            var record = Data()
            record.appendLE(UInt32(0x0201_4B50))
            record.appendLE(UInt16(20)) // made by
            record.appendLE(UInt16(20)) // needed
            record.appendLE(entry.flags)
            record.appendLE(UInt16(8))
            record.appendLE(dosTime)
            record.appendLE(dosDate)
            record.appendLE(entry.crc)
            record.appendLE(entry.compressedSize)
            record.appendLE(entry.size)
            record.appendLE(UInt16(entry.name.count))
            record.appendLE(UInt16(0)) // extra
            record.appendLE(UInt16(0)) // comment
            record.appendLE(UInt16(0)) // disk
            record.appendLE(UInt16(0)) // internal attributes
            record.appendLE(UInt32(0)) // external attributes
            record.appendLE(entry.offset)
            record.append(contentsOf: entry.name)
            try emit(record)
        }
        guard offset <= UInt64(UInt32.max) else { throw ConversionError.unsupported("an XLSX over 4 GB") }
        var end = Data()
        end.appendLE(UInt32(0x0605_4B50))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt32(offset - directoryStart))
        end.appendLE(UInt32(directoryStart))
        end.appendLE(UInt16(0))
        try emit(end)
        try flush()
        try handle.close()
    }

    fileprivate func emit(_ bytes: UnsafeRawBufferPointer) throws {
        pending.append(contentsOf: bytes)
        offset += UInt64(bytes.count)
        if pending.count >= 1 << 20 { try flush() }
    }

    fileprivate func emit(_ data: Data) throws {
        try data.withUnsafeBytes { try emit($0) }
    }

    private func flush() throws {
        guard !pending.isEmpty else { return }
        try handle.write(contentsOf: pending)
        pending.removeAll(keepingCapacity: true)
    }

    /// Takes an entry's uncompressed bytes, counts and checksums them, and deflates them into the file.
    final class EntrySink {
        private let writer: ZipWriter
        private let deflater: DeflateStream
        private(set) var crc: UInt32 = 0
        private(set) var size: UInt64 = 0
        private(set) var compressedSize: UInt64 = 0

        fileprivate init(writer: ZipWriter) throws {
            self.writer = writer
            deflater = try DeflateStream(encode: true)
        }

        func write(_ bytes: UnsafeRawBufferPointer) throws {
            guard !bytes.isEmpty else { return }
            crc = CRC32.update(crc, bytes)
            size += UInt64(bytes.count)
            try deflater.process(bytes, final: false) { chunk in
                compressedSize += UInt64(chunk.count)
                try writer.emit(chunk)
            }
        }

        func write(_ data: Data) throws {
            try data.withUnsafeBytes { try write($0) }
        }

        func write(_ bytes: [UInt8]) throws {
            try bytes.withUnsafeBytes { try write($0) }
        }

        fileprivate func close() throws {
            try deflater.process(UnsafeRawBufferPointer(start: nil, count: 0), final: true) { chunk in
                compressedSize += UInt64(chunk.count)
                try writer.emit(chunk)
            }
        }
    }
}

/// Reads entries of a ZIP file (stored or deflated), for XLSX. The file is memory-mapped.
struct ZipReader {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let size: Int
        let localHeaderOffset: Int
    }

    let data: Data
    let entries: [String: Entry]

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        self.data = data
        let unreadable = ConversionError.unreadable(url.lastPathComponent)
        guard data.count >= 22 else { throw unreadable }
        // End of central directory: the last 22 bytes, or earlier when there is a comment (≤ 64 KB).
        var end = -1
        var i = data.count - 22
        let lowest = max(0, data.count - 22 - 65_535)
        while i >= lowest {
            if data.u32(at: i) == 0x0605_4B50 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw unreadable }
        let count = Int(data.u16(at: end + 10))
        var position = Int(data.u32(at: end + 16))
        guard count != 0xFFFF, position != 0xFFFF_FFFF else { throw ConversionError.unsupported("ZIP64 spreadsheets") }
        var entries: [String: Entry] = [:]
        for _ in 0..<count {
            guard position + 46 <= data.count, data.u32(at: position) == 0x0201_4B50 else { throw unreadable }
            let method = data.u16(at: position + 10)
            let compressed = Int(data.u32(at: position + 20))
            let size = Int(data.u32(at: position + 24))
            let nameLength = Int(data.u16(at: position + 28))
            let extraLength = Int(data.u16(at: position + 30))
            let commentLength = Int(data.u16(at: position + 32))
            let local = Int(data.u32(at: position + 42))
            guard position + 46 + nameLength <= data.count else { throw unreadable }
            let name = String(decoding: data[(data.startIndex + position + 46)..<(data.startIndex + position + 46 + nameLength)],
                              as: UTF8.self)
            entries[name] = Entry(name: name, method: method, compressedSize: compressed, size: size, localHeaderOffset: local)
            position += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
    }

    /// The entry's uncompressed bytes. Refuses parts that would inflate beyond `limit`.
    func read(_ name: String, limit: Int = 2_000_000_000) throws -> Data? {
        guard let entry = entries[name] ?? entries.first(where: { $0.key.lowercased() == name.lowercased() })?.value else {
            return nil
        }
        let unreadable = ConversionError.unreadable(name)
        let local = entry.localHeaderOffset
        guard local + 30 <= data.count, data.u32(at: local) == 0x0403_4B50 else { throw unreadable }
        let start = local + 30 + Int(data.u16(at: local + 26)) + Int(data.u16(at: local + 28))
        guard start + entry.compressedSize <= data.count else { throw unreadable }
        let compressed = data[(data.startIndex + start)..<(data.startIndex + start + entry.compressedSize)]
        switch entry.method {
        case 0:
            guard compressed.count <= limit else { throw ConversionError.unsupported("a spreadsheet part over \(limit) bytes") }
            return Data(compressed)
        case 8:
            var output = Data()
            output.reserveCapacity(min(entry.size, limit))
            let inflater = try DeflateStream(encode: false)
            _ = try compressed.withUnsafeBytes { input in
                try inflater.process(input, final: true) { chunk in
                    guard output.count + chunk.count <= limit else {
                        throw ConversionError.unsupported("a spreadsheet part over \(limit) bytes")
                    }
                    output.append(contentsOf: chunk)
                }
            }
            return output
        default:
            throw ConversionError.unsupported("ZIP compression method \(entry.method)")
        }
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func u16(at offset: Int) -> UInt16 {
        let i = startIndex + offset
        return UInt16(self[i]) | UInt16(self[i + 1]) << 8
    }

    func u32(at offset: Int) -> UInt32 {
        let i = startIndex + offset
        return UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
}
