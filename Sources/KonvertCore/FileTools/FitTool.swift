import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Quartz

/// "Fit for…" (T17y): a copy that fits under a size limit, so it goes through WhatsApp (16 MB), Mail (20 MB) or a
/// limit typed in (Custom…). Video → H.264 MP4 (VideoToolbox) at a bit rate computed from the limit, 720p when the
/// picture would get too starved, AAC 96 kbps; photos → JPEG, long side ≤ 2560 px, the best quality that fits; PDFs →
/// the "Smaller PDF" re-save, then images downsampled step by step (Quartz filter, text and vectors stay).
/// The note is the toast's "14.8 MB ✓ fits"; when even the lowest setting is too big, the smallest result is kept and the
/// note says it doesn't fit.
public struct FitTool: Tool {
    public enum Preset: String, Sendable, CaseIterable {
        case whatsapp, mail, custom
    }

    /// Decimal megabytes, the way Finder counts: under WhatsApp's 16 MB video limit and mail servers' 20–25 MB.
    public static let whatsappBytes: Int64 = 16_000_000
    public static let mailBytes: Int64 = 20_000_000
    public static let defaultCustomBytes: Int64 = 10_000_000
    public static let customID = "fit-custom"

    public let preset: Preset
    /// The limit: the result is at most this many bytes.
    public let bytes: Int64

    public init(_ preset: Preset, bytes: Int64? = nil) {
        self.preset = preset
        self.bytes = switch preset {
        case .whatsapp: Self.whatsappBytes
        case .mail: Self.mailBytes
        case .custom: max(bytes ?? Self.defaultCustomBytes, 1)
        }
    }

    public var id: String { "fit-\(preset.rawValue)" }

    public var name: String {
        switch preset {
        case .whatsapp: "WhatsApp 16 MB"
        case .mail: "Mail 20 MB"
        case .custom: "Fit to size…"
        }
    }

    public var nameSuffix: String {
        switch preset {
        case .whatsapp: " (WhatsApp)"
        case .mail: " (Mail)"
        case .custom: " (\(Self.formatted(bytes)))"
        }
    }

    /// Custom… asks for the size first (the app's prompt; `konvert-cli tool fit-custom --target 5MB`).
    public var isInteractive: Bool { preset == .custom }
    /// Custom… asks once for the whole selection.
    public var opensForSelection: Bool { preset == .custom }

    /// Photos (not GIF: a JPEG would lose the animation), PDFs and MOV/MP4/M4V.
    public func applies(to input: ToolInput) -> Bool {
        switch input {
        case .image(let format): format != .gif
        case .pdf, .video: true
        case .audio: false
        }
    }

    /// WhatsApp and Mail only for a file that doesn't fit yet (a stat, no decoding); Custom… always.
    public func applies(to url: URL) -> Bool {
        guard let input = ToolInput.of(url), applies(to: input) else { return false }
        guard preset != .custom else { return true }
        let size = FileSize.total(of: url)
        return size == 0 || size > bytes
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let input = request.input
        let before = FileSize.total(of: input)
        guard before > bytes else {
            throw ConversionError.nothingToGain("\(input.lastPathComponent) already fits \(limitLabel) (\(Self.formatted(before)))")
        }
        let base = input.deletingPathExtension().lastPathComponent
        let result: FitResult
        switch ToolInput.of(input) {
        case .image:
            result = try FitImage.fit(input, bytes: bytes,
                                      to: request.workDirectory.appendingPathComponent(base).appendingPathExtension("jpg"))
        case .pdf:
            result = try FitPDF.fit(input, bytes: bytes, workDirectory: request.workDirectory,
                                    to: request.workDirectory.appendingPathComponent(base).appendingPathExtension("pdf"))
        case .video:
            result = try await FitVideo.fit(request, bytes: bytes,
                                            to: request.workDirectory.appendingPathComponent(base).appendingPathExtension("mp4"))
        default:
            throw ConversionError.unsupported("\(input.lastPathComponent) with \(name)")
        }
        // Even the smallest attempt is no smaller than the original: nothing worth keeping.
        guard result.fits || result.size < before else {
            throw ConversionError.nothingToGain("\(input.lastPathComponent) can't get under \(limitLabel)")
        }
        return .noted(result.url, note(result))
    }

