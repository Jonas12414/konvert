import Accelerate
import CoreGraphics
import Foundation

/// 8-bit straight (not premultiplied) RGBA pixels, rows top to bottom, in the image's own RGB colour space. What the
/// palette quantizer, the PNG writer, SSIM and border trimming work on.
struct RGBABitmap: Sendable {
    let width: Int
    let height: Int
    /// `width * height * 4` bytes: R, G, B, A.
    var pixels: [UInt8]
    /// The colour space the values are in (the source's own when it is RGB, else sRGB).
    let colorSpace: CGColorSpace

    init(width: Int, height: Int, pixels: [UInt8], colorSpace: CGColorSpace) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.colorSpace = colorSpace
    }

    /// Decodes without colour conversion when the image is RGB (a Display P3 screenshot stays P3); grey and CMYK
    /// images become sRGB. Alpha is un-premultiplied by vImage, so translucent colours keep their full precision.
    init(_ image: CGImage) throws {
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let space = own ?? CGColorSpace(name: CGColorSpace.sRGB),
              var format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: space,
                                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue))
        else { throw ConversionError.unreadable("image pixels") }
        var buffer = vImage_Buffer()
        guard vImageBuffer_InitWithCGImage(&buffer, &format, nil, image, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
            throw ConversionError.unreadable("image pixels")
        }
        defer { free(buffer.data) }
        let width = Int(buffer.width), height = Int(buffer.height), rowBytes = buffer.rowBytes
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { target in
            guard let to = target.baseAddress, let from = buffer.data else { return }
            for y in 0..<height {
                memcpy(to + y * width * 4, from + y * rowBytes, width * 4)
            }
        }
        self.init(width: width, height: height, pixels: pixels, colorSpace: space)
    }

    /// True when every pixel is fully opaque.
    var isOpaque: Bool {
        pixels.withUnsafeBufferPointer { p in
            var i = 3
            while i < p.count {
                if p[i] != 255 { return false }
                i += 4
            }
            return true
        }
    }

    /// A CGImage of these pixels (straight alpha, or no alpha when opaque), for ImageIO to encode.
    func makeImage() throws -> CGImage {
        let opaque = isOpaque
        let info: CGImageAlphaInfo = opaque ? .noneSkipLast : .last
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: info.rawValue), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw ConversionError.encodeFailed("image") }
        return image
    }

    /// The pixels inside `rect` (top-left origin).
    func cropped(x: Int, y: Int, width: Int, height: Int) -> RGBABitmap {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeBytes { from in
            out.withUnsafeMutableBytes { to in
                for row in 0..<height {
                    memcpy(to.baseAddress! + row * width * 4, from.baseAddress! + ((y + row) * self.width + x) * 4, width * 4)
                }
            }
        }
        return RGBABitmap(width: width, height: height, pixels: out, colorSpace: colorSpace)
    }
}
