import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import PDFKit
import Vision

// T17v "Scans → searchable PDF": photographed pages (and scanned PDFs) → one clean, searchable PDF, in one go.
// Order → upright (EXIF, then Vision if a page reads upside down) → optional cleanup (crop to the document edge,
// perspective-correct, a little contrast) → one PDF at A4 width (JPEG 0.8) → blank pages dropped (`BlankPage`, T17q) →
// invisible text layer (`SearchablePDF`, T17j). Vision and CoreImage only; nothing leaves the Mac.

/// "Scans → searchable PDF" ("Scan → searchable PDF" for one file): the whole selection becomes one
/// `<first name> (scan).pdf` next to the first file, with the toast note "4 pages · 1 blank removed · searchable".
public struct ScanPDFTool: Tool {
    public static let toolID = "scan-pdf"
    public let id = ScanPDFTool.toolID
    public let name = "Scans → searchable PDF"
    public let nameSuffix = " (scan)"

    public init() {}

    public var combinesSelection: Bool { true }

    public func label(for count: Int) -> String { count == 1 ? "Scan → searchable PDF" : name }

    public func applies(to input: ToolInput) -> Bool { OCR.applies(to: input) }

    public func ordered(_ inputs: [URL]) -> [URL] { ScanOrder.sorted(inputs) }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let output = request.workDirectory
            .appendingPathComponent(request.input.deletingPathExtension().lastPathComponent).appendingPathExtension("pdf")
        let report = try await ScanPipeline.make(request.inputs, to: output, workDirectory: request.workDirectory,
                                                 cleanup: request.options.scanCleanup, progress: request.options.progress)
        return .noted(output, report.note)
    }
}

/// The page order of a scan batch. The rule: when every file has a camera-style name (IMG_0412, DSC01234, PXL_2026…,
/// P1000123, Photo 2026-…) and an EXIF capture time, by capture time (name breaks ties); otherwise by name, natural
/// sort like Finder (2 before 10, case-insensitive). PDFs and screenshots have no EXIF time, so a mixed selection goes
/// by name.
public enum ScanOrder {
    /// A camera's or phone's own file name: a known prefix, then at least three digits.
    static let cameraName = try! NSRegularExpression(
        pattern: "^(IMG|DSC[FN]?|_DSC|PXL|MVIMG|GOPR|DJI|CIMG|SAM|WP|Photo|P)[ _-]?\\d{3,}", options: [.caseInsensitive])

    public static func isCameraName(_ url: URL) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent
        return cameraName.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    public static func sorted(_ inputs: [URL], captureTime: (URL) -> Date? = { CaptureDate.exif($0) }) -> [URL] {
        let byName = inputs.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard inputs.count > 1, inputs.allSatisfy(isCameraName) else { return byName }
        let times = byName.map(captureTime)
        guard !times.contains(nil) else { return byName }
        // Stable: equal times keep the name order.
        return zip(byName, times).enumerated()
            .sorted { ($0.element.1!, $0.offset) < ($1.element.1!, $1.offset) }
            .map(\.element.0)
    }
}

/// The steps, UI-free and testable one by one.
enum ScanPipeline {
    /// A4 width in points (210 mm); every photographed page gets it, the height follows the aspect ratio.
    static let pageWidth: CGFloat = 595.276
    /// 300 dpi across A4: plenty for OCR and print, and a phone photo shrinks from 12 MP to about 7.
    static let maxPixelWidth = 2480
    static let jpegQuality = 0.8

    struct Report: Sendable, Equatable {
        var pages: Int
        var blanksRemoved: Int
        var searchable: Bool
        /// Photos cropped and straightened, and pages turned upright by their text (for the log and tests).
        var cleaned = 0
        var turned = 0

        /// "4 pages · 1 blank removed · searchable".
        var note: String {
            var parts = [pages == 1 ? "1 page" : "\(pages) pages"]
            if blanksRemoved > 0 { parts.append(blanksRemoved == 1 ? "1 blank removed" : "\(blanksRemoved) blanks removed") }
            parts.append(searchable ? "searchable" : "no text found")
            return parts.joined(separator: " · ")
        }
    }

