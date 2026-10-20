import Foundation

/// ffmpeg recipes for the tools. Video stays in its container (MOV/MP4/M4V); re-encodes use VideoToolbox.
/// HEVC sources stay HEVC (10-bit HDR stays 10-bit), everything else becomes H.264: H.264 at the bit rate
/// that makes an iPhone HEVC clip smaller would look much worse than HEVC at that rate.
enum MediaOps {
    /// Bits per pixel per frame: the ceiling a re-encode gets, and the floor compression won't go below.
    static let ceilingBPP = (h264: 0.1, hevc: 0.06)
    static let floorBPP = (h264: 0.025, hevc: 0.015)

    static func requireVideo(_ probe: Probe, _ input: URL) throws -> (codec: String, width: Int, height: Int) {
        guard let codec = probe.videoCodec, let width = probe.width, let height = probe.height, width > 0, height > 0 else {
            throw ConversionError.unsupported("\(input.lastPathComponent): no video track")
        }
        return (codec, width, height)
    }

    /// Source video bit rate: stream, else container, else file size over duration.
    static func sourceBitRate(_ probe: Probe, _ input: URL) -> Double? {
        if let rate = probe.videoBitRate, rate > 0 { return Double(rate) }
        guard let duration = probe.duration, duration > 0 else { return nil }
        return Double(ImageOps.fileSize(input)) * 8 / duration
    }

    /// Same resolution, about half the bit rate.
    static func compress(_ request: ToolRequest) async throws {
        let probe = try await Probe.inspect(request.input)
        let video = try requireVideo(probe, request.input)
        let hevc = video.codec == "hevc"
        let pixelsPerSecond = Double(video.width * video.height) * (probe.frameRate ?? 30)
        let ceiling = pixelsPerSecond * (hevc ? ceilingBPP.hevc : ceilingBPP.h264)
        let floor = pixelsPerSecond * (hevc ? floorBPP.hevc : floorBPP.h264)
        let source = sourceBitRate(probe, request.input)
        let target = max(min((source ?? .infinity) * 0.5, ceiling), floor)
        if let source, target >= source * 0.9 {
            throw ConversionError.nothingToGain("\(request.input.lastPathComponent) is already as small as it gets")
        }
        try await encode(request, probe: probe, hevc: hevc, bitRate: Int(target), filter: nil)
        try ImageOps.requireSmaller(request.output, than: request.input)
    }

    /// Scales so the short side is `shortSide` (1080p, 720p). Never upscales.
    static func resize(_ request: ToolRequest, shortSide: Int) async throws {
        let probe = try await Probe.inspect(request.input)
        let video = try requireVideo(probe, request.input)
        guard min(video.width, video.height) > shortSide else {
            throw ConversionError.nothingToGain("\(request.input.lastPathComponent) is already \(shortSide)p or smaller")
        }
        let hevc = video.codec == "hevc"
        let longSide = Double(max(video.width, video.height)) * Double(shortSide) / Double(min(video.width, video.height))
        let ceiling = Double(shortSide) * longSide * (probe.frameRate ?? 30) * (hevc ? ceilingBPP.hevc : ceilingBPP.h264)
        let target = min(ceiling, sourceBitRate(probe, request.input) ?? ceiling)
        // ffmpeg turns frames upright (display matrix) before the filter, so "short side" is the real one.
        let filter = "scale='if(gte(iw,ih),-2,\(shortSide))':'if(gte(iw,ih),\(shortSide),-2)':flags=lanczos"
        try await encode(request, probe: probe, hevc: hevc, bitRate: Int(target), filter: filter)
    }

    /// Turns the picture 90° clockwise by rewriting the display matrix. No re-encode.
    static func rotateRight(_ request: ToolRequest) async throws {
        let probe = try await Probe.inspect(request.input)
        _ = try requireVideo(probe, request.input)
        let rotation = normalizedRotation(probe.rotation - 90) // ffmpeg's rotation is counter-clockwise
        try await Tools.run("ffmpeg", [
            "-hide_banner", "-nostdin", "-loglevel", "error", "-y",
            "-display_rotation:v:0", String(rotation), "-i", request.input.path,
            "-map", "0:V:0", "-map", "0:a?", "-c", "copy", "-map_metadata", "0",
        ] + movFlags(request.output, keepTags: true) + [request.output.path])
    }

    /// Drops all container and stream metadata (location, device, dates, chapters, cover art, timed metadata tracks).
    /// Stream copy: the display matrix (rotation) is kept, the pictures and sound are untouched.
    static func stripMetadata(_ request: ToolRequest, audioOnly: Bool) async throws {
        var arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-i", request.input.path]
        arguments += audioOnly ? ["-map", "0:a"] : ["-map", "0:V", "-map", "0:a?"]
        arguments += ["-c", "copy", "-map_metadata", "-1", "-map_chapters", "-1", "-fflags", "+bitexact"]
        if request.output.pathExtension.lowercased() == "mp3" { arguments += ["-id3v2_version", "0"] }
        if !audioOnly { arguments += movFlags(request.output, keepTags: false) }
        try await Tools.run("ffmpeg", arguments + [request.output.path])
    }

