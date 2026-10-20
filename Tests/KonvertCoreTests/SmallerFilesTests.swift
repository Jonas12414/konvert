import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// T17m fixtures, all drawn here: app screenshots (window chrome, anti-aliased text, a soft shadow), a smooth gradient,
/// pages with margins (PNG and PDF), and ffmpeg test clips. Never a real file.
enum SmallerFixture {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    static func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha)
    }

    /// Draws `text` with its baseline at `y` points from the top.
    static func text(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, bold: Bool = false, color: CGColor,
                     in context: CGContext, height: CGFloat) {
        let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]))
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: height - y)
        CTLineDraw(line, context)
    }

    static let paragraph = [
        "Konvert turns files into other files right where you drop them. Hold Shift while dragging,",
        "pick a format on the wheel, and the converted copy lands next to the original. Nothing is",
        "uploaded: images, documents, audio and video are converted on this Mac. Die Umwandlung läuft",
        "vollständig offline, auch für größere Dateien. Screenshots werden mit einer Palette kleiner.",
    ]

    /// A synthetic app screenshot at `scale` points-to-pixels: title bar with traffic lights, a sidebar with a selected
    /// row, a heading, paragraphs, a zebra table, a blue button, a progress bar, an avatar gradient, and a soft window
    /// shadow. `window`: transparent around the window (⌘⇧4 + Space); else a desktop gradient behind it.
    static func screenshot(width: Int, height: Int, scale: CGFloat = 1, window: Bool = false, variant: Int = 0,
                           space: CGColorSpace = sRGB) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: (window ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue))
        let w = CGFloat(width) / scale, h = CGFloat(height) / scale
        context.scaleBy(x: scale, y: scale)
        if !window {
            let wallpaper = try #require(CGGradient(colorsSpace: sRGB, colors: [color(0x3A2F6B), color(0x2E6FB0), color(0x7FB7D9)] as CFArray,
                                                    locations: [0, 0.6, 1]))
            context.drawLinearGradient(wallpaper, start: .zero, end: CGPoint(x: w, y: h), options: [])
        }
        let frame = CGRect(x: 40, y: 40, width: w - 80, height: h - 80)
        let body = CGPath(roundedRect: frame, cornerWidth: 10, cornerHeight: 10, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: CGColor(gray: 0, alpha: 0.45))
        context.addPath(body)
        context.setFillColor(color(0xFFFFFF))
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(body)
        context.clip()
        // Title bar, traffic lights, sidebar.
        context.setFillColor(color(0xECECEC))
        context.fill(CGRect(x: frame.minX, y: frame.maxY - 28, width: frame.width, height: 28))
        for (i, hex) in [UInt32(0xFF5F57), 0xFEBC2E, 0x28C840].enumerated() {
            context.setFillColor(color(hex))
            context.fillEllipse(in: CGRect(x: frame.minX + 12 + CGFloat(i) * 20, y: frame.maxY - 20, width: 12, height: 12))
        }
        let sidebar = CGRect(x: frame.minX, y: frame.minY, width: 180, height: frame.height - 28)
        context.setFillColor(color(0xF2F2F7))
        context.fill(sidebar)
        let items = ["Recents", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "iCloud Drive", "Shared"]
        for (row, item) in items.enumerated() {
            let top = h - frame.maxY + 50 + CGFloat(row) * 26
            if row == 2 + variant % 3 {
                context.setFillColor(color(0x0A84FF))
                context.fill(CGRect(x: sidebar.minX + 8, y: h - top - 18, width: sidebar.width - 16, height: 24))
            }
            context.setFillColor(color(row == 2 + variant % 3 ? 0xFFFFFF : 0x8E8E93))
            context.fillEllipse(in: CGRect(x: sidebar.minX + 16, y: h - top - 12, width: 12, height: 12))
            text(item, x: sidebar.minX + 36, y: top, size: 13, color: row == 2 + variant % 3 ? color(0xFFFFFF) : color(0x1C1C1E),
                 in: context, height: h)
        }
        // Content: heading, paragraphs, table, button, progress bar, avatar.
        let left = sidebar.maxX + 24
        var baseline = h - frame.maxY + 70
        text(["Smaller files", "Kleinere Dateien", "Release notes"][variant % 3], x: left, y: baseline, size: 22, bold: true,
             color: color(0x1C1C1E), in: context, height: h)
        baseline += 30
        for _ in 0..<2 {
            for line in paragraph {
                text(line, x: left, y: baseline, size: 13, color: color(0x3A3A3C), in: context, height: h)
                baseline += 19
            }
            baseline += 12
        }
        for row in 0..<8 {
            let y = h - baseline - CGFloat(row) * 24
            if row % 2 == 1 {
                context.setFillColor(color(0xF5F5F7))
                context.fill(CGRect(x: left - 6, y: y - 7, width: frame.maxX - left - 18, height: 24))
            }
            let cells = ["IMG_\(4210 + row).png", "\(2 + row).\(row * 7 % 10) MB", "PNG image", "20 Oct 2026 at 1\(row):0\(row)"]
            for (column, cell) in cells.enumerated() {
                text(cell, x: left + CGFloat(column) * 170, y: baseline + CGFloat(row) * 24, size: 12, color: color(0x1C1C1E),
                     in: context, height: h)
            }
        }
        baseline += 8 * 24 + 20
        let button = CGRect(x: left, y: h - baseline - 8, width: 120, height: 30)
        context.addPath(CGPath(roundedRect: button, cornerWidth: 7, cornerHeight: 7, transform: nil))
        context.setFillColor(color(0x0A84FF))
        context.fillPath()
        text("Convert", x: left + 34, y: baseline + 12, size: 14, bold: true, color: color(0xFFFFFF), in: context, height: h)
        let bar = CGRect(x: left + 150, y: h - baseline + 2, width: 260, height: 8)
        context.saveGState()
        context.addPath(CGPath(roundedRect: bar, cornerWidth: 4, cornerHeight: 4, transform: nil))
        context.clip()
        let progress = try #require(CGGradient(colorsSpace: sRGB, colors: [color(0x34C759), color(0x0A84FF)] as CFArray, locations: [0, 1]))
        context.drawLinearGradient(progress, start: CGPoint(x: bar.minX, y: 0), end: CGPoint(x: bar.maxX, y: 0), options: [])
        context.restoreGState()
        let avatar = CGRect(x: frame.maxX - 90, y: frame.maxY - 100, width: 56, height: 56)
        context.saveGState()
        context.addEllipse(in: avatar)
        context.clip()
        let skin = try #require(CGGradient(colorsSpace: sRGB, colors: [color(0xFFD7A8), color(0xE08E5B)] as CFArray, locations: [0, 1]))
        context.drawRadialGradient(skin, startCenter: CGPoint(x: avatar.midX - 8, y: avatar.midY + 8), startRadius: 2,
                                   endCenter: CGPoint(x: avatar.midX, y: avatar.midY), endRadius: 32, options: [])
        context.restoreGState()
        context.restoreGState()
        return try #require(context.makeImage())
    }

    /// A smooth 2D gradient: tens of thousands of colours, no edges.
    static func gradient(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = try #require(CGGradient(colorsSpace: sRGB, colors: [color(0xFF6B35), color(0x7B2FF7), color(0x00C2A8)] as CFArray,
                                               locations: [0, 0.5, 1]))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        let glow = try #require(CGGradient(colorsSpace: sRGB, colors: [CGColor(gray: 1, alpha: 0.6), CGColor(gray: 1, alpha: 0)] as CFArray,
                                           locations: [0, 1]))
        context.drawRadialGradient(glow, startCenter: CGPoint(x: width / 3, y: height / 2), startRadius: 0,
                                   endCenter: CGPoint(x: width / 3, y: height / 2), endRadius: CGFloat(height) / 2, options: [])
        return try #require(context.makeImage())
    }

    /// A photo-like landscape for the AVIF numbers: sky gradient, sun glow, clouds, three ridges, a forest of small trees,
    /// a lake with ripples, and light sensor grain. Synthetic, so only indicative for real photos.
    static func landscape(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: displayP3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let w = CGFloat(width), h = CGFloat(height)
        let sky = try #require(CGGradient(colorsSpace: sRGB, colors: [color(0x1B3A6B), color(0x6A8FC7), color(0xF2C08A)] as CFArray,
                                          locations: [0, 0.65, 1]))
        context.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.45), options: [.drawsAfterEndLocation])
        let sun = try #require(CGGradient(colorsSpace: sRGB, colors: [color(0xFFF4D6), color(0xFFD08A, alpha: 0)] as CFArray,
                                          locations: [0, 1]))
        context.drawRadialGradient(sun, startCenter: CGPoint(x: w * 0.68, y: h * 0.58), startRadius: 0,
                                   endCenter: CGPoint(x: w * 0.68, y: h * 0.58), endRadius: h * 0.3, options: [])
        for (ridge, (base, top)) in [(0x3D4F6B, 0x6E7FA0), (0x2E3D2F, 0x56704A), (0x1E2A1C, 0x3C5236)].enumerated() {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: h * 0.3))
            var x: CGFloat = 0
            var state = UInt64(ridge + 1) * 0x9E37_79B9
            while x <= w {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let jitter = CGFloat(state >> 40) / CGFloat(1 << 24)
                path.addLine(to: CGPoint(x: x, y: h * (0.42 + 0.08 * sin(x / w * 7 + CGFloat(ridge) * 2) - 0.06 * CGFloat(ridge))
                                         + jitter * h * 0.02))
                x += w / 60
            }
            path.addLine(to: CGPoint(x: w, y: h * 0.3))
            path.closeSubpath()
            context.saveGState()
            context.addPath(path)
            context.clip()
            let fill = try #require(CGGradient(colorsSpace: sRGB, colors: [color(UInt32(base)), color(UInt32(top))] as CFArray,
                                               locations: [0, 1]))
            context.drawLinearGradient(fill, start: CGPoint(x: 0, y: h * 0.3), end: CGPoint(x: 0, y: h * 0.55), options: [])
            context.restoreGState()
        }
        let lake = try #require(CGGradient(colorsSpace: sRGB, colors: [color(0xC9A27A), color(0x4B6A93), color(0x1B2F4F)] as CFArray,
                                           locations: [0, 0.4, 1]))
        context.drawLinearGradient(lake, start: CGPoint(x: 0, y: h * 0.3), end: .zero, options: [])
        var state: UInt64 = 0xC0FFEE
        func random() -> CGFloat {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(state >> 40) / CGFloat(1 << 24)
        }
        // Clouds: soft white blobs in the upper sky.
        let puff = try #require(CGGradient(colorsSpace: sRGB, colors: [CGColor(gray: 1, alpha: 0.35), CGColor(gray: 1, alpha: 0)] as CFArray,
                                           locations: [0, 1]))
        for _ in 0..<40 {
            let center = CGPoint(x: random() * w, y: h * (0.72 + 0.25 * random()))
            context.drawRadialGradient(puff, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: h * (0.03 + 0.05 * random()), options: [])
        }
        // A forest along the shore: thousands of small trees in varied greens (detail at every scale, like a photo).
        for _ in 0..<6000 {
            let x = random() * w, base = h * (0.3 + 0.07 * random()), size = h * (0.008 + 0.02 * random())
            let tree = CGMutablePath()
            tree.move(to: CGPoint(x: x - size * 0.35, y: base))
            tree.addLine(to: CGPoint(x: x, y: base + size * 1.6))
            tree.addLine(to: CGPoint(x: x + size * 0.35, y: base))
            tree.closeSubpath()
            context.addPath(tree)
            context.setFillColor(CGColor(srgbRed: 0.08 + 0.12 * random(), green: 0.2 + 0.25 * random(), blue: 0.08 + 0.1 * random(),
                                         alpha: 1))
            context.fillPath()
        }
        // Ripples on the lake.
        for _ in 0..<1500 {
            let y = h * 0.28 * random()
            context.setFillColor(CGColor(gray: 1, alpha: 0.08 + 0.12 * random()))
            context.fill(CGRect(x: random() * w, y: y, width: w * (0.01 + 0.04 * random()), height: max(1, h * 0.0012)))
        }
        guard let data = context.data else { return try #require(context.makeImage()) }
        // Light sensor grain, ±2 levels.
        let p = data.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(width * height * 4) where i % 4 != 3 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            p[i] = UInt8(clamping: Int(p[i]) + Int(state >> 62) - 2 + Int(state >> 63))
        }
        return try #require(context.makeImage())
    }

    /// `gradient` with ±3 levels of grain per channel: smooth, many colours, detail too faint for a palette.
    static func grainyGradient(width: Int, height: Int) throws -> CGImage {
        let base = try RGBABitmap(try gradient(width: width, height: height))
        var pixels = base.pixels
        var state: UInt64 = 0x5EED
        for i in pixels.indices where i % 4 != 3 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            pixels[i] = UInt8(clamping: Int(pixels[i]) + Int(state >> 61) - 3)
        }
        return try RGBABitmap(width: width, height: height, pixels: pixels, colorSpace: sRGB).makeImage()
    }

    /// Saves `image` as PNG (ImageIO, as macOS saves screenshots), with DPI if given.
    static func png(_ image: CGImage, name: String, dpi: Double? = nil, format: Format = .png, in dir: URL? = nil) throws -> URL {
        let url = try (dir ?? Fixture.directory()).appendingPathComponent(name).appendingPathExtension(format.fileExtension)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, 1, nil))
        let properties: [CFString: Any] = dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] } ?? [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// `size` canvas in `background` with a block of `content` (and a line of text in it) at `rect` (top-left origin).
    /// `noise`: ± that many levels of grain on the background plus a dust speck in the margin, like a scan.
    static func margins(size: (Int, Int), content rect: CGRect, background: CGColor = CGColor(gray: 1, alpha: 1),
                        content: CGColor = color(0x2B4C7E), noise: Int = 0) throws -> CGImage {
        let (width, height) = size
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: sRGB,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let flipped = CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)
        context.setFillColor(content)
        context.fill(flipped)
        if noise > 0, let data = context.data {
            let p = data.assumingMemoryBound(to: UInt8.self)
            var state: UInt64 = 42
            for y in 0..<height {
                for x in 0..<width where !flipped.contains(CGPoint(x: x, y: height - 1 - y)) {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    let delta = Int(state >> 59) % (noise + 1)
                    for c in 0..<3 { p[(y * width + x) * 4 + c] = UInt8(max(0, Int(p[(y * width + x) * 4 + c]) - delta)) }
                }
            }
            // One dark speck of dust, 1 px, in the top margin.
            let speck = (3 * width + width / 2) * 4
            p[speck] = 40; p[speck + 1] = 40; p[speck + 2] = 40
        }
        return try #require(context.makeImage())
    }

    /// Decoded pixels of a file (straight RGBA in sRGB), for SSIM and pixel checks.
    static func bitmap(_ url: URL) throws -> RGBABitmap {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try sRGBBitmap(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
    }

    /// An image's pixels converted to sRGB, so two files in different colour spaces compare.
    static func sRGBBitmap(_ image: CGImage) throws -> RGBABitmap {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                                 bytesPerRow: width * 4, space: sRGB,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // Un-premultiply, so it matches what RGBABitmap(image) gives.
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 0 && pixels[i + 3] < 255 {
            let a = Int(pixels[i + 3])
            for c in 0..<3 { pixels[i + c] = UInt8(min(255, (Int(pixels[i + c]) * 255 + a / 2) / a)) }
        }
        return RGBABitmap(width: width, height: height, pixels: pixels, colorSpace: sRGB)
    }

    static func image(_ url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    static func properties(_ url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    static func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
}

/// All T17m suites, one test at a time and in this order: media (waiting on ffmpeg), trim, then lossy PNG.
/// Quantizing is seconds of CPU in a debug build; run beside the other image suites at the start of a full run it
/// held back the GCD delivery `partialDeliveryConvertsWhatArrived` waits 2 s for (failed in every full run on a
/// loaded machine; passes with the lossy PNG tests last).
@Suite(.serialized) enum SmallerFilesTests {}

// MARK: - WebM, MKV, AVIF, SDR

extension SmallerFilesTests {
    @Suite(.enabled(if: MediaConverter.available, "needs ffmpeg + ffprobe"))
    struct MediaTests {
        let engine = ConversionEngine.shared
        let ffmpeg = FFmpegCapabilities.shared

        static let everything = FFmpegCapabilities(
            encoders: ["libx264", "h264_videotoolbox", "libvpx-vp9", "libopus", "libsvtav1", "aac_at", "libmp3lame"],
            filters: ["scale_vt", "hwupload", "hwdownload", "palettegen"])

        func clip(_ name: String, codec: String = "libx264", size: String = "320x240", seconds: Int = 2,
                  extra: [String] = []) async throws -> URL {
            let url = try Fixture.directory().appendingPathComponent(name)
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                           "-f", "lavfi", "-i", "testsrc2=duration=\(seconds):size=\(size):rate=30",
                                           "-f", "lavfi", "-i", "sine=frequency=440:duration=\(seconds)"]
                + extra + ["-c:v", codec, "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", url.path])
            return url
        }

        /// Two grey patches (code values 0x80 and 0xE0) encoded as 10-bit HEVC tagged `transfer` (HLG or PQ). A tone-mapped
        /// SDR copy shows them brighter than the raw code values; one that only drops the tags shows them as they are.
        func hdrClip(_ name: String, transfer: String) async throws -> URL {
            let url = try Fixture.directory().appendingPathComponent(name)
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                           "-f", "lavfi", "-i", "color=c=0x808080:size=160x96:rate=30:duration=1",
                                           "-f", "lavfi", "-i", "color=c=0xE0E0E0:size=160x96:rate=30:duration=1",
                                           "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
                                           "-filter_complex", "[0][1]hstack,format=yuv420p10le[v]", "-map", "[v]", "-map", "2:a",
                                           "-c:v", "libx265", "-x265-params", "log-level=error:colorprim=bt2020:transfer=\(transfer):colormatrix=bt2020nc",
                                           "-tag:v", "hvc1", "-c:a", "aac", "-shortest", url.path])
            return url
        }

        /// The first frame's RGB at a point, as ffmpeg decodes it.
        func pixel(_ url: URL, x: Int, y: Int) async throws -> [UInt8] {
            let raw = try Fixture.directory().appendingPathComponent("frame.rgb")
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-i", url.path, "-frames:v", "1", "-an",
                                           "-vf", "format=rgb24,crop=1:1:\(x):\(y)", "-f", "rawvideo", raw.path])
            return Array(try Data(contentsOf: raw))
        }

        func streams(_ url: URL) async throws -> [String] {
            // One CSV line per stream; a stream with side data (rotation) gets an extra field.
            try await Tools.capture("ffprobe", ["-v", "error", "-show_entries", "stream=codec_name", "-of", "csv=p=0", url.path])
                .split(separator: "\n").compactMap { $0.split(separator: ",").first.map(String.init) }
        }

        @Test func parsesEncoderAndFilterLists() {
            let encoders = """
            Encoders:
             V..... = Video
             ------
             V....D libx264              libx264 H.264 / AVC / MPEG-4 AVC / MPEG-4 part 10 (codec h264)
             V..... libsvtav1            SVT-AV1(Scalable Video Technology for AV1) encoder (codec av1)
             A....D libopus              libopus Opus (codec opus)
            """
            #expect(FFmpegCapabilities.parseEncoders(encoders) == ["libx264", "libsvtav1", "libopus"])
            let filters = """
            Filters:
              T.. = Timeline support
             TS colorspace        V->V       Convert between colorspaces.
             .. scale_vt          V->V       Scale Videotoolbox frames
             .S tonemap           V->V       Conversion to/from different dynamic ranges.
            """
            #expect(FFmpegCapabilities.parseFilters(filters) == ["colorspace", "scale_vt", "tonemap"])
            #expect(!ffmpeg.encoders.isEmpty && !ffmpeg.filters.isEmpty, "the installed ffmpeg was probed")
        }

        @Test func slicesWhoseEncoderIsMissingAreHidden() throws {
            let movie = try #require(UTType(filenameExtension: "mov")), png = UTType.png
            let full = ConversionEngine(converters: [ImageConverter(capabilities: Self.everything), MediaConverter(capabilities: Self.everything)])
            #expect(full.formats(for: movie) == [.mp4, .sdrMP4, .webm, .gif, .mp3, .m4a, .wav, .mkv])
            #expect(full.formats(for: png).contains(.avif))
            // An MP4 still gets SDR MP4: a variant of its own format, not the format itself.
            #expect(full.formats(for: .mpeg4Movie) == [.mov, .sdrMP4, .webm, .gif, .mp3, .m4a, .wav, .mkv])

            let bare = FFmpegCapabilities(encoders: ["h264_videotoolbox"], filters: [])
            let minimal = ConversionEngine(converters: [ImageConverter(capabilities: bare), MediaConverter(capabilities: bare)])
            #expect(minimal.formats(for: movie) == [.mp4, .gif, .mp3, .m4a, .wav, .mkv])
            #expect(!minimal.formats(for: png).contains(.avif))
            let none = ConversionEngine(converters: [MediaConverter(capabilities: .empty)])
            #expect(none.formats(for: movie) == [.mp4, .gif, .mp3, .m4a, .wav])
            // zscale + tonemap stand in for VideoToolbox.
            #expect(FFmpegCapabilities(encoders: ["libx264"], filters: ["zscale", "tonemap"]).toneMapping == .zscale)
            #expect(Self.everything.toneMapping == .videoToolbox)
        }

        @Test func webmIsVP9AndOpusWithProgress() async throws {
            try #require(ffmpeg.webm, "this ffmpeg has no libvpx-vp9/libopus")
            let mov = try await clip("screen.mov")
            let seen = Seen()
            let webm = try await engine.convert(mov, to: .webm, options: .init(progress: { seen.record($0) }))
            #expect(webm.lastPathComponent == "screen.webm")
            #expect(try await streams(webm) == ["vp9", "opus"])
            #expect(abs((try await Probe.inspect(webm).duration ?? 0) - 2) < 0.2)
            #expect(seen.maximum >= 0.9, "progress peaked at \(seen.maximum)")
        }

        @Test func mkvRemuxesAndKeepsRotation() async throws {
            let plain = try await clip("plain.mov")
            let mov = plain.deletingLastPathComponent().appendingPathComponent("portrait.mov")
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-display_rotation:v:0", "-90", "-i", plain.path,
                                           "-c", "copy", mov.path])
            let mkv = try await engine.convert(mov, to: .mkv)
            #expect(mkv.lastPathComponent == "portrait.mkv")
            #expect(try await streams(mkv) == ["h264", "aac"])
            #expect(try await Probe.inspect(mkv).rotation == -90)
            #expect(abs(SmallerFixture.size(mkv) - SmallerFixture.size(mov)) < SmallerFixture.size(mov) / 20, "stream copy")
        }

        @Test func mkvReencodesWhatItCantCarryAndConvertsSubtitles() async throws {
            let dir = try Fixture.directory()
            let srt = dir.appendingPathComponent("subs.srt")
            try Data("1\n00:00:00,000 --> 00:00:01,500\nHallo Welt\n".utf8).write(to: srt)
            // QuickTime Animation video + QuickTime text subtitles: neither belongs in an MKV.
            let mov = dir.appendingPathComponent("animation.mov")
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                           "-f", "lavfi", "-i", "testsrc2=duration=2:size=160x120:rate=10",
                                           "-f", "lavfi", "-i", "sine=duration=2", "-i", srt.path,
                                           "-map", "0", "-map", "1", "-map", "2", "-c:v", "qtrle", "-c:a", "aac", "-c:s", "mov_text",
                                           "-shortest", mov.path])
            #expect(try await streams(mov) == ["qtrle", "aac", "mov_text"])
            let mkv = try await engine.convert(mov, to: .mkv)
            #expect(try await streams(mkv) == ["h264", "aac", "subrip"])
        }

        @Test func avifStillIsSmallTrueToTheOriginalAndOpaque() async throws {
            try #require(ffmpeg.avif, "this ffmpeg has no libsvtav1")
            let dir = try Fixture.directory()
            let png = try SmallerFixture.png(try SmallerFixture.gradient(width: 480, height: 320), name: "sunset", in: dir)
            let avif = try await engine.convert(png, to: .avif)
            #expect(avif.lastPathComponent == "sunset.avif")
            #expect(try await streams(avif).first == "av1")
            let source = try #require(CGImageSourceCreateWithURL(avif as CFURL, nil))
            #expect(CGImageSourceGetType(source) as String? == "public.avif")
            #expect(try ToolFixture.geometry(avif) == (480, 320, 1))
            let ssim = ImageQuality.ssim(try SmallerFixture.bitmap(png), try SmallerFixture.bitmap(avif))
            #expect(ssim >= 0.95, "SSIM \(ssim)")
            #expect(SmallerFixture.size(avif) < SmallerFixture.size(try await engine.convert(png, to: .jpg)) / 2)

            // Transparency becomes white (no alpha plane with SVT-AV1); Display P3 stays P3.
            let clear = try SmallerFixture.margins(size: (64, 48), content: CGRect(x: 32, y: 0, width: 32, height: 48),
                                                   background: CGColor(gray: 0, alpha: 0))
            let flat = try await engine.convert(try SmallerFixture.png(clear, name: "logo", in: dir), to: .avif)
            let white = try Fixture.pixel(flat, x: 4, y: 24)
            #expect(white.r > 240 && white.g > 240 && white.b > 240, "\(white)")
            let p3 = try SmallerFixture.png(try SmallerFixture.screenshot(width: 320, height: 240, space: SmallerFixture.displayP3),
                                            name: "p3", in: dir)
            let p3AVIF = try await engine.convert(p3, to: .avif)
            #expect(try SmallerFixture.image(p3AVIF).colorSpace?.name == CGColorSpace.displayP3)
        }

        @Test func animatedGIFBecomesAnimatedAVIF() async throws {
            try #require(ffmpeg.avif, "this ffmpeg has no libsvtav1")
            let gif = try Fixture.directory().appendingPathComponent("loop.gif")
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=160x120:d=1:r=10",
                                           "-vf", "split[a][b];[a]palettegen[p];[b][p]paletteuse", gif.path])
            let frames = CGImageSourceGetCount(try #require(CGImageSourceCreateWithURL(gif as CFURL, nil)))
            #expect(frames == 10)
            let avif = try await engine.convert(gif, to: .avif)
            let source = try #require(CGImageSourceCreateWithURL(avif as CFURL, nil))
            #expect(CGImageSourceGetType(source) as String? == "public.avis")
            #expect(CGImageSourceGetCount(source) == frames)
            #expect(SmallerFixture.size(avif) < SmallerFixture.size(gif) / 2)
        }

        @Test func hdrVideoBecomesToneMappedSDR() async throws {
            try #require(ffmpeg.sdrMP4 && ffmpeg.encoders.contains("libx265"), "needs tone mapping and libx265 for the fixture")
            let pq = try await hdrClip("hdr10.mov", transfer: "smpte2084")
            #expect(try await Probe.inspect(pq).isHDR)
            #expect(await MediaProbeCache.ffprobe(pq)?.isHDR == true)
            #expect(await engine.availableFormats(for: [pq]).contains(.sdrMP4))
            let raw = try await pixel(pq, x: 40, y: 48)
            let sdr = try await engine.convert(pq, to: .sdrMP4)
            #expect(sdr.lastPathComponent == "hdr10 (SDR).mp4")
            let probe = try await Probe.inspect(sdr)
            #expect(probe.videoCodec == "h264" && probe.audioCodec == "aac" && probe.colorTransfer == "bt709" && !probe.isHDR)
            // PQ code value 0x80 is about 90 nits: SDR white-ish once tone-mapped, mid-grey if the tags were just dropped.
            let mapped = try await pixel(sdr, x: 40, y: 48)
            #expect(Int(raw[0]) < 140 && Int(mapped[0]) > 160, "raw \(raw) → SDR \(mapped)")

            // WebM (VP9 8-bit) and GIF from an HDR source are tone-mapped the same way.
            if ffmpeg.webm {
                let webm = try await engine.convert(pq, to: .webm)
                #expect(Int(try await pixel(webm, x: 40, y: 48)[0]) > 160)
            }
            // HLG (iPhone): the same path; its tags go and its picture stays in range.
            let hlg = try await hdrClip("iphone.mov", transfer: "arib-std-b67")
            let hlgSDR = try await engine.convert(hlg, to: .sdrMP4)
            #expect(try await Probe.inspect(hlgSDR).colorTransfer == "bt709")
        }

        @Test func sdrVideoHasNoSDRSlice() async throws {
            let mov = try await clip("plain.mov", seconds: 1)
            #expect(await engine.unavailableFormats(for: [mov])[.sdrMP4] == (ffmpeg.sdrMP4 ? "not HDR" : nil))
            await #expect(throws: ConversionError.self) {
                _ = try await engine.convert(mov, to: .sdrMP4)
            }
        }
    }
}

