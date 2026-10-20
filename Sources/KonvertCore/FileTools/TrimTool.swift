import CoreGraphics
import Foundation
import ImageIO
import PDFKit

/// ⇧⌥ "Trim borders": removes uniform borders (white margins, a solid frame, transparent padding) from screenshots and
/// scanned pages. Images: PNG/TIFF/BMP, cropped losslessly (pixels copied, not resampled). PDFs: each page's CropBox
/// is set to its content, nothing is re-rendered or re-encoded; blank pages keep theirs. JPG/HEIC are left out: they'd
/// need a re-encode, and photos rarely have borders (⇧-drag a scan to PNG first).
public struct TrimTool: Tool {
    public let id = "trim"
    public let name = "Trim borders"
    public let nameSuffix = " (trimmed)"

    static let imageFormats: Set<Format> = [.png, .tiff, .bmp]
    /// PDF pages are measured at this resolution (≤ 12 MP); the box is then widened by `pdfPadding` points so
    /// anti-aliased glyph edges below one pixel aren't cut.
    static let pdfDPI: CGFloat = 100
    static let pdfPadding: CGFloat = 1

    public init() {}

    public func applies(to input: ToolInput) -> Bool {
        switch input {
        case .pdf: true
        case .image(let format?): Self.imageFormats.contains(format) && ImageOps.editable.contains(format)
        default: false
        }
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        switch ToolInput.of(request.input) {
        case .pdf:
            try trimPDF(request)
        case .image(let format?) where Self.imageFormats.contains(format):
            try await trimImage(format, request)
        default:
            throw ConversionError.unsupported("\(request.input.lastPathComponent) with \(name)")
        }
        return .file(request.output)
    }

    private func trimImage(_ format: Format, _ request: ToolRequest) async throws {
        let source = try ImageOps.source(request.input)
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let image = try Imaging.uprightImage(source, at: index)
        let name = request.input.lastPathComponent
        switch BorderTrim.find(try RGBABitmap(image)) {
        case .noBorder:
            throw ConversionError.nothingToGain("No border to trim in \(name)")
        case .blank:
            throw ConversionError.nothingToGain("\(name) is all border")
        case .content(let rect):
            guard let cropped = image.cropping(to: rect) else { throw ConversionError.encodeFailed(format.name) }
            try await ImageOps.write(cropped, as: format, quality: 1, metadata: ImageOps.carriedMetadataForResize(source, index),
                                     to: request.output)
        }
    }

    private func trimPDF(_ request: ToolRequest) throws {
        let name = request.input.lastPathComponent
        guard let document = PDFDocument(url: request.input) else { throw ConversionError.unreadable(name) }
        guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(name)") }
        var trimmed = 0
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index), let pageRef = page.pageRef else { continue }
            let crop = page.bounds(for: .cropBox)
            if let content = try Self.contentBox(of: pageRef, in: crop) {
                page.setBounds(content, for: .cropBox)
                trimmed += 1
            }
            request.options.progress?(Double(index + 1) / Double(document.pageCount))
        }
        guard trimmed > 0 else { throw ConversionError.nothingToGain("No borders to trim in \(name)") }
        guard document.write(to: request.output) else { throw ConversionError.encodeFailed("PDF") }
    }

    /// The page's content inside `crop` (PDF user space, unrotated), or nil when there's no border or nothing on it.
    static func contentBox(of page: CGPDFPage, in crop: CGRect) throws -> CGRect? {
        guard crop.width >= 1, crop.height >= 1 else { return nil }
        let scale = min(pdfDPI / 72, (12_000_000 / (crop.width * crop.height)).squareRoot())
        let width = max(Int((crop.width * scale).rounded(.up)), 1), height = max(Int((crop.height * scale).rounded(.up)), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.drawPDFPage(page)
            return true
        }
        guard drawn else { return nil }
        // Opaque after the white fill, so premultiplied = straight.
        guard case .content(let rect) = BorderTrim.find(RGBABitmap(width: width, height: height, pixels: pixels, colorSpace: space))
        else { return nil }
        let left = crop.minX + rect.minX / scale - pdfPadding
        let right = crop.minX + rect.maxX / scale + pdfPadding
        let top = crop.maxY - rect.minY / scale + pdfPadding     // bitmap rows run top to bottom
        let bottom = crop.maxY - rect.maxY / scale - pdfPadding
        let box = CGRect(x: left, y: bottom, width: right - left, height: top - bottom).intersection(crop)
        return box.isNull || box.width < 1 || box.height < 1 ? nil : box
    }
}

