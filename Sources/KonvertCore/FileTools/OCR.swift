import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

/// On-device text recognition with Apple's Vision framework, for the OCR tools. Nothing leaves the Mac.
enum OCR {
    /// In priority order. Vision also detects the language itself and corrects words with its language model.
    static let languages = ["de-DE", "en-US"]
    /// PDF pages are rendered at this resolution (greyscale) for recognition.
    static let pdfDPI: CGFloat = 300
    static let maxWorkers = 4

    /// One recognized line. Corners are normalized to the recognized image, origin bottom left (Vision's space).
    struct Line: Sendable, Equatable {
        var text: String
        var topLeft: CGPoint
        var topRight: CGPoint
        var bottomLeft: CGPoint
        var bottomRight: CGPoint
    }

    /// What one PDF page or image frame contributes.
    struct Page: Sendable {
        /// The page's own text layer when it has one; then nothing was recognized.
        var textLayer: String?
        var lines: [Line] = []
        /// Pixel size of the image the lines were recognized in.
        var imageSize: CGSize = .zero
        /// Searchable PDF: the page redrawn with its invisible text, as a one-page PDF.
        var redrawn: Data?

        var text: String {
            (textLayer ?? ReadingOrder.text(lines, imageSize: imageSize)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func applies(to input: ToolInput) -> Bool {
        switch input {
        case .image, .pdf: true
        default: false
        }
    }

    /// All the text of an image or PDF in reading order, for "Text (OCR)" and "Copy text". Several pages are
    /// separated by `--- page N ---` lines. Throws `nothingToGain` when there is no text at all.
    static func text(in url: URL, progress: (@Sendable (Double) -> Void)?) async throws -> String {
        let pages: [Page]
        switch ToolInput.of(url) {
        case .pdf: pages = try await pdfPages(url, redraw: false, progress: progress)
        case .image: pages = try await imagePages(try ImageOps.source(url), progress: progress)
        default: throw ConversionError.unsupported("\(url.lastPathComponent) with OCR")
        }
        let texts = pages.map(\.text)
        guard texts.contains(where: { !$0.isEmpty }) else {
            throw ConversionError.nothingToGain("No text found in \(url.lastPathComponent)")
        }
        guard texts.count > 1 else { return texts[0] }
        return texts.enumerated().map { "--- page \($0.offset + 1) ---\n\($0.element)" }.joined(separator: "\n\n")
    }

    /// `.accurate` recognition with language correction. Cancelling the task cancels the Vision request.
    static func recognize(_ image: CGImage) async throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        request.automaticallyDetectsLanguage = true
        let cancel = RequestCanceller(request)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            } catch where Task.isCancelled {
                throw CancellationError()
            }
            try Task.checkCancellation()
        } onCancel: {
            cancel.cancel()
        }
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces),
                  !text.isEmpty else { return nil }
            return Line(text: text, topLeft: observation.topLeft, topRight: observation.topRight,
                        bottomLeft: observation.bottomLeft, bottomRight: observation.bottomRight)
        }
    }

    /// A page counts as text when its own text layer has at least 3 letters or digits (a stray glyph or a lone page
    /// number on a scan doesn't). Such pages are read, not recognized, and pass through a searchable PDF untouched.
    static func hasTextLayer(_ page: PDFPage) -> Bool {
        var count = 0
        for scalar in (page.string ?? "").unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            count += 1
            if count >= 3 { return true }
        }
        return false
    }

    /// Frames to recognize: every page of a multi-page TIFF (fax, scanner), else the primary image (a GIF's first frame).
    static func frameIndices(_ source: CGImageSource) -> [Int] {
        let isTIFF = (CGImageSourceGetType(source) as String?) == Format.tiff.typeIdentifier
        return isTIFF ? Array(0..<CGImageSourceGetCount(source)) : [CGImageSourceGetPrimaryImageIndex(source)]
    }

    /// One page per frame, upright (EXIF orientation applied). `frame` sees each frame with its lines, so the
    /// searchable PDF can draw it.
    static func imagePages(
        _ source: CGImageSource,
        progress: (@Sendable (Double) -> Void)?,
        frame: ((_ index: Int, _ image: CGImage, _ lines: [Line]) throws -> Void)? = nil
    ) async throws -> [Page] {
        let indices = frameIndices(source)
        var pages: [Page] = []
        for (done, index) in indices.enumerated() {
            try Task.checkCancellation()
            let image = try Imaging.uprightImage(source, at: index)
            let lines = try await recognize(image)
            try frame?(index, image, lines)
            pages.append(Page(lines: lines, imageSize: CGSize(width: image.width, height: image.height)))
            progress?(Double(done + 1) / Double(indices.count))
        }
        return pages
    }

    /// Every page in order, recognized on up to 4 cores; pages with a text layer are read instead. With `redraw`
    /// (searchable PDF) a recognized page also comes back redrawn with its invisible text. Progress per page.
    static func pdfPages(_ url: URL, redraw: Bool, progress: (@Sendable (Double) -> Void)?) async throws -> [Page] {
        let name = url.lastPathComponent
        guard let document = PDFDocument(url: url) else { throw ConversionError.unreadable(name) }
        guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(name)") }
        let count = document.pageCount
        guard count > 0 else { throw ConversionError.unreadable(name) }
        let workers = max(1, min(maxWorkers, ProcessInfo.processInfo.activeProcessorCount, count))
        let done = Counter()
        return try await withThrowingTaskGroup(of: [(Int, Page)].self) { group in
            for worker in 0..<workers {
                group.addTask {
                    // Each worker opens its own document: PDFKit objects aren't safe to share across threads.
                    guard let document = PDFDocument(url: url) else { throw ConversionError.unreadable(name) }
                    var pages: [(Int, Page)] = []
                    for index in stride(from: worker, to: count, by: workers) {
                        try Task.checkCancellation()
                        if let page = document.page(at: index) {
                            pages.append((index, try await recognize(page, redraw: redraw)))
                        }
                        progress?(Double(done.increment()) / Double(count))
                    }
                    return pages
                }
            }
            var pages = [Page](repeating: Page(), count: count)
            for try await batch in group {
                for (index, page) in batch { pages[index] = page }
            }
            return pages
        }
    }

    static func recognize(_ page: PDFPage, redraw: Bool) async throws -> Page {
        if hasTextLayer(page) {
            let text = (page.string ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            return Page(textLayer: text)
        }
        let image = try PDFConverter.renderImage(page, dpi: pdfDPI, gray: true)
        let lines = try await recognize(image)
        var result = Page(lines: lines, imageSize: CGSize(width: image.width, height: image.height))
        if redraw, !lines.isEmpty { result.redrawn = try SearchablePDF.redraw(page, with: lines) }
        return result
    }
}

/// Lets the task's cancellation handler (another thread) cancel the running Vision request.
private final class RequestCanceller: @unchecked Sendable {
    private let request: VNRequest

    init(_ request: VNRequest) {
        self.request = request
    }

    func cancel() {
        request.cancel()
    }
}
