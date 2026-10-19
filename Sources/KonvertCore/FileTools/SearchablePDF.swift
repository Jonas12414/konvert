import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit

/// "Searchable PDF": the input's look plus an invisible text layer (text render mode 3) on the recognized lines, so
/// search, selection and copy work in Preview. Recognized PDF pages are redrawn (their content unchanged, the text on
/// top); pages that already have text, the outline, links and the document info are kept as they are.
enum SearchablePDF {
    static let fontName = "Helvetica"

    /// Writes the searchable PDF of an image or PDF to `output`. Throws `nothingToGain` when there is nothing to add:
    /// every page already has text, or no text was found.
    static func make(from input: URL, to output: URL, quality: Double, progress: (@Sendable (Double) -> Void)?) async throws {
        switch ToolInput.of(input) {
        case .pdf: try await makeFromPDF(input, to: output, progress: progress)
        case .image: try await makeFromImage(input, to: output, quality: quality, progress: progress)
        default: throw ConversionError.unsupported("\(input.lastPathComponent) with OCR")
        }
    }

    static func makeFromPDF(_ input: URL, to output: URL, progress: (@Sendable (Double) -> Void)?) async throws {
        let pages = try await OCR.pdfPages(input, redraw: true, progress: progress)
        let name = input.lastPathComponent
        guard pages.contains(where: { $0.textLayer == nil }) else {
            throw ConversionError.nothingToGain("\(name) is already searchable")
        }
        guard pages.contains(where: { $0.redrawn != nil }) else { throw ConversionError.nothingToGain("No text found in \(name)") }
        try Task.checkCancellation()
        try assemble(input, pages: pages, to: output)
    }

    /// One page per frame at the size Image → PDF gives it (DPI from the file, else 1 px = 1 pt up to A4), the image
    /// drawn as is, the text on top.
    static func makeFromImage(_ input: URL, to output: URL, quality: Double, progress: (@Sendable (Double) -> Void)?) async throws {
        let source = try ImageOps.source(input)
        guard let context = CGContext(output as CFURL, mediaBox: nil, nil) else { throw ConversionError.encodeFailed("PDF") }
        var found = false
        _ = try await OCR.imagePages(source, progress: progress) { index, image, lines in
            var box = Imaging.pageRect(for: image, dpi: Imaging.properties(source, index)[kCGImagePropertyDPIWidth] as? Double)
            context.beginPage(mediaBox: &box)
            context.interpolationQuality = .high
            context.draw(embeddable(image, from: input, source: source, index: index, quality: quality), in: box)
            drawInvisibleText(lines, in: context) { CGPoint(x: $0.x * box.width, y: $0.y * box.height) }
            context.endPage()
            found = found || !lines.isEmpty
        }
        context.closePDF()
        guard found else { throw ConversionError.nothingToGain("No text found in \(input.lastPathComponent)") }
    }

    static let losslessTypes: Set<String> = Set([Format.png, .tiff, .bmp, .gif].map(\.typeIdentifier))

