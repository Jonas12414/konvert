import Foundation

/// ⇧⌥ "Speed 0.5×", "1.5×", "2×" for video and audio (T17p). Video: `setpts` retimes the frames and `fps` keeps the
/// source frame rate (2× drops every other frame, 0.5× shows each twice), re-encoded through VideoToolbox like the
/// other video tools (HEVC stays HEVC) at the source bit rate. Sound: `atempo`, which keeps the pitch. Audio files keep
/// their codec (PCM/FLAC/ALAC stay lossless, MP3 and AAC are re-encoded).
public struct SpeedTool: Tool {
    public let factor: Double

    public static let factors: [Double] = [0.5, 1.5, 2]

    public init(_ factor: Double) {
        self.factor = factor
    }

    /// "0.5x", "1.5x", "2x".
    var factorText: String {
        factor == factor.rounded() ? String(Int(factor)) : String(factor)
    }

    public var id: String { "speed-\(factorText)x" }
    public var name: String { "Speed \(factorText)×" }
    public var nameSuffix: String { " (\(factorText)x speed)" }

    public func applies(to input: ToolInput) -> Bool {
        input == .video || input == .audio
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let probe = try await Probe.inspect(request.input)
        let duration = probe.duration.map { $0 / factor }
        let tempo = "atempo=\(factor)"
        if probe.videoCodec != nil {
            let rate = min(probe.frameRate ?? 30, 60)
            let filter = "setpts=PTS/\(factor),fps=\(Self.rateText(rate))"
            let target = MediaOps.sourceBitRate(probe, request.input) ?? MediaOps.ceilingBitRate(probe)
            try await MediaOps.encode(request, probe: probe, hevc: probe.videoCodec == "hevc", bitRate: Int(target),
                                      filter: filter, audioFilter: probe.audioCodec == nil ? nil : tempo,
                                      reencodeAudio: true, outputDuration: duration, dropChapters: true)
        } else if probe.audioCodec != nil {
            try await MediaOps.encodeAudio(request, probe: probe, filter: tempo, outputDuration: duration)
        } else {
            throw ConversionError.unsupported("\(request.input.lastPathComponent): no video or audio")
        }
        return .file(request.output)
    }

    /// 29.97 → "29.97", 30 → "30".
    static func rateText(_ rate: Double) -> String {
        let rounded = (rate * 1000).rounded() / 1000
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}
