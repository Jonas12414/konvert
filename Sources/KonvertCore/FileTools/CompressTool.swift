import CoreGraphics
import Foundation
import ImageIO
import PDFKit

/// Smaller copy in the same format. JPG/HEIC/WebP re-encode at quality 0.7; PNG and TIFF stay lossless
/// (a lossy PNG is what the ⇧ wheel's JPG/WebP slices are for); PDFs reuse "Smaller"; video halves its bit rate.
public struct CompressTool: Tool {
    public let id = "compress"
    public let name = "Compress"
    public let nameSuffix = " (compressed)"

    static let imageQuality = 0.7
    static let imageFormats: Set<Format> = [.jpg, .heic, .webp, .png, .tiff]

    public init() {}

    public func applies(to url: URL) -> Bool {
        switch ToolInput.of(url) {
        case .image(let format?): Self.imageFormats.contains(format) && ImageOps.editable.contains(format)
        case .pdf, .video: true
        default: false
        }
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        switch ToolInput.of(request.input) {
        case .pdf:
            guard let document = PDFDocument(url: request.input) else { throw ConversionError.unreadable(request.input.lastPathComponent) }
            guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(request.input.lastPathComponent)") }
            try PDFConverter.writeSmaller(document, from: request.input, to: request.output)
        case .video:
            try await MediaOps.compress(request)
        case .image(let format?) where Self.imageFormats.contains(format):
            try await compressImage(format, request)
        default:
            throw ConversionError.unsupported("\(request.input.lastPathComponent) with \(name)")
        }
        return .file(request.output)
    }

    private func compressImage(_ format: Format, _ request: ToolRequest) async throws {
        let source = try ImageOps.source(request.input)
        let index = CGImageSourceGetPrimaryImageIndex(source)
        switch format {
        case .jpg, .heic:
            // Straight from the source: EXIF, GPS and the orientation tag stay exactly as they were.
            try ImageOps.recompress(source, as: format, properties: [kCGImageDestinationLossyCompressionQuality: Self.imageQuality],
                                    to: request.output)
        case .tiff:
            let lzw: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]]
            try ImageOps.recompress(source, as: .tiff, properties: lzw, allFrames: true, to: request.output)
        case .png:
            var image = try Imaging.uprightImage(source, at: index)
            // An alpha channel where every pixel is opaque costs a quarter of the raw data for nothing.
            if image.hasAlpha, image.bitsPerComponent == 8, ImageOps.isOpaque(image) {
                image = try Imaging.flattened(image)
            }
            try Imaging.encode(image, as: .png, quality: 1, metadata: Imaging.carriedMetadata(source, index), to: request.output)
        case .webp:
            try await ImageOps.write(try Imaging.uprightImage(source, at: index), as: .webp, quality: Self.imageQuality,
                                     to: request.output)
        default:
            throw ConversionError.unsupported("\(request.input.lastPathComponent) with \(name)")
        }
        let lossless = format == .png || format == .tiff
        try ImageOps.requireSmaller(request.output, than: request.input,
                                    hint: lossless ? " without losing quality. ⇧-drag it to JPG or WebP for a smaller copy" : "")
    }
}
