import Foundation

/// How Trim… cuts a clip.
public enum TrimMode: String, Sendable, Codable, CaseIterable {
    /// Stream copy from the keyframe at or before the in point: instant and lossless, but it may start up to one GOP
    /// (iPhone: about 1 s) before the in point. Audio files are cut at the in point (every audio packet is a sync point).
    case fast
    /// Re-encodes the selected segment (VideoToolbox H.264, HEVC stays HEVC, at the source bit rate): starts and ends
    /// on the chosen frame (±1), takes about as long as the segment plays on a fast Mac.
    case exact

    /// "fast (keyframe)", "exact (re-encode)": the toggle's labels.
    public var title: String {
        switch self {
        case .fast: "Fast (keyframe)"
        case .exact: "Exact (re-encode)"
        }
    }
}

/// The part of a clip to keep, in seconds from its start.
public struct TrimSpec: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var mode: TrimMode

    public init(start: Double, end: Double, mode: TrimMode) {
        self.start = start
        self.end = end
        self.mode = mode
    }

    public var length: Double { end - start }
}

/// What a trim did.
public struct TrimResult: Sendable, Equatable {
    public var output: URL
    /// Where the result starts and ends in the original. Fast mode: `start` is the keyframe the copy began at.
    public var start: Double
    public var end: Double
    /// The mode actually used.
    public var mode: TrimMode
    /// Fast mode was asked for, but the stream copy didn't land where it should (the accurate-seek check), so the
    /// segment was re-encoded instead.
    public var fellBack: Bool
}

/// Trim… (T17p): cuts a video or audio file to [start, end] with ffmpeg.
///
/// Fast mode looks up the keyframes itself (packet flags of the first video stream, no decoding) and seeks to the one at
/// or before the in point with `-ss <keyframe> -i … -t … -c copy`. Seeking exactly onto a keyframe makes the copy start
/// with it: nothing before it is carried along, no edit list hides a pre-roll, video and audio both start at 0. The
/// seek time is the keyframe's pts rounded *up* to the microsecond, so ffmpeg's own rounding can't drop it onto the
/// keyframe before. The accurate-seek check then probes the result: its first video packet must be a keyframe and its
/// video must last (out − keyframe) within a few frames; otherwise the segment is re-encoded (exact) instead.
///
/// Exact mode re-encodes only the selected segment (accurate input seek: frames before the in point are decoded and
/// dropped) through VideoToolbox, like the other video tools; audio is re-encoded to AAC so it starts on the same
/// sample. Smart rendering (re-encode only up to the first keyframe, copy the rest) was left out: the copied part would
/// need the encoder's exact SPS/PPS, which VideoToolbox doesn't let us match.
public enum MediaTrim {
    /// A trim that keeps all but this much of the clip is no trim.
    static let wholeClipSlack = 0.001

    /// Keyframe times of the first video stream, ascending, in seconds from the file's start, rounded up to the
    /// microsecond. Empty for audio-only files.
    public static func keyframes(of url: URL) async throws -> [Double] {
        try await keyframeMicroseconds(of: url).map { Double($0) / 1_000_000 }
    }

