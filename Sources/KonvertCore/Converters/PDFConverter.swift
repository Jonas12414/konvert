import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// PDF → page images (one file, or a folder for multi-page PDFs), → text, → smaller PDF.
public struct PDFConverter: Converter {
    public init() {}

    /// Page images at 200 dpi: sharp on Retina, an A4 page is 1654 × 2339 px.
    static let dpi: CGFloat = 200
    static let maxPixelSide: CGFloat = 10_000

    public func outputs(for type: UTType) -> [Format] {
        type.conforms(to: .pdf) ? [.jpg, .png, .smallerPDF, .txt] : []
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        guard let document = PDFDocument(url: request.input) else {
            throw ConversionError.unreadable(request.input.lastPathComponent)
        }
        guard !document.isLocked else {
            throw ConversionError.unsupported("password-protected \(request.input.lastPathComponent)")
        }

        switch request.format {
        case .txt:
            try (document.string ?? "").write(to: request.output, atomically: false, encoding: .utf8)
            return request.output

        case .smallerPDF:
            try Self.writeSmaller(document, from: request.input, to: request.output)
            return request.output

        case .jpg, .png:
            if document.pageCount == 1, let page = document.page(at: 0) {
                try Self.render(page, as: request.format, quality: request.options.quality, to: request.output)
                return request.output
            }
            let folder = request.workDirectory.appendingPathComponent("pages", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await Self.renderAllPages(of: request, pageCount: document.pageCount, into: folder)
            return folder

        default:
            throw ConversionError.unsupported("PDF to \(request.format.name)")
        }
    }

    /// Re-saves with images as screen-resolution JPEGs. Throws `nothingToGain` unless the result is
    /// at least 5 % smaller than `input`. Shared by "Smaller" and the Compress tool.
    static func writeSmaller(_ document: PDFDocument, from input: URL, to output: URL) throws {
        let options: [PDFDocumentWriteOption: Any] = [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]
        guard document.write(to: output, withOptions: options) else { throw ConversionError.encodeFailed("PDF") }
        let before = (try? input.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let after = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        guard after < Int(Double(before) * 0.95) else {
            throw ConversionError.nothingToGain("\(input.lastPathComponent) is already as small as it gets")
        }
    }

    /// Renders pages on up to 4 cores. Each worker opens its own PDFDocument: PDFKit objects
    /// aren't safe to share across threads.
    static func renderAllPages(of request: ConversionRequest, pageCount: Int, into folder: URL) async throws {
        let workers = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount, pageCount))
        let digits = String(pageCount).count
        let done = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<workers {
                group.addTask {
                    guard let document = PDFDocument(url: request.input) else { throw ConversionError.unreadable(request.input.lastPathComponent) }
                    for index in stride(from: worker, to: pageCount, by: workers) {
                        guard let page = document.page(at: index) else { continue }
                        let number = String(repeating: "0", count: digits - String(index + 1).count) + String(index + 1)
                        let file = folder.appendingPathComponent("\(request.baseName) \(number)")
                            .appendingPathExtension(request.format.fileExtension)
                        try render(page, as: request.format, quality: request.options.quality, to: file)
                        request.options.progress?(Double(done.increment()) / Double(pageCount))
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    /// Renders a page on white at `dpi`, honouring the page's rotation.
    static func render(_ page: PDFPage, as format: Format, quality: Double, to url: URL) throws {
        try Imaging.encode(try renderImage(page, format: format), as: format, quality: quality, to: url)
    }

    /// The page as it is displayed (rotation applied), at `dpi`. `gray`: 8-bit greyscale, a quarter of the memory
    /// (OCR at 300 dpi).
    static func renderImage(_ page: PDFPage, format: Format = .png, dpi: CGFloat = dpi, gray: Bool = false) throws -> CGImage {
        let size = displayedSize(of: page)
        let scale = min(dpi / 72, maxPixelSide / max(size.width, size.height, 1))
        let width = max(Int((size.width * scale).rounded()), 1), height = max(Int((size.height * scale).rounded()), 1)
        guard let space = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ConversionError.encodeFailed(format.name) }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        guard let image = context.makeImage() else { throw ConversionError.encodeFailed(format.name) }
        return image
    }

    /// The media box as displayed: width and height swap for a page turned by 90° or 270°.
    static func displayedSize(of page: PDFPage) -> CGSize {
        let box = page.bounds(for: .mediaBox)
        return (page.rotation / 90) % 2 != 0 ? CGSize(width: box.height, height: box.width) : box.size
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}