    /// "WhatsApp's 16 MB", "Mail's 20 MB", "5 MB".
    var limitLabel: String {
        switch preset {
        case .whatsapp: "WhatsApp's 16 MB"
        case .mail: "Mail's 20 MB"
        case .custom: Self.formatted(bytes)
        }
    }

    /// The toast's line: "14.8 MB ✓ fits", or "17.2 MB ✗ still over WhatsApp's 16 MB at the lowest quality".
    func note(_ result: FitResult) -> String {
        let size = Self.formatted(result.size)
        return result.fits ? "\(size) ✓ fits" : "\(size) ✗ still over \(limitLabel) at the lowest quality"
    }

    public static func formatted(_ bytes: Int64) -> String {
        FileSize.formatted(bytes)
    }

    /// "5MB", "5 MB", "1.5 GB", "200KB", "200k", "300000" (bytes), "5" (a bare number up to 4096 = MB). Decimal units,
    /// like Finder. Nil for anything else or ≤ 0.
    public static func parseSize(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        let digits = trimmed.prefix { $0.isNumber || $0 == "." }
        guard let value = Double(digits), value > 0 else { return nil }
        let unit = trimmed.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
        let multiplier: Double
        switch unit {
        case "": multiplier = value <= 4096 ? 1_000_000 : 1
        case "b", "bytes": multiplier = 1
        case "k", "kb": multiplier = 1_000
        case "m", "mb": multiplier = 1_000_000
        case "g", "gb": multiplier = 1_000_000_000
        default: return nil
        }
        let bytes = (value * multiplier).rounded(.down)
        return bytes >= 1 && bytes < 1e15 ? Int64(bytes) : nil
    }
}

/// One fitted file: where it is, its size, whether it's within the limit.
struct FitResult: Sendable, Equatable {
    let url: URL
    let size: Int64
    let fits: Bool
}

// MARK: photos

/// JPEG at the best quality that fits. Long side 2560 px first, quality searched between 0.5 and 0.92; when 0.5 doesn't
/// fit, the next smaller side; on the last side quality goes down to 0.1 (the "lowest quality").
enum FitImage {
    static let sides = [2560, 1920, 1280, 960, 640]
    static let qualityRange = (low: 0.5, high: 0.92)
    static let lowestQuality = 0.1
    /// Binary search steps per side: 0.42 / 2⁶ ≈ 0.007 quality.
    static let searchSteps = 6

