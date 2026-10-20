import Foundation

/// Decides when a new file is complete enough to convert: its size and modification time haven't changed for
/// `quietPeriod` (2 s), it isn't empty, it isn't a browser's partial download (`.download`, `.crdownload`, `.part`, …) or
/// a hidden file, and Finder isn't still copying it (Finder dates a file 1984-01-24 while it copies). Pure state: the
/// caller feeds it observations, tests feed simulated ones.
public struct SettleDetector: Sendable {
    /// A file as one look at it found it.
    public struct Snapshot: Sendable, Equatable {
        public var size: Int64
        public var modified: Int64
        /// Finder is copying it (or something else marked it busy).
        public var busy: Bool

        public init(size: Int64, modified: Int64, busy: Bool = false) {
            self.size = size
            self.modified = modified
            self.busy = busy
        }

        /// Reads `url` now; nil when it's gone, a folder or not a regular file.
        public static func of(_ url: URL) -> Snapshot? {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
            // Finder's "copy in progress" mark: the creation date 1984-01-24 08:00 UTC (443779200 in Unix time).
            let busy = Int64(info.st_birthtimespec.tv_sec) == finderCopyingBirth
            return Snapshot(size: Int64(info.st_size), modified: modified, busy: busy)
        }

        static let finderCopyingBirth: Int64 = 443_779_200
    }

    public static let defaultQuietPeriod: TimeInterval = 2
    /// A file that never settles (stays empty, keeps growing) is given up after this.
    public static let defaultMaxWait: TimeInterval = 600

    public static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "opdownload", "tmp"]

    public let quietPeriod: TimeInterval
    public let maxWait: TimeInterval

    private struct Pending: Sendable {
        var snapshot: Snapshot?
        var stableSince: Date
        var firstSeen: Date
    }

    private var pending: [URL: Pending] = [:]

    public init(quietPeriod: TimeInterval = SettleDetector.defaultQuietPeriod, maxWait: TimeInterval = SettleDetector.defaultMaxWait) {
        self.quietPeriod = quietPeriod
        self.maxWait = maxWait
    }

    public var isEmpty: Bool { pending.isEmpty }
    public var waiting: [URL] { Array(pending.keys) }

    /// Never worth waiting for: hidden files and partial downloads (the finished file arrives under its real name).
    public static func isIgnored(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix(".") || name.hasPrefix("~$") || partialExtensions.contains(url.pathExtension.lowercased())
    }

    /// Starts (or restarts) waiting for `url`: something happened to it at `now`.
    public mutating func add(_ url: URL, at now: Date) {
        guard !Self.isIgnored(url) else { return }
        if var item = pending[url] {
            item.stableSince = now // a new event: whatever it saw is old news
            pending[url] = item
        } else {
            pending[url] = Pending(snapshot: nil, stableSince: now, firstSeen: now)
        }
    }

    public mutating func forget(_ url: URL) {
        pending[url] = nil
    }

    /// Looks at every waiting file through `probe` and returns those that have been unchanged for `quietPeriod`, in
    /// path order. They (and files that vanished or waited past `maxWait`) stop being tracked.
    public mutating func poll(at now: Date, probe: (URL) -> Snapshot?) -> [URL] {
        var settled: [URL] = []
        for (url, item) in pending {
            guard let snapshot = probe(url) else {
                pending[url] = nil // gone (renamed away, deleted) or not a file
                continue
            }
            if now.timeIntervalSince(item.firstSeen) > maxWait {
                pending[url] = nil
                continue
            }
            var item = item
            if snapshot != item.snapshot {
                item.snapshot = snapshot
                item.stableSince = now
            }
            if !snapshot.busy, snapshot.size > 0, now.timeIntervalSince(item.stableSince) >= quietPeriod {
                settled.append(url)
                pending[url] = nil
            } else {
                pending[url] = item
            }
        }
        return settled.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