// MARK: - trim borders

extension SmallerFilesTests {
    @Suite struct TrimTests {
        let registry = ToolRegistry.shared

        func file(_ outcome: ToolOutcome) throws -> URL {
            guard case .file(let url) = outcome else { throw ConversionError.encodeFailed("expected a file, got \(outcome)") }
            return url
        }

        /// A two-page A4 PDF: page 1 has a box and a line of text inside (72, 100)–(400, 600) in PDF points (origin bottom
        /// left), page 2 is blank.
        static func marginPDF(in dir: URL, name: String = "letter", rotatedFirstPage: Bool = false) throws -> URL {
            let url = dir.appendingPathComponent(name).appendingPathExtension("pdf")
            let context = try #require(CGContext(url as CFURL, mediaBox: nil, nil))
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            context.beginPage(mediaBox: &box)
            context.setFillColor(SmallerFixture.color(0xDDE6F0))
            context.fill(CGRect(x: 72, y: 100, width: 328, height: 500))
            SmallerFixture.text("Invoice 2026-1017", x: 90, y: 842 - 560, size: 18, bold: true, color: CGColor(gray: 0, alpha: 1),
                                in: context, height: 842)
            context.endPage()
            context.beginPage(mediaBox: &box)
            context.endPage()
            context.closePDF()
            if rotatedFirstPage {
                let document = try #require(PDFDocument(url: url))
                document.page(at: 0)?.rotation = 90
                #expect(document.write(to: url))
            }
            return url
        }

