import Darwin
import Foundation

/// What a file looked like when Konvert made it. Undo only touches a file that still matches: the same file (device +
/// inode, not just the same name), the same size, not modified since. So a file someone edited, replaced or moved is
/// left alone.
public struct FileIdentity: Codable, Sendable, Equatable {
    /// Bytes; for a folder (PDF pages, an extracted archive) the files inside it.
    public var size: Int64
    public var device: Int64
    public var inode: UInt64
    /// Content modification time in nanoseconds since 1970; for a folder the newest of it and everything inside.
    public var modified: Int64
    public var isFolder: Bool

    public init(size: Int64, device: Int64, inode: UInt64, modified: Int64, isFolder: Bool) {
        self.size = size
        self.device = device
        self.inode = inode
        self.modified = modified
        self.isFolder = isFolder
    }

    enum CodingKeys: String, CodingKey {
        case size, device = "dev", inode = "ino", modified = "mtime", isFolder = "dir"
    }

    /// Reads the item at `url` without following a symlink; nil when nothing is there. Walks a folder's contents, so
    /// call it off the main thread.
    public static func of(_ url: URL) -> FileIdentity? {
        guard let info = lstatInfo(url.path) else { return nil }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        var size = Int64(info.st_size)
        var modified = nanoseconds(info.st_mtimespec)
        if isFolder, let contents = FileManager.default.enumerator(atPath: url.path) {
            size = 0
            while let relative = contents.nextObject() as? String {
                guard let item = lstatInfo(url.appendingPathComponent(relative).path) else { continue }
                if item.st_mode & S_IFMT == S_IFREG { size += Int64(item.st_size) }
                modified = max(modified, nanoseconds(item.st_mtimespec))
            }
        }
        return FileIdentity(size: size, device: Int64(info.st_dev), inode: UInt64(info.st_ino), modified: modified,
                            isFolder: isFolder)
    }

    /// Why the item at `url` no longer is this one, or nil when it still is.
    public func mismatch(at url: URL) -> String? {
        guard let now = Self.of(url) else { return "moved or deleted since" }
        return now == self ? nil : "changed since"
    }

    private static func lstatInfo(_ path: String) -> Darwin.stat? {
        var info = Darwin.stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    private static func nanoseconds(_ time: timespec) -> Int64 {
        Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
    }
}
