import CoreGraphics
import Foundation
import ImageIO
import PDFKit

/// Removes location, camera, dates, faces, author and the like before sharing.
/// - JPG: lossless copy that keeps only the orientation tag (and the colour profile).
/// - HEIC/PNG/TIFF/WebP: ImageIO keeps HEIC's XMP even when told not to, so these are re-encoded from
///   upright pixels with no metadata (PNG/TIFF losslessly, HEIC/WebP at quality ≥ 0.9).
/// - PDF: empties the document info dictionary. Quartz still stamps Producer and dates when it writes.
/// - Audio/video: ffmpeg stream copy with `-map_metadata -1`; rotation survives, timed-metadata tracks don't.
public struct StripMetadataTool: Tool {
    public let id = "strip-metadata"
    public let name = "Strip metadata"
    public let nameSuffix = " (no metadata)"

    static let imageFormats: Set<Format> = [.jpg, .heic, .png, .tiff, .webp]

    public init() {}

    public func applies(to url: URL) -> Bool {
        switch ToolInput.of(url) {
        case .image(let format?): Self.imageFormats.contains(format) && ImageOps.editable.contains(format)
        case .pdf, .video, .audio: true
        default: false
        }
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        switch ToolInput.of(request.input) {
        case .pdf:
            guard let document = PDFDocument(url: request.input) else { throw ConversionError.unreadable(request.input.lastPathComponent) }
            guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(request.input.lastPathComponent)") }
            document.documentAttributes = [:]
            guard document.write(to: request.output) else { throw ConversionError.encodeFailed("PDF") }
        case .video:
            try await MediaOps.stripMetadata(request, audioOnly: false)
        case .audio:
            try await MediaOps.stripMetadata(request, audioOnly: true)
        case .image(let format?) where Self.imageFormats.contains(format):
            try await stripImage(format, request)
        default:
            throw ConversionError.unsupported("\(request.input.lastPathComponent) with \(name)")
        }
        return .file(request.output)
    }

    private func stripImage(_ format: Format, _ request: ToolRequest) async throws {
        let source = try ImageOps.source(request.input)
        if format == .jpg {
            let metadata = CGImageMetadataCreateMutable()
            let orientation = ImageOps.orientation(source)
            if orientation != 1 {
                CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyTIFFDictionary,
                                                             kCGImagePropertyTIFFOrientation, orientation as CFNumber)
            }
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: metadata,
                kCGImageDestinationMergeMetadata: false,
                kCGImageMetadataShouldExcludeGPS: true,
                kCGImageMetadataShouldExcludeXMP: true,
            ]
            if ImageOps.losslessCopy(source, as: .jpg, options: options, to: request.output) { return }
        }
        // Upright pixels, so dropping the orientation tag doesn't turn the picture.
        let image = try Imaging.uprightImage(source, at: CGImageSourceGetPrimaryImageIndex(source))
        try await ImageOps.write(image, as: format, quality: max(request.options.quality, 0.9), metadata: [:], to: request.output)
    }
}