    // MARK: helpers

    /// - Parameters:
    ///   - audioFilter: e.g. `atempo=2` (Speed); implies re-encoding the sound.
    ///   - reencodeAudio: AAC even when the source is AAC (a trim must start the sound on the same sample as the picture).
    ///   - inputOptions: before `-i` (Trim's accurate `-ss`); `outputOptions` after the codecs (`-t`).
    ///   - outputDuration: the result's length, for the progress percentage (default: the source's).
    ///   - dropChapters: chapter times that wouldn't fit any more (Speed).
    static func encode(_ request: ToolRequest, probe: Probe, hevc: Bool, bitRate: Int, filter: String?,
                       audioFilter: String? = nil, reencodeAudio: Bool = false, inputOptions: [String] = [],
                       outputOptions: [String] = [], outputDuration: Double? = nil, dropChapters: Bool = false) async throws {
        var arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y"] + inputOptions + ["-i", request.input.path,
                         "-map", "0:V:0", "-map", "0:a?"]
        if let filter { arguments += ["-vf", filter] }
        if hevc {
            arguments += ["-c:v", "hevc_videotoolbox", "-tag:v", "hvc1"]
            arguments += probe.is10Bit ? ["-profile:v", "main10", "-pix_fmt", "p010le"] : ["-pix_fmt", "yuv420p"]
        } else {
            arguments += ["-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p"]
        }
        arguments += ["-b:v", String(bitRate)]
        if let audioFilter { arguments += ["-af", audioFilter] }
        arguments += probe.audioCodec == "aac" && audioFilter == nil && !reencodeAudio ? ["-c:a", "copy"]
            : ["-c:a", "aac_at", "-b:a", probe.audioCodec == "aac" ? "192k" : "160k"]
        arguments += outputOptions
        arguments += ["-map_metadata", "0"] + (dropChapters ? ["-map_chapters", "-1"] : []) + movFlags(request.output, keepTags: true)
        arguments += ["-progress", "pipe:1", "-nostats", request.output.path]
        try await MediaConverter.runFFmpeg(arguments, duration: outputDuration ?? probe.duration, progress: request.options.progress)
    }

    /// An audio file through a filter (`atempo`) and/or a range (`-ss`/`-t`), in its own container and, where it can,
    /// its own codec: PCM, FLAC and ALAC stay lossless; MP3 and AAC are re-encoded at a high setting.
    static func encodeAudio(_ request: ToolRequest, probe: Probe, filter: String?, inputOptions: [String] = [],
                            outputOptions: [String] = [], outputDuration: Double? = nil) async throws {
        var arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y"] + inputOptions
            + ["-i", request.input.path, "-map", "0:a"]
        if let filter { arguments += ["-af", filter] }
        arguments += audioCodecArguments(source: probe.audioCodec ?? "", fileExtension: request.output.pathExtension)
        arguments += outputOptions + ["-map_metadata", "0", "-map_chapters", "-1"]
        if ["m4a", "mp4", "mov"].contains(request.output.pathExtension.lowercased()) {
            arguments += movFlags(request.output, keepTags: true)
        }
        arguments += ["-progress", "pipe:1", "-nostats", request.output.path]
        try await MediaConverter.runFFmpeg(arguments, duration: outputDuration ?? probe.duration, progress: request.options.progress)
    }

    /// The encoder for re-encoding audio of codec `source` into a file with this extension.
    static func audioCodecArguments(source: String, fileExtension: String) -> [String] {
        if source.hasPrefix("pcm_") || source == "flac" || source == "alac" { return ["-c:a", source] }
        switch fileExtension.lowercased() {
        case "mp3": return ["-c:a", "libmp3lame", "-q:a", "2"]
        case "wav": return ["-c:a", "pcm_s16le"]
        case "aif", "aiff": return ["-c:a", "pcm_s16be"]
        case "flac": return ["-c:a", "flac"]
        default: return ["-c:a", "aac_at", "-b:a", "192k"]
        }
    }

    /// The ceiling bit rate for this video, when the source's is unknown.
    static func ceilingBitRate(_ probe: Probe) -> Double {
        let pixels = Double((probe.width ?? 1920) * (probe.height ?? 1080)) * (probe.frameRate ?? 30)
        return pixels * (probe.videoCodec == "hevc" ? ceilingBPP.hevc : ceilingBPP.h264)
    }

    /// MP4 gets faststart; `keepTags` writes Apple's mdta keys (creation date, location) so Photos sorts the copy right.
    static func movFlags(_ output: URL, keepTags: Bool) -> [String] {
        var flags = output.pathExtension.lowercased() == "mov" ? "" : "+faststart"
        if keepTags { flags += "+use_metadata_tags" }
        return flags.isEmpty ? [] : ["-movflags", flags]
    }

    /// Degrees into (-180, 180].
    static func normalizedRotation(_ degrees: Int) -> Int {
        let r = ((degrees % 360) + 360) % 360
        return r > 180 ? r - 360 : r
    }
}