        @Test func whiteMarginsAreCutExactly() async throws {
            let image = try SmallerFixture.margins(size: (300, 200), content: CGRect(x: 40, y: 30, width: 200, height: 100))
            let png = try SmallerFixture.png(image, name: "page")
            let out = try file(try await registry.run(TrimTool(), on: png))
            #expect(out.lastPathComponent == "page (trimmed).png")
            #expect(try ToolFixture.geometry(out) == (200, 100, 1))
            let corner = try Fixture.pixel(out, x: 0, y: 0)
            #expect(corner == (0x2B, 0x4C, 0x7E), "\(corner)")
        }

        @Test func transparentPaddingAndSolidFramesToo() async throws {
            let dir = try Fixture.directory()
            let clear = try SmallerFixture.margins(size: (120, 90), content: CGRect(x: 10, y: 20, width: 50, height: 40),
                                                   background: CGColor(gray: 0, alpha: 0))
            let out = try file(try await registry.run(TrimTool(), on: try SmallerFixture.png(clear, name: "logo", in: dir)))
            #expect(try ToolFixture.geometry(out) == (50, 40, 1))
            let framed = try SmallerFixture.margins(size: (160, 120), content: CGRect(x: 16, y: 16, width: 128, height: 88),
                                                    background: SmallerFixture.color(0x222222), content: SmallerFixture.color(0xFAFAFA))
            for format in [Format.png, .tiff, .bmp] {
                let input = try SmallerFixture.png(framed, name: "framed-\(format.id)", format: format, in: dir)
                let trimmed = try file(try await registry.run(TrimTool(), on: input))
                #expect(trimmed.pathExtension == format.fileExtension)
                #expect(try ToolFixture.geometry(trimmed) == (128, 88, 1), "\(format)")
            }
        }

