import Darwin
import Foundation

/// The history file, `~/Library/Application Support/Konvert/history.jsonl`: one JSON object per line, only ever
/// appended to. Each entry of a run is a `{"type":"run","entry":{…}}` line; Undo appends
/// `{"type":"undone","ids":[…],"time":…}`. Capped and rotated: once the file holds more than twice `maxEntries` lines
/// or more than `maxBytes`, it's rewritten (a temp file, then an atomic rename) with the newest `maxEntries` entries
/// (at most half of `maxBytes`), their undo marks folded in. It stays on this Mac; nothing but Konvert reads it.
public actor HistoryLog {
    public static let defaultMaxEntries = 200
    public static let defaultMaxBytes = 2_000_000

    /// Where the app keeps it. Only the app writes history: not `konvert-cli`, not its isolated children, not tests.
    public static var defaultFile: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Konvert", isDirectory: true).appendingPathComponent("history.jsonl")
    }

    public nonisolated let file: URL
    let maxEntries: Int
    let maxBytes: Int

    private var entries: [HistoryEntry] = []
    private var loaded = false
    private var lines = 0
    private var bytes = 0
    /// False after a write that was cut short (a crash): the next line starts on a new line.
    private var endsWithNewline = true
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private struct Line: Codable {
        var type: String
        var entry: HistoryEntry?
        var ids: [UUID]?
        var time: Date?
    }

    public init(file: URL, maxEntries: Int = HistoryLog.defaultMaxEntries, maxBytes: Int = HistoryLog.defaultMaxBytes) {
        self.file = file
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = maxBytes
    }

    /// The newest `maxEntries` entries, oldest first. Lines that don't parse (a write cut short, a newer format) are
    /// skipped. Reads the file once; later calls return what this log holds.
    public func load() -> [HistoryEntry] {
        guard !loaded else { return entries }
        loaded = true
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return entries }
        bytes = data.count
        endsWithNewline = data.last == UInt8(ascii: "\n")
        var all: [HistoryEntry] = []
        var undone: [UUID: Date] = [:]
        for raw in data.split(separator: UInt8(ascii: "\n")) where !raw.isEmpty {
            lines += 1
            guard let line = try? decoder.decode(Line.self, from: Data(raw)) else { continue }
            switch line.type {
            case "run":
                if let entry = line.entry { all.append(entry) }
            case "undone":
                for id in line.ids ?? [] { undone[id] = line.time ?? Date() }
            default:
                continue
            }
        }
        entries = all.suffix(maxEntries).map { entry in
            var entry = entry
            entry.undone = entry.undone ?? undone[entry.id]
            return entry
        }
        if needsCompaction { try? compact() }
        return entries
    }

    /// Appends a run's entries; returns the newest `maxEntries`, oldest first.
    @discardableResult
    public func append(_ new: [HistoryEntry]) throws -> [HistoryEntry] {
        _ = load()
        guard !new.isEmpty else { return entries }
        entries = Array((entries + new).suffix(maxEntries))
        try write(new.map { try encoder.encode(Line(type: "run", entry: $0)) })
        if needsCompaction { try compact() }
        return entries
    }

    /// Records that Undo moved these entries' outputs to the Trash.
    @discardableResult
    public func markUndone(_ ids: [UUID], at time: Date = Date()) throws -> [HistoryEntry] {
        _ = load()
        let ids = Set(ids)
        let marked = entries.filter { ids.contains($0.id) && $0.undone == nil }.map(\.id)
        guard !marked.isEmpty else { return entries }
        entries = entries.map { entry in
            var entry = entry
            if ids.contains(entry.id) { entry.undone = entry.undone ?? time }
            return entry
        }
        try write([encoder.encode(Line(type: "undone", ids: marked, time: time))])
        if needsCompaction { try compact() }
        return entries
    }

    /// "Clear history" (and turning the history off): empties the file.
    public func clear() throws {
        loaded = true
        entries = []
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try Data().write(to: file) // in place: the file keeps its permissions
        lines = 0
        bytes = 0
        endsWithNewline = true
    }

    private var needsCompaction: Bool { lines > 2 * maxEntries || bytes > maxBytes }

    private func write(_ newLines: [Data]) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: file.path) {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
            }
            (lines, bytes, endsWithNewline) = (0, 0, true)
        }
        var data = endsWithNewline ? Data() : Data([UInt8(ascii: "\n")])
        for line in newLines {
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        lines += newLines.count
        bytes += data.count
        endsWithNewline = true
    }

    /// Rewrites the file with the newest entries only.
    private func compact() throws {
        var kept: [Data] = []
        var size = 0
        for entry in entries.reversed() {
            let line = try encoder.encode(Line(type: "run", entry: entry))
            if kept.count >= maxEntries || (!kept.isEmpty && size + line.count + 1 > maxBytes / 2) { break }
            kept.append(line)
            size += line.count + 1
        }
        entries = Array(entries.suffix(kept.count))
        var data = Data()
        for line in kept.reversed() {
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        let fm = FileManager.default
        let temp = file.deletingLastPathComponent().appendingPathComponent(".history-\(UUID().uuidString).jsonl")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temp.path])
        }
        guard rename(temp.path, file.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? fm.removeItem(at: temp)
            throw error
        }
        (lines, bytes, endsWithNewline) = (kept.count, data.count, true)
    }
}
