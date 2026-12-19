import CoreGraphics
import Foundation
import ImageIO
import PDFKit

/// Turns 90° clockwise without quality loss: JPG/HEIC/TIFF get a new orientation tag (pixels untouched),
/// PNG/BMP/WebP get their pixels moved, PDFs get each page's rotation, videos their display matrix.
/// `RotateTool(.half)` ("Rotate 180°", T17q) is for PDFs only: every page's /Rotate goes up by 180, nothing is re-rendered.
public struct RotateTool: Tool {
    public enum Turn: Int, Sendable {
        /// 90° clockwise: images, PDFs, videos.
        case right = 90
        /// 180°: PDFs (a scan fed upside down).
        case half = 180
    }

    public let turn: Turn
    public var id: String { turn == .right ? "rotate-right" : "rotate-180" }
    public var name: String { turn == .right ? "Rotate ↻" : "Rotate 180°" }
    public let nameSuffix = " (rotated)"

    /// Formats whose orientation tag every common viewer honours.
    static let tagRotated: Set<Format> = [.jpg, .heic, .tiff]

    public init(_ turn: Turn = .right) {
        self.turn = turn
    }

    public func applies(to input: ToolInput) -> Bool {
        if turn == .half { return input == .pdf }
        return switch input {
        case .pdf, .video: true
        default: input.editableImage != nil
        }
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        switch ToolInput.of(request.input) {
        case .pdf:
            // The page dictionary's /Rotate: the content stream stays as it is.
            let document = try PDFPages.open(request.input)
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                guard let page = document.page(at: index) else { continue }
                page.rotation = (page.rotation + turn.rawValue) % 360
            }
            try PDFPages.write(document, to: request.output)
        case .video where turn == .right:
            try await MediaOps.rotateRight(request)
        case .image(let format?) where turn == .right && ImageOps.editable.contains(format):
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