        @Test func scannerNoiseAndDustAreToleratedWithinAPixel() async throws {
            let image = try SmallerFixture.margins(size: (620, 877), content: CGRect(x: 60, y: 70, width: 500, height: 740),
                                                   background: SmallerFixture.color(0xF4F1EA), noise: 10)
            let out = try file(try await registry.run(TrimTool(), on: try SmallerFixture.png(image, name: "scan")))
            let (width, height, _) = try ToolFixture.geometry(out)
            #expect(abs(width - 500) <= 1 && abs(height - 740) <= 1, "\(width)×\(height)")
        }

        @Test func nothingToTrimOrNothingButBorderIsASkip() async throws {
            let dir = try Fixture.directory()
            let blank = try SmallerFixture.margins(size: (100, 80), content: .zero)
            // A window screenshot cut tight: grey title bar on top, a sidebar down the left, white content. The corners
            // disagree, so neither the title bar nor the sidebar is mistaken for a border.
            let tight = try SmallerFixture.screenshot(width: 400, height: 300, window: true).cropping(to: CGRect(x: 40, y: 40, width: 320, height: 220))
            let cases = [("tight", try #require(tight), "No border to trim in tight.png"), ("blank", blank, "blank.png is all border"),
                         ("halves", try SmallerFixture.image(try Fixture.image(.png, name: "x", width: 100, height: 80, in: dir)),
                          "No border to trim in halves.png")]
            for (name, image, expected) in cases {
                do {
                    _ = try await registry.run(TrimTool(), on: try SmallerFixture.png(image, name: name, in: dir))
                    Issue.record("expected nothingToGain for \(name)")
                } catch ConversionError.nothingToGain(let message) {
                    #expect(message == expected)
                }
            }
        }

        @Test func pdfPagesGetACropBoxAndKeepTheirText() async throws {
            let pdf = try Self.marginPDF(in: try Fixture.directory())
            let out = try file(try await registry.run(TrimTool(), on: pdf))
            #expect(out.lastPathComponent == "letter (trimmed).pdf")
            let document = try #require(PDFDocument(url: out))
            let page = try #require(document.page(at: 0))
            let crop = page.bounds(for: .cropBox)
            // The content box, widened by the 1 pt padding and at most one 100 dpi pixel (0.72 pt).
            for (got, want) in [(crop.minX, 71.0), (crop.minY, 99.0), (crop.maxX, 401.0), (crop.maxY, 601.0)] {
                #expect(abs(got - want) <= 0.8, "crop \(crop)")
            }
            #expect(page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 595, height: 842))
            #expect(page.string?.contains("Invoice 2026-1017") == true, "text, not pixels")
            // The blank page keeps its box.
            #expect(document.page(at: 1)?.bounds(for: .cropBox) == CGRect(x: 0, y: 0, width: 595, height: 842))
        }

        @Test func rotatedPagesAreMeasuredInTheirOwnSpace() async throws {
            let pdf = try Self.marginPDF(in: try Fixture.directory(), rotatedFirstPage: true)
            let out = try file(try await registry.run(TrimTool(), on: pdf))
            let page = try #require(PDFDocument(url: out)?.page(at: 0))
            #expect(page.rotation == 90)
            let crop = page.bounds(for: .cropBox)
            #expect(abs(crop.minX - 71) <= 0.8 && abs(crop.maxY - 601) <= 0.8, "crop \(crop)")
        }

        @Test func offeredForScreenshotsScansAndPDFsNotPhotos() throws {
            let dir = try Fixture.directory()
            #expect(registry.tools(for: [try Fixture.image(.png, name: "a", in: dir)]).map(\.id).contains("trim"))
            #expect(registry.tools(for: [try Self.marginPDF(in: dir)]).map(\.id).contains("trim"))
            #expect(!registry.tools(for: [try Fixture.image(.jpg, name: "b", in: dir)]).map(\.id).contains("trim"))
            #expect(registry.tools(forTypes: [.png]).map(\.id).contains("trim"))
        }
    }
}

// MARK: - lossy PNG

extension SmallerFilesTests {
    @Suite struct LossyPNGTests {
        let registry = ToolRegistry.shared

