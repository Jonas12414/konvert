import Foundation
import UniformTypeIdentifiers

/// Audio and video through ffmpeg. MOV ↔ MP4 (and → MKV) is re-wrapped without re-encoding when the
/// codecs allow it (instant, lossless); otherwise H.264 via VideoToolbox (hardware) + AAC. WebM is VP9 + Opus,
/// SDR MP4 tone-maps HLG/PQ (iPhone HDR) to BT.709. Slices whose encoder this ffmpeg lacks are hidden.
public struct MediaConverter: Converter {

    static let available = Tools.path("ffmpeg") != nil && Tools.path("ffprobe") != nil
    /// Longest stretch turned into a GIF; longer videos would make enormous files.
    static let maxGIFSeconds = 60
    /// WebM: VP9 constant quality (CRF 32, the libvpx docs' "good for 1080p"), row multithreading, speed 4.
    static let webmCRF = 32
    static let webmOpusBitRate = "96k"

    /// Wheel order for videos: the MP4/MOV rewrap first, then SDR MP4 (HDR only), WebM, GIF, audio, MKV.
    static let videoOutputs: [Format] = [.mp4, .mov, .sdrMP4, .webm, .gif, .mp3, .m4a, .wav, .mkv]
    static let audioOutputs: [Format] = [.mp3, .m4a, .wav, .aiff, .flac]
    /// Formats that need a video track.
    static let videoFormats: [Format] = [.mp4, .mov, .sdrMP4, .webm, .mkv, .gif]

    public func outputs(for type: UTType) -> [Format] {
        guard Self.available else { return [] }
        let outputs: [Format]
        if type.conforms(to: .movie) || type.conforms(to: .video) {
            let ffmpeg = capabilities
            outputs = Self.videoOutputs.filter { format in
                switch format {
                case .webm: ffmpeg.webm
                case .sdrMP4: ffmpeg.sdrMP4
                case .mkv: ffmpeg.h264
                default: true
                }
            }
        } else if type.conforms(to: .audio) {
            outputs = Self.audioOutputs
        } else {
            return []
        }
        // Never the file's own format; a variant of it (SDR MP4 of an MP4) is fine.
        return outputs.filter { format in !format.nameSuffix.isEmpty || !(format.utType.map { type.conforms(to: $0) } ?? false) }
    }

    public let probes: MediaProbeCache
    private let injectedCapabilities: FFmpegCapabilities?

    /// - Parameter capabilities: what ffmpeg can encode; nil = the installed one's (`FFmpegCapabilities.shared`, probed
    ///   once, only when a media file asks).
    public init(probes: MediaProbeCache = .shared, capabilities: FFmpegCapabilities? = nil) {
        self.probes = probes
        self.injectedCapabilities = capabilities
    }

    var capabilities: FFmpegCapabilities { injectedCapabilities ?? .shared }

