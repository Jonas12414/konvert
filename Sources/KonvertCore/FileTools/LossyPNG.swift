import CoreGraphics
import Foundation
import ImageIO

/// Lossy PNG, pngquant-style: at most 256 colours (`PaletteQuantizer`), written as an indexed PNG (`IndexedPNG`) with
/// the colour profile and DPI kept. Refused when it would look worse than `minimumSSIM` against the original; then the
/// caller falls back to a lossless PNG or to the original. Used by Compress (PNG) and Smaller PNG (TIFF, BMP).
enum LossyPNG {
    /// The quality floor: SSIM against the original (ffmpeg's definition, `ImageQuality`). Screenshots land at
    /// 0.98–1.0; a photo saved as PNG usually lands below and stays lossless.
    static let minimumSSIM = 0.95

    struct Result {
        let data: Data
        /// 1 for an exact palette.
        let ssim: Double
        let colors: Int
        /// The image had ≤ 256 colours: nothing was lost.
        let exact: Bool
    }

    /// The indexed PNG for `image`, or nil when 256 colours can't hold it at `minimumSSIM`.
    static func make(_ image: CGImage, dpi: (x: Double, y: Double)?, minimumSSIM: Double = minimumSSIM) throws -> Result? {
        let bitmap = try RGBABitmap(image)
        // Undithered first: cheap (flat areas repeat colours) and SSIM's best case, since SSIM counts dither grain as
        // lost structure. Below the floor undithered, dithering can't pass either: give up early (photos, noise).
        var quantized = PaletteQuantizer.quantize(bitmap, dither: false)
        var ssim = 1.0
        if !quantized.exact {
            try Task.checkCancellation()
            ssim = ImageQuality.ssim(bitmap, render(quantized, like: bitmap))
            guard ssim >= minimumSSIM else { return nil }
            // Dithered looks better in gradients and shadows (no bands); kept while it stays above the floor.
            try Task.checkCancellation()
            var dithered = quantized
            dithered.indices = PaletteQuantizer.remap(bitmap, palette: quantized.palette, dither: true)
            let ditheredSSIM = ImageQuality.ssim(bitmap, render(dithered, like: bitmap))
            if ditheredSSIM >= minimumSSIM {
                quantized = dithered
                ssim = ditheredSSIM
            }
        }
        let data = try IndexedPNG.encode(width: bitmap.width, height: bitmap.height, palette: quantized.palette,
                                         indices: quantized.indices,
                                         options: .init(colorSpace: bitmap.colorSpace, dpi: dpi))
        return Result(data: data, ssim: ssim, colors: quantized.palette.count, exact: quantized.exact)
    }

    /// The quantized image as pixels again, to measure what it lost.
    static func render(_ quantized: PaletteQuantizer.Result, like bitmap: RGBABitmap) -> RGBABitmap {
        let count = quantized.indices.count
        var pixels = [UInt8](repeating: 0, count: count * 4)
        let palette = quantized.palette.flatMap { [$0.r, $0.g, $0.b, $0.a] }
        quantized.indices.withUnsafeBufferPointer { indexBuffer in
            palette.withUnsafeBufferPointer { paletteBuffer in
                pixels.withUnsafeMutableBufferPointer { pixelBuffer in
                    guard let indices = indexBuffer.baseAddress, let colors = paletteBuffer.baseAddress,
                          let out = pixelBuffer.baseAddress else { return }
                    var i = 0
                    while i < count {
                        (out + i * 4).update(from: colors + Int(indices[i]) * 4, count: 4)
                        i += 1
                    }
                }
            }
        }
        return RGBABitmap(width: bitmap.width, height: bitmap.height, pixels: pixels, colorSpace: bitmap.colorSpace)
    }

    /// The source's DPI, for the pHYs chunk.
    static func dpi(_ properties: [CFString: Any]) -> (x: Double, y: Double)? {
        guard let x = properties[kCGImagePropertyDPIWidth] as? Double, let y = properties[kCGImagePropertyDPIHeight] as? Double,
              x > 0, y > 0 else { return nil }
        return (x, y)
    }
}

/// ⇧⌥ "Smaller PNG": a lossless-looking palette PNG from a TIFF or BMP (old screenshots, scans of drawings). For PNGs
/// the same thing is what Compress does, so this tool isn't offered for them; JPG/HEIC photos would only grow.
public struct SmallerPNGTool: Tool {
    public let id = "png-smaller"
    public let name = "Smaller PNG"
    public let nameSuffix = " (smaller)"

    static let sources: Set<Format> = [.tiff, .bmp]

    public init() {}

    public func applies(to input: ToolInput) -> Bool {
        guard case .image(let format?) = input else { return false }
        return Self.sources.contains(format)
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let source = try ImageOps.source(request.input)
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let image = try Imaging.uprightImage(source, at: index)
        let output = request.workDirectory.appendingPathComponent(request.output.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("png")
        if let lossy = try LossyPNG.make(image, dpi: LossyPNG.dpi(Imaging.properties(source, index))) {
            try lossy.data.write(to: output)
        } else {
            // Too many colours for a palette: a plain PNG is still the PNG that was asked for.
            try Imaging.encode(image, as: .png, quality: 1, metadata: Imaging.carriedMetadata(source, index), to: output)
        }
        try ImageOps.requireSmaller(output, than: request.input)
        return .file(output)
    }
}
