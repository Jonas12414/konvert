import Foundation

/// Which streams a media file has. A silent video can't become MP3, an audio-only MP4 can't become GIF, an SDR video
/// has nothing to tone-map.
public struct MediaStreams: Sendable, Equatable {
    public var hasAudio: Bool
    public var hasVideo: Bool
    /// HLG or PQ video (iPhone HDR): only these can become "SDR MP4".
    public var isHDR: Bool

    public init(hasAudio: Bool, hasVideo: Bool, isHDR: Bool = false) {
        self.hasAudio = hasAudio
        self.hasVideo = hasVideo
        self.isHDR = isHDR
    }
}

/// ffprobe answers, cached per file version (path + modification date + size), so the wheel probes a file once
/// and a re-saved file is probed again. Probes run in the background while the wheel is already visible; two
/// requests for the same file share one probe. A failed or timed-out probe isn't cached and means "unknown":
/// nothing gets greyed out.
public actor MediaProbeCache {
    public typealias Prober = @Sendable (URL) async -> MediaStreams?

    public static let shared = MediaProbeCache()
    /// ffprobe reads only the container header, so this is generous; a stuck network volume shouldn't hang it.
    public static let probeTimeout: TimeInterval = 5
    /// Entries kept before the cache starts over (each is a few bytes; this only bounds a long-running app).
    static let capacity = 1000

    struct Key: Hashable {
        let path: String
        let modified: TimeInterval
        let size: Int

        /// nil when the file doesn't exist (a promised file, a deleted one).
        init?(_ url: URL) {
            // URLs cache resource values; a file re-saved since must show its new date and size.
            var url = url.standardizedFileURL
            url.removeAllCachedResourceValues()
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { return nil }
            path = url.path
            modified = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            size = values.fileSize ?? 0
        }
    }

    private let prober: Prober
    private var known: [Key: MediaStreams] = [:]
    private var running: [Key: Task<MediaStreams?, Never>] = [:]

    public init(prober: @escaping Prober = MediaProbeCache.ffprobe) {
        self.prober = prober
    }

    /// The streams of `url`, probing it unless this version of the file was probed before. nil = unknown.
    public func streams(for url: URL) async -> MediaStreams? {
        guard let key = Key(url) else { return nil }
        if let streams = known[key] { return streams }
        if let task = running[key] { return await task.value }
        let prober = prober
        let task = Task { await prober(url) }
        running[key] = task
        let streams = await task.value
        running[key] = nil
        if let streams {
            if known.count >= Self.capacity { known.removeAll() }
            known[key] = streams
        }
        return streams
    }

    /// What's known about this version of `url`, without probing.
    public func cached(_ url: URL) -> MediaStreams? {
        Key(url).flatMap { known[$0] }
    }

    /// The real prober: ffprobe's stream list (cover art in audio files doesn't count as video).
    public static func ffprobe(_ url: URL) async -> MediaStreams? {
        guard let probe = try? await Probe.inspect(url, timeout: probeTimeout) else { return nil }
        return MediaStreams(hasAudio: probe.audioCodec != nil, hasVideo: probe.videoCodec != nil, isHDR: probe.isHDR)
    }
}