    /// Writes the scan PDF of `inputs` (already in order) to `output`. Progress: preparing the pages is the first 40 %,
    /// text recognition the rest.
    static func make(_ inputs: [URL], to output: URL, workDirectory: URL, cleanup: Bool,
                     progress: (@Sendable (Double) -> Void)?) async throws -> Report {
        guard !inputs.isEmpty else { throw ConversionError.unsupported("an empty selection") }
        let combined = PDFDocument()
        var sources: [PDFDocument] = [] // pages inserted from these must outlive the write
        var report = Report(pages: 0, blanksRemoved: 0, searchable: false)
        for (done, input) in inputs.enumerated() {
            try Task.checkCancellation()
            // Per page within the input too: a long scanned PDF must not leave the child silent for 60 s.
            let step = { @Sendable (page: Int, of: Int) in
                progress?(0.4 * (Double(done) + Double(page) / Double(max(of, 1))) / Double(inputs.count))
            }
            switch ToolInput.of(input) {
            case .image:
                let source = try ImageOps.source(input)
                let frames = OCR.frameIndices(source)
                for (number, index) in frames.enumerated() {
                    try Task.checkCancellation()
                    if number > 0 { step(number, frames.count) }
                    let page = try await preparePhoto(try Imaging.uprightImage(source, at: index), cleanup: cleanup)
                    report.cleaned += page.cleaned ? 1 : 0
                    report.turned += page.turned ? 1 : 0
                    guard let document = PDFDocument(data: page.pdf), let copy = document.page(at: 0) else {
                        throw ConversionError.encodeFailed("scan page")
                    }
                    sources.append(document)
                    combined.insert(copy, at: combined.pageCount)
                }
            case .pdf:
                let document = try PDFPages.open(input)
                sources.append(document)
                for index in 0..<document.pageCount {
                    try Task.checkCancellation()
                    if index > 0 { step(index, document.pageCount) }
                    guard let page = document.page(at: index)?.copy() as? PDFPage else { continue }
                    // A scanned page (no text layer) fed in upside down is turned; typed pages are left as they are.
                    if !OCR.hasTextLayer(page), try await isUpsideDown(page) {
                        page.rotation = (page.rotation + 180) % 360
                        report.turned += 1
                    }
                    combined.insert(page, at: combined.pageCount)
                }
            default:
                throw ConversionError.unsupported("\(input.lastPathComponent) in a scan PDF")
            }
            progress?(0.4 * Double(done + 1) / Double(inputs.count))
        }
        guard combined.pageCount > 0 else { throw ConversionError.encodeFailed("scan PDF") }

        // Blank pages go before recognition: the same result as after it (a blank page has no text), and less to read.
        let blanks = (0..<combined.pageCount).filter { combined.page(at: $0).map(BlankPage.isBlank) ?? false }
        if !blanks.isEmpty, blanks.count < combined.pageCount {
            for index in blanks.reversed() { combined.removePage(at: index) }
            report.blanksRemoved = blanks.count
        }
        report.pages = combined.pageCount

        let joined = workDirectory.appendingPathComponent("combined-\(UUID().uuidString).pdf")
        guard combined.write(to: joined) else { throw ConversionError.encodeFailed("scan PDF") }
        withExtendedLifetime(sources) {}
        try Task.checkCancellation()

        do {
            try await SearchablePDF.makeFromPDF(joined, to: output, progress: progress.map { forward in
                { @Sendable value in forward(0.4 + 0.6 * value) }
            })
            report.searchable = true
        } catch ConversionError.nothingToGain {
            // Every page already had text (a typed PDF), or no text anywhere: the combined PDF as it is.
            try FileManager.default.moveItem(at: joined, to: output)
            report.searchable = PDFDocument(url: output).map { document in
                (0..<document.pageCount).allSatisfy { document.page(at: $0).map(OCR.hasTextLayer) ?? false }
            } ?? false
        }
        return report
    }

    struct PreparedPage {
        /// A one-page PDF: the photo as a JPEG at A4 width.
        var pdf: Data
        var cleaned: Bool
        var turned: Bool
    }

    /// One upright photo → one page: cleaned up (when asked and a document edge is found), turned if its text reads
    /// upside down, at most 2480 px wide, JPEG 0.8, on a page 595 pt (A4) wide with the photo's aspect ratio.
    static func preparePhoto(_ photo: CGImage, cleanup: Bool) async throws -> PreparedPage {
        var image = photo
        var cleaned = false
        if cleanup, let straightened = DocumentCleanup.straighten(image) {
            image = straightened
            cleaned = true
        }
        let turned = try await TextOrientation.isUpsideDown(image)
        if turned { image = try rotated180(image) }
        image = try fitted(image, maxWidth: maxPixelWidth)
        let embedded = Imaging.jpegBacked(image, quality: jpegQuality) ?? image
        var box = CGRect(x: 0, y: 0, width: pageWidth, height: pageWidth * CGFloat(image.height) / CGFloat(max(image.width, 1)))
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw ConversionError.encodeFailed("scan page") }
        context.beginPDFPage(nil)
        context.interpolationQuality = .high
        context.draw(embedded, in: box)
        context.endPDFPage()
        context.closePDF()
        return PreparedPage(pdf: data as Data, cleaned: cleaned, turned: turned)
    }

    /// Whether a scanned PDF page reads upside down, from a 150 dpi greyscale rendering.
    static func isUpsideDown(_ page: PDFPage) async throws -> Bool {
        try await TextOrientation.isUpsideDown(try PDFConverter.renderImage(page, dpi: 150, gray: true))
    }

    /// Opaque sRGB pixels at most `maxWidth` wide (alpha composited onto white).
    static func fitted(_ image: CGImage, maxWidth: Int) throws -> CGImage {
        guard image.width > maxWidth || image.hasAlpha else { return image }
        let scale = min(1, CGFloat(maxWidth) / CGFloat(image.width))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ConversionError.encodeFailed("scan page") }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw ConversionError.encodeFailed("scan page") }
        return result
    }

    static func rotated180(_ image: CGImage) throws -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb || $0.model == .monochrome ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let gray = space.model == .monochrome
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ConversionError.encodeFailed("scan page") }
        context.translateBy(x: CGFloat(image.width), y: CGFloat(image.height))
        context.rotate(by: .pi)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = context.makeImage() else { throw ConversionError.encodeFailed("scan page") }
        return result
    }
}

