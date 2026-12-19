import Foundation

/// Sizes of conversion results, for the done toast and `konvert-cli matrix`.
public enum FileSize {
    /// Bytes of a file, or of all files inside a folder output (PDF pages → images). 0 when unreadable.
    public static func total(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        guard (try? url.resourceValues(forKeys: keys))?.isDirectory == true else {
            return Int64((try? url.resourceValues(forKeys: keys).fileSize) ?? 0)
        }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))?.allObjects as? [URL] ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: keys).fileSize) ?? 0) }
    }

    public static func total(of urls: [URL]) -> Int64 {
        urls.reduce(0) { $0 + total(of: $1) }
    }

    /// "2.4 MB", the way Finder shows it.
    public static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
