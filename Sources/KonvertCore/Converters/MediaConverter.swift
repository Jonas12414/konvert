import Foundation
import UniformTypeIdentifiers

/// Audio and video through ffmpeg. MOV ↔ MP4 is re-wrapped without re-encoding when the
/// codecs allow it (instant, lossless); otherwise H.264 via VideoToolbox (hardware) + AAC.
public struct MediaConverter: Converter {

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

    public let probes: MediaProbeCache

    public init(probes: MediaProbeCache = .shared) {
        self.probes = probes
    }

    /// A video without sound can't become MP3/M4A/WAV, an audio-only MP4/MOV can't become a video or GIF.
    /// Asks the probe cache (ffprobe, once per file version); unknown streams hide nothing.
    public func unavailableOutputs(for url: URL) async -> [Format: String] {
        guard Self.available, let type = ConversionEngine.contentType(of: url),
              type.conforms(to: .movie) || type.conforms(to: .video),
              let streams = await probes.streams(for: url) else { return [:] }
        let offered = Set(outputs(for: type))
        return Self.impossible(with: streams).filter { offered.contains($0.key) }
    }

    /// Outputs a file with these streams can't become, with the reason shown on the greyed-out slice.
    static func impossible(with streams: MediaStreams) -> [Format: String] {
        var result: [Format: String] = [:]
        if !streams.hasAudio {
            for format in [Format.mp3, .m4a, .wav, .aiff, .flac] { result[format] = "no audio track" }
        }
        if !streams.hasVideo {
            for format in [Format.mp4, .mov, .gif] { result[format] = "no video track" }
        }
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
    /// Stored frame size of the first video stream (before `rotation` is applied).
    var width: Int?
    var height: Int?
    /// Display-matrix rotation in degrees, counter-clockwise (ffprobe's sign convention). 0 when absent.
    var rotation: Int = 0
    var frameRate: Double?
    /// Video stream bit rate, else the container's.
    var videoBitRate: Int?
    var pixelFormat: String?

    var is10Bit: Bool { pixelFormat.map { $0.contains("10") || $0.contains("p010") } ?? false }

    static func inspect(_ url: URL, timeout: TimeInterval? = nil) async throws -> Probe {
        let json = try await Tools.capture("ffprobe", [
            "-v", "error", "-show_entries",
            "format=duration,bit_rate:stream=codec_type,codec_name,disposition,width,height,bit_rate,avg_frame_rate,r_frame_rate,pix_fmt:stream_side_data=rotation",
            "-of", "json", url.path,
        ], timeout: timeout)
        struct Output: Decodable {
            struct Stream: Decodable {
                struct Disposition: Decodable { let attached_pic: Int? }
                struct SideData: Decodable { let rotation: Int? }
                let codec_type: String?
                let codec_name: String?
                let disposition: Disposition?
                let width: Int?
                let height: Int?
                let bit_rate: String?
                let avg_frame_rate: String?
                let r_frame_rate: String?
                let pix_fmt: String?
                let side_data_list: [SideData]?
            }
            struct Container: Decodable { let duration: String?; let bit_rate: String? }
            let streams: [Stream]?
            let format: Container?
        }
        let output = try JSONDecoder().decode(Output.self, from: Data(json.utf8))
        let streams = output.streams ?? []
        // Album art in audio files shows up as a "video" stream with attached_pic; it's not a video.
        let video = streams.first { $0.codec_type == "video" && $0.disposition?.attached_pic != 1 }
        let audio = streams.first { $0.codec_type == "audio" }
        let rate = [video?.avg_frame_rate, video?.r_frame_rate].lazy.compactMap { $0.flatMap(Self.fraction) }
            .first { $0 > 0 && $0 <= 240 }
        return Probe(videoCodec: video?.codec_name, audioCodec: audio?.codec_name,
                     duration: output.format?.duration.flatMap(Double.init),
                     width: video?.width, height: video?.height,
                     rotation: video?.side_data_list?.lazy.compactMap(\.rotation).first ?? 0,
                     frameRate: rate,
                     videoBitRate: (video?.bit_rate ?? output.format?.bit_rate).flatMap(Int.init),
                     pixelFormat: video?.pix_fmt)
    }

    /// "30000/1001" → 29.97
    static func fraction(_ text: String) -> Double? {
        let parts = text.split(separator: "/").compactMap { Double($0) }
        guard let first = parts.first else { return nil }
        guard parts.count == 2 else { return first }
        return parts[1] == 0 ? nil : first / parts[1]
    }
}
