import Darwin
import Foundation
import os

/// Extracts any archive the system's bsdtar reads (ZIP, 7z, TAR + gz/bz2/xz, RAR) without letting bsdtar write to disk:
/// bsdtar only re-encodes the archive as a pax stream on stdout (`tar -c -f - @archive`), and `TarStreamWriter` creates
/// every file itself, behind four guards. Any violation stops the extraction and throws; the caller's work folder (and
/// whatever was written into it) is deleted by the engine, so nothing half-extracted ever reaches the user.
///  1. Path traversal: an entry with a `..` component.
///  2. Absolute paths: an entry starting with `/`.
///  3. Symlink escape: a symlink that is absolute or resolves outside the folder (also through other links), a hard
///     link to outside, a file written through a link.
///  4. Expansion cap: more bytes than `limit` in total (counted as written, so lying headers don't help), or more than
///     `maxEntries` entries.
/// Skipped: Finder metadata (`__MACOSX/`, `._*`), device files and FIFOs.
enum SafeExtraction {
    static let maxEntries = 1_000_000

    /// Locale for bsdtar: without a UTF-8 locale it can't translate non-ASCII names (umlauts) between formats.
    static let environment = ["LC_ALL": "en_US.UTF-8"]

    static func extract(_ archive: URL, into root: URL, limit: Int64, tar: String = ArchiveConverter.tarPath) async throws {
        let stderrFile = root.deletingLastPathComponent().appendingPathComponent("tar-\(UUID().uuidString.prefix(8)).log")
        FileManager.default.createFile(atPath: stderrFile.path, contents: nil)
        let stderr = try FileHandle(forWritingTo: stderrFile)
        defer { try? stderr.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: tar)
        // -P: keep names exactly as stored (bsdtar would quietly strip a leading "/"), so the guards see them.
        process.arguments = ["-c", "-P", "-f", "-", "--format", "pax", "--no-mac-metadata", "--no-xattrs", "--no-acls",
                             "--no-fflags", "@" + archive.path]
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardError = stderr
        let pipe = Pipe()
        process.standardOutput = pipe
        let name = archive.lastPathComponent
        let state = ProcessBox(process)
        // Not waitUntilExit(): on a worker thread without a run loop it spins, and a few of those starve the machine.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                do {
                    guard try state.start() else { throw CancellationError() }
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let reader = pipe.fileHandleForReading
                    var failure: (any Error)?
                    do {
                        let writer = try TarStreamWriter(root: root, limit: limit, archiveName: name)
                        try writer.run(reading: reader.fileDescriptor)
                    } catch {
                        failure = error
                        state.stop()
                    }
                    try? reader.close()
                    exited.wait()
                    if state.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if let failure, !(failure is TarStreamWriter.Truncated) {
                        continuation.resume(throwing: failure)
                    } else if process.terminationStatus != 0 || process.terminationReason == .uncaughtSignal {
                        let log = (try? String(contentsOf: stderrFile, encoding: .utf8)) ?? ""
                        continuation.resume(throwing: Self.tarError(log, file: name))
                    } else if failure != nil {
                        continuation.resume(throwing: ConversionError.unreadable(name))
                    } else {
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    /// bsdtar only reads here (this code writes), so its failures are about the archive: encrypted or unreadable.
    static func tarError(_ log: String, file: String) -> ConversionError {
        let lower = log.lowercased()
        if lower.contains("encrypt") || lower.contains("passphrase") || lower.contains("password") {
            return .unsupported("password-protected \(file)")
        }
        log.split(separator: "\n").suffix(3).forEach { Self.log.notice("tar: \($0, privacy: .public)") }
        return .unreadable(file)
    }

    private static let log = Logger(subsystem: "online.jonasjancke.konvert", category: "convert")

    /// The process, shared between the reader thread and the task's cancellation handler.
    private final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var cancelled = false

        init(_ process: Process) {
            self.process = process
        }

        var isCancelled: Bool { lock.withLock { cancelled } }

        /// Launches unless the task was cancelled first.
        func start() throws -> Bool {
            try lock.withLock {
                guard !cancelled else { return false }
                try process.run()
                return true
            }
        }

        func stop() {
            lock.withLock { Self.terminate(process) }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                Self.terminate(process)
            }
        }

        /// SIGTERM, SIGKILL 2 s later if bsdtar is still there.
        private static func terminate(_ process: Process) {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
}

/// Reads a pax/ustar stream from a file descriptor and creates its entries under `root`, enforcing the guards of
/// `SafeExtraction`. Blocking; run it off the cooperative pool.
final class TarStreamWriter {
    /// The stream ended early (bsdtar failed or was stopped); bsdtar's own error explains why.
    struct Truncated: Error {}

    let root: URL
    let limit: Int64
    let archiveName: String
    private(set) var written: Int64 = 0
    private var entries = 0
    /// Relative paths (components joined by "/") of the symlinks created, checked once everything is in place.
    private var symlinks: [String: String] = [:]
    /// Directories created, with the mode and time from the archive, applied at the end (deepest first).
    private var directoryAttributes: [(path: String, mode: mode_t, mtime: Double?)] = []
    private var knownDirectories = Set<String>()

    private var reader: BlockReader!

    init(root: URL, limit: Int64, archiveName: String) throws {
        self.root = root
        self.limit = limit
        self.archiveName = archiveName
        knownDirectories.insert("")
    }

    private func unsafe(_ reason: String) -> ConversionError {
        .unsafeArchive(file: archiveName, reason: reason)
    }

    func run(reading fd: Int32) throws {
        reader = BlockReader(fd: fd)
        defer { reader = nil }
        var pax: [String: String] = [:]
        var longName: String?
        var longLink: String?
        var header = [UInt8](repeating: 0, count: 512)
        while true {
            guard try reader.read(into: &header) else { throw Truncated() }
            if header.allSatisfy({ $0 == 0 }) { break } // end of archive
            guard Self.checksumMatches(header) else { throw ConversionError.unreadable(archiveName) }
            let type = header[156]
            var size = Self.number(header[124..<136])
            switch type {
            case UInt8(ascii: "x"):
                pax = Self.parsePax(try reader.readData(size))
                try reader.skip(Self.padding(size))
                continue
            case UInt8(ascii: "g"):
                try reader.skip(size + Self.padding(size))
                continue
            case UInt8(ascii: "L"):
                longName = Self.cString(try reader.readData(size)[...])
                try reader.skip(Self.padding(size))
                continue
            case UInt8(ascii: "K"):
                longLink = Self.cString(try reader.readData(size)[...])
                try reader.skip(Self.padding(size))
                continue
            default:
                break
            }
            var path = Self.cString(header[0..<100])
            let prefix = Self.cString(header[345..<500])
            if !prefix.isEmpty, header[257..<262].elementsEqual("ustar".utf8) { path = prefix + "/" + path }
            path = pax["path"] ?? longName ?? path
            let link = pax["linkpath"] ?? longLink ?? Self.cString(header[157..<257])
            if let paxSize = pax["size"].flatMap(Int64.init) { size = paxSize }
            let mode = mode_t(Self.number(header[100..<108]) & 0o7777)
            let mtime = pax["mtime"].flatMap(Double.init) ?? Double(Self.number(header[136..<148]))
            pax = [:]
            longName = nil
            longLink = nil

            entries += 1
            guard entries <= SafeExtraction.maxEntries else {
                throw unsafe("more than \(SafeExtraction.maxEntries.formatted()) entries")
            }
            let components = try safeComponents(path)
            guard !components.isEmpty, !Self.isFinderMetadata(components) else {
                try reader.skip(size + Self.padding(size))
                continue
            }
            switch type {
            case UInt8(ascii: "0"), 0, UInt8(ascii: "7"):
                try writeFile(components, size: size, mode: mode, mtime: mtime)
            case UInt8(ascii: "5"):
                try makeDirectory(components, mode: mode, mtime: mtime)
                try reader.skip(size + Self.padding(size))
            case UInt8(ascii: "2"):
                try makeSymlink(components, target: link)
                try reader.skip(size + Self.padding(size))
            case UInt8(ascii: "1"):
                try makeHardLink(components, target: link)
                try reader.skip(size + Self.padding(size))
            default: // devices, FIFOs, unknown: nothing to create
                try reader.skip(size + Self.padding(size))
            }
        }
        // bsdtar pads the stream to its record size; read it to the end so it exits normally.
        try reader.drain()
        try checkSymlinks()
        for directory in directoryAttributes.sorted(by: { $0.path.count > $1.path.count }) {
            chmod(directory.path, directory.mode | 0o700)
            if let mtime = directory.mtime { Self.setTime(path: directory.path, mtime) }
        }
    }

    // MARK: guards

    /// Guards 1 and 2: the entry's path as components below the root.
    func safeComponents(_ path: String) throws -> [String] {
        if path.hasPrefix("/") { throw unsafe("absolute path \(path)") }
        let components = path.split(separator: "/").map(String.init).filter { $0 != "." }
        if components.contains("..") { throw unsafe("path \(path) points outside the folder") }
        return components
    }

    static func isFinderMetadata(_ components: [String]) -> Bool {
        components.first == "__MACOSX" || components.last?.hasPrefix("._") == true
    }

    private func fullPath(_ components: some Collection<String>) -> String {
        components.isEmpty ? root.path : root.path + "/" + components.joined(separator: "/")
    }

    /// Creates the folders above an entry. A component that is a symlink (or a file) stops the extraction: writing
    /// through it could land anywhere (guard 3).
    private func ensureDirectory(_ components: ArraySlice<String>) throws {
        var relative = ""
        for component in components {
            relative = relative.isEmpty ? component : relative + "/" + component
            if knownDirectories.contains(relative) { continue }
            let path = root.path + "/" + relative
            var info = stat()
            if lstat(path, &info) == 0 {
                if info.st_mode & S_IFMT == S_IFLNK { throw unsafe("\(relative) is a link, and an entry goes through it") }
                guard info.st_mode & S_IFMT == S_IFDIR else { throw ConversionError.unreadable(archiveName) }
            } else if mkdir(path, 0o755) != 0 {
                throw ConversionError.encodeFailed(relative)
            }
            knownDirectories.insert(relative)
        }
    }

    private func makeDirectory(_ components: [String], mode: mode_t, mtime: Double) throws {
        try ensureDirectory(components[...])
        directoryAttributes.append((fullPath(components), mode, mtime))
    }

    private func writeFile(_ components: [String], size: Int64, mode: mode_t, mtime: Double) throws {
        try ensureDirectory(components.dropLast())
        let path = fullPath(components)
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            if errno == ELOOP { throw unsafe("\(components.joined(separator: "/")) is a link, and an entry writes through it") }
            throw ConversionError.encodeFailed(components.joined(separator: "/"))
        }
        defer { close(fd) }
        try reader.copy(size) { chunk in
            written += Int64(chunk.count)
            guard written <= limit else {
                throw unsafe("it expands to more than \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) (zip bomb guard)")
            }
            var offset = 0
            while offset < chunk.count {
                let result = Darwin.write(fd, chunk.baseAddress! + offset, chunk.count - offset)
                guard result > 0 else { throw ConversionError.encodeFailed(components.joined(separator: "/")) }
                offset += result
            }
        }
        try reader.skip(Self.padding(size))
        fchmod(fd, (mode & 0o777) | 0o600)
        var times = [Self.timeSpec(mtime), Self.timeSpec(mtime)]
        futimens(fd, &times)
    }

    /// Guard 3 for links: no absolute target, and the target, walked from the link's folder, never leaves the root.
    private func makeSymlink(_ components: [String], target: String) throws {
        let relative = components.joined(separator: "/")
        guard !target.isEmpty, !target.hasPrefix("/") else { throw unsafe("link \(relative) points to \(target)") }
        try resolve(target, from: Array(components.dropLast()), link: relative)
        try ensureDirectory(components.dropLast())
        guard symlink(target, fullPath(components)) == 0 else { throw ConversionError.encodeFailed(relative) }
        symlinks[relative] = target
    }

    /// Hard links name their target by its path in the archive: it must be a regular file already extracted.
    private func makeHardLink(_ components: [String], target: String) throws {
        let relative = components.joined(separator: "/")
        let targetComponents: [String]
        do { targetComponents = try safeComponents(target) } catch { throw unsafe("hard link \(relative) points to \(target)") }
        guard !targetComponents.isEmpty else { throw unsafe("hard link \(relative) points to \(target)") }
        // No component of the target may be a link (it would resolve somewhere else).
        var walked = ""
        for component in targetComponents {
            walked = walked.isEmpty ? component : walked + "/" + component
            var info = stat()
            guard lstat(root.path + "/" + walked, &info) == 0 else { throw unsafe("hard link \(relative) points to a missing \(target)") }
            if info.st_mode & S_IFMT == S_IFLNK { throw unsafe("hard link \(relative) goes through a link") }
        }
        try ensureDirectory(components.dropLast())
        guard link(fullPath(targetComponents), fullPath(components)) == 0 else { throw ConversionError.encodeFailed(relative) }
    }

    /// Walks `target` lexically from `directory` (components below the root). Throws when it climbs above the root.
    /// A first check when the link is created; `checkSymlinks` then follows the links that are in place.
    private func resolve(_ target: String, from directory: [String], link: String) throws {
        var resolved = directory
        for part in target.split(separator: "/") where part != "." {
            if part == ".." {
                guard !resolved.isEmpty else { throw unsafe("link \(link) points outside the folder (\(target))") }
                resolved.removeLast()
            } else {
                resolved.append(String(part))
            }
        }
    }

    /// Once all entries are in: resolves every link the way the system will, following the links it passes through
    /// (a framework's `App -> Versions/Current/App` is fine), and refuses any that end up outside the folder. Checked on
    /// disk, so case-insensitive names and Unicode normalization can't hide a link. A chain like `d/l1 -> ..` plus
    /// `l2 -> d/l1/..` climbs out although each link looks fine alone; this catches it.
    private func checkSymlinks() throws {
        for (relative, target) in symlinks {
            var stack = Array(relative.split(separator: "/").dropLast().map(String.init))
            var pending = target.split(separator: "/").map(String.init)
            var hops = 0
            while !pending.isEmpty {
                let part = pending.removeFirst()
                if part == "." || part.isEmpty { continue }
                if part == ".." {
                    guard !stack.isEmpty else { throw unsafe("link \(relative) points outside the folder (\(target))") }
                    stack.removeLast()
                    continue
                }
                let candidate = stack + [part]
                let path = fullPath(candidate)
                var info = stat()
                guard !pending.isEmpty, lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else {
                    stack = candidate // a folder, a missing name (the system stops there), or the last hop
                    continue
                }
                hops += 1
                guard hops <= 32, let next = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
                    throw unsafe("link \(relative) loops (\(target))")
                }
                if next.hasPrefix("/") { throw unsafe("link \(relative) points outside the folder (\(target))") }
                pending = next.split(separator: "/").map(String.init) + pending
            }
        }
    }

