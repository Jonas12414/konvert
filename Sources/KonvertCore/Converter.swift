import Foundation
import UniformTypeIdentifiers

public struct ConversionOptions: Sendable {
    /// Lossy encoder quality, 0...1.
    public var quality: Double
    /// Called with 0...1 by converters that know how far along they are (audio/video).
    public var progress: (@Sendable (Double) -> Void)?

    public init(quality: Double = 0.85, progress: (@Sendable (Double) -> Void)? = nil) {
        self.quality = min(max(quality, 0), 1)
        self.progress = progress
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
    /// Writes the result and returns it: usually `request.output`, or a folder inside
    /// `request.workDirectory` when one input yields several files (PDF pages → images).
    func convert(_ request: ConversionRequest) async throws -> URL
}

public enum ConversionError: LocalizedError, Sendable {
    case unsupported(String)
    case unreadable(String)
    case encodeFailed(String)
    case toolMissing(String)
    case toolFailed(tool: String, message: String)
    case nothingToGain(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let what): "Can't convert \(what)"
        case .unreadable(let file): "Couldn't read \(file)"
        case .encodeFailed(let format): "Couldn't write \(format)"
        case .toolMissing(let tool): "Missing helper tool: \(tool)"
        case .toolFailed(let tool, let message): "\(tool) failed: \(message)"
        case .nothingToGain(let message): message
        }
    }
}