/// Finds uniform borders. The background is the colour of the four corners, and all four must agree (median of a
/// small patch each, so a noisy scan pixel doesn't decide): a margin that runs around the content, never a title bar
/// or sidebar that merely touches one edge. A row or column counts as border while all but a speck of its pixels match
/// the background within `tolerance` per channel (scanner grain, JPEG ringing, one dust speck). Fully transparent
/// pixels match each other whatever their hidden colour.
enum BorderTrim {
    enum Outcome: Equatable {
        /// What's inside the borders, top-left origin, in pixels.
        case content(CGRect)
        /// The corners don't share a colour, or no side has a uniform border.
        case noBorder
        /// Nothing but background.
        case blank
    }

    /// Per channel, of 255: wide enough for paper grain, narrower than UI greys (#ECECEC vs white is 19).
    static let tolerance = 16
    /// Share of a row's or column's pixels that may differ from the background (a dust speck on a scan).
    static let speckFraction = 0.002

    static func find(_ bitmap: RGBABitmap, tolerance: Int = tolerance) -> Outcome {
        let width = bitmap.width, height = bitmap.height
        guard width > 2, height > 2 else { return .noBorder }
        return bitmap.pixels.withUnsafeBufferPointer { p -> Outcome in
            /// Median colour of the k×k patch at a corner; (0, 0, 0, 0) when it's mostly transparent.
            func patch(_ x0: Int, _ y0: Int, _ k: Int) -> (Int, Int, Int, Int) {
                var channels: [[Int]] = [[], [], [], []]
                for y in y0..<(y0 + k) {
                    for x in x0..<(x0 + k) {
                        for c in 0..<4 { channels[c].append(Int(p[(y * width + x) * 4 + c])) }
                    }
                }
                let median = channels.map { $0.sorted()[$0.count / 2] }
                return median[3] < 16 ? (0, 0, 0, 0) : (median[0], median[1], median[2], median[3])
            }
            let k = max(1, min(4, width / 8, height / 8))
            let corners = [patch(0, 0, k), patch(width - k, 0, k), patch(0, height - k, k), patch(width - k, height - k, k)]
            func close(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int)) -> Bool {
                if a.3 < 16 || b.3 < 16 { return a.3 < 16 && b.3 < 16 }
                return abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
                    && abs(a.3 - b.3) <= tolerance
            }
            guard corners.allSatisfy({ close($0, corners[0]) }) else { return .noBorder }
            let bg = corners[0]

            @inline(__always) func matches(_ i: Int) -> Bool {
                let a = Int(p[i + 3])
                if a < 16 || bg.3 < 16 { return a < 16 && bg.3 < 16 }
                return abs(Int(p[i]) - bg.0) <= tolerance && abs(Int(p[i + 1]) - bg.1) <= tolerance
                    && abs(Int(p[i + 2]) - bg.2) <= tolerance && abs(a - bg.3) <= tolerance
            }
            func rowIsBorder(_ y: Int, _ x0: Int, _ x1: Int) -> Bool {
                let allowed = Int(Double(x1 - x0) * speckFraction)
                var misses = 0
                for x in x0..<x1 where !matches((y * width + x) * 4) {
                    misses += 1
                    if misses > allowed { return false }
                }
                return true
            }
            func columnIsBorder(_ x: Int, _ y0: Int, _ y1: Int) -> Bool {
                let allowed = Int(Double(y1 - y0) * speckFraction)
                var misses = 0
                for y in y0..<y1 where !matches((y * width + x) * 4) {
                    misses += 1
                    if misses > allowed { return false }
                }
                return true
            }

            var top = 0
            while top < height, rowIsBorder(top, 0, width) { top += 1 }
            guard top < height else { return .blank }
            var bottom = height
            while bottom > top + 1, rowIsBorder(bottom - 1, 0, width) { bottom -= 1 }
            var left = 0
            while left < width - 1, columnIsBorder(left, top, bottom) { left += 1 }
            var right = width
            while right > left + 1, columnIsBorder(right - 1, top, bottom) { right -= 1 }
            if top == 0, left == 0, bottom == height, right == width { return .noBorder }
            return .content(CGRect(x: left, y: top, width: right - left, height: bottom - top))
        }
    }
}