    static func fit(_ input: URL, bytes: Int64, to output: URL) throws -> FitResult {
        let source = try ImageOps.source(input)
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let props = Imaging.properties(source, index)
        let longSide = max(props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
        guard longSide > 0 else { throw ConversionError.unreadable(input.lastPathComponent) }
        let metadata = ImageOps.carriedMetadataForResize(source, index)
        // Only sides smaller than the photo, plus the photo itself when it's under 2560.
        var ladder = sides.filter { $0 < longSide }
        if longSide <= sides[0] { ladder.insert(longSide, at: 0) }

        var smallest: Data?
        for (step, side) in ladder.enumerated() {
            let image = try upright(source, index: index, maxSide: side, longSide: longSide)
            let last = step == ladder.count - 1
            let low = last ? lowestQuality : qualityRange.low
            guard let floor = encode(image, quality: low, metadata: metadata) else { throw ConversionError.encodeFailed("JPEG") }
            if smallest.map({ floor.count < $0.count }) ?? true { smallest = floor }
            guard Int64(floor.count) <= bytes else { continue }
            // It fits at `low`: find the highest quality that still does.
            var best = floor, (lo, hi) = (low, qualityRange.high)
            if let top = encode(image, quality: hi, metadata: metadata), Int64(top.count) <= bytes {
                best = top
            } else {
                for _ in 0..<searchSteps {
                    let mid = (lo + hi) / 2
                    guard let data = encode(image, quality: mid, metadata: metadata) else { break }
                    if Int64(data.count) <= bytes { best = data; lo = mid } else { hi = mid }
                }
            }
            try best.write(to: output)
            return FitResult(url: output, size: Int64(best.count), fits: true)
        }
        guard let smallest else { throw ConversionError.encodeFailed("JPEG") }
        try smallest.write(to: output)
        return FitResult(url: output, size: Int64(smallest.count), fits: false)
    }

    /// The photo upright, at most `maxSide` px long, on white (JPEG has no alpha).
    static func upright(_ source: CGImageSource, index: Int, maxSide: Int, longSide: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxSide, longSide),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw ConversionError.unreadable("the photo")
        }
        return image.hasAlpha ? try Imaging.flattened(image) : image
    }

    static func encode(_ image: CGImage, quality: Double, metadata: [CFString: Any]) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, Format.jpg.typeIdentifier as CFString, 1, nil) else {
            return nil
        }
        var props = metadata
        props[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

// MARK: PDFs

/// "Smaller PDF" first (images as screen-resolution JPEGs); then a Quartz filter that downsamples every image to a
/// resolution and JPEG quality, step by step. Text, vectors, links and the outline stay as they are.
enum FitPDF {
    static let steps: [(dpi: Int, quality: Double)] = [(150, 0.6), (110, 0.5), (72, 0.4), (50, 0.25)]

    static func fit(_ input: URL, bytes: Int64, workDirectory: URL, to output: URL) throws -> FitResult {
        guard let document = PDFDocument(url: input) else { throw ConversionError.unreadable(input.lastPathComponent) }
        guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(input.lastPathComponent)") }
        var attempts: [URL] = []

        let smaller = workDirectory.appendingPathComponent("fit-smaller.pdf")
        if document.write(to: smaller, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]) {
            attempts.append(smaller)
            if FileSize.total(of: smaller) <= bytes { return try place(smaller, fits: true, at: output) }
        }
        for (number, step) in steps.enumerated() {
            try Task.checkCancellation()
            let attempt = workDirectory.appendingPathComponent("fit-\(number).pdf")
            guard try write(document, downsampledTo: step.dpi, quality: step.quality, workDirectory: workDirectory,
                            to: attempt) else { continue }
            attempts.append(attempt)
            if FileSize.total(of: attempt) <= bytes { return try place(attempt, fits: true, at: output) }
        }
        guard let best = attempts.min(by: { FileSize.total(of: $0) < FileSize.total(of: $1) }) else {
            throw ConversionError.encodeFailed("PDF")
        }
        return try place(best, fits: false, at: output)
    }

    static func place(_ attempt: URL, fits: Bool, at output: URL) throws -> FitResult {
        try FileManager.default.moveItem(at: attempt, to: output)
        return FitResult(url: output, size: FileSize.total(of: output), fits: fits)
    }

    /// PDFKit's writer through a Quartz filter (the kind Preview's "Reduce File Size" is): images above `dpi` are
    /// resampled to it and stored as JPEG at `quality`.
    static func write(_ document: PDFDocument, downsampledTo dpi: Int, quality: Double, workDirectory: URL,
                      to output: URL) throws -> Bool {
        let filterURL = workDirectory.appendingPathComponent("fit-\(dpi).qfilter")
        try PropertyListSerialization.data(fromPropertyList: filterPlist(dpi: dpi, quality: quality), format: .xml, options: 0)
            .write(to: filterURL)
        guard let filter = QuartzFilter(url: filterURL) else { return false }
        return document.write(to: output, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
    }

    static func filterPlist(dpi: Int, quality: Double) -> [String: Any] {
        [
            "Domains": ["Applications": true, "Printing": true],
            "FilterData": [
                "ColorSettings": [
                    "ImageSettings": [
                        "Compression Quality": quality,
                        "ImageCompression": "ImageJPEGCompress",
                        "ImageScaleSettings": [
                            "ImageResolution": dpi, "ImageScaleFactor": 0.0, "ImageScaleInterpolate": true,
                            "ImageSizeMax": 0, "ImageSizeMin": 0,
                        ] as [String: Any],
                    ] as [String: Any],
                ],
            ],
            "FilterType": 1,
            "Name": "Konvert fit \(dpi) dpi",
        ]
    }
}

// MARK: video

/// H.264 MP4 at a bit rate computed from the limit: (limit × 0.96 − audio) / duration. VideoToolbox has no real two-pass
/// mode, so a second (and third) pass corrects the rate by how far the last one missed (`nextBitRate`). 720p (then 480p,
/// 360p, 240p) and at most 30 fps when the source size would leave fewer than 0.05 bits per pixel; AAC at 96 kbps.
enum FitVideo {
    /// Container and rate-control headroom.
    static let headroom = 0.96
    static let audioBitRate = 96_000
    /// Below this many bits per pixel H.264 falls apart: scale down first.
    static let minimumBPP = 0.05
    static let smallerSides = [720, 480, 360, 240]
    static let passesPerSize = 3
    /// All sizes together: a long clip that can't fit shouldn't keep the Mac busy for a quarter of an hour.
    static let maximumPasses = 6
    /// The lowest rate VideoToolbox is asked for.
    static let minimumVideoBitRate = 50_000

    struct Plan: Equatable, Sendable {
        /// Short side to scale to, nil = as it is.
        var shortSide: Int?
        var frameRate: Double?
        var videoBitRate: Int
    }

    /// The sizes to try, best first: as it is when that leaves ≥ `minimumBPP`, else the first of 720p/480p/360p/240p
    /// that does (at most 30 fps), else the smallest. The smaller sizes follow as fallbacks, for when VideoToolbox can't get a
    /// size down to the rate.
    static func plans(bytes: Int64, duration: Double, width: Int, height: Int, frameRate: Double, hasAudio: Bool) -> [Plan] {
        let audio = hasAudio ? Double(audioBitRate) : 0
        let rate = Int(max(Double(bytes) * 8 * headroom / max(duration, 0.1) - audio, Double(minimumVideoBitRate)))
        let shortSide = max(min(width, height), 1), longSide = max(width, height, 1)
        func bpp(_ short: Int, _ fps: Double) -> Double {
            Double(rate) / (Double(short) * Double(longSide) * Double(short) / Double(shortSide) * max(fps, 1))
        }
        let smaller = smallerSides.filter { $0 < shortSide }
        if bpp(shortSide, frameRate) >= minimumBPP {
            return [Plan(shortSide: nil, frameRate: nil, videoBitRate: rate)]
                + smaller.map { Plan(shortSide: $0, frameRate: frameRate > 31 ? 30 : nil, videoBitRate: rate) }
        }
        let fps: Double? = frameRate > 31 ? 30 : nil
        if let first = smaller.firstIndex(where: { bpp($0, fps ?? frameRate) >= minimumBPP }) {
            return smaller[first...].map { Plan(shortSide: $0, frameRate: fps, videoBitRate: rate) }
        }
        return [Plan(shortSide: smaller.last, frameRate: fps, videoBitRate: rate)]
    }

    static func fit(_ request: ToolRequest, bytes: Int64, to output: URL) async throws -> FitResult {
        let input = request.input
        let probe = try await Probe.inspect(input)
        let video = try MediaOps.requireVideo(probe, input)
        guard let duration = probe.duration, duration > 0 else { throw ConversionError.unreadable(input.lastPathComponent) }
        // Sizes as displayed (a portrait iPhone clip is stored landscape + rotation).
        let turned = abs(probe.rotation) % 180 == 90
        let (width, height) = turned ? (video.height, video.width) : (video.width, video.height)
        let hasAudio = probe.audioCodec != nil
        let audioBits = hasAudio ? Double(audioBitRate) * duration : 0
        let plans = plans(bytes: bytes, duration: duration, width: width, height: height,
                          frameRate: probe.frameRate ?? 30, hasAudio: hasAudio)
        var best: (url: URL, size: Int64)?
        var pass = 0
        let budget = Double(bytes) * 8 * headroom - audioBits
        passes: for plan in plans {
            var rate = plan.videoBitRate
            var misses: [(rate: Double, bits: Double)] = []
            for _ in 0..<passesPerSize {
                guard pass < maximumPasses else { break passes }
                try Task.checkCancellation()
                let attempt = output.deletingLastPathComponent().appendingPathComponent("fit-pass-\(pass).mp4")
                // Each pass reports 0…100 % (most clips need one).
                try await encode(input, probe: probe, plan: plan, videoBitRate: rate, duration: duration,
                                 progress: request.options.progress, to: attempt)
                pass += 1
                let size = FileSize.total(of: attempt)
                if best.map({ size < $0.size }) ?? true { best = (attempt, size) }
                if size <= bytes {
                    try FileManager.default.moveItem(at: attempt, to: output)
                    return FitResult(url: output, size: size, fits: true)
                }
                misses.append((Double(rate), max(Double(size) * 8 - audioBits, 1)))
                let next = nextBitRate(after: misses, budget: budget)
                guard next < rate else { break }
                rate = next
            }
        }
        guard let best else { throw ConversionError.encodeFailed("MP4") }
        try FileManager.default.moveItem(at: best.url, to: output)
        return FitResult(url: output, size: best.size, fits: false)
    }

    /// The second (and third) pass: VideoToolbox overshoots on hard footage, and its sizes grow slower than the rate
    /// (size ∝ rate^k, k < 1). k is measured from the last two misses (0.7 until there are two), and the rate scaled so
    /// the video's bits land just under the budget. Never below `minimumVideoBitRate`.
    static func nextBitRate(after misses: [(rate: Double, bits: Double)], budget: Double) -> Int {
        guard let last = misses.last else { return minimumVideoBitRate }
        guard budget > 0 else { return minimumVideoBitRate }
        var k = 0.7
        if misses.count >= 2 {
            let previous = misses[misses.count - 2]
            if previous.rate != last.rate, previous.bits > 0, last.bits > 0, previous.bits != last.bits {
                k = log(last.bits / previous.bits) / log(last.rate / previous.rate)
            }
        }
        k = min(max(k, 0.25), 1.5)
        let next = last.rate * pow(budget / last.bits, 1 / k) * 0.97
        return max(Int(next), minimumVideoBitRate)
    }

    static func encode(_ input: URL, probe: Probe, plan: Plan, videoBitRate: Int, duration: Double,
                       progress: (@Sendable (Double) -> Void)?, to output: URL) async throws {
        var inputOptions: [String] = []
        var filters: [String] = []
        var tags: [String] = []
        if probe.isHDR, let toneMapping = FFmpegCapabilities.shared.toneMapping {
            inputOptions += toneMapping.inputOptions
            filters.append(toneMapping.filter(software: true))
            tags = ToneMapping.outputTags
        }
        if let side = plan.shortSide {
            // ffmpeg turns frames upright before the filters, so "short side" is the displayed one.
            filters.append("scale='if(gte(iw,ih),-2,\(side))':'if(gte(iw,ih),\(side),-2)':flags=lanczos")
        }
        if let fps = plan.frameRate { filters.append("fps=\(Int(fps))") }
        var arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y"] + inputOptions
            + ["-i", input.path, "-map", "0:V:0", "-map", "0:a:0?"]
        if !filters.isEmpty { arguments += ["-vf", filters.joined(separator: ",")] }
        arguments += ["-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p", "-b:v", String(videoBitRate),
                      "-maxrate", String(videoBitRate * 3 / 2), "-bufsize", String(videoBitRate * 2)] + tags
        arguments += ["-c:a", "aac_at", "-b:a", String(audioBitRate)]
        arguments += ["-map_metadata", "0", "-map_chapters", "-1"] + MediaOps.movFlags(output, keepTags: true)
        arguments += ["-progress", "pipe:1", "-nostats", output.path]
        try await MediaConverter.runFFmpeg(arguments, duration: duration, progress: progress)
    }
}
