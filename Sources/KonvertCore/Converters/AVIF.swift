import CoreGraphics
import Foundation
import ImageIO

/// AVIF through ffmpeg + SVT-AV1 (ImageIO reads AVIF but can't write it).
/// - Stills: ImageIO decodes (EXIF orientation applied, colours converted to sRGB, or kept in Display P3 for iPhone
///   photos), the pixels go to ffmpeg raw, SVT-AV1 encodes one all-intra frame (`avif=1`) as full-range BT.709 4:2:0
///   tagged with its primaries, so Preview and browsers show the same colours.
/// - Animated GIF: ffmpeg decodes the GIF itself (frame timing kept) into an AV1 sequence (AVIS), looping forever.
/// - No transparency: ffmpeg's AVIF muxer wants alpha as a monochrome AV1 stream, which SVT-AV1 can't encode, so
///   transparent pixels become white, as for JPG.
enum AVIF {
    /// Photo quality 0...1 → CRF (0 best … 63 worst). The default 0.85 gives 29: on the 12 MP test landscape a third
    /// of WebP's size at the same SSIM (78 KB vs 240 KB; the 0.92 JPEG was 2 MB).
    static func crf(quality: Double) -> Int {
        min(max(Int((63 - quality * 40).rounded()), 18), 55)
    }

    /// SVT-AV1 prints its configuration banner to stderr unless told otherwise; errors only.
    static let environment = ["SVT_LOG": "1"]

    static func write(_ source: CGImageSource, from input: URL, quality: Double, to output: URL, work: URL,
                      progress: (@Sendable (Double) -> Void)?) async throws {
        let isGIF = (CGImageSourceGetType(source) as String?) == Format.gif.typeIdentifier
        if isGIF, CGImageSourceGetCount(source) > 1 {
            try await writeAnimated(gif: input, quality: quality, to: output, progress: progress)
        } else {
            try await writeStill(source, quality: quality, to: output, work: work)
        }
    }

    static func writeStill(_ source: CGImageSource, quality: Double, to output: URL, work: URL) async throws {
        let image = try Imaging.uprightImage(source, at: CGImageSourceGetPrimaryImageIndex(source))
        let displayP3 = image.colorSpace?.name == CGColorSpace.displayP3
        guard let space = CGColorSpace(name: displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB) else {
            throw ConversionError.encodeFailed("AVIF")
        }
        let width = image.width, height = image.height
        var pixels = Data(count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(rect)
            context.draw(image, in: rect)
            return true
        }
        guard drawn else { throw ConversionError.encodeFailed("AVIF") }
        let raw = work.appendingPathComponent("avif-input-\(UUID().uuidString).rgb")
        try pixels.write(to: raw)
        defer { try? FileManager.default.removeItem(at: raw) }

        try await Tools.run("ffmpeg", [
            "-hide_banner", "-nostdin", "-loglevel", "error", "-y",
            "-f", "rawvideo", "-pix_fmt", "rgb0", "-s", "\(width)x\(height)", "-i", raw.path,
            "-frames:v", "1", "-vf", yuvFilter(primaries: displayP3 ? "smpte432" : "bt709"),
            "-c:v", "libsvtav1", "-crf", String(crf(quality: quality)), "-preset", "6", "-svtav1-params", "avif=1",
            output.path,
        ], environment: environment)
    }

    static func writeAnimated(gif: URL, quality: Double, to output: URL, progress: (@Sendable (Double) -> Void)?) async throws {
        // Transparent GIF pixels: a white copy of each frame underneath, the frame itself on top.
        let flatten = "[0:v]format=rgba,split[a][b];[a]drawbox=c=white@1:t=fill[w];[w][b]overlay=format=rgb,"
            + yuvFilter(primaries: "bt709")
        let duration = try? await Probe.inspect(gif).duration
        try await MediaConverter.runFFmpeg([
            "-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-i", gif.path,
            "-filter_complex", flatten,
            "-c:v", "libsvtav1", "-crf", String(crf(quality: quality)), "-preset", "8", "-loop", "0",
            "-progress", "pipe:1", "-nostats", output.path,
        ], duration: duration, progress: progress, environment: environment)
    }

    /// RGB → full-range BT.709 YUV 4:2:0 with the colour tags written into the file (sRGB transfer).
    static func yuvFilter(primaries: String) -> String {
        "scale=out_color_matrix=bt709:out_range=pc:flags=accurate_rnd+full_chroma_int,format=yuv420p,"
            + "setparams=range=pc:color_primaries=\(primaries):color_trc=iec61966-2-1:colorspace=bt709"
    }
}