        func file(_ outcome: ToolOutcome) throws -> URL {
            guard case .file(let url) = outcome else { throw ConversionError.encodeFailed("expected a file, got \(outcome)") }
            return url
        }

        @Test func screenshotsShrinkByMoreThanHalfAndStaySimilar() async throws {
            let dir = try Fixture.directory()
            let original = try SmallerFixture.screenshot(width: 640, height: 420)
            let png = try SmallerFixture.png(original, name: "Screenshot", in: dir)
            let out = try file(try await registry.run(CompressTool(), on: png))
            #expect(out.lastPathComponent == "Screenshot (compressed).png")
            let before = SmallerFixture.size(png), after = SmallerFixture.size(out)
            #expect(Double(after) < Double(before) * 0.4, "\(before) → \(after) bytes")
            let props = try SmallerFixture.properties(out)
            #expect(props[kCGImagePropertyIsIndexed] as? Bool == true)
            let ssim = ImageQuality.ssim(try SmallerFixture.bitmap(png), try SmallerFixture.bitmap(out))
            #expect(ssim >= 0.95, "SSIM \(ssim)")
        }

        @Test func retinaDPIAndDisplayP3ProfileAreKept() async throws {
            let image = try SmallerFixture.screenshot(width: 720, height: 480, scale: 2, variant: 1, space: SmallerFixture.displayP3)
            let png = try SmallerFixture.png(image, name: "Retina", dpi: 144)
            let out = try file(try await registry.run(CompressTool(), on: png))
            let props = try SmallerFixture.properties(out)
            #expect(props[kCGImagePropertyDPIWidth] as? Double == 144)
            #expect(props[kCGImagePropertyIsIndexed] as? Bool == true)
            // The source's profile, embedded as iCCP.
            #expect(props[kCGImagePropertyProfileName] as? String == "Display P3", "\(props)")
            #expect(ImageQuality.ssim(try SmallerFixture.bitmap(png), try SmallerFixture.bitmap(out)) >= 0.95)
        }