    // MARK: stream parsing

    static func padding(_ size: Int64) -> Int64 { (512 - size % 512) % 512 }

    static func checksumMatches(_ header: [UInt8]) -> Bool {
        let stored = number(header[148..<156])
        var unsigned: Int64 = 0
        var signed: Int64 = 0
        for (index, byte) in header.enumerated() {
            let value = (148..<156).contains(index) ? UInt8(ascii: " ") : byte
            unsigned += Int64(value)
            signed += Int64(Int8(bitPattern: value))
        }
        return stored == unsigned || stored == signed
    }

    /// Octal, or base-256 when the first byte has its high bit set.
    static func number(_ field: ArraySlice<UInt8>) -> Int64 {
        guard let first = field.first else { return 0 }
        if first & 0x80 != 0 {
            var value: Int64 = Int64(first & 0x3F)
            for byte in field.dropFirst() { value = value << 8 | Int64(byte) }
            return value
        }
        var value: Int64 = 0
        for byte in field {
            guard byte >= 48, byte <= 55 else {
                if byte == 0 || byte == 32 { if value > 0 { break } else { continue } }
                break
            }
            value = value * 8 + Int64(byte - 48)
        }
        return value
    }

    static func cString(_ field: ArraySlice<UInt8>) -> String {
        let end = field.firstIndex(of: 0) ?? field.endIndex
        return String(decoding: field[field.startIndex..<end], as: UTF8.self)
    }

