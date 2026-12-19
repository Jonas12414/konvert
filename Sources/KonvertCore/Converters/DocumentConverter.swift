import AppKit
import os
import UniformTypeIdentifiers

/// Text documents via AppKit's importers (Word, RTF, ODT, HTML, web archives), Markdown via
/// Foundation's parser, plain text/code/data as typeset text, and SVG via NSImage's native renderer.
/// Everything here takes well under a second; Office decks/sheets and iWork are out of scope.
/// Exception: Word/ODT → PDF goes through LibreOffice when it's installed (Word-like pagination, floating
/// images, tables); the text layout below is the fallback when it's missing or fails on a file.
public struct DocumentConverter: Converter {
    public let office: OfficeConverter

    public init(office: OfficeConverter = OfficeConverter()) {
        self.office = office
    }

    private static let log = Logger(subsystem: "online.jonasjancke.konvert", category: "convert")

    /// True when `format` from a file of `type` will be rendered by LibreOffice rather than TextKit.
    public func usesLibreOffice(for type: UTType, to format: Format) -> Bool {
        Self.source(for: type).map { usesLibreOffice($0, to: format) } ?? false
    }

    func usesLibreOffice(_ source: Source, to format: Format) -> Bool {
        guard format == .pdf, case .rich(let documentType, _) = source,
              documentType == .officeOpenXML || documentType == .docFormat || documentType == .openDocument
        else { return false }
        return office.isAvailable
    }

    enum Source: Sendable {
        /// `fromDocument`: use the file's own paper size and margins (Word, RTF, ODT).
        case rich(NSAttributedString.DocumentType, fromDocument: Bool)
        case markdown
        case plainText(code: Bool)
        case svg
    }

