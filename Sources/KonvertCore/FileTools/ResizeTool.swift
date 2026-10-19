import CoreGraphics
import Foundation
import ImageIO

/// Downscales images (50 %, or a maximum long side) and videos (to 1080p/720p). Never upscales.
public struct ResizeTool: Tool {
    public enum Mode: Sendable, Equatable {
        /// Half the width and height.
        case half
        /// Long side at most this many pixels.
        case maxSide(Int)
        /// Video short side (1080p, 720p).
        case videoHeight(Int)
    }

    public let mode: Mode

    public init(_ mode: Mode) {
        self.mode = mode
    }

    public var id: String {
        switch mode {
        case .half: "resize-50"
        case .maxSide(let side): "resize-\(side)"
        case .videoHeight(let lines): "resize-\(lines)p"
        }
    }

    public var name: String {
        switch mode {
        case .half: "50 %"
        case .maxSide(let side): "\(side) px"
        case .videoHeight(let lines): "\(lines)p"
        }
    }

    public var nameSuffix: String {
        switch mode {
        case .half: " (half size)"
        case .maxSide(let side): " (\(side) px)"
        case .videoHeight(let lines): " (\(lines)p)"
        }
    }

    public func applies(to input: ToolInput) -> Bool {
        switch mode {
        case .videoHeight: input == .video
        case .half, .maxSide: input.editableImage != nil
        }
    }

    public func applies(to url: URL) -> Bool {
        guard let input = ToolInput.of(url), applies(to: input) else { return false }
        // Hide "2048 px" for a 1500 px image; unknown size: offer it and let run() decide.
        guard case .maxSide(let side) = mode else { return true }
        return ImageOps.pixelSize(url).map { max($0.width, $0.height) > side } ?? true
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        if case .videoHeight(let lines) = mode {
            try await MediaOps.resize(request, shortSide: lines)
            return .file(request.output)
        }
        guard let format = ToolInput.of(request.input)?.editableImage else {
            throw ConversionError.unsupported("\(request.input.lastPathComponent) with \(name)")
        }
        let source = try ImageOps.source(request.input)
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let props = Imaging.properties(source, index)
        let longSide = max(props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let target: Int
        switch mode {
        case .half: target = longSide / 2
        case .maxSide(let side): target = side
        case .videoHeight: target = 0
        }
        guard target > 0, longSide > target else {
            throw ConversionError.nothingToGain("\(request.input.lastPathComponent) is already \(target) px or smaller")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw ConversionError.unreadable(request.input.lastPathComponent)
        }
        // Thumbnails always come with an alpha channel; opaque photos shouldn't grow one.
        if props[kCGImagePropertyHasAlpha] as? Bool == false, image.hasAlpha {
            image = try Imaging.flattened(image)
        }
        try await ImageOps.write(image, as: format, quality: request.options.quality,
                                 metadata: ImageOps.carriedMetadataForResize(source, index), to: request.output)
        return .file(request.output)
    }
}
