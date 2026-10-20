import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Raster images via ImageIO; WebP output via cwebp, AVIF via ffmpeg's SVT-AV1 (ImageIO decodes both but encodes
/// neither).
public struct ImageConverter: Converter {
    private let injectedCapabilities: FFmpegCapabilities?

    /// - Parameter capabilities: what ffmpeg can encode (AVIF needs libsvtav1); nil = the installed one's.
    public init(capabilities: FFmpegCapabilities? = nil) {
        injectedCapabilities = capabilities
    }

    /// Wheel order: most used first. With AVIF an image's wheel has 11 slices: two rings, the first six inside.
    static let wheel: [Format] = [.jpg, .png, .heic, .webp, .avif, .pdf, .tiff, .gif, .ico, .icns, .bmp, .jp2]
    static let readableTypes = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
    static let writableTypes = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
    static let hasCWebP = Tools.path("cwebp") != nil

    static func canWrite(_ format: Format) -> Bool {
        switch format {
        case .webp: hasCWebP || writableTypes.contains(format.typeIdentifier)
        default: format.kind == .image || format == .pdf ? writableTypes.contains(format.typeIdentifier) : false
        }
    }

    public func outputs(for type: UTType) -> [Format] {
        guard type.conforms(to: .image), Self.readableTypes.contains(type.identifier) else { return [] }
        return Self.wheel.filter { format in
            guard format.typeIdentifier != type.identifier else { return false }
            return format == .avif ? canWriteAVIF : Self.canWrite(format)
        }
    }

    /// ffmpeg with SVT-AV1. Asked only for images, after the type check above.
    var canWriteAVIF: Bool {
        MediaConverter.available && (injectedCapabilities ?? .shared).avif
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        guard let source = CGImageSourceCreateWithURL(request.input as CFURL, nil),
              CGImageSourceGetCount(source) > 0
        else {
            throw ConversionError.unreadable(request.input.lastPathComponent)
        }
        switch request.format {
        case .pdf:
            try Imaging.writePDF(source, quality: max(request.options.quality, 0.9), to: request.output)
        case .ico:
            try Imaging.writeIconFamily(source, sides: [256, 128, 64, 48, 32, 16], as: .ico, to: request.output)
        case .icns:
            try Imaging.writeIconFamily(source, sides: [1024, 512, 256, 128, 32, 16], as: .icns, to: request.output)
        case .webp where !Self.writableTypes.contains(Format.webp.typeIdentifier):
            try await writeWebP(source, request)
        case .avif:
            try await AVIF.write(source, from: request.input, quality: request.options.quality, to: request.output,
                                 work: request.workDirectory, progress: request.options.progress)
        default:
            try Imaging.write(source, as: request.format, quality: request.options.quality, to: request.output)
        }
        return request.output
    }

    private func writeWebP(_ source: CGImageSource, _ request: ConversionRequest) async throws {
        let png = request.output.deletingPathExtension().appendingPathExtension("cwebp-input.png")
        defer { try? FileManager.default.removeItem(at: png) }
        try Imaging.write(source, as: .png, quality: 1, to: png)
        let quality = String(Int((request.options.quality * 100).rounded()))
        try await Tools.run("cwebp", ["-quiet", "-q", quality, "-metadata", "icc", png.path, "-o", request.output.path])
    }
}