    /// "27 path=Daten/Grüße.txt\n" records.
    static func parsePax(_ data: [UInt8]) -> [String: String] {
        var result: [String: String] = [:]
        var i = 0
        while i < data.count {
            guard let space = data[i...].firstIndex(of: 32),
                  let length = Int(String(decoding: data[i..<space], as: UTF8.self)), length > 0, i + length <= data.count
            else { break }
            let record = data[(space + 1)..<(i + length)]
            if let equals = record.firstIndex(of: UInt8(ascii: "=")) {
                let key = String(decoding: record[record.startIndex..<equals], as: UTF8.self)
                var value = record[(equals + 1)...]
                if value.last == 10 { value = value.dropLast() }
                result[key] = String(decoding: value, as: UTF8.self)
            }
            i += length
        }
        return result
    }

    /// Whole seconds. A time that fits no Int (an archive can claim 2^63 - 1, which rounds up as a Double) would trap in
    /// `Int(_:)` and take the app down; such a file gets 1970 instead.
    static func timeSpec(_ mtime: Double) -> timespec {
        timespec(tv_sec: Int(exactly: mtime.rounded(.towardZero)) ?? 0, tv_nsec: 0)
    }

    static func setTime(path: String, _ mtime: Double) {
        var times = [timeSpec(mtime), timeSpec(mtime)]
        utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW)
    }

    /// Buffered blocking reads from the pipe.
    final class BlockReader {
        let fd: Int32
        private let buffer: UnsafeMutableRawBufferPointer
        private var start = 0
        private var end = 0
        private var eof = false

        init(fd: Int32) {
            self.fd = fd
            buffer = .allocate(byteCount: 1 << 20, alignment: 16)
        }

        deinit { buffer.deallocate() }

        private func fill() throws {
            if start == end { start = 0; end = 0 }
            guard !eof, end < buffer.count else { return }
            while true {
                let count = Darwin.read(fd, buffer.baseAddress! + end, buffer.count - end)
                if count > 0 { end += count; return }
                if count == 0 { eof = true; return }
                if errno == EINTR { continue }
                throw TarStreamWriter.Truncated()
            }
        }

        /// Fills `block` completely; false at a clean end of stream.
        func read(into block: inout [UInt8]) throws -> Bool {
            var filled = 0
            while filled < block.count {
                if start == end {
                    try fill()
                    if start == end { if filled == 0 { return false } else { throw TarStreamWriter.Truncated() } }
                }
                let take = min(block.count - filled, end - start)
                block.withUnsafeMutableBytes { target in
                    target.baseAddress!.advanced(by: filled).copyMemory(from: buffer.baseAddress! + start, byteCount: take)
                }
                filled += take
                start += take
            }
            return true
        }

        func readData(_ count: Int64) throws -> [UInt8] {
            guard count >= 0, count < 64 << 20 else { throw TarStreamWriter.Truncated() } // pax headers are small
            var data = [UInt8](repeating: 0, count: Int(count))
            if count > 0, try !read(into: &data) { throw TarStreamWriter.Truncated() }
            return data
        }

        /// Hands `count` bytes to `body` in chunks, straight from the buffer.
        func copy(_ count: Int64, _ body: (UnsafeRawBufferPointer) throws -> Void) throws {
            var remaining = count
            while remaining > 0 {
                if start == end {
                    try fill()
                    if start == end { throw TarStreamWriter.Truncated() }
                }
                let take = Int(min(remaining, Int64(end - start)))
                try body(UnsafeRawBufferPointer(start: buffer.baseAddress! + start, count: take))
                start += take
                remaining -= Int64(take)
            }
        }

        func skip(_ count: Int64) throws {
            try copy(count) { _ in }
        }

        func drain() throws {
            while true {
                start = end
                try fill()
                if start == end { return }
            }
        }
    }
}