/// Is the page upside down? Vision's accurate recognizer reads upside-down text too, and reports each line's corners
/// in the text's own direction: on a page that lies upside down the lines run right to left across the image. The
/// page is turned when clearly more text (by characters) runs that way than the right way. Pages with little or no
/// text stay as they are. (The fast recognizer is no help: it reads upside-down glyphs as confident nonsense.)
enum TextOrientation {
    /// A4 at about 140 dpi: enough to read body text, a fraction of the full recognition's work.
    static let maxSide = 1600
    /// Characters that must run backwards, and how many times more than forwards, before a page is turned.
    static let minimumCharacters = 12.0
    static let margin = 2.0

    static func isUpsideDown(_ image: CGImage) async throws -> Bool {
        let longSide = max(image.width, image.height, 1)
        let small = try ScanPipeline.fitted(image, maxWidth: max(1, maxSide * image.width / longSide))
        let (forward, backward) = try directions(small)
        return backward >= minimumCharacters && backward > forward * margin
    }

    /// Characters on lines that run left to right (`forward`) and right to left (`backward`) across the image.
    static func directions(_ image: CGImage) throws -> (forward: Double, backward: Double) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = OCR.languages
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        var forward = 0.0, backward = 0.0
        for observation in request.results ?? [] {
            guard let text = observation.topCandidates(1).first?.string else { continue }
            let characters = Double(text.unicodeScalars.filter(CharacterSet.alphanumerics.contains).count)
            let dx = observation.bottomRight.x - observation.bottomLeft.x
            let dy = observation.bottomRight.y - observation.bottomLeft.y
            guard abs(dx) > abs(dy) else { continue } // sideways lines (a margin note) don't vote
            if dx > 0 { forward += characters } else { backward += characters }
        }
        return (forward, backward)
    }
}

/// "Clean up the photo": find the sheet of paper (`VNDetectDocumentSegmentationRequest`, else the largest rectangle),
/// take it out of the photo straight (`CIPerspectiveCorrection`) and raise the contrast a little. Nil when no
/// plausible document edge is found; the photo is then used as it is.
enum DocumentCleanup {
    struct Quad: Equatable {
        /// Normalized, origin bottom left (Vision's and CoreImage's space).
        var topLeft: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottomLeft: CGPoint

        /// Every corner moved `share` of its way towards the centre.
        func inset(by share: CGFloat) -> Quad {
            let points = [topLeft, topRight, bottomRight, bottomLeft]
            let centre = CGPoint(x: points.map(\.x).reduce(0, +) / 4, y: points.map(\.y).reduce(0, +) / 4)
            func move(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + (centre.x - p.x) * share, y: p.y + (centre.y - p.y) * share) }
            return Quad(topLeft: move(topLeft), topRight: move(topRight), bottomRight: move(bottomRight),
                        bottomLeft: move(bottomLeft))
        }