    /// A video without sound can't become MP3/M4A/WAV, an audio-only MP4/MOV can't become a video or GIF, an SDR video
    /// has nothing for "SDR MP4" to do. Asks the probe cache (ffprobe, once per file version); unknown streams hide nothing.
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
            for format in audioOutputs { result[format] = "no audio track" }
        }
        if !streams.hasVideo {
            for format in videoFormats { result[format] = "no video track" }
        } else if !streams.isHDR {
            result[.sdrMP4] = "not HDR"
        }
        return result
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        let probe = try await Probe.inspect(request.input)
        let name = request.input.lastPathComponent
        var inputOptions: [String] = []
        var arguments: [String] = []
        if Self.videoFormats.contains(request.format), probe.videoCodec == nil {
            throw ConversionError.unsupported("\(name): no video track")
        }
        // HDR video into an SDR-only format (VP9 8-bit, GIF) is tone-mapped when this ffmpeg can.
        let toneMapping = probe.isHDR ? capabilities.toneMapping : nil

        switch request.format {
        case .mp4, .mov:
            let video = probe.videoCodec ?? ""
            if Probe.remuxableVideo.contains(video), probe.audioCodec.map(Probe.remuxableAudio.contains) ?? true {
                arguments += ["-map", "0:v:0", "-map", "0:a?", "-c", "copy"]
                if video == "hevc" { arguments += ["-tag:v", "hvc1"] } // QuickTime/Finder only play hvc1-tagged HEVC
            } else {
                arguments += ["-map", "0:v:0", "-map", "0:a:0?"] + Self.h264Arguments(quality: request.options.quality)
                    + ["-pix_fmt", "yuv420p", "-c:a", "aac_at", "-b:a", "160k"]
            }
            if request.format == .mp4 { arguments += ["-movflags", "+faststart"] }
        case .sdrMP4:
            guard probe.isHDR else { throw ConversionError.nothingToGain("\(name) isn't HDR video") }
            guard let toneMapping, capabilities.h264 else { throw ConversionError.unsupported("HDR → SDR with this ffmpeg") }
            inputOptions += toneMapping.inputOptions
            arguments += ["-map", "0:V:0", "-map", "0:a:0?", "-vf", toneMapping.filter(software: false)]
                + Self.h264Arguments(quality: request.options.quality) + ToneMapping.outputTags
                + Self.aacArguments(sourceCodec: probe.audioCodec) + ["-movflags", "+faststart"]
        case .webm:
            if let toneMapping {
                inputOptions += toneMapping.inputOptions
                arguments += ["-vf", toneMapping.filter(software: true)] + ToneMapping.outputTags
            }
            arguments += ["-map", "0:V:0", "-map", "0:a:0?",
                          "-c:v", "libvpx-vp9", "-crf", String(Self.webmCRF), "-b:v", "0", "-row-mt", "1",
                          "-deadline", "good", "-cpu-used", "4", "-pix_fmt", "yuv420p",
                          "-c:a", "libopus", "-b:a", Self.webmOpusBitRate]
        case .mkv:
            arguments += Self.matroskaArguments(probe, quality: request.options.quality)
        case .gif:
            var filter = "fps=12,scale='min(480,iw)':-2:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4"
            if let toneMapping {
                inputOptions += toneMapping.inputOptions
                filter = toneMapping.filter(software: true) + "," + filter
            }
            arguments += ["-t", String(Self.maxGIFSeconds), "-vf", filter, "-loop", "0", "-an"]
        default:
            guard let audio = probe.audioCodec else { throw ConversionError.unsupported("\(name): no audio track") }
            arguments += ["-vn"] + Self.audioArguments(for: request.format, sourceCodec: audio)
        }
        arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y"] + inputOptions + ["-i", request.input.path]
            + arguments + ["-map_metadata", "0", "-progress", "pipe:1", "-nostats", request.output.path]

        try await Self.runFFmpeg(arguments, duration: probe.duration, progress: request.options.progress)
        return request.output
    }

    /// Runs ffmpeg with `-progress pipe:1`, turning `out_time_us=` lines into 0...1 for the toast.
    static func runFFmpeg(_ arguments: [String], duration: Double?, progress: (@Sendable (Double) -> Void)?,
                          environment: [String: String]? = nil) async throws {
        try await Tools.run("ffmpeg", arguments, environment: environment) { line in
            guard let progress, let duration, duration > 0, line.hasPrefix("out_time_us="),
                  let microseconds = Double(line.dropFirst("out_time_us=".count)) else { return }
            progress(min(max(microseconds / 1_000_000 / duration, 0), 1))
        }
    }

    /// H.264 through VideoToolbox at a constant quality from the video quality setting.
    static func h264Arguments(quality: Double) -> [String] {
        ["-c:v", "h264_videotoolbox", "-q:v", String(Int((quality * 75).rounded()))]
    }

    static func aacArguments(sourceCodec: String?) -> [String] {
        sourceCodec == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac_at", "-b:a", "160k"]
    }

    // MARK: Matroska

    /// Codecs Matroska carries that common players (VLC, IINA, mpv, browsers for VP9/AV1) play from an MKV.
    static let matroskaVideo: Set<String> = ["h264", "hevc", "av1", "vp8", "vp9", "mpeg4", "mpeg2video", "prores", "mjpeg"]
    static let matroskaAudio: Set<String> = ["aac", "mp3", "opus", "vorbis", "flac", "alac", "ac3", "eac3", "dts",
                                             "pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le", "pcm_s16be", "pcm_s24be"]
    /// Subtitles copied as they are; QuickTime's mov_text becomes SRT, anything else is dropped.
    static let matroskaSubtitles: Set<String> = ["subrip", "ass", "ssa", "webvtt", "dvd_subtitle", "hdmv_pgs_subtitle"]

    /// A remux (stream copy: instant, lossless, rotation kept) when every stream fits; else the video becomes H.264
    /// (VideoToolbox) and/or the audio AAC, the rest is still copied.
    static func matroskaArguments(_ probe: Probe, quality: Double) -> [String] {
        var arguments = ["-map", "0:V:0", "-map", "0:a?"]
        if let video = probe.videoCodec, matroskaVideo.contains(video) {
            arguments += ["-c:v", "copy"]
        } else {
            arguments += h264Arguments(quality: quality) + ["-pix_fmt", "yuv420p"]
        }
        arguments += probe.audioCodecs.allSatisfy(matroskaAudio.contains) ? ["-c:a", "copy"] : ["-c:a", "aac_at", "-b:a", "160k"]
        var written = 0
        for (index, codec) in probe.subtitleCodecs.enumerated() {
            let conversion = codec == "mov_text" ? "srt" : matroskaSubtitles.contains(codec) ? "copy" : nil
            guard let conversion else { continue }
            arguments += ["-map", "0:s:\(index)", "-c:s:\(written)", conversion]
            written += 1
        }
        return arguments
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
    /// The video stream's transfer function: "arib-std-b67" (HLG, iPhone HDR), "smpte2084" (PQ, HDR10/Dolby Vision).
    var colorTransfer: String?
    /// Every audio stream's codec, in order (MKV copies them all when it can).
    var audioCodecs: [String] = []
    /// Every subtitle stream's codec, in order.
    var subtitleCodecs: [String] = []

    var is10Bit: Bool { pixelFormat.map { $0.contains("10") || $0.contains("p010") } ?? false }
    /// HLG or PQ: needs tone mapping to look right on an SDR screen or in a player that ignores the tags.
    var isHDR: Bool { colorTransfer.map(Self.hdrTransfers.contains) ?? false }
    static let hdrTransfers: Set<String> = ["arib-std-b67", "smpte2084"]

    static func inspect(_ url: URL, timeout: TimeInterval? = nil) async throws -> Probe {
        let json = try await Tools.capture("ffprobe", [
            "-v", "error", "-show_entries",
            "format=duration,bit_rate:stream=codec_type,codec_name,disposition,width,height,bit_rate,avg_frame_rate,r_frame_rate,pix_fmt,color_transfer:stream_side_data=rotation",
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
                let color_transfer: String?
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
                     pixelFormat: video?.pix_fmt,
                     colorTransfer: video?.color_transfer,
                     audioCodecs: streams.filter { $0.codec_type == "audio" }.compactMap(\.codec_name),
                     subtitleCodecs: streams.filter { $0.codec_type == "subtitle" }.compactMap(\.codec_name))
    }

    /// "30000/1001" → 29.97
    static func fraction(_ text: String) -> Double? {
        let parts = text.split(separator: "/").compactMap { Double($0) }
        guard let first = parts.first else { return nil }
        guard parts.count == 2 else { return first }
        return parts[1] == 0 ? nil : first / parts[1]
    }
}
