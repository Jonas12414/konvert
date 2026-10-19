import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

/// Reads QR codes (and the other barcodes Vision knows: Aztec, PDF417, EAN, ... as on tickets and boarding
/// passes) from an image or the first pages of a PDF. Produces text, no file: the app copies it.
public struct ReadQRTool: Tool {
    public let id = "read-qr"
    public let name = "Read QR"
    public let nameSuffix = ""

    static let maxPDFPages = 20

    public init() {}

    public func applies(to url: URL) -> Bool {
        switch ToolInput.of(url) {
        case .image, .pdf: true
        default: false
        }
    }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        var payloads: [String] = []
        switch ToolInput.of(request.input) {
        case .pdf:
            guard let document = PDFDocument(url: request.input) else { throw ConversionError.unreadable(request.input.lastPathComponent) }
            guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(request.input.lastPathComponent)") }
            for index in 0..<min(document.pageCount, Self.maxPDFPages) {
                guard let page = document.page(at: index) else { continue }
                payloads += try Self.payloads(in: try PDFConverter.renderImage(page))
            }
        case .image:
            let source = try ImageOps.source(request.input)
            payloads = try Self.payloads(in: try Imaging.uprightImage(source, at: CGImageSourceGetPrimaryImageIndex(source)))
        default:
            throw ConversionError.unsupported("\(request.input.lastPathComponent) with \(name)")
        }
        var seen = Set<String>()
        let unique = payloads.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !unique.isEmpty else {
            throw ConversionError.nothingToGain("No QR code found in \(request.input.lastPathComponent)")
        }
        return .text(unique.joined(separator: "\n"))
    }

    /// Payload strings of every barcode Vision finds, top to bottom.
    static func payloads(in image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? [])
            .sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
            .compactMap(\.payloadStringValue)
    }
}
