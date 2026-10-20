import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import KonvertCore

/// German and English text with umlauts and ß, rendered black on white at known positions on an A4 page, as an image,
/// an image-only "scan" PDF (optionally with a page stored turned) and a mixed PDF. Never a real scan.
enum OCRFixture {
    struct Line {
        let text: String
        let x: CGFloat
        /// Baseline, in points from the top of the page.
        let baseline: CGFloat
        var size: CGFloat = 11
        var bold = false

        var font: CTFont { CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil) }

        var run: CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            ]))
        }
    }

    static let page = CGSize(width: 595, height: 842)

    /// A DIN-style letter: sender line, address block with an info block beside it, subject, body, signature.
    static let letter: [Line] = [
        Line(text: "Familie Weiß · Lindenstraße 7 · 10115 Berlin", x: 70, baseline: 120, size: 8),
        Line(text: "Stadtwerke Süd GmbH", x: 70, baseline: 150),
        Line(text: "Kundenservice", x: 70, baseline: 165),
        Line(text: "Güterplatz 3", x: 70, baseline: 180),
        Line(text: "80331 München", x: 70, baseline: 195),
        Line(text: "Kundennummer: 4711-0815", x: 380, baseline: 150),
        Line(text: "Berlin, 20. Oktober 2026", x: 380, baseline: 165),
        Line(text: "Kündigung meines Stromvertrags zum 31.12.2026", x: 70, baseline: 260, size: 12, bold: true),
        Line(text: "Sehr geehrte Damen und Herren,", x: 70, baseline: 295),
        Line(text: "hiermit kündige ich meinen Stromvertrag fristgerecht zum Jahresende. Bitte", x: 70, baseline: 325),
        Line(text: "bestätigen Sie mir die Kündigung schriftlich und überweisen Sie das Guthaben", x: 70, baseline: 340),
        Line(text: "auf mein Konto. Die Zählerstände übermittle ich Ihnen gemäß Ihrer Anleitung.", x: 70, baseline: 355),
        Line(text: "Übersicht der Änderungen: Öffnungszeiten, Straßenreinigung und Gebühren für", x: 70, baseline: 385),
        Line(text: "die Müllabfuhr. Außerdem bitte ich um eine kurze Rückmeldung bis Freitag.", x: 70, baseline: 400),
        Line(text: "Please note: a copy of this letter was also sent by email. The quick brown", x: 70, baseline: 430),
        Line(text: "fox jumps over the lazy dog, and the weather in Berlin stays rather cold.", x: 70, baseline: 445),
        Line(text: "Mit freundlichen Grüßen", x: 70, baseline: 480),
        Line(text: "Jürgen Weiß", x: 70, baseline: 530),
    ]

    /// A heading over two columns whose lines share baselines (sorting by y alone would interleave them), a footer.
    static let twoColumns: [Line] = {
        var lines = [Line(text: "Bericht über das Wochenende am See", x: 70, baseline: 100, size: 14, bold: true)]
        let left = ["Die linke Spalte beginnt mit einem", "Ausflug zum Müggelsee bei schönem",
                    "Wetter. Wir packen Äpfel, Brötchen", "und eine große Thermoskanne ein und",
                    "fahren früh am Morgen mit dem Rad los."]
        let right = ["Die rechte Spalte erzählt danach von", "der Rückfahrt über die Landstraße.",
                     "Ein Gewitter überrascht uns kurz vor", "Köpenick, doch wir finden ein Café",
                     "und warten dort bei heißer Schokolade."]
        for (row, text) in left.enumerated() { lines.append(Line(text: text, x: 70, baseline: 140 + CGFloat(row) * 15)) }
        for (row, text) in right.enumerated() { lines.append(Line(text: text, x: 318, baseline: 140 + CGFloat(row) * 15)) }
        lines.append(Line(text: "Seite 1 von 1", x: 270, baseline: 800, size: 9))
        return lines
    }()

    /// Real text (a text layer), for the pages of a mixed PDF that must pass through.
    static let typed: [Line] = [
        Line(text: "Anlage 1: Zählerstände vom Oktober", x: 70, baseline: 100, size: 14, bold: true),
        Line(text: "Strom 012345 kWh, Gas 6789 m³, Wasser 321 m³.", x: 70, baseline: 140),
        Line(text: "This page was typed, not scanned: it already has a text layer.", x: 70, baseline: 160),
    ]

    /// Draws `lines` into a context whose user space is the A4 page in points.
    static func draw(_ lines: [Line], in context: CGContext) {
        for line in lines {
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: line.x, y: page.height - line.baseline)
            CTLineDraw(line.run, context)
        }
    }

    /// The page as a greyscale bitmap at `dpi`, like a scanner's.
    static func render(_ lines: [Line], dpi: CGFloat) throws -> CGImage {
        let scale = dpi / 72
        let width = Int(page.width * scale), height = Int(page.height * scale)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        draw(lines, in: context)
        return try #require(context.makeImage())
    }

    /// A photo-like image of the page with its DPI recorded (Image → PDF then makes an A4 page).
    static func image(_ lines: [Line], name: String, dpi: CGFloat = 200, format: Format = .png, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name).appendingPathExtension(format.fileExtension)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try render(lines, dpi: dpi),
                                   [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi,
                                    kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// Like an iPhone photo: HEIC, pixels stored landscape with EXIF orientation 6 (shown turned 90° clockwise).
    static func turnedPhoto(_ lines: [Line], name: String, dpi: CGFloat = 200, in dir: URL) throws -> URL {
        let upright = try render(lines, dpi: dpi)
        let (width, height) = (upright.height, upright.width)
        // RGB, as a camera writes it (the HEIC encoder takes no greyscale).
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // Turned 90° counter-clockwise: the page's top lies along the left edge, as the camera stored it.
        context.translateBy(x: CGFloat(width), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(upright, in: CGRect(x: 0, y: 0, width: upright.width, height: upright.height))
        let url = dir.appendingPathComponent(name).appendingPathExtension("heic")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, Format.heic.typeIdentifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()),
                                   [kCGImagePropertyOrientation: 6, kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi,
                                    kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// A multi-page TIFF (fax, old scanners): one frame per page.
    static func tiff(_ pages: [[Line]], name: String, dpi: CGFloat = 150, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name).appendingPathExtension("tiff")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, Format.tiff.typeIdentifier as CFString,
                                                                       pages.count, nil))
        for lines in pages {
            CGImageDestinationAddImage(destination, try render(lines, dpi: dpi),
                                       [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    enum Content {
        case scanned([Line])
        case typed([Line])
    }

    /// A PDF of A4 pages: scanned pages are JPEGs of the rendered text (no text layer), typed pages real text.
    /// Pages in `turned` are stored landscape and shown upright through /Rotate 90, as some scanners save them.
    static func pdf(_ pages: [Content], name: String, dpi: CGFloat = 200, turned: Set<Int> = [], in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name).appendingPathExtension("pdf")
        let drawn = turned.isEmpty ? url : dir.appendingPathComponent("\(name)-unrotated.pdf")
        let context = try #require(CGContext(drawn as CFURL, mediaBox: nil, nil))
        for (index, content) in pages.enumerated() {
            var box = turned.contains(index) ? CGRect(x: 0, y: 0, width: page.height, height: page.width)
                : CGRect(origin: .zero, size: page)
            context.beginPage(mediaBox: &box)
            if turned.contains(index) {
                // (x, y) → (842 − y, x): the page's top lies along the left edge.
                context.translateBy(x: page.height, y: 0)
                context.rotate(by: .pi / 2)
            }
            switch content {
            case .scanned(let lines):
                let image = try #require(Imaging.jpegBacked(try render(lines, dpi: dpi), quality: 0.85))
                context.draw(image, in: CGRect(origin: .zero, size: page))
            case .typed(let lines):
                draw(lines, in: context)
            }
            context.endPage()
        }
        context.closePDF()
        if !turned.isEmpty {
            let document = try #require(PDFDocument(url: drawn))
            for index in turned { document.page(at: index)?.rotation = 90 }
            #expect(document.write(to: url))
        }
        return url
    }

    /// Where `word` of `line` is drawn, in the PDF page's own (unrotated) space.
    static func rect(of word: String, in line: Line, turned: Bool = false) throws -> CGRect {
        let range = NSRange(try #require(line.text.range(of: word)), in: line.text)
        let start = range.location, end = range.location + range.length
        let run = line.run
        var ascent: CGFloat = 0, descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(run, &ascent, &descent, nil)
        let x0 = CTLineGetOffsetForStringIndex(run, start, nil), x1 = CTLineGetOffsetForStringIndex(run, end, nil)
        let shown = CGRect(x: line.x + x0, y: page.height - line.baseline - descent, width: x1 - x0, height: ascent + descent)
        guard turned else { return shown }
        let corners = [CGPoint(x: shown.minX, y: shown.minY), CGPoint(x: shown.maxX, y: shown.maxY)]
            .map { CGPoint(x: page.height - $0.y, y: $0.x) }
        return CGRect(x: min(corners[0].x, corners[1].x), y: min(corners[0].y, corners[1].y),
                      width: abs(corners[0].x - corners[1].x), height: abs(corners[0].y - corners[1].y))
    }

    /// Search finds `word` on page `index`, and the hit sits on the visible word.
    static func expectHit(_ word: String, of line: Line, in document: PDFDocument, page index: Int, turned: Bool = false,
                          sourceLocation: SourceLocation = #_sourceLocation) throws {
        let page = try #require(document.page(at: index))
        let hit = document.findString(word, withOptions: []).first { $0.pages.contains(page) }
        let bounds = try #require(hit?.bounds(for: page), "\(word) not found on page \(index + 1)", sourceLocation: sourceLocation)
        let expected = try rect(of: word, in: line, turned: turned).insetBy(dx: -8, dy: -8)
        #expect(expected.contains(CGPoint(x: bounds.midX, y: bounds.midY)),
                "\(word): hit \(bounds), drawn at \(expected)", sourceLocation: sourceLocation)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Share of the fixture's distinct words that appear in `text`, and the ones missing.
    static func recall(of lines: [Line], in text: String) -> (recall: Double, missing: [String]) {
        let expected = Set(lines.flatMap { words($0.text) })
        let missing = expected.subtracting(words(text)).sorted()
        return (Double(expected.count - missing.count) / Double(expected.count), missing)
    }

    /// True when the anchors appear in this order.
    static func inOrder(_ anchors: [String], in text: String) -> Bool {
        var position = text.startIndex
        for anchor in anchors {
            guard let found = text.range(of: anchor, range: position..<text.endIndex) else { return false }
            position = found.upperBound
        }
        return true
    }

    /// The page rendered small, as greyscale bytes, to compare looks.
    static func pixels(_ page: PDFPage) throws -> [UInt8] {
        let image = try PDFConverter.renderImage(page, dpi: 36, gray: true)
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: image.width * image.height))
    }

    static func maxDifference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return .max }
        return zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }
}

