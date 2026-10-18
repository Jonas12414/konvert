import Foundation
import UniformTypeIdentifiers

public struct ConversionOptions: Sendable {
    /// Lossy encoder quality, 0...1.
    public var quality: Double

    public init(quality: Double = 0.85) {
        self.quality = min(max(quality, 0), 1)
    }
}

public struct ConversionRequest: Sendable {
    public let input: URL
    public let format: Format
    /// Where the converter writes. The engine moves it to its final, collision-free name.
    public let output: URL
    public let options: ConversionOptions
}

/// One family of conversions (images, PDFs, media, ...).
public protocol Converter: Sendable {
    /// Formats this converter can produce from a file of `type`. Never includes the input's own format.
    func outputs(for type: UTType) -> [Format]
    func convert(_ request: ConversionRequest) async throws
}

public enum ConversionError: LocalizedError, Sendable {
    case unsupported(String)
    case unreadable(String)
    case encodeFailed(String)
    case toolMissing(String)
    case toolFailed(tool: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let what): "Can't convert \(what)"
        case .unreadable(let file): "Couldn't read \(file)"
        case .encodeFailed(let format): "Couldn't write \(format)"
        case .toolMissing(let tool): "Missing helper tool: \(tool)"
        case .toolFailed(let tool, let message): "\(tool) failed: \(message)"
        }
    }
}
