import CoreGraphics
import Foundation
import ImageIO
import PDFKit

/// Turns 90° clockwise without quality loss: JPG/HEIC/TIFF get a new orientation tag (pixels untouched),
/// PNG/BMP/WebP get their pixels moved, PDFs get each page's rotation, videos their display matrix.
public struct RotateTool: Tool {
    public let id = "rotate-right"
    public let name = "Rotate ↻"
    public let nameSuffix = " (rotated)"

    /// Formats whose orientation tag every common viewer honours.
    static let tagRotated: Set<Format> = [.jpg, .heic, .tiff]

    public init() {}

    public func applies(to url: URL) -> Bool {
        switch ToolInput.of(url) {
        case .pdf, .video: true
        case let input?: input.editableImage != nil
        case nil: false
        }
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        switch ToolInput.of(request.input) {
        case .pdf:
            guard let document = PDFDocument(url: request.input) else { throw ConversionError.unreadable(request.input.lastPathComponent) }
            guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(request.input.lastPathComponent)") }
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                page.rotation = (page.rotation + 90) % 360
            }
            guard document.write(to: request.output) else { throw ConversionError.encodeFailed("PDF") }
        case .video:
            try await MediaOps.rotateRight(request)
        case .image(let format?) where ImageOps.editable.contains(format):
            try await rotateImage(format, request)
        default:
            throw ConversionError.unsupported("\(request.input.lastPathComponent) with \(name)")
        }
        return .file(request.output)
    }

    private func rotateImage(_ format: Format, _ request: ToolRequest) async throws {
        let source = try ImageOps.source(request.input)
        if Self.tagRotated.contains(format) {
            let current = ImageOps.orientation(source)
            let options: [CFString: Any] = [
                kCGImageDestinationOrientation: ImageOps.orientationRotatedRight[current] ?? 6,
                kCGImageDestinationMergeMetadata: true,
            ]
            if ImageOps.losslessCopy(source, as: format, options: options, to: request.output) { return }
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let rotated = try ImageOps.rotatedRight(try Imaging.uprightImage(source, at: index))
        // Lossless formats stay lossless; JPG/HEIC only get here if ImageIO refused the tag-only copy.
        try await ImageOps.write(rotated, as: format, quality: max(request.options.quality, 0.92),
                                 metadata: Imaging.carriedMetadata(source, index), to: request.output)
    }
}