    /// The keyframes as whole microseconds (the `-ss` fast mode passes), from the packets' integer pts and the stream's
    /// time base, minus the container's start time (which ffmpeg adds back to `-ss`).
    static func keyframeMicroseconds(of url: URL) async throws -> [Int] {
        let text = try await Tools.capture("ffprobe", [
            "-v", "error", "-select_streams", "V:0",
            "-show_entries", "format=start_time:stream=time_base:packet=pts,flags", "-of", "compact", url.path,
        ])
        var timeBase: (num: Int, den: Int)?
        var start = 0
        var pts: [Int] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = Dictionary(line.split(separator: "|").dropFirst().compactMap { field -> (String, String)? in
                let pair = field.split(separator: "=", maxSplits: 1)
                return pair.count == 2 ? (String(pair[0]), String(pair[1])) : nil
            }, uniquingKeysWith: { first, _ in first })
            if line.hasPrefix("packet|") {
                if fields["flags"]?.hasPrefix("K") == true, let value = fields["pts"].flatMap(Int.init) { pts.append(value) }
            } else if line.hasPrefix("stream|"), let base = fields["time_base"] {
                let parts = base.split(separator: "/").compactMap { Int($0) }
                if parts.count == 2, parts[0] > 0, parts[1] > 0 { timeBase = (parts[0], parts[1]) }
            } else if line.hasPrefix("format|"), let value = fields["start_time"] {
                start = microseconds(value) ?? 0
            }
        }
        guard let timeBase else { return [] }
        return pts.map { value in
            // ceil(pts × num / den × 10⁶), in integers.
            let scaled = value * timeBase.num * 1_000_000
            let (quotient, remainder) = scaled.quotientAndRemainder(dividingBy: timeBase.den)
            return quotient + (remainder > 0 ? 1 : 0) - start
        }.sorted()
    }

    /// "12.345678" → 12345678 (ffprobe prints times with six decimals).
    static func microseconds(_ text: String) -> Int? {
        let negative = text.hasPrefix("-")
        let parts = text.drop(while: { $0 == "-" }).split(separator: ".", maxSplits: 1)
        guard let whole = parts.first.flatMap({ Int($0) }) else { return nil }
        var fraction = 0
        if parts.count == 2 {
            let digits = String(parts[1].prefix(6)).padding(toLength: 6, withPad: "0", startingAt: 0)
            guard let value = Int(digits) else { return nil }
            fraction = value
        }
        let total = whole * 1_000_000 + fraction
        return negative ? -total : total
    }

    /// `-ss`/`-t` argument for a time in whole microseconds: "2.002344".
    static func seconds(_ microseconds: Int) -> String {
        let sign = microseconds < 0 ? "-" : ""
        let value = abs(microseconds)
        return sign + String(value / 1_000_000) + "." + String(format: "%06d", value % 1_000_000)
    }

    /// Fast mode's real start: the latest keyframe at or before `time` (a microsecond of slack, so a handle parked on a
    /// keyframe stays there). Without keyframes (audio), `time` itself.
    public static func keyframe(atOrBefore time: Double, in keyframes: [Double]) -> Double {
        keyframes.last { $0 <= time + 0.000_001 } ?? keyframes.first.map { min($0, time) } ?? time
    }

    /// Cuts `input` to `spec` and places the result next to it (or in `directory`) as `<name> (trimmed).<ext>`, never
    /// overwriting anything. What `konvert-cli trim` runs; the app goes through `ToolRegistry` with `MediaTrimTool`.
    public static func run(_ input: URL, _ spec: TrimSpec, into directory: URL? = nil,
                           progress: (@Sendable (Double) -> Void)? = nil) async throws -> TrimResult {
        let work = try ConversionEngine.makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let baseName = input.deletingPathExtension().lastPathComponent
        var result = try await trim(input, spec, to: work.appendingPathComponent(baseName).appendingPathExtension(input.pathExtension),
                                    progress: progress)
        try Task.checkCancellation()
        result.output = try OutputNaming.place(result.output, in: directory ?? input.deletingLastPathComponent(),
                                               baseName: baseName + MediaTrimTool.suffix, fileExtension: input.pathExtension)
        return result
    }

    /// Writes the trimmed clip to `output` (same container as the input).
    public static func trim(_ input: URL, _ spec: TrimSpec, to output: URL,
                            progress: (@Sendable (Double) -> Void)? = nil) async throws -> TrimResult {
        let name = input.lastPathComponent
        let probe = try await Probe.inspect(input)
        guard let duration = probe.duration, duration > 0 else { throw ConversionError.unreadable(name) }
        let start = max(spec.start, 0)
        let end = min(spec.end, duration)
        guard end - start >= 0.01 else {
            throw ConversionError.unsupported("\(name): the out point must come after the in point")
        }
        if start <= wholeClipSlack, end >= duration - wholeClipSlack {
            throw ConversionError.nothingToGain("Nothing to trim: in and out are the whole of \(name)")
        }
        let hasVideo = probe.videoCodec != nil
        let frame = 1 / (probe.frameRate ?? 30)
        // PCM, FLAC and ALAC re-encode losslessly and to the sample, so "fast" has nothing to win there; a stream copy
        // would end on a whole packet (PCM: up to 0.1 s late).
        let losslessAudio = !hasVideo && probe.audioCodec.map(Self.isLossless) == true

        if spec.mode == .fast, !losslessAudio {
            let keyframes = hasVideo ? try await keyframeMicroseconds(of: input) : []
            let startMicros = Int((start * 1_000_000).rounded())
            let cut = hasVideo ? keyframes.last { $0 <= startMicros + 1 } : startMicros
            if let cut {
                let endMicros = Int((end * 1_000_000).rounded())
                try await copy(input, from: cut, length: endMicros - cut, probe: probe, to: output)
                let begin = Double(cut) / 1_000_000
                if !hasVideo { return TrimResult(output: output, start: begin, end: end, mode: .fast, fellBack: false) }
                if try await landed(output, expectedLength: end - begin, frame: frame) {
                    return TrimResult(output: output, start: begin, end: end, mode: .fast, fellBack: false)
                }
            }
            // No keyframe known, or the copy didn't start where it should: re-encode the segment instead.
            var result = try await trim(input, TrimSpec(start: start, end: end, mode: .exact), to: output, progress: progress)
            result.fellBack = true
            return result
        }
        // The first frame kept is the one at or after the in point; seeking right onto it starts the video at 0 (between
        // frames, the encoder's 1/fps time base would round it to one frame in and leave the sound early).
        let first = hasVideo ? min((start / frame - 0.000_1).rounded(.up) * frame, end - 0.01) : start
        try await encode(input, from: first, to: end, probe: probe, output: output, progress: progress)
        return TrimResult(output: output, start: first, end: end, mode: .exact, fellBack: false)
    }

    static func isLossless(_ audioCodec: String) -> Bool {
        audioCodec.hasPrefix("pcm_") || audioCodec == "flac" || audioCodec == "alac"
    }

    /// Stream copy of [cut, cut + length] (microseconds). Video, its first audio tracks; data tracks (iPhone's timed
    /// metadata) are left out, tags and the display matrix (rotation) are kept.
    static func copy(_ input: URL, from cut: Int, length: Int, probe: Probe, to output: URL) async throws {
        var arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y",
                         "-ss", seconds(cut), "-i", input.path, "-t", seconds(length)]
        if probe.videoCodec != nil {
            arguments += ["-map", "0:V:0", "-map", "0:a?", "-c", "copy"]
            if probe.videoCodec == "hevc" { arguments += ["-tag:v", "hvc1"] }
        } else {
            arguments += ["-map", "0:a", "-c", "copy"]
        }
        arguments += ["-map_metadata", "0", "-map_chapters", "-1"] + MediaOps.movFlags(output, keepTags: true)
        try await Tools.run("ffmpeg", arguments + [output.path])
    }

    /// The accurate-seek check: the copy starts on a keyframe and its video lasts what it should, within a few frames
    /// (B-frame reordering at the out point adds a frame or two). Starting a whole GOP early fails it.
    static func landed(_ output: URL, expectedLength: Double, frame: Double) async throws -> Bool {
        let text = try await Tools.capture("ffprobe", [
            "-v", "error", "-select_streams", "V:0", "-read_intervals", "%+#1",
            "-show_entries", "stream=duration:packet=pts_time,flags", "-of", "compact", output.path,
        ])
        var firstFlags: String?
        var length: Double?
        for line in text.split(whereSeparator: \.isNewline) {
            for field in line.split(separator: "|") {
                if line.hasPrefix("packet|"), firstFlags == nil, field.hasPrefix("flags=") { firstFlags = String(field.dropFirst(6)) }
                if line.hasPrefix("stream|"), field.hasPrefix("duration=") { length = Double(field.dropFirst(9)) }
            }
        }
        guard firstFlags?.hasPrefix("K") == true, let length else { return false }
        return abs(length - expectedLength) <= max(0.25, 4 * frame)
    }

    /// Re-encodes [start, end]: frames before `start` are decoded and dropped (accurate seek).
    static func encode(_ input: URL, from start: Double, to end: Double, probe: Probe, output: URL,
                       progress: (@Sendable (Double) -> Void)?) async throws {
        let range = ["-ss", seconds(Int((start * 1_000_000).rounded()))]
        let length = ["-t", seconds(Int(((end - start) * 1_000_000).rounded()))]
        let request = ToolRequest(input: input, output: output, workDirectory: output.deletingLastPathComponent(),
                                  options: ConversionOptions(progress: progress))
        if probe.videoCodec != nil {
            let target = MediaOps.sourceBitRate(probe, input) ?? MediaOps.ceilingBitRate(probe)
            try await MediaOps.encode(request, probe: probe, hevc: probe.videoCodec == "hevc", bitRate: Int(target),
                                      filter: nil, reencodeAudio: true, inputOptions: range, outputOptions: length,
                                      outputDuration: end - start)
        } else {
            try await MediaOps.encodeAudio(request, probe: probe, filter: nil, inputOptions: range, outputOptions: length,
                                           outputDuration: end - start)
        }
    }
}

/// ⇧⌥ "Trim…" for video and audio: the app opens the trim window (in/out handles, fast or exact) instead of running it
/// straight away; the window's choice reaches `run` as `options.trim`. `konvert-cli trim` calls `MediaTrim.run`.
public struct MediaTrimTool: Tool {
    public static let toolID = "trim-media"
    static let suffix = " (trimmed)"

    public let id = MediaTrimTool.toolID
    public let name = "Trim…"
    public let nameSuffix = MediaTrimTool.suffix
    public var isInteractive: Bool { true }

    public init() {}

    public func applies(to input: ToolInput) -> Bool {
        input == .video || input == .audio
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        guard let spec = request.options.trim else {
            throw ConversionError.nothingToGain("Trim… needs in and out points (the trim window, or konvert-cli trim)")
        }
        let result = try await MediaTrim.trim(request.input, spec, to: request.output, progress: request.options.progress)
        return .file(result.output)
    }
}