        @Test func windowShadowKeepsItsTransparency() async throws {
            let image = try SmallerFixture.screenshot(width: 560, height: 400, window: true, variant: 2)
            let png = try SmallerFixture.png(image, name: "Window")
            let out = try file(try await registry.run(CompressTool(), on: png))
            #expect(try SmallerFixture.properties(out)[kCGImagePropertyHasAlpha] as? Bool == true)
            let before = try SmallerFixture.bitmap(png), after = try SmallerFixture.bitmap(out)
            // The corner is clear, the window opaque, the shadow under it translucent: alpha within a few levels.
            for (x, y) in [(2, 2), (280, 200), (280, 375), (280, 382), (15, 250)] {
                let a = Int(before.pixels[(y * 560 + x) * 4 + 3]), b = Int(after.pixels[(y * 560 + x) * 4 + 3])
                #expect(abs(a - b) <= 12, "alpha at \(x),\(y): \(a) → \(b)")
            }
            #expect(before.pixels[(2 * 560 + 2) * 4 + 3] == 0)
            #expect(ImageQuality.ssim(before, after) >= 0.95)
            #expect(SmallerFixture.size(out) < SmallerFixture.size(png) / 2)
        }

        @Test func fewColoursGiveAnExactLosslessPalette() async throws {
            // Two flat colours, one translucent: 1-bit indexed, every pixel as before.
            let png = try Fixture.image(.png, name: "flat", width: 640, height: 480)
            let out = try file(try await registry.run(CompressTool(), on: png))
            #expect(try SmallerFixture.properties(out)[kCGImagePropertyDepth] as? Int == 1)
            let before = try RGBABitmap(try SmallerFixture.image(png)), after = try RGBABitmap(try SmallerFixture.image(out))
            #expect(before.pixels == after.pixels)
        }