    static func source(for type: UTType) -> Source? {
        func conforms(_ identifier: String) -> Bool {
            UTType(identifier).map { type.conforms(to: $0) } ?? (type.identifier == identifier)
        }
        if type.conforms(to: .svg) { return .svg }
        if type.conforms(to: .html) { return .rich(.html, fromDocument: false) }
        if type.conforms(to: .webArchive) { return .rich(.webArchive, fromDocument: false) }
        if type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD) { return .rich(.rtfd, fromDocument: true) }
        if type.conforms(to: .rtf) { return .rich(.rtf, fromDocument: true) }
        if conforms(Format.docx.typeIdentifier) { return .rich(.officeOpenXML, fromDocument: true) }
        if conforms("com.microsoft.word.doc") { return .rich(.docFormat, fromDocument: true) }
        if conforms(Format.odt.typeIdentifier) { return .rich(.openDocument, fromDocument: true) }
        if conforms("net.daringfireball.markdown") { return .markdown }
        if type.conforms(to: .text) { return .plainText(code: type != .plainText) }
        return nil
    }

    public func outputs(for type: UTType) -> [Format] {
        guard let source = Self.source(for: type) else { return [] }
        let outputs: [Format] = switch source {
        case .rich: [.pdf, .docx, .rtf, .odt, .txt, .html]
        case .markdown: [.pdf, .docx, .rtf, .html]
        case .plainText(let code): code ? [.pdf] : [.pdf, .docx, .rtf]
        case .svg: [.png, .pdf, .jpg]
        }
        return outputs.filter { format in !(format.utType.map { type.conforms(to: $0) } ?? false) }
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        guard let type = ConversionEngine.contentType(of: request.input), let source = Self.source(for: type) else {
            throw ConversionError.unsupported(request.input.lastPathComponent)
        }
        if usesLibreOffice(source, to: request.format) {
            do {
                return try await office.convert(request)
            } catch {
                try Task.checkCancellation()
                Self.log.error("LibreOffice failed on \(request.input.lastPathComponent, privacy: .public), using the text layout: \(error.localizedDescription, privacy: .public)")
            }
        }
        if case .rich(let documentType, _) = source, documentType == .html || documentType == .webArchive {
            // The HTML importer runs WebKit and must be called on the main thread.
            try await MainActor.run { try Self.convertNow(request, source: source) }
        } else {
            try Self.convertNow(request, source: source)
        }
        return request.output
    }

    static func convertNow(_ request: ConversionRequest, source: Source) throws {
        if case .svg = source {
            return try SVG.convert(request)
        }
        let (text, layout) = try load(request.input, source)
        let title = request.input.deletingPathExtension().lastPathComponent
        switch request.format {
        case .pdf:
            var chunked = false
            if case .plainText = source { chunked = true }
            try PagedText.renderPDF(text, layout: layout, title: title, chunked: chunked, to: request.output)
        case .txt:
            try text.string.write(to: request.output, atomically: false, encoding: .utf8)
        default:
            let documentType: NSAttributedString.DocumentType = switch request.format {
            case .docx: .officeOpenXML
            case .rtf: .rtf
            case .odt: .openDocument
            case .html: .html
            default: throw ConversionError.unsupported("documents to \(request.format.name)")
            }
            var attributes: [NSAttributedString.DocumentAttributeKey: Any] = [
                .documentType: documentType,
                .characterEncoding: String.Encoding.utf8.rawValue,
                .title: title,
            ]
            layout.apply(to: &attributes)
            let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: attributes)
            try data.write(to: request.output)
        }
    }

    static func load(_ url: URL, _ source: Source) throws -> (NSAttributedString, PageLayout) {
        switch source {
        case .rich(let documentType, let fromDocument):
            var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: documentType]
            if documentType == .html {
                options[.characterEncoding] = String.Encoding.utf8.rawValue
            }
            var attributes: NSDictionary?
            let text = try NSAttributedString(url: url, options: options, documentAttributes: &attributes)
            let documentAttributes = fromDocument ? attributes as? [NSAttributedString.DocumentAttributeKey: Any] : nil
            return (text, PageLayout(documentAttributes: documentAttributes))
        case .markdown:
            return (Markdown.render(try readText(url), baseURL: url.deletingLastPathComponent()), .standard)
        case .plainText(let code):
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = code ? 1.1 : 1.2
            let font = code ? NSFont.monospacedSystemFont(ofSize: 9, weight: .regular) : NSFont.systemFont(ofSize: 11)
            let text = NSAttributedString(string: try readText(url), attributes: [
                .font: font, .paragraphStyle: style, .foregroundColor: NSColor.black,
            ])
            return (text, code ? .compact : .standard)
        case .svg:
            throw ConversionError.unsupported("SVG as text")
        }
    }

    static func readText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
    }
}

/// SVG through NSImage (CoreSVG): vector into PDF, rasterized for PNG/JPG.
enum SVG {
    /// Raster output is at least this many pixels on the long side (SVGs are often icon-sized).
    static let minRasterSide: CGFloat = 1024
    static let maxRasterSide: CGFloat = 8192

    static func convert(_ request: ConversionRequest) throws {
        guard let image = NSImage(contentsOf: request.input), image.size.width > 0, image.size.height > 0 else {
            throw ConversionError.unreadable(request.input.lastPathComponent)
        }
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }

        if request.format == .pdf {
            var box = CGRect(origin: .zero, size: image.size)
            guard let pdf = CGContext(request.output as CFURL, mediaBox: &box, nil) else { throw ConversionError.encodeFailed("PDF") }
            pdf.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
            image.draw(in: box)
            pdf.endPDFPage()
            pdf.closePDF()
            return
        }

        let longSide = max(image.size.width, image.size.height)
        let scale = min(maxRasterSide / longSide, max(2, minRasterSide / longSide))
        let width = Int((image.size.width * scale).rounded()), height = Int((image.size.height * scale).rounded())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ConversionError.encodeFailed(request.format.name) }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if Imaging.opaqueFormats.contains(request.format) {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(rect)
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: rect)
        guard let raster = context.makeImage() else { throw ConversionError.encodeFailed(request.format.name) }
        try Imaging.encode(raster, as: request.format, quality: request.options.quality, to: request.output)
    }
}
