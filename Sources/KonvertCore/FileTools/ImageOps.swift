import CoreGraphics
import Foundation
import ImageIO

/// ImageIO plumbing for the tools. Builds on `Imaging` (decode upright, encode, carry metadata).
enum ImageOps {
    /// Image formats a tool can write back as themselves.
    static let editable: Set<Format> = Set([Format.jpg, .png, .heic, .tiff, .bmp, .webp].filter(ImageConverter.canWrite))

    static func source(_ url: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw ConversionError.unreadable(url.lastPathComponent)
        }
        return source
    }

    /// Pixel size from the file header, without decoding. Stored orientation (not rotated).
    static func pixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let props = Imaging.properties(source, CGImageSourceGetPrimaryImageIndex(source))
        guard let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (width, height)
    }

    /// Encodes as `format`; WebP goes through cwebp when ImageIO can't write it.
    static func write(_ image: CGImage, as format: Format, quality: Double, metadata: [CFString: Any] = [:], to url: URL) async throws {
        guard format == .webp, !ImageConverter.writableTypes.contains(Format.webp.typeIdentifier) else {
            return try Imaging.encode(image, as: format, quality: quality, metadata: metadata, to: url)
        }
        let png = url.deletingPathExtension().appendingPathExtension("cwebp-input.png")
        defer { try? FileManager.default.removeItem(at: png) }
        try Imaging.encode(image, as: .png, quality: 1, to: png)
        let q = String(Int((quality * 100).rounded()))
        try await Tools.run("cwebp", ["-quiet", "-q", q, "-metadata", "icc", png.path, "-o", url.path])
    }

    /// Re-encodes frames straight from the source with extra destination `properties` (quality, compression).
    /// Metadata and the orientation tag are carried over by ImageIO.
    static func recompress(_ source: CGImageSource, as format: Format, properties: [CFString: Any],
                           allFrames: Bool = false, to url: URL) throws {
        let indices = allFrames ? Array(0..<CGImageSourceGetCount(source)) : [CGImageSourceGetPrimaryImageIndex(source)]
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, indices.count, nil) else {
            throw ConversionError.encodeFailed(format.name)
        }
        for index in indices {
            CGImageDestinationAddImageFromSource(destination, source, index, properties as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.encodeFailed(format.name) }
    }

    /// Lossless copy (no recompression) with only the orientation changed or with all metadata replaced.
    /// Returns false when ImageIO can't do it for this file, so the caller can re-encode instead.
    static func losslessCopy(_ source: CGImageSource, as format: Format, options: [CFString: Any], to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, 1, nil) else {
            return false
        }
        var error: Unmanaged<CFError>?
        let ok = CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error)
        error?.release()
        if !ok { try? FileManager.default.removeItem(at: url) }
        return ok
    }

    static func orientation(_ source: CGImageSource) -> Int {
        Imaging.properties(source, CGImageSourceGetPrimaryImageIndex(source))[kCGImagePropertyOrientation] as? Int ?? 1
    }

    /// EXIF orientation after turning the displayed image another 90° clockwise.
    static let orientationRotatedRight: [Int: Int] = [1: 6, 6: 3, 3: 8, 8: 1, 2: 7, 7: 4, 4: 5, 5: 2]

    /// The image turned 90° clockwise. Lossless: pixels are moved, not resampled.
    static func rotatedRight(_ image: CGImage) throws -> CGImage {
        let width = image.width, height = image.height
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let alpha = image.hasAlpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
        let deep = image.bitsPerComponent > 8 // keep 16-bit PNG/TIFF at 16 bit
        guard let context = CGContext(data: nil, width: height, height: width, bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: alpha.rawValue)
                ?? CGContext(data: nil, width: height, height: width, bitsPerComponent: 8, bytesPerRow: 0,
                             space: space, bitmapInfo: alpha.rawValue)
        else { throw ConversionError.encodeFailed("rotated image") }
        // CoreGraphics' origin is bottom-left: turn −90° and shift up, so the old top-left lands top-right.
        context.translateBy(x: 0, y: CGFloat(width))
        context.rotate(by: -.pi / 2)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let rotated = context.makeImage() else { throw ConversionError.encodeFailed("rotated image") }
        return rotated
    }

    /// True when every pixel is fully opaque (an alpha channel that carries nothing).
    static func isOpaque(_ image: CGImage) -> Bool {
        guard image.hasAlpha else { return true }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        return stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 255 }
    }

    /// `carriedMetadata` without the stale EXIF pixel dimensions (for resized output).
    static func carriedMetadataForResize(_ source: CGImageSource, _ index: Int) -> [CFString: Any] {
        var metadata = Imaging.carriedMetadata(source, index)
        if var exif = metadata[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = nil
            exif[kCGImagePropertyExifPixelYDimension] = nil
            metadata[kCGImagePropertyExifDictionary] = exif
        }
        return metadata
    }

    static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    /// Throws `nothingToGain` unless `output` is at least 5 % smaller than `input`.
    static func requireSmaller(_ output: URL, than input: URL, hint: String = "") throws {
        guard fileSize(output) < Int(Double(fileSize(input)) * 0.95) else {
            throw ConversionError.nothingToGain("\(input.lastPathComponent) is already as small as it gets\(hint)")
        }
    }
}
