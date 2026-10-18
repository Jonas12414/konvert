import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Raster images via ImageIO; WebP output via cwebp (ImageIO decodes WebP but can't encode it).
public struct ImageConverter: Converter {
    public init() {}

    /// Wheel order: most used first.
    static let wheel: [Format] = [.jpg, .png, .heic, .webp, .pdf, .tiff, .gif, .ico, .icns, .bmp, .jp2]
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
        return Self.wheel.filter { $0.typeIdentifier != type.identifier && Self.canWrite($0) }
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