        @Test func gradientsAreDitheredOrStayLossless() async throws {
            let png = try SmallerFixture.png(try SmallerFixture.gradient(width: 480, height: 320), name: "gradient")
            do {
                let out = try file(try await registry.run(CompressTool(), on: png))
                let ssim = ImageQuality.ssim(try SmallerFixture.bitmap(png), try SmallerFixture.bitmap(out))
                #expect(ssim >= 0.95, "SSIM \(ssim)")
                #expect(SmallerFixture.size(out) < SmallerFixture.size(png))
            } catch ConversionError.nothingToGain(let message) {
                #expect(message.contains("already as small"))
            }
        }

        @Test func fineGrainOnAGradientStaysLossless() async throws {
            // A sky with sensor grain: 256 colours can't keep grain this faint (SSIM < 0.95), so Compress falls back to a
            // lossless PNG, which gains nothing here: the original stays and nothing is written.
            let png = try SmallerFixture.png(try SmallerFixture.grainyGradient(width: 400, height: 300), name: "sky")
            #expect(try LossyPNG.make(try SmallerFixture.image(png), dpi: nil) == nil)
            do {
                let out = try file(try await registry.run(CompressTool(), on: png))
                #expect(try SmallerFixture.properties(out)[kCGImagePropertyIsIndexed] as? Bool != true)
                #expect(try SmallerFixture.bitmap(out).pixels == SmallerFixture.bitmap(png).pixels, "lossless")
            } catch ConversionError.nothingToGain(let message) {
                #expect(message.contains("already as small"), "\(message)")
            }
        }

        @Test func noiseQuantizesAboveTheQualityFloor() async throws {
            // Loud noise hides the palette's error (SSIM ≥ 0.95), as it does for pngquant: it gets quantized.
            let png = try ToolFixture.photo(.png, name: "noise", width: 320, height: 240)
            let lossy = try #require(try LossyPNG.make(try SmallerFixture.image(png), dpi: nil))
            #expect(lossy.ssim >= LossyPNG.minimumSSIM && !lossy.exact && lossy.colors <= 256)
        }

        @Test func smallerPNGFromTIFFAndBMP() async throws {
            let dir = try Fixture.directory()
            let image = try SmallerFixture.screenshot(width: 480, height: 320, variant: 1)
            for format in [Format.tiff, .bmp] {
                let input = try SmallerFixture.png(image, name: "legacy-\(format.id)", format: format, in: dir)
                #expect(registry.tools(for: [input]).map(\.id).contains("png-smaller"))
                let out = try file(try await registry.run(SmallerPNGTool(), on: input))
                #expect(out.lastPathComponent == "legacy-\(format.id) (smaller).png")
                #expect(try SmallerFixture.properties(out)[kCGImagePropertyIsIndexed] as? Bool == true)
                #expect(SmallerFixture.size(out) < SmallerFixture.size(input) / 3)
            }
            // A PNG gets this from Compress; JPG and HEIC photos would only grow.
            #expect(!registry.tools(for: [try SmallerFixture.png(image, name: "shot", in: dir)]).map(\.id).contains("png-smaller"))
            #expect(!registry.tools(for: [try Fixture.image(.jpg, name: "photo", in: dir)]).map(\.id).contains("png-smaller"))
        }

        // MARK: building blocks