/// Cancels a task from its own progress callback at the first report, on whatever thread reports it: right then, not
/// whenever the test's sleeping task gets a thread on a busy Mac. Counts the reports, before and after the cancel.
final class CancelOnFirstProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var cancel: (@Sendable () -> Void)?
    private var cancelled = false
    private var count = 0
    private var late = 0
    private var highest = 0.0
    private var cancelTime: ContinuousClock.Instant?

    var reports: Int { lock.withLock { count } }
    var cancelledAt: ContinuousClock.Instant? { lock.withLock { cancelTime } }
    /// Reports that came after the cancel.
    var reportsAfterCancel: Int { lock.withLock { late } }
    var highestProgress: Double { lock.withLock { highest } }

    func progress(_ value: Double) {
        let fire = lock.withLock { () -> (@Sendable () -> Void)? in
            count += 1
            highest = max(highest, value)
            if cancelled { late += 1 }
            guard !cancelled, let cancel else { return nil } // no task yet: `watch` cancels it
            cancelled = true
            cancelTime = .now
            return cancel
        }
        fire?()
    }

    func watch<Success: Sendable, Failure: Error>(_ task: Task<Success, Failure>) {
        let fire = lock.withLock { () -> Bool in
            cancel = { task.cancel() }
            guard count > 0, !cancelled else { return false }
            cancelled = true
            cancelTime = .now
            return true
        }
        if fire { task.cancel() }
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []

    var all: [Double] { lock.withLock { values } }

    func record(_ value: Double) {
        lock.withLock { values.append(value) }
    }
}

