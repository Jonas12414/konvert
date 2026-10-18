import CoreGraphics
import Foundation
import ImageIO

/// CoreGraphics/ImageIO plumbing shared by the image converters and tools.
enum Imaging {
    static let lossyFormats: Set<Format> = [.jpg, .heic, .jp2]
    /// Formats without alpha: transparent pixels are composited onto white instead of black.
    static let opaqueFormats: Set<Format> = [.jpg, .bmp]
    /// A4 long edge in points. Images without real DPI info get pages no larger than this.
    static let maxPageSide: CGFloat = 842

    static func properties(_ source: CGImageSource, _ index: Int) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
    }

    /// Decodes a frame with its EXIF orientation applied, so the pixels are upright.
    static func uprightImage(_ source: CGImageSource, at index: Int) throws -> CGImage {
        let props = properties(source, index)
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        guard let original = CGImageSourceCreateImageAtIndex(source, index, nil) else {
            throw ConversionError.unreadable("image frame \(index)")
        }
        if orientation == 1 { return original }
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height, 1),
        ]
        guard let rotated = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw ConversionError.unreadable("image frame \(index)")
        }
        // The rotated decode always carries an alpha channel; drop it again for opaque photos.
        return original.hasAlpha ? rotated : try flattened(rotated)
    }

    /// EXIF/GPS/IPTC/TIFF metadata worth carrying over, with orientation reset because
    /// the pixels are already upright.
    static let descriptiveTIFFKeys: Set<String> = [
        kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFSoftware, kCGImagePropertyTIFFDateTime,
        kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright, kCGImagePropertyTIFFImageDescription,
        kCGImagePropertyTIFFHostComputer,
    ].reduce(into: []) { $0.insert($1 as String) }

    static func carriedMetadata(_ source: CGImageSource, _ index: Int) -> [CFString: Any] {
        let props = properties(source, index)
        var kept: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
            if let value = props[key] { kept[key] = value }
        }
        // Descriptive TIFF tags only: layout tags (tiles, compression) from the source
        // would override the encoder's own settings.
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            var descriptive = tiff.filter { descriptiveTIFFKeys.contains($0.key as String) }
            descriptive[kCGImagePropertyTIFFOrientation] = 1
            kept[kCGImagePropertyTIFFDictionary] = descriptive
        }
        kept[kCGImagePropertyOrientation] = 1
        return kept
    }

    static func write(_ source: CGImageSource, as format: Format, quality: Double, to url: URL) throws {
        let count = CGImageSourceGetCount(source)
        if format == .gif && count > 1 {
            return try writeAnimatedGIF(source, frameCount: count, to: url)
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        var image = try uprightImage(source, at: index)
        if opaqueFormats.contains(format) && image.hasAlpha {
            image = try flattened(image)
        }
        try encode(image, as: format, quality: quality, metadata: carriedMetadata(source, index), to: url)
    }

    static func encode(_ image: CGImage, as format: Format, quality: Double, metadata: [CFString: Any] = [:], to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, 1, nil) else {
            throw ConversionError.encodeFailed(format.name)
        }
        var props = metadata
        if lossyFormats.contains(format) {
            props[kCGImageDestinationLossyCompressionQuality] = quality
        }
        if format == .tiff {
            var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            tiff[kCGImagePropertyTIFFCompression] = 5 // LZW: lossless, ~3x smaller than raw
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.encodeFailed(format.name) }
    }

    /// Keeps animation (animated WebP/PNG/HEICS → GIF) with per-frame delays.
    static func writeAnimatedGIF(_ source: CGImageSource, frameCount: Int, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, Format.gif.typeIdentifier as CFString, frameCount, nil) else {
            throw ConversionError.encodeFailed("GIF")
        }
        let loop = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
        CGImageDestinationSetProperties(destination, loop as CFDictionary)
        for index in 0..<frameCount {
            let image = try uprightImage(source, at: index)
            let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: frameDelay(properties(source, index))]]
            CGImageDestinationAddImage(destination, image, frame as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.encodeFailed("GIF") }
    }

    static func frameDelay(_ props: [CFString: Any]) -> Double {
        let containers: [(CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSDelayTime),
        ]
        for (dictionary, key) in containers {
            if let delay = (props[dictionary] as? [CFString: Any])?[key] as? Double, delay > 0 {
                return delay
            }
        }
        return 0.1
    }

    /// One page per image (every page for multi-page TIFFs). Opaque images are embedded
    /// as JPEG, otherwise CoreGraphics stores raw pixels and a phone photo becomes ~17 MB.
    static func writePDF(_ source: CGImageSource, quality: Double, to url: URL) throws {
        let isTIFF = (CGImageSourceGetType(source) as String?) == Format.tiff.typeIdentifier
        let indices = isTIFF ? Array(0..<CGImageSourceGetCount(source)) : [CGImageSourceGetPrimaryImageIndex(source)]
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else {
            throw ConversionError.encodeFailed("PDF")
        }
        for index in indices {
            let decoded = try uprightImage(source, at: index)
            let image = decoded.hasAlpha ? decoded : (jpegBacked(decoded, quality: quality) ?? decoded)
            var page = pageRect(for: image, dpi: properties(source, index)[kCGImagePropertyDPIWidth] as? Double)
            context.beginPage(mediaBox: &page)
            context.interpolationQuality = .high
            context.draw(image, in: page)
            context.endPage()
        }
        context.closePDF()
    }

    /// Re-encodes as JPEG so PDF contexts embed it as DCT data instead of raw pixels.
    static func jpegBacked(_ image: CGImage, quality: Double) -> CGImage? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, Format.jpg.typeIdentifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func pageRect(for image: CGImage, dpi: Double?) -> CGRect {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        if let dpi, dpi > 72 {
            return CGRect(x: 0, y: 0, width: width * 72 / dpi, height: height * 72 / dpi)
        }
        // No usable DPI: 1 px = 1 pt, but shrink oversized photos to A4 size (pixels are kept).
        let scale = min(1, maxPageSide / max(width, height))
        return CGRect(x: 0, y: 0, width: width * scale, height: height * scale)
    }

    /// ICO/ICNS: the image fitted onto square transparent canvases, one per size.
    static func writeIconFamily(_ source: CGImageSource, sides: [Int], as format: Format, to url: URL) throws {
        let image = try uprightImage(source, at: CGImageSourceGetPrimaryImageIndex(source))
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, sides.count, nil) else {
            throw ConversionError.encodeFailed(format.name)
        }
        for side in sides {
            CGImageDestinationAddImage(destination, try squareCanvas(image, side: side), nil)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.encodeFailed(format.name) }
    }

    static func squareCanvas(_ image: CGImage, side: Int) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ConversionError.encodeFailed("icon") }
        let scale = min(CGFloat(side) / CGFloat(image.width), CGFloat(side) / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                                       width: size.width, height: size.height))
        guard let result = context.makeImage() else { throw ConversionError.encodeFailed("icon") }
        return result
    }

    static func flattened(_ image: CGImage) throws -> CGImage {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let ownSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        for space in [ownSpace, CGColorSpace(name: CGColorSpace.sRGB)].compactMap({ $0 }) {
            guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { continue }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(rect)
            context.draw(image, in: rect)
            if let result = context.makeImage() { return result }
        }
        throw ConversionError.encodeFailed("flattened image")
    }
}

extension CGImage {
    var hasAlpha: Bool {
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }
}