        @Test func indexedPNGRoundTripsAtEveryBitDepth() throws {
            for colors in [2, 3, 10, 200] {
                let width = 37, height = 23 // odd sizes: packed rows end mid-byte
                let palette: [PaletteQuantizer.Color] = (0..<colors).map { (i: Int) -> PaletteQuantizer.Color in
                    let r = UInt8(i * 251 % 256), g = UInt8(i * 97 % 256), b = UInt8(i * 13 % 256)
                    return PaletteQuantizer.Color(r: r, g: g, b: b, a: i == 1 ? 128 : 255)
                }
                let indices: [UInt8] = (0..<(width * height)).map { (n: Int) -> UInt8 in UInt8((n * 7 + n / width) % colors) }
                let data = try IndexedPNG.encode(width: width, height: height, palette: palette, indices: indices)
                let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
                #expect(props[kCGImagePropertyDepth] as? Int == (colors <= 2 ? 1 : colors <= 4 ? 2 : colors <= 16 ? 4 : 8))
                let decoded = try RGBABitmap(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
                for i in [0, 1, 36, 37, 400, width * height - 1] {
                    let c = palette[Int(indices[i])]
                    let got = Array(decoded.pixels[(i * 4)..<(i * 4 + 4)])
                    if c.a == 255 {
                        #expect(got == [c.r, c.g, c.b, 255], "\(colors) colours, pixel \(i)")
                    } else {
                        #expect(got[3] == c.a && abs(Int(got[0]) - Int(c.r)) <= 2, "\(colors) colours, pixel \(i): \(got)")
                    }
                }
            }
        }

        @Test func adler32MatchesZlib() {
            #expect(IndexedPNG.adler32(Data("Wikipedia".utf8)) == 0x11E6_0398)
            #expect(IndexedPNG.adler32(Data()) == 1)
            #expect(IndexedPNG.adler32(Data(repeating: 0xFF, count: 100_000)) == 0x149A_302C) // zlib.adler32 in Python
        }

        @Test func quantizerKeepsAtMost256ColoursAndTheDominantOnesExact() throws {
            let bitmap = try RGBABitmap(try SmallerFixture.screenshot(width: 500, height: 340))
            let result = PaletteQuantizer.quantize(bitmap)
            #expect(!result.exact)
            #expect(result.palette.count <= 256 && result.palette.count > 64)
            #expect(result.indices.allSatisfy { Int($0) < result.palette.count })
            // The flat white of the window and the sidebar grey are in the palette exactly.
            #expect(result.palette.contains(PaletteQuantizer.Color(r: 255, g: 255, b: 255, a: 255)))
            #expect(result.palette.contains(PaletteQuantizer.Color(r: 0xF2, g: 0xF2, b: 0xF7, a: 255)))
        }

        @Test func ssimIsOneForIdenticalImagesAndDropsWithNoise() throws {
            let a = try RGBABitmap(try SmallerFixture.gradient(width: 160, height: 120))
            #expect(ImageQuality.ssim(a, a) == 1)
            var b = a
            var state: UInt64 = 7
            for i in stride(from: 0, to: b.pixels.count, by: 4) {
                state = state &* 6_364_136_223_846_793_005 &+ 1
                b.pixels[i] = UInt8(clamping: Int(b.pixels[i]) + Int(state >> 60) - 8)
            }
            let noisy = ImageQuality.ssim(a, b)
            #expect(noisy < 0.99 && noisy > 0.5, "\(noisy)")
        }

        /// Our SSIM is ffmpeg's: same windows, same constants.
        @Test(.enabled(if: MediaConverter.available, "needs ffmpeg"))
        func ssimAgreesWithFFmpeg() async throws {
            let dir = try Fixture.directory()
            let png = try SmallerFixture.png(try SmallerFixture.screenshot(width: 480, height: 320), name: "a", in: dir)
            let out = try file(try await registry.run(CompressTool(), on: png))
            let ours = ImageQuality.ssim(try SmallerFixture.bitmap(png), try SmallerFixture.bitmap(out))
            let log = dir.appendingPathComponent("ssim.log")
            try await Tools.run("ffmpeg", ["-hide_banner", "-nostdin", "-loglevel", "error", "-i", png.path, "-i", out.path, "-lavfi",
                                           "[0]format=gbrp[a];[1]format=gbrp[b];[a][b]ssim=stats_file=\(log.path)", "-f", "null", "-"])
            // stats_file: one line per frame, "n:1 R:0.98 G:0.97 B:0.99 All:0.98 (17.3)".
            let line = try String(contentsOf: log, encoding: .utf8)
            let all = try #require(line.split(separator: " ").first { $0.hasPrefix("All:") }.flatMap { Double($0.dropFirst(4)) })
            #expect(abs(ours - all) < 0.01, "ours \(ours), ffmpeg \(all)")
        }

        /// `KONVERT_SMALLER_SAMPLES=<dir> Scripts/test.sh --filter writesSmallerSamplesWhenAsked`: the fixtures behind the
        /// PR's size table (three screenshots, a gradient, margin images and PDF, a photo), as files to run the CLI on.
        @Test func writesSmallerSamplesWhenAsked() throws {
            guard let folder = ProcessInfo.processInfo.environment["KONVERT_SMALLER_SAMPLES"] else { return }
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            _ = try SmallerFixture.png(try SmallerFixture.screenshot(width: 2880, height: 1800, scale: 2, space: SmallerFixture.displayP3),
                                       name: "screenshot-retina-desktop", dpi: 144, in: dir)
            _ = try SmallerFixture.png(try SmallerFixture.screenshot(width: 1600, height: 1100, scale: 2, window: true, variant: 1),
                                       name: "screenshot-window-shadow", dpi: 144, in: dir)
            _ = try SmallerFixture.png(try SmallerFixture.screenshot(width: 1440, height: 900, variant: 2), name: "screenshot-1440", in: dir)
            _ = try SmallerFixture.png(try SmallerFixture.gradient(width: 1200, height: 800), name: "gradient", in: dir)
            _ = try SmallerFixture.png(try SmallerFixture.margins(size: (1200, 1600), content: CGRect(x: 150, y: 200, width: 900, height: 1100)),
                                       name: "margins-white", in: dir)
            _ = try SmallerFixture.png(try SmallerFixture.margins(size: (1240, 1754), content: CGRect(x: 118, y: 140, width: 1000, height: 1480),
                                                                  background: SmallerFixture.color(0xF4F1EA), noise: 10),
                                       name: "margins-scan", in: dir)
            _ = try TrimTests.marginPDF(in: dir, name: "margins")
            let photo = dir.appendingPathComponent("photo-landscape.jpg")
            let destination = try #require(CGImageDestinationCreateWithURL(photo as CFURL, Format.jpg.typeIdentifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try SmallerFixture.landscape(width: 4032, height: 3024),
                                       [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
        }
    }
}
