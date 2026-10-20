import Foundation
import UniformTypeIdentifiers

public struct ConversionOptions: Sendable {
    /// Lossy encoder quality, 0...1.
    public var quality: Double
    /// Called with 0...1 by converters that know how far along they are (audio/video).
    public var progress: (@Sendable (Double) -> Void)?
    /// Trim… (T17p): the range the trim window (or `konvert-cli trim`) chose. Other tools ignore it.
    public var trim: TrimSpec?
    /// Scans → searchable PDF (T17v): crop photos to the document edge, straighten them and raise the contrast a
    /// little. On by default; `konvert-cli tool scan-pdf --no-cleanup` and Settings turn it off.
    public var scanCleanup: Bool

    public init(quality: Double = 0.85, progress: (@Sendable (Double) -> Void)? = nil, trim: TrimSpec? = nil,
                scanCleanup: Bool = true) {
        self.quality = min(max(quality, 0), 1)
        self.progress = progress
        self.trim = trim
        self.scanCleanup = scanCleanup
    }
}

public struct ConversionRequest: Sendable {
    public let input: URL
    public let format: Format
    /// Suggested result path inside `workDirectory`. The engine moves the result to its final,
    /// collision-free name next to the input.
    public let output: URL
    /// Private scratch folder for this conversion, deleted afterwards.
    public let workDirectory: URL
    public let baseName: String
    public let options: ConversionOptions
}

/// One family of conversions (images, documents, PDFs, media, ...).
public protocol Converter: Sendable {
    /// Formats this converter can produce from a file of `type`, in wheel order.
    /// Never includes the input's own format.
    func outputs(for type: UTType) -> [Format]
    /// Formats from `outputs(for:)` that this specific file cannot become, with the reason shown on the greyed-out
    /// slice (a silent video can't become MP3: "no audio track"). Runs while the wheel is already visible, so it may
    /// inspect the file, but should cache its answers. Return nothing when unsure.
    func unavailableOutputs(for url: URL) async -> [Format: String]
    /// Writes the result and returns it: usually `request.output`, or a folder inside
    /// `request.workDirectory` when one input yields several files (PDF pages → images).
    func convert(_ request: ConversionRequest) async throws -> URL
}

public extension Converter {
    func unavailableOutputs(for url: URL) async -> [Format: String] { [:] }
}

public enum ConversionError: LocalizedError, Sendable {
    case unsupported(String)
    case unreadable(String)
    case encodeFailed(String)
    case toolMissing(String)
    case toolFailed(tool: String, message: String)
    case nothingToGain(String)
    case timedOut(tool: String, seconds: TimeInterval)
    case crashed(tool: String, signal: Int32)
    /// A conversion in the isolated child process hung or died: "Couldn't convert X (took too long)".
    case isolatedFailure(file: String, reason: String)
    /// An error message produced by the child process, passed through verbatim.
    case reported(String)
    /// An archive that tried to write outside its folder or to expand past the cap: nothing was extracted.
    case unsafeArchive(file: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let what): "Can't convert \(what)"
        case .unreadable(let file): "Couldn't read \(file)"
        case .encodeFailed(let format): "Couldn't write \(format)"
        case .toolMissing(let tool): "Missing helper tool: \(tool)"
        case .toolFailed(let tool, let message): "\(tool) failed: \(message)"
        case .nothingToGain(let message): message
        case .timedOut(let tool, let seconds): "\(tool) timed out after \(Int(seconds)) s"
        case .crashed(let tool, let signal): "\(tool) crashed (signal \(signal))"
        case .reported(let message): message
        case .isolatedFailure(let file, let reason): "Couldn't convert \(file) (\(reason))"
        case .unsafeArchive(let file, let reason): "Didn't extract \(file): \(reason)"
        }
    }
}