    /// What goes into the page: an upright JPEG's own bytes (no re-encode), lossless formats as their pixels, anything
    /// else (HEIC, WebP, ...) as a JPEG at 0.9 or better, like Image → PDF.
    static func embeddable(_ image: CGImage, from url: URL, source: CGImageSource, index: Int, quality: Double) -> CGImage {
        let type = CGImageSourceGetType(source) as String?
        let orientation = Imaging.properties(source, index)[kCGImagePropertyOrientation] as? Int ?? 1
        if type == Format.jpg.typeIdentifier, orientation == 1, CGImageSourceGetCount(source) == 1,
           let provider = CGDataProvider(url: url as CFURL),
           let original = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            return original
        }
        if image.hasAlpha || type.map(losslessTypes.contains) == true { return image }
        return Imaging.jpegBacked(image, quality: max(quality, 0.9)) ?? image
    }

    /// The page's content drawn into a new one-page PDF (same boxes, rotation set later by `assemble`), plus `lines`.
    /// The lines were recognized in the page as displayed, so they're mapped back through the page's rotation.
    static func redraw(_ page: PDFPage, with lines: [OCR.Line]) throws -> Data {
        guard let original = page.pageRef else { throw ConversionError.encodeFailed("searchable PDF") }
        let media = page.bounds(for: .mediaBox)
        var box = CGRect(origin: .zero, size: media.size)
        let crop = page.bounds(for: .cropBox).offsetBy(dx: -media.minX, dy: -media.minY)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw ConversionError.encodeFailed("searchable PDF") }
        context.beginPDFPage([kCGPDFContextMediaBox: boxData(box), kCGPDFContextCropBox: boxData(crop)] as CFDictionary)
        // The original user space, so the content lands where it was.
        context.translateBy(x: -media.minX, y: -media.minY)
        context.drawPDFPage(original)
        let displayed = PDFConverter.displayedSize(of: page)
        let toPage = page.transform(for: .mediaBox).inverted()
        drawInvisibleText(lines, in: context) {
            CGPoint(x: $0.x * displayed.width, y: $0.y * displayed.height).applying(toPage)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// The input with every redrawn page swapped in (keeping its rotation and annotations), written to `output`.
    static func assemble(_ input: URL, pages: [OCR.Page], to output: URL) throws {
        guard let document = PDFDocument(url: input) else { throw ConversionError.unreadable(input.lastPathComponent) }
        var sources: [PDFDocument] = [] // the redrawn pages' documents must live until the write
        for (index, page) in pages.enumerated() {
            guard let data = page.redrawn else { continue }
            guard let source = PDFDocument(data: data), let redrawn = source.page(at: 0)?.copy() as? PDFPage,
                  let old = document.page(at: index)
            else { throw ConversionError.encodeFailed("searchable PDF") }
            sources.append(source)
            redrawn.rotation = old.rotation
            for annotation in old.annotations {
                old.removeAnnotation(annotation)
                redrawn.addAnnotation(annotation)
            }
            document.removePage(at: index)
            document.insert(redrawn, at: index)
        }
        guard document.write(to: output) else { throw ConversionError.encodeFailed("searchable PDF") }
        withExtendedLifetime(sources) {}
    }

    /// Each line as invisible Helvetica, scaled so its run fills the recognized box (font size from the box height,
    /// width by horizontal scaling) and turned with the box, so search hits and selections sit on the visible text.
    /// `place` maps a normalized Vision point (origin bottom left) into the context's user space.
    static func drawInvisibleText(_ lines: [OCR.Line], in context: CGContext, place: (CGPoint) -> CGPoint) {
        let unit = CTFontCreateWithName(fontName as CFString, 1, nil)
        let descent = CTFontGetDescent(unit), unitHeight = CTFontGetAscent(unit) + descent
        context.saveGState()
        defer { context.restoreGState() }
        context.setTextDrawingMode(.invisible)
        for line in lines {
            let bottomLeft = place(line.bottomLeft), bottomRight = place(line.bottomRight), topLeft = place(line.topLeft)
            let width = hypot(bottomRight.x - bottomLeft.x, bottomRight.y - bottomLeft.y)
            let height = hypot(topLeft.x - bottomLeft.x, topLeft.y - bottomLeft.y)
            guard width > 0, height > 0 else { continue }
            let size = height / unitHeight
            let font = CTFontCreateWithName(fontName as CFString, size, nil)
            let attributed = NSAttributedString(string: line.text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let run = CTLineCreateWithAttributedString(attributed)
            let natural = CGFloat(CTLineGetTypographicBounds(run, nil, nil, nil))
            guard natural > 0 else { continue }
            context.saveGState()
            context.translateBy(x: bottomLeft.x, y: bottomLeft.y)
            context.rotate(by: atan2(bottomRight.y - bottomLeft.y, bottomRight.x - bottomLeft.x))
            context.scaleBy(x: width / natural, y: 1)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 0, y: descent * size)
            CTLineDraw(run, context)
            context.restoreGState()
        }
    }

    static func boxData(_ rect: CGRect) -> CFData {
        var rect = rect
        return Data(bytes: &rect, count: MemoryLayout<CGRect>.size) as CFData
    }
}
