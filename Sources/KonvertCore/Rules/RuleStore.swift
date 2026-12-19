import Darwin
import Foundation

/// The rules file, `~/Library/Application Support/Konvert/rules.json`: `{"version":1,"rules":[…]}`, 0600, written to a
/// temp file and renamed into place. No file means no rules (there are no default rules). Only the app writes it; tests
/// pass a path of their own.
public struct RuleStore: Sendable {
    public static let version = 1

    public static var defaultFile: URL {
        HistoryLog.defaultFile.deletingLastPathComponent().appendingPathComponent("rules.json")
    }

    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    private struct Contents: Codable {
        var version: Int
        var rules: [FolderRule]
    }

    /// The rules, in the order they were added. Throws when the file exists but can't be read, so it isn't
    /// overwritten by accident (`setAside` moves it out of the way first).
    public func load() throws -> [FolderRule] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try Data(contentsOf: file)
        if data.isEmpty { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Contents.self, from: data).rules
    }

    public func save(_ rules: [FolderRule]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Contents(version: Self.version, rules: rules))
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = file.deletingLastPathComponent().appendingPathComponent(".rules-\(UUID().uuidString).json")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temp.path])
        }
        guard rename(temp.path, file.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    /// Renames an unreadable rules file to `rules (unreadable <date>).json` next to it, so saving doesn't lose it.
    @discardableResult
    public func setAside(now: Date = Date()) throws -> URL? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let stamp = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate, .withTime])
        let aside = file.deletingLastPathComponent().appendingPathComponent("rules (unreadable \(stamp)).json")
        try FileManager.default.moveItem(at: file, to: aside)
        return aside
    }
}