        var area: Double {
            let p = [topLeft, topRight, bottomRight, bottomLeft]
            var sum = 0.0
            for i in 0..<4 {
                let a = p[i], b = p[(i + 1) % 4]
                sum += Double(a.x * b.y - b.x * a.y)
            }
            return abs(sum) / 2
        }
    }

    /// Less than this share of the photo is a detail (a label, a sticker), not the page.
    static let minimumArea = 0.2
    /// The page fills the photo already: nothing to crop. Unless it's clearly skewed.
    static let fullFrameArea = 0.95
    static let minimumConfidence: Float = 0.5
    static let contrast: Float = 1.12

    /// CIContext is thread-safe; one for every page.
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// Each corner moves this share of its way towards the middle before the crop: the detected edge may sit a few
    /// pixels out on the desk, which would leave a dark line along the page; the margin it costs is blank paper.
    static let inset: CGFloat = 0.025

    static func straighten(_ image: CGImage) -> CGImage? {
        guard let found = detect(image) else { return nil }
        let quad = found.inset(by: inset)
        let size = CGSize(width: image.width, height: image.height)
        func pixel(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * size.width, y: point.y * size.height) }
        let correction = CIFilter.perspectiveCorrection()
        correction.inputImage = CIImage(cgImage: image)
        correction.topLeft = pixel(quad.topLeft)
        correction.topRight = pixel(quad.topRight)
        correction.bottomRight = pixel(quad.bottomRight)
        correction.bottomLeft = pixel(quad.bottomLeft)
        let controls = CIFilter.colorControls()
        controls.inputImage = correction.outputImage
        controls.contrast = contrast
        controls.saturation = 1
        controls.brightness = 0
        guard let output = controls.outputImage, !output.extent.isInfinite, output.extent.width >= 64, output.extent.height >= 64,
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        return context.createCGImage(output, from: output.extent.integral, format: .RGBA8, colorSpace: space)
    }

    /// The document's corners, or nil (no document, too small, or the whole frame already).
    static func detect(_ image: CGImage) -> Quad? {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let segmentation = VNDetectDocumentSegmentationRequest()
        let rectangles = VNDetectRectanglesRequest()
        rectangles.minimumSize = 0.3
        rectangles.minimumConfidence = 0.6
        rectangles.quadratureTolerance = 30
        rectangles.minimumAspectRatio = 0.3
        rectangles.maximumObservations = 1
        try? handler.perform([segmentation])
        let found = (segmentation.results ?? []).filter { $0.confidence >= minimumConfidence }.map(quad)
        if let best = found.max(by: { $0.area < $1.area }), plausible(best, in: image) { return best }
        try? handler.perform([rectangles])
        return (rectangles.results ?? []).map(quad).filter { plausible($0, in: image) }.max { $0.area < $1.area }
    }

    static func quad(_ observation: VNRectangleObservation) -> Quad {
        Quad(topLeft: observation.topLeft, topRight: observation.topRight, bottomRight: observation.bottomRight,
             bottomLeft: observation.bottomLeft)
    }

    /// Big enough to be the page, not just the photo's own frame (a scan or screenshot that is all page), and a sheet
    /// that stands out from what's around it (a white page on a desk; not a guess on an empty white sheet).
    static func plausible(_ quad: Quad, in image: CGImage) -> Bool {
        guard quad.area >= minimumArea else { return false }
        if quad.area >= fullFrameArea {
            // Nearly the whole frame: only worth it when the corners are visibly off the frame's corners.
            let corners = [(quad.topLeft, CGPoint(x: 0, y: 1)), (quad.topRight, CGPoint(x: 1, y: 1)),
                           (quad.bottomRight, CGPoint(x: 1, y: 0)), (quad.bottomLeft, CGPoint(x: 0, y: 0))]
            guard corners.contains(where: { hypot($0.0.x - $0.1.x, $0.0.y - $0.1.y) > 0.04 }) else { return false }
        }
        return standsOut(quad, in: image)
    }

    /// Mean brightness inside the quad and outside it differ by at least this much (0…1).
    static let minimumContrast = 0.12

    /// Compares the mean brightness inside and outside the quad on a 96 × 96 greyscale thumbnail.
    static func standsOut(_ quad: Quad, in image: CGImage) -> Bool {
        let side = 96
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return false }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return false }
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side)
        let corners = [quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft]
        func inside(_ point: CGPoint) -> Bool {
            var sign = 0
            for i in 0..<4 {
                let a = corners[i], b = corners[(i + 1) % 4]
                let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
                let s = cross > 0 ? 1 : (cross < 0 ? -1 : 0)
                if s != 0 { if sign == 0 { sign = s } else if s != sign { return false } }
            }
            return true
        }
        var sums = (inside: 0.0, outside: 0.0), counts = (inside: 0, outside: 0)
        for row in 0..<side {
            for column in 0..<side {
                // Row 0 of the bitmap is the top; the quad's origin is bottom left.
                let point = CGPoint(x: (Double(column) + 0.5) / Double(side), y: 1 - (Double(row) + 0.5) / Double(side))
                let value = Double(pixels[row * side + column]) / 255
                if inside(point) { sums.inside += value; counts.inside += 1 } else { sums.outside += value; counts.outside += 1 }
            }
        }
        guard counts.inside > 0, Double(counts.outside) >= 0.01 * Double(side * side) else { return false }
        return abs(sums.inside / Double(counts.inside) - sums.outside / Double(counts.outside)) >= minimumContrast
    }
}