// Serialized: Vision runs on every core; parallel suites would starve the timing tests elsewhere.
@Suite(.serialized) struct OCRTests {
    let registry = ToolRegistry.shared

    func file(_ outcome: ToolOutcome) throws -> URL {
        guard case .file(let url) = outcome else { throw ConversionError.encodeFailed("expected a file, got \(outcome)") }
        return url
    }

    // MARK: text

    @Test func letterImageToTextRecallsTheWordsInReadingOrder() async throws {
        let dir = try Fixture.directory()
        let image = try OCRFixture.image(OCRFixture.letter, name: "Brief", in: dir)
        let txt = try file(try await registry.run(OCRTextTool(), on: image))
        #expect(txt.lastPathComponent == "Brief.txt")
        let text = try String(contentsOf: txt, encoding: .utf8)
        let (recall, missing) = OCRFixture.recall(of: OCRFixture.letter, in: text)
        print("OCR letter image → TXT: word recall \(String(format: "%.1f", recall * 100)) %, missing \(missing)")
        #expect(recall >= 0.95, "missing: \(missing)\n\(text)")
        // Umlauts and ß come through as such.
        for word in ["Straßenreinigung", "Grüßen", "Müllabfuhr", "Übersicht", "Öffnungszeiten"] {
            #expect(text.contains(word), "\(word) missing")
        }
        // Column-aware: the address block, then the info block beside it, then subject, body, signature.
        #expect(OCRFixture.inOrder(["Familie", "Stadtwerke", "80331", "Kundennummer", "Oktober", "Stromvertrags",
                                    "Sehr geehrte", "hiermit", "Please note", "freundlichen"], in: text), "\(text)")
        // Paragraphs: lines of one paragraph on consecutive lines, a blank line between paragraphs.
        #expect(text.contains("Kundenservice\nGüterplatz 3"), "\(text)")
        #expect(text.contains("Jahresende. Bitte\nbestätigen"), "\(text)")
    }

    @Test func twoColumnsAreReadOneAfterTheOther() async throws {
        let image = try OCRFixture.image(OCRFixture.twoColumns, name: "Spalten", in: try Fixture.directory())
        guard case .text(let text) = try await registry.run(CopyTextTool(), on: image) else { Issue.record("no text"); return }
        let (recall, missing) = OCRFixture.recall(of: OCRFixture.twoColumns, in: text)
        print("OCR two columns: word recall \(String(format: "%.1f", recall * 100)) %, missing \(missing)")
        #expect(recall >= 0.95, "missing: \(missing)")
        // (At 200 dpi Vision reads the proper noun "Müggelsee" as "Muggelsee"; the order check doesn't depend on it.)
        #expect(OCRFixture.inOrder(["Wochenende", "linke Spalte", "Ausflug", "Rad los", "rechte Spalte", "Rückfahrt",
                                    "Schokolade", "Seite 1"], in: text), "\(text)")
    }

    @Test func copyTextReturnsTextAndWritesNothing() async throws {
        let dir = try Fixture.directory()
        let image = try OCRFixture.image(OCRFixture.letter, name: "Brief", format: .jpg, in: dir)
        guard case .text(let text) = try await registry.run(CopyTextTool(), on: image) else { Issue.record("no text"); return }
        #expect(OCRFixture.recall(of: OCRFixture.letter, in: text).recall >= 0.95)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["Brief.jpg"])
        let toast = CopiedText.toast([text], toolID: CopyTextTool.toolID)
        #expect(toast.hasPrefix("Copied \(text.count.formatted()) characters: Familie Weiß"), "\(toast)")
    }

    @Test func copiedTextToastsAndClipboard() {
        // Read QR as before.
        #expect(CopiedText.toast(["https://example.com/t/42"], toolID: "read-qr") == "Copied: https://example.com/t/42")
        #expect(CopiedText.toast(["a", "b\nc"], toolID: "read-qr") == "Copied 3 codes")
        #expect(CopiedText.clipboard(["a", "b"], toolID: "read-qr") == "a\nb")
        // Copy text: blank line between files, first real line (not a page marker) and the length in the toast.
        #expect(CopiedText.clipboard(["a", "b"], toolID: CopyTextTool.toolID) == "a\n\nb")
        let pages = "--- page 1 ---\nHallo Welt\n\n--- page 2 ---\nZweite Seite"
        #expect(CopiedText.toast([pages], toolID: CopyTextTool.toolID) == "Copied \(pages.count) characters: Hallo Welt")
        let long = String(repeating: "Straße ", count: 20)
        #expect(CopiedText.toast([long, "x"], toolID: CopyTextTool.toolID)
            == "Copied \((long + "\n\nx").count) characters from 2 files: \(long.trimmingCharacters(in: .whitespaces).prefix(45))…")
    }

    @Test func imageWithoutTextIsASkip() async throws {
        let noise = try Fixture.image(.png, name: "noise", width: 400, height: 300)
        for tool in [OCRTextTool(), CopyTextTool(), SearchablePDFTool()] as [any Tool] {
            do {
                _ = try await registry.run(tool, on: noise)
                Issue.record("\(tool.id): expected nothingToGain")
            } catch ConversionError.nothingToGain(let message) {
                #expect(message == "No text found in noise.png")
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: noise.deletingLastPathComponent().path) == ["noise.png"])
    }

    // MARK: searchable PDF

    @Test func searchablePDFFromAnImage() async throws {
        let dir = try Fixture.directory()
        let image = try OCRFixture.image(OCRFixture.letter, name: "Brief", in: dir)
        let pdf = try file(try await registry.run(SearchablePDFTool(), on: image))
        #expect(pdf.lastPathComponent == "Brief (OCR).pdf")
        let document = try #require(PDFDocument(url: pdf))
        #expect(document.pageCount == 1)
        let page = try #require(document.page(at: 0))
        // Image → PDF's page: 200 dpi recorded in the file → A4.
        let box = page.bounds(for: .mediaBox)
        #expect(abs(box.width - 595) < 1 && abs(box.height - 842) < 1, "\(box)")
        let (recall, missing) = OCRFixture.recall(of: OCRFixture.letter, in: document.string ?? "")
        print("OCR letter image → searchable PDF: word recall \(String(format: "%.1f", recall * 100)) %, missing \(missing)")
        #expect(recall >= 0.95, "missing: \(missing)")
        try OCRFixture.expectHit("Stromvertrags", of: OCRFixture.letter[7], in: document, page: 0)
        try OCRFixture.expectHit("Straßenreinigung", of: OCRFixture.letter[12], in: document, page: 0)
        try OCRFixture.expectHit("Kundennummer", of: OCRFixture.letter[5], in: document, page: 0)

        // The text is invisible: the page looks exactly like the image alone on the same page.
        let plain = dir.appendingPathComponent("plain.pdf")
        let source = try ImageOps.source(image)
        var page2 = box
        let context = try #require(CGContext(plain as CFURL, mediaBox: &page2, nil))
        context.beginPDFPage(nil)
        context.interpolationQuality = .high
        context.draw(try Imaging.uprightImage(source, at: 0), in: box)
        context.endPDFPage()
        context.closePDF()
        let reference = try #require(PDFDocument(url: plain)?.page(at: 0))
        #expect(OCRFixture.maxDifference(try OCRFixture.pixels(page), try OCRFixture.pixels(reference)) <= 2)
    }

    @Test func turnedIPhonePhotoIsReadUpright() async throws {
        let photo = try OCRFixture.turnedPhoto(OCRFixture.letter, name: "IMG_0042", in: try Fixture.directory())
        guard case .text(let text) = try await registry.run(CopyTextTool(), on: photo) else { Issue.record("no text"); return }
        let (recall, missing) = OCRFixture.recall(of: OCRFixture.letter, in: text)
        print("OCR turned HEIC photo → Copy text: word recall \(String(format: "%.1f", recall * 100)) %, missing \(missing)")
        #expect(recall >= 0.95, "missing: \(missing)")
        // The searchable PDF is upright too (portrait A4), its text on the words.
        let document = try #require(PDFDocument(url: try file(try await registry.run(SearchablePDFTool(), on: photo))))
        let box = try #require(document.page(at: 0)).bounds(for: .mediaBox)
        #expect(abs(box.width - 595) < 1 && abs(box.height - 842) < 1, "\(box)")
        try OCRFixture.expectHit("Stromvertrags", of: OCRFixture.letter[7], in: document, page: 0)
    }

    @Test func multiPageTIFFGivesAPagePerFrame() async throws {
        let tiff = try OCRFixture.tiff([Array(OCRFixture.letter.prefix(8)), Array(OCRFixture.twoColumns.prefix(6))],
                                       name: "Fax", in: try Fixture.directory())
        let txt = try String(contentsOf: try file(try await registry.run(OCRTextTool(), on: tiff)), encoding: .utf8)
        #expect(OCRFixture.inOrder(["--- page 1 ---", "Stadtwerke", "Stromvertrags", "--- page 2 ---", "Wochenende"], in: txt), "\(txt)")
        let document = try #require(PDFDocument(url: try file(try await registry.run(SearchablePDFTool(), on: tiff))))
        #expect(document.pageCount == 2)
        #expect(OCRFixture.recall(of: Array(OCRFixture.twoColumns.prefix(6)), in: document.page(at: 1)?.string ?? "").recall >= 0.95)
    }

    @Test func scannedPDFBecomesSearchableWithTheSamePagesAndLook() async throws {
        let dir = try Fixture.directory()
        let scan = try OCRFixture.pdf([.scanned(OCRFixture.letter), .scanned(OCRFixture.twoColumns), .scanned(OCRFixture.letter)],
                                      name: "Scan", turned: [1], in: dir)
        let input = try #require(PDFDocument(url: scan))
        #expect((input.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "the fixture must be image-only")

        let progress = ProgressLog()
        let pdf = try file(try await registry.run(SearchablePDFTool(), on: scan,
                                                  options: .init(progress: { progress.record($0) })))
        #expect(pdf.lastPathComponent == "Scan (OCR).pdf")
        let output = try #require(PDFDocument(url: pdf))
        #expect(output.pageCount == 3)
        for index in 0..<3 {
            let before = try #require(input.page(at: index)), after = try #require(output.page(at: index))
            #expect(after.bounds(for: .mediaBox) == before.bounds(for: .mediaBox))
            #expect(after.rotation == before.rotation)
            #expect(OCRFixture.maxDifference(try OCRFixture.pixels(after), try OCRFixture.pixels(before)) <= 2,
                    "page \(index + 1) looks different")
            let lines = index == 1 ? OCRFixture.twoColumns : OCRFixture.letter
            let (recall, missing) = OCRFixture.recall(of: lines, in: after.string ?? "")
            print("OCR scan page \(index + 1) → searchable PDF: word recall \(String(format: "%.1f", recall * 100)) %, missing \(missing)")
            #expect(recall >= 0.95, "page \(index + 1) missing: \(missing)")
        }
        try OCRFixture.expectHit("Stromvertrags", of: OCRFixture.letter[7], in: output, page: 0)
        // Page 2 is stored turned; the hit still sits on the word.
        try OCRFixture.expectHit("Müggelsee", of: OCRFixture.twoColumns[2], in: output, page: 1, turned: true)
        try OCRFixture.expectHit("Köpenick", of: OCRFixture.twoColumns[9], in: output, page: 1, turned: true)
        // Per page, from 4 workers: the order of the calls may vary.
        #expect(progress.all.sorted() == [1.0 / 3, 2.0 / 3, 1])
    }

    @Test func pagesThatAlreadyHaveTextPassThroughUntouched() async throws {
        let dir = try Fixture.directory()
        let mixed = try OCRFixture.pdf([.typed(OCRFixture.typed), .scanned(OCRFixture.letter), .typed(OCRFixture.typed)],
                                       name: "Gemischt", in: dir)
        let input = try #require(PDFDocument(url: mixed))
        let output = try #require(PDFDocument(url: try file(try await registry.run(SearchablePDFTool(), on: mixed))))
        #expect(output.pageCount == 3)
        for index in [0, 2] {
            let before = try #require(input.page(at: index)), after = try #require(output.page(at: index))
            #expect(after.string == before.string)
            #expect(after.bounds(for: .mediaBox) == before.bounds(for: .mediaBox))
            #expect(OCRFixture.maxDifference(try OCRFixture.pixels(after), try OCRFixture.pixels(before)) == 0)
        }
        #expect(OCRFixture.recall(of: OCRFixture.letter, in: output.page(at: 1)?.string ?? "").recall >= 0.95)

        // Text: the typed pages' own text layer, the scanned one recognized, pages marked.
        let txt = try file(try await registry.run(OCRTextTool(), on: mixed))
        let text = try String(contentsOf: txt, encoding: .utf8)
        let typed = (input.page(at: 0)?.string ?? "").replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(text.hasPrefix("--- page 1 ---\n\(typed)\n\n--- page 2 ---\n"), "\(text)")
        #expect(text.hasSuffix("--- page 3 ---\n\(typed)\n"), "\(text)")
        #expect(text.contains("m³"))
    }

    @Test func aPDFWithTextEverywhereIsAlreadySearchable() async throws {
        let typed = try OCRFixture.pdf([.typed(OCRFixture.typed)], name: "Getippt", in: try Fixture.directory())
        do {
            _ = try await registry.run(SearchablePDFTool(), on: typed)
            Issue.record("expected nothingToGain")
        } catch ConversionError.nothingToGain(let message) {
            #expect(message == "Getippt.pdf is already searchable")
        }
        // Its text is still there to copy, without OCR.
        guard case .text(let text) = try await registry.run(CopyTextTool(), on: typed) else { Issue.record("no text"); return }
        #expect(text.contains("Zählerstände") && text.contains("already has a text layer"))
    }

    @Test(.timeLimit(.minutes(1))) func cancellingStopsBetweenPages() async throws {
        let scan = try OCRFixture.pdf(Array(repeating: .scanned(OCRFixture.letter), count: 8), name: "Lang", in: try Fixture.directory())
        let registry = registry
        let canceller = CancelOnFirstProgress()
        let task = Task { try await registry.run(SearchablePDFTool(), on: scan, options: .init(progress: canceller.progress)) }
        canceller.watch(task)
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        // Cancelled when the first page was done: the other workers' pages may still finish (one each), no new page
        // starts. Counted in pages, not seconds, so a loaded Mac can't fail it.
        #expect(canceller.reports <= OCR.maxWorkers, "\(canceller.reports) of 8 pages after the cancel")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scan.deletingLastPathComponent().path) == ["Lang.pdf"])
    }

    // MARK: reading order (no Vision)

    func item(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 20) -> ReadingOrder.Item {
        ReadingOrder.Item(text: text, rect: CGRect(x: x, y: y, width: width, height: height))
    }

    func read(_ items: [ReadingOrder.Item]) -> String {
        ReadingOrder.text(ReadingOrder.order(ReadingOrder.blocks(items.shuffled())))
    }

    @Test func readingOrderIsColumnAware() {
        // Header, two columns with shared baselines, footer.
        var items = [item("Header", 100, 50, 800)]
        for row in 0..<4 {
            items.append(item("L\(row)", 100, 100 + CGFloat(row) * 25, 380))
            items.append(item("R\(row)", 520, 100 + CGFloat(row) * 25, 380))
        }
        items.append(item("Footer", 450, 400, 100))
        #expect(read(items) == "Header\n\nL0\nL1\nL2\nL3\n\nR0\nR1\nR2\nR3\n\nFooter")
    }

    @Test func readingOrderKeepsRowsAndParagraphs() {
        let items = [
            item("Address one", 100, 100, 300), item("Address two", 100, 125, 280),
            item("Date: 20.10.2026", 700, 100, 200),
            item("First paragraph line", 100, 220, 800), item("continues here.", 100, 245, 300),
            item("Second paragraph", 100, 300, 800),
            // One row split by Vision: label far left, amount far right; a word gap stays a space.
            item("Total", 100, 380, 100), item("12,00 €", 800, 380, 100),
            item("Thanks", 100, 440, 100), item("again", 215, 440, 100),
        ]
        #expect(read(items) == """
            Address one
            Address two

            Date: 20.10.2026

            First paragraph line
            continues here.

            Second paragraph

            Total\t12,00 €

            Thanks again
            """)
    }

    @Test func readingOrderStraightensACrookedPhoto() {
        // Two lines of one paragraph, photographed 3° off: their axis-aligned boxes overlap vertically.
        let angle = 3 * CGFloat.pi / 180
        func line(_ text: String, y: CGFloat) -> OCR.Line {
            let size = CGSize(width: 1000, height: 1000)
            func normalized(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                // Rotate around the image centre, then to Vision's normalized space (origin bottom left).
                let dx = x - 500, dy = y - 500
                let px = 500 + dx * cos(angle) - dy * sin(angle), py = 500 + dx * sin(angle) + dy * cos(angle)
                return CGPoint(x: px / size.width, y: 1 - py / size.height)
            }
            return OCR.Line(text: text, topLeft: normalized(100, y), topRight: normalized(900, y),
                            bottomLeft: normalized(100, y + 20), bottomRight: normalized(900, y + 20))
        }
        let lines = [line("first line", y: 300), line("second line", y: 325), line("new paragraph", y: 400)]
        #expect(ReadingOrder.text(lines, imageSize: CGSize(width: 1000, height: 1000)) == "first line\nsecond line\n\nnew paragraph")
    }

    // MARK: child process

    func fakeChild(_ body: String) throws -> String {
        let script = try Fixture.directory().appendingPathComponent("fake-konvert-cli")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script.path
    }

    @Test(.timeLimit(.minutes(1))) func childProgressReachesTheCallerAndKeepsItAlive() async throws {
        let pdf = try ToolFixture.scanPDF()
        // Reports a sixteenth every 0.2 s for 3.2 s: longer than the 2 s timeout, but never quiet for that long. Each gap
        // leaves 1.8 s of slack (0.4 s against 1 s left 0.6 s, too little on a loaded Mac).
        let child = try fakeChild("""
            for p in $(seq 0.0625 0.0625 1); do sleep 0.2; echo "{\\"progress\\":$p}"; done
            echo '{"ok":true,"output":"/tmp/x (OCR).pdf","ms":3200}'
            """)
        let progress = ProgressLog()
        let outcome = try await registry.runIsolated(SearchablePDFTool(), on: pdf, options: .init(progress: { progress.record($0) }),
                                                     helper: child, timeout: 2)
        #expect(outcome == .file(URL(fileURLWithPath: "/tmp/x (OCR).pdf")))
        #expect(progress.all == (1...16).map { Double($0) / 16 })

        // Quiet for longer than the timeout: killed. It would hang for 10 minutes, so the time limit is the bound.
        let stuck = try fakeChild(#"echo '{"progress":0.5}'; exec sleep 600"#)
        do {
            _ = try await registry.runIsolated(SearchablePDFTool(), on: pdf, helper: stuck, timeout: 1)
            Issue.record("expected a timeout")
        } catch {
            #expect(error.localizedDescription == "Couldn't convert scan.pdf (took too long)")
        }
    }

    @Test func childResultWithLongUnicodeTextSurvivesThePipe() async throws {
        // A result line far bigger than one pipe read, umlauts everywhere (a split UTF-8 sequence must stay whole).
        let text = String(repeating: "Größenänderung für Straßen ", count: 8000)
        let resultFile = try Fixture.directory().appendingPathComponent("result.json")
        try JSONEncoder().encode(ChildResult(ok: true, ms: 1, text: text)).write(to: resultFile)
        let child = try fakeChild("cat '\(resultFile.path)'")
        let outcome = try await registry.runIsolated(CopyTextTool(), on: try ToolFixture.scanPDF(), helper: child)
        #expect(outcome == .text(text))
    }

    @Test func progressLinesParse() {
        #expect(ChildProgress.value(in: Substring(ChildProgress.line(0.25))) == 0.25)
        #expect(ChildProgress.value(in: Substring(ChildProgress.line(7))) == 1)
        #expect(ChildProgress.value(in: #"{"ok":true,"ms":1}"#) == nil)
    }

    // MARK: samples for the CLI

    /// `KONVERT_OCR_SAMPLES=<folder> Scripts/test.sh --filter writesSamples` writes the fixtures for a `konvert-cli tool`
    /// run: the letter as a photo-like JPEG, a 10-page 300 dpi image-only scan, a mixed PDF. Otherwise a no-op.
    @Test func writesSamplesWhenAsked() throws {
        guard let folder = ProcessInfo.processInfo.environment["KONVERT_OCR_SAMPLES"] else { return }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = try OCRFixture.image(OCRFixture.letter, name: "letter", dpi: 300, format: .jpg, in: dir)
        // Odd pages the letter with a page number, even pages the two columns (with their own footer).
        let pages: [OCRFixture.Content] = (1...10).map { number in
            let letterPage = OCRFixture.letter + [OCRFixture.Line(text: "Seite \(number) von 10", x: 270, baseline: 800, size: 9)]
            return .scanned(number.isMultiple(of: 2) ? OCRFixture.twoColumns : letterPage)
        }
        _ = try OCRFixture.pdf(pages, name: "scan-10-pages", dpi: 300, in: dir)
        _ = try OCRFixture.pdf([.typed(OCRFixture.typed), .scanned(OCRFixture.letter), .typed(OCRFixture.typed),
                                .scanned(OCRFixture.twoColumns)], name: "mixed", dpi: 300, in: dir)
    }
}
