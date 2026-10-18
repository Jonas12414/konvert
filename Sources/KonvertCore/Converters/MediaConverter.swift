import Foundation
import UniformTypeIdentifiers

/// Audio and video through ffmpeg. MOV ↔ MP4 is re-wrapped without re-encoding when the
/// codecs allow it (instant, lossless); otherwise H.264 via VideoToolbox (hardware) + AAC.
public struct MediaConverter: Converter {
    public init() {}

    static let available = Tools.path("ffmpeg") != nil && Tools.path("ffprobe") != nil
    /// Longest stretch turned into a GIF; longer videos would make enormous files.
    static let maxGIFSeconds = 60

    public func outputs(for type: UTType) -> [Format] {
        guard Self.available else { return [] }
        let outputs: [Format]
        if type.conforms(to: .movie) || type.conforms(to: .video) {
            outputs = [.mp4, .mov, .gif, .mp3, .m4a, .wav]
        } else if type.conforms(to: .audio) {
            outputs = [.mp3, .m4a, .wav, .aiff, .flac]
        } else {
            return []
        }
        return outputs.filter { format in !(format.utType.map { type.conforms(to: $0) } ?? false) }
    }

    /// A video without an audio stream can't become MP3/M4A/WAV. Probed once per file version
    /// (path + mtime + size) with a short timeout; if ffprobe is slow or fails, nothing is hidden.
    public func unavailableOutputs(for url: URL) -> Set<Format> {
        guard Self.available, let type = ConversionEngine.contentType(of: url),
              type.conforms(to: .movie) || type.conforms(to: .video) else { return [] }
        return Self.hasAudioStream(url) == false ? [.mp3, .m4a, .wav] : []
    }

    private static let audioCache = AudioCache()
    private final class AudioCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Bool] = [:]
        func get(_ key: String) -> Bool? { lock.lock(); defer { lock.unlock() }; return values[key] }
        func set(_ key: String, _ value: Bool) { lock.lock(); values[key] = value; lock.unlock() }
    }

    /// nil = unknown (probe missing, failed or timed out).
    static func hasAudioStream(_ url: URL, timeout: TimeInterval = 1.5) -> Bool? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)"
        if let cached = audioCache.get(key) { return cached }
        guard let ffprobe = Tools.path("ffprobe") else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = ["-v", "error", "-select_streams", "a", "-show_entries", "stream=index", "-of", "csv=p=0", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        guard done.wait(timeout: .now() + timeout) == .success else { process.terminate(); return nil }
        guard process.terminationStatus == 0 else { return nil }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let result = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        audioCache.set(key, result)
        return result
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        let probe = try await Probe.inspect(request.input)
        var arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-i", request.input.path]

        switch request.format {
        case .mp4, .mov:
            guard let video = probe.videoCodec else { throw ConversionError.unsupported("\(request.input.lastPathComponent): no video track") }
            if Probe.remuxableVideo.contains(video), probe.audioCodec.map(Probe.remuxableAudio.contains) ?? true {
                arguments += ["-map", "0:v:0", "-map", "0:a?", "-c", "copy"]
                if video == "hevc" { arguments += ["-tag:v", "hvc1"] } // QuickTime/Finder only play hvc1-tagged HEVC
            } else {
                let quality = String(Int((request.options.quality * 75).rounded()))
                arguments += ["-map", "0:v:0", "-map", "0:a:0?", "-c:v", "h264_videotoolbox", "-q:v", quality,
                              "-pix_fmt", "yuv420p", "-c:a", "aac_at", "-b:a", "160k"]
            }
            if request.format == .mp4 { arguments += ["-movflags", "+faststart"] }
        case .gif:
            guard probe.videoCodec != nil else { throw ConversionError.unsupported("\(request.input.lastPathComponent): no video track") }
            let filter = "fps=12,scale='min(480,iw)':-2:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4"
            arguments += ["-t", String(Self.maxGIFSeconds), "-vf", filter, "-loop", "0", "-an"]
        default:
            guard let audio = probe.audioCodec else { throw ConversionError.unsupported("\(request.input.lastPathComponent): no audio track") }
            arguments += ["-vn"] + Self.audioArguments(for: request.format, sourceCodec: audio)
        }
        arguments += ["-map_metadata", "0", "-progress", "pipe:1", "-nostats", request.output.path]

        let duration = probe.duration
        let progress = request.options.progress
        try await Tools.run("ffmpeg", arguments) { line in
            guard let progress, let duration, duration > 0, line.hasPrefix("out_time_us="),
                  let microseconds = Double(line.dropFirst("out_time_us=".count)) else { return }
            progress(min(max(microseconds / 1_000_000 / duration, 0), 1))
        }
        return request.output
    }

    static func audioArguments(for format: Format, sourceCodec: String) -> [String] {
        switch format {
        case .mp3: ["-c:a", "libmp3lame", "-q:a", "2"]
        case .m4a: sourceCodec == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac_at", "-b:a", "192k"]
        case .wav: ["-c:a", "pcm_s16le"]
        case .aiff: ["-c:a", "pcm_s16be"]
        case .flac: ["-c:a", "flac", "-sample_fmt", "s16"] // else lossy sources decode to 24-bit and grow
        default: []
        }
    }
}

/// Stream codecs + duration via ffprobe.
struct Probe: Sendable {
    static let remuxableVideo: Set<String> = ["h264", "hevc"]
    static let remuxableAudio: Set<String> = ["aac"]

    var videoCodec: String?
    var audioCodec: String?
    var duration: Double?

    static func inspect(_ url: URL) async throws -> Probe {
        let json = try await Tools.capture("ffprobe", [
            "-v", "error", "-show_entries", "format=duration:stream=codec_type,codec_name,disposition",
            "-of", "json", url.path,
        ])
        struct Output: Decodable {
            struct Stream: Decodable {
                struct Disposition: Decodable { let attached_pic: Int? }
                let codec_type: String?
                let codec_name: String?
                let disposition: Disposition?
            }
            struct Container: Decodable { let duration: String? }
            let streams: [Stream]?
            let format: Container?
        }
        let output = try JSONDecoder().decode(Output.self, from: Data(json.utf8))
        let streams = output.streams ?? []
        // Album art in audio files shows up as a "video" stream with attached_pic; it's not a video.
        let video = streams.first { $0.codec_type == "video" && $0.disposition?.attached_pic != 1 }
        let audio = streams.first { $0.codec_type == "audio" }
        return Probe(videoCodec: video?.codec_name, audioCodec: audio?.codec_name,
                     duration: output.format?.duration.flatMap(Double.init))
    }
}
