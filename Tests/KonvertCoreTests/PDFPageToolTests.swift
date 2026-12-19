import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// Generated PDFs for the T17q page tools: text pages (a real text layer), empty pages, scan-like pages (noisy paper as
/// pixels, no text layer: empty, or with faint grey text), pages with embedded images.
enum PDFToolFixture {
    enum Page {
        /// "Page 3" etc. as real text, 14 pt black.
        case text(String)
        case blank
        /// An empty duplex back: off-white paper with grain, a few dust specks and a shadow line along the left edge.
        case scanBlank
        /// The same paper (no shadow) with two short lines of light grey text, as pixels (a faint scan, no text layer).
        case scanFaintText
        /// An image drawn in the middle of the page.
        case image(CGImage)
    }

    static let size = CGSize(width: 595, height: 842) // A4

    static func pdf(_ pages: [Page], name: String, size: CGSize = size, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name).appendingPathExtension("pdf")
        var box = CGRect(origin: .zero, size: size)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in pages {
            context.beginPDFPage(nil)
            switch page {
            case .text(let text): draw(text, in: context, at: CGPoint(x: 18, y: size.height - 40), size: 14, gray: 0)
            case .blank: break
            case .scanBlank: context.draw(try scan(faintText: false), in: box)
            case .scanFaintText: context.draw(try scan(faintText: true), in: box)
            case .image(let image): context.draw(image, in: CGRect(x: 100, y: 300, width: 300, height: 200))
            }
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    static func draw(_ text: String, in context: CGContext, at point: CGPoint, size: CGFloat, gray: CGFloat) {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = point
        CTLineDraw(line, context)
    }

    /// A 75 dpi page scan (close to the 72 dpi the blank test renders at, so the grain survives): paper at 240 ± 8,
    /// 30 dust specks, a 2 px shadow down the left edge (only the empty one). A cheap LCG keeps it fast in debug builds.
    static func scan(faintText: Bool) throws -> CGImage {
        let width = 620, height = 877
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let pixels = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        for i in 0..<(width * height) { pixels[i] = UInt8(232 + Int(next() % 17)) }
        for _ in 0..<30 { pixels[Int(next() % UInt64(width * height))] = 60 }
        if !faintText { for y in 0..<height { pixels[y * width] = 90; pixels[y * width + 1] = 110 } }
        if faintText {
            // Light grey (#A6A6A6) 11 pt: under 0.5 % of the page, so only the cluster check keeps the page.
            let scale = CGFloat(width) / size.width
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            draw("Kontoauszug Nr. 7, Seite 2 von 2", in: context, at: CGPoint(x: 72, y: 600), size: 11, gray: 0.65)
            draw("Übertrag: 1.204,17 EUR", in: context, at: CGPoint(x: 72, y: 585), size: 11, gray: 0.65)
            context.restoreGState()
        }
        return try #require(context.makeImage())
    }

    static func jpegData(width: Int = 120, height: Int = 90) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try ToolFixture.noise(width: width, height: height, alpha: false),
                                   [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// 64 × 48, red to blue, alpha falling from opaque (left) to clear (right).
    static func translucentImage() throws -> CGImage {
        let width = 64, height = 48
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pixels = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let alpha = 255 - x * 4
                pixels[i] = UInt8(alpha) // red, premultiplied
                pixels[i + 1] = 0
                pixels[i + 2] = UInt8(y * 5 * alpha / 255)
                pixels[i + 3] = UInt8(alpha)
            }
        }
        return try #require(context.makeImage())
    }

    /// A hand-written PDF whose one image XObject is `jpeg` as a /DCTDecode stream, byte for byte.
    static func jpegPDF(_ jpeg: Data, width: Int, height: Int, name: String, in dir: URL) throws -> URL {
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        func object(_ body: Data) {
            offsets.append(pdf.count)
            pdf.append(Data("\(offsets.count) 0 obj\n".utf8))
            pdf.append(body)
            pdf.append(Data("\nendobj\n".utf8))
        }
        object(Data("<< /Type /Catalog /Pages 2 0 R >>".utf8))
        object(Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8))
        object(Data(("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Resources << /XObject << /Im1 5 0 R >> >>"
            + " /Contents 4 0 R >>").utf8))
        let content = "q 240 0 0 180 30 10 cm /Im1 Do Q"
        object(Data("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream".utf8))
        var image = Data(("<< /Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace /DeviceRGB"
            + " /BitsPerComponent 8 /Filter /DCTDecode /Length \(jpeg.count) >>\nstream\n").utf8)
        image.append(jpeg)
        image.append(Data("\nendstream".utf8))
        object(image)
        let xref = pdf.count
        var table = "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { table += String(format: "%010d 00000 n \n", offset) }
        table += "trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        pdf.append(Data(table.utf8))
        let url = dir.appendingPathComponent(name).appendingPathExtension("pdf")
        try pdf.write(to: url)
        return url
    }

    /// Each page's text, trimmed: ["Page 1", "", …].
    static func texts(_ url: URL) throws -> [String] {
        let document = try #require(PDFDocument(url: url))
        return (0..<document.pageCount).map {
            (document.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// /Rotate of every page, as CoreGraphics reads it from the page dictionary.
    static func rotations(_ url: URL) throws -> [Int32] {
        let document = try #require(CGPDFDocument(url as CFURL))
        return (1...max(document.numberOfPages, 1)).compactMap { document.page(at: $0)?.rotationAngle }
    }

    static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
    }
}

extension ToolRegistryTests {
    /// T17q: Split pages, Rotate 180°, Remove blank pages, Reverse pages, Extract images. Hangs off the serialized
    /// `ToolRegistryTests` (PDFKit and page rendering are CPU-bound; a suite of its own would run beside the others).
    @Suite struct PDFPageToolTests {
        let registry = ToolRegistry.shared

        /// A6: a quarter of A4's pixels, for tests that aren't about the blank test's numbers (CPU for the timing
        /// tests running alongside).
        static let small = CGSize(width: 298, height: 420)

        func file(_ outcome: ToolOutcome) throws -> URL {
            try #require(outcome.file, "expected a file, got \(outcome)")
        }

        func numbered(_ count: Int) -> [PDFToolFixture.Page] {
            (1...count).map { .text("Page \($0)") }
        }

        @Test func pdfsGetThePageToolsOnTwoRings() throws {
            let dir = try Fixture.directory()
            let pdf = try PDFToolFixture.pdf(numbered(2), name: "Brief", in: dir)
            let ids = registry.tools(for: [pdf]).map(\.id)
            #expect(ids == ["compress", "split-pages", "rotate-right", "rotate-180", "remove-blank", "reverse-pages",
                            "extract-images", "strip-metadata", "trim", "fit-custom", "read-qr", "ocr-copy", "ocr-txt", "ocr-pdf",
                            "scan-pdf", "rename"])
            // 16 slices (Rename… since T17s, Scans → searchable PDF since T17v, Fit to size… since T17y): the page chores
            // on the inner ring of six, the rest outside.
            let layout = WheelLayout(sliceCount: ids.count)
            #expect(layout.rings.count == 2 && layout.rings[0].slices == 0..<6)
            // Photos don't get any of them (their wheel keeps one ring).
            let photo = try Fixture.image(.jpg, name: "photo", in: dir)
            #expect(Set(registry.tools(for: [photo]).map(\.id)).isDisjoint(with: ["split-pages", "rotate-180", "remove-blank",
                                                                                  "reverse-pages", "extract-images"]))
            // A promised PDF: the same without Rename… and Fit to size… (they open a window first), with Fit for WhatsApp
            // and Mail (its size isn't known before the drop).
            #expect(registry.tools(forTypes: [.pdf]).map(\.id)
                == ids.filter { $0 != "rename" }.flatMap { $0 == "fit-custom" ? ["fit-whatsapp", "fit-mail"] : [$0] })
        }

        @Test func pageNumbersArePaddedToThePageCount() {
            #expect(PDFPages.number(3, of: 9) == "03")
            #expect(PDFPages.number(12, of: 12) == "12")
            #expect(PDFPages.number(7, of: 120) == "007")
        }

        // MARK: split

        @Test func splitWritesOnePDFPerPageIntoAFolder() async throws {
            let dir = try Fixture.directory()
            let pdf = try PDFToolFixture.pdf(numbered(3), name: "Brief", in: dir)
            let folder = try file(try await registry.run(SplitPagesTool(), on: pdf))
            #expect(folder.path == dir.appendingPathComponent("Brief pages").path)
            #expect(try PDFToolFixture.names(in: folder) == ["Brief p01.pdf", "Brief p02.pdf", "Brief p03.pdf"])
            for number in 1...3 {
                let part = folder.appendingPathComponent("Brief p0\(number).pdf")
                #expect(try PDFToolFixture.texts(part) == ["Page \(number)"])
            }
            #expect(try PDFToolFixture.texts(pdf).count == 3) // the original is untouched
            // Again: a second folder, never into the first.
            #expect(try file(try await registry.run(SplitPagesTool(), on: pdf)).lastPathComponent == "Brief pages 2")

            let single = try PDFToolFixture.pdf(numbered(1), name: "One", in: dir)
            await #expect(throws: ConversionError.self) { _ = try await registry.run(SplitPagesTool(), on: single) }
        }

        // MARK: rotate

        @Test func rotateTurnsEveryPageInThePageDictionary() async throws {
            let dir = try Fixture.directory()
            let pdf = try PDFToolFixture.pdf(numbered(2), name: "Scan", in: dir)
            // Page 2 is already turned by 90°.
            let document = try #require(PDFDocument(url: pdf))
            document.page(at: 1)?.rotation = 90
            #expect(document.write(to: pdf))
            #expect(try PDFToolFixture.rotations(pdf) == [0, 90])

            let half = try file(try await registry.run(RotateTool(.half), on: pdf))
            #expect(half.lastPathComponent == "Scan (rotated).pdf")
            #expect(try PDFToolFixture.rotations(half) == [180, 270])
            let right = try file(try await registry.run(RotateTool(), on: pdf))
            #expect(try PDFToolFixture.rotations(right) == [90, 180])
            // Not re-rendered: the text layer is still there and no page became an image.
            #expect(try PDFToolFixture.texts(half) == ["Page 1", "Page 2"])
            var extractor = PDFImageExtractor()
            let output = try #require(CGPDFDocument(half as CFURL))
            #expect((1...2).allSatisfy { extractor.newImages(on: output.page(at: $0)!).isEmpty })
            #expect(!RotateTool(.half).applies(to: .image(.jpg)) && !RotateTool(.half).applies(to: .video))
        }

        // MARK: reverse

        @Test func reverseOrdersPagesBackToFront() async throws {
            let dir = try Fixture.directory()
            let pdf = try PDFToolFixture.pdf(numbered(5), name: "Feed", in: dir)
            let reversed = try file(try await registry.run(ReversePagesTool(), on: pdf))
            #expect(reversed.lastPathComponent == "Feed (reversed).pdf")
            #expect(try PDFToolFixture.texts(reversed) == ["Page 5", "Page 4", "Page 3", "Page 2", "Page 1"])
            #expect(try PDFToolFixture.texts(pdf) == ["Page 1", "Page 2", "Page 3", "Page 4", "Page 5"])
            let single = try PDFToolFixture.pdf(numbered(1), name: "One", in: dir)
            await #expect(throws: ConversionError.self) { _ = try await registry.run(ReversePagesTool(), on: single) }
        }

        // MARK: remove blank pages

        @Test func removesEmptyAndNoisyBlankPagesButKeepsFaintText() async throws {
            let dir = try Fixture.directory()
            let pdf = try PDFToolFixture.pdf([.text("Page 1"), .blank, .scanBlank, .text("Page 4"), .scanFaintText, .blank],
                                             name: "Duplex", in: dir)
            let outcome = try await registry.run(RemoveBlankPagesTool(), on: pdf)
            let output = try file(outcome)
            #expect(output.lastPathComponent == "Duplex (no blanks).pdf")
            #expect(outcome.note == "removed 3 of 6 pages")
            // Page 1, Page 4 and the faint scan (no text layer: an empty string) stay, in order.
            #expect(try PDFToolFixture.texts(output) == ["Page 1", "Page 4", ""])
            let kept = try #require(PDFDocument(url: output)?.page(at: 2))
            #expect(!BlankPage.isBlank(kept), "the faint-text scan must not count as blank")
            // It is over 99.5 % one colour, so the share alone would have dropped it: the ink cluster keeps it.
            let ink = BlankPage.measure(try RGBABitmap(try PDFConverter.renderImage(kept, dpi: BlankPage.dpi)))
            #expect(ink.share < 1 - BlankPage.uniformShare && ink.cluster, "\(ink)")

            // Nothing blank, or nothing but blank: nothing to gain, no file.
            let full = try PDFToolFixture.pdf(numbered(2), name: "Full", in: dir)
            await #expect(throws: ConversionError.self) { _ = try await registry.run(RemoveBlankPagesTool(), on: full) }
            let empty = try PDFToolFixture.pdf([.blank, .scanBlank], name: "Empty", in: dir)
            await #expect(throws: ConversionError.self) { _ = try await registry.run(RemoveBlankPagesTool(), on: empty) }
        }

        @Test func blankTestNeedsBothTheShareAndNoInkCluster() throws {
            func bitmap(_ draw: (CGContext) -> Void) throws -> RGBABitmap {
                let width = 595, height = 842
                let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                     bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(red: 1, green: 0.97, blue: 0.85, alpha: 1)) // yellowish paper
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                draw(context)
                return try RGBABitmap(try #require(context.makeImage()))
            }
            #expect(BlankPage.isBlank(try bitmap { _ in }))
            // One faint word, far below 0.5 % of the page: kept because it's a cluster.
            let word = try bitmap { PDFToolFixture.draw("Seite 2", in: $0, at: CGPoint(x: 280, y: 40), size: 9, gray: 0.7) }
            #expect(!BlankPage.isBlank(word) && BlankPage.measure(word).share < 0.001)
            // Scattered specks: blank.
            #expect(BlankPage.isBlank(try bitmap { context in
                context.setFillColor(CGColor(gray: 0.2, alpha: 1))
                for i in 0..<40 { context.fill(CGRect(x: 30 + (i * 97) % 530, y: 30 + (i * 211) % 780, width: 1, height: 1)) }
            }))
            // More than 0.5 % of the page: a page (a big pale shape).
            #expect(!BlankPage.isBlank(try bitmap { context in
                context.setFillColor(CGColor(gray: 0.5, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 595, height: 6)) // in the edge margin, but 0.7 % of the page
            }))
        }

        // MARK: extract images

        @Test func extractedJPEGIsByteIdenticalToTheEmbeddedStream() async throws {
            let dir = try Fixture.directory()
            let jpeg = try PDFToolFixture.jpegData()
            let pdf = try PDFToolFixture.jpegPDF(jpeg, width: 120, height: 90, name: "Photo", in: dir)
            let outcome = try await registry.run(ExtractImagesTool(), on: pdf)
            let folder = try file(outcome)
            #expect(folder.path == dir.appendingPathComponent("Photo images").path)
            #expect(outcome.note == "1 image")
            #expect(try PDFToolFixture.names(in: folder) == ["Photo p01-1.jpg"])
            #expect(try Data(contentsOf: folder.appendingPathComponent("Photo p01-1.jpg")) == jpeg)
        }

        @Test func extractDecodesOtherImagesToPNGOnceEach() async throws {
            let dir = try Fixture.directory()
            let translucent = try PDFToolFixture.translucentImage()
            let jpegSource = try #require(CGImageSourceCreateWithData(try PDFToolFixture.jpegData() as CFData, nil))
            let photo = try #require(CGImageSourceCreateImageAtIndex(jpegSource, 0, nil))
            // Page 3 reuses page 1's image: written once.
            let pdf = try PDFToolFixture.pdf([.image(translucent), .image(photo), .image(translucent), .text("Page 4")],
                                             name: "Mixed", in: dir)
            let outcome = try await registry.run(ExtractImagesTool(), on: pdf)
            let folder = try file(outcome)
            let names = try PDFToolFixture.names(in: folder)
            #expect(names.count == 2 && names.first == "Mixed p01-1.png", "\(names)")
            let png = folder.appendingPathComponent(names[0])
            let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            // Native size and the soft mask's alpha kept.
            #expect(image.width == 64 && image.height == 48)
            #expect(image.alphaInfo != .none && image.alphaInfo != .noneSkipLast && image.alphaInfo != .noneSkipFirst)
            let pixels = try RGBABitmap(image).pixels
            #expect(pixels[3] > 240 && pixels[(63) * 4 + 3] < 20, "alpha \(pixels[3]) … \(pixels[63 * 4 + 3])")
            #expect(pixels[0] > 200 && pixels[1] < 30) // red where opaque
            // Page 2's picture: native size too (JPEG kept, or decoded when Quartz re-encoded it).
            let second = try #require(names.last)
            #expect(second.hasPrefix("Mixed p02-1."))
            let geometry = try ToolFixture.geometry(folder.appendingPathComponent(second))
            #expect(geometry.width == 120 && geometry.height == 90)
        }

        @Test func extractRendersPagesWhenNothingIsEmbedded() async throws {
            let dir = try Fixture.directory()
            // Small pages: a 300 dpi A4 render is 8.7 MP, needless CPU for the timing tests running alongside.
            let pdf = try PDFToolFixture.pdf(numbered(2), name: "Letter", size: CGSize(width: 144, height: 72), in: dir)
            let outcome = try await registry.run(ExtractImagesTool(), on: pdf)
            let folder = try file(outcome)
            #expect(outcome.note == "no embedded images: 2 pages at 300 dpi")
            #expect(try PDFToolFixture.names(in: folder) == ["Letter p01.png", "Letter p02.png"])
            let geometry = try ToolFixture.geometry(folder.appendingPathComponent("Letter p01.png"))
            #expect(geometry.width == 600 && geometry.height == 300) // 2 × 1 inch at 300 dpi
        }

        // MARK: app wiring: history, Undo, folder rules, child protocol

        @Test func batchCarriesTheNoteIntoTheHistoryAndUndoTrashesTheFolder() async throws {
            let dir = try Fixture.directory()
            let pdf = try PDFToolFixture.pdf([.text("Page 1"), .blank, .text("Page 3")], name: "Scan", size: Self.small, in: dir)
            let result = await registry.runAll(RemoveBlankPagesTool(), on: [pdf], helper: "/nonexistent")
            #expect(result.errors.isEmpty && result.notes == ["removed 1 of 3 pages"])
            let entries = HistoryEntry.make(result, action: .tool(RemoveBlankPagesTool()))
            #expect(entries.map(\.message) == ["removed 1 of 3 pages"] && entries.allSatisfy { $0.result == .ok })

            let split = await registry.runAll(SplitPagesTool(), on: [pdf], helper: "/nonexistent")
            #expect(split.outputs.map(\.lastPathComponent) == ["Scan pages"])
            let trash = try FolderTrash()
            let report = await HistoryUndo.undo(HistoryEntry.make(split, action: .tool(SplitPagesTool())), trash: trash)
            #expect(report.trashed.map(\.lastPathComponent) == ["Scan pages"])
            #expect(try PDFToolFixture.names(in: dir) == ["Scan (no blanks).pdf", "Scan.pdf"])
        }

        @Test func folderRulesCanSplitAndRemoveBlanks() async throws {
            let offered = RuleActions.tools().map(\.id)
            #expect(offered.contains("split-pages") && offered.contains("remove-blank"))
            #expect(RuleActions.problem(.tool(SplitPagesTool())) == nil)

            let dir = try Fixture.directory()
            let pdf = try PDFToolFixture.pdf([.text("Page 1"), .blank, .text("Page 3")], name: "Scan", size: Self.small, in: dir)
            let clean = FolderRule(folder: dir, filter: RuleFilter(kinds: [.pdfs]), action: .tool(RemoveBlankPagesTool()),
                                   created: Date().addingTimeInterval(-60))
            let run = await RuleRunner.run(clean, on: [pdf], trash: try FolderTrash(), helper: "/nonexistent")
            #expect(run.toast == "Remove blank pages: Scan.pdf in \(dir.lastPathComponent) · removed 1 of 3 pages")

            let split = FolderRule(folder: dir, filter: RuleFilter(kinds: [.pdfs]), action: .tool(SplitPagesTool()),
                                   created: Date().addingTimeInterval(-60))
            let matcher = RuleMatcher()
            #expect(matcher.skipReason(pdf, for: split, loopGuard: LoopGuard(), includingOld: true) == nil)
            let splitRun = await RuleRunner.run(split, on: [pdf], trash: try FolderTrash(), helper: "/nonexistent")
            #expect(splitRun.result.outputs.map(\.lastPathComponent) == ["Scan pages"])
            // Its folder is there now, so the rule doesn't split the same file again.
            #expect(matcher.skipReason(pdf, for: split, loopGuard: LoopGuard(), includingOld: true) == .alreadyConverted)
        }

        /// `KONVERT_PDFTOOLS_SAMPLES=<dir> Scripts/test.sh --filter writesPDFToolSamplesWhenAsked`: generated PDFs to run
        /// `konvert-cli tool …` and `matrix` on (a duplex scan with empty backs and one faint page, images, a letter).
        @Test func writesPDFToolSamplesWhenAsked() throws {
            guard let folder = ProcessInfo.processInfo.environment["KONVERT_PDFTOOLS_SAMPLES"] else { return }
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            _ = try PDFToolFixture.pdf([.text("Page 1"), .scanBlank, .text("Page 2"), .blank, .scanFaintText, .scanBlank,
                                        .text("Page 3"), .text("Page 4"), .scanBlank, .text("Page 5")],
                                       name: "Duplex scan", in: dir)
            let jpeg = try PDFToolFixture.jpegData(width: 640, height: 480)
            _ = try PDFToolFixture.jpegPDF(jpeg, width: 640, height: 480, name: "Photo", in: dir)
            try jpeg.write(to: dir.appendingPathComponent("Photo embedded.jpg"))
            let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let photo = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let translucent = try PDFToolFixture.translucentImage()
            _ = try PDFToolFixture.pdf([.image(translucent), .image(photo), .image(translucent), .text("Page 4")],
                                       name: "Catalog", in: dir)
            _ = try PDFToolFixture.pdf(numbered(12), name: "Letter", in: dir)
        }

        @Test func childProtocolCarriesTheNote() async throws {
            let script = try Fixture.directory().appendingPathComponent("fake-konvert-cli")
            try Data(#"#!/bin/sh\#necho '{"ok":true,"output":"/tmp/x (no blanks).pdf","note":"removed 1 of 2 pages","ms":3}'\#n"#.utf8)
                .write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            let pdf = try PDFToolFixture.pdf(numbered(2), name: "Two", in: try Fixture.directory())
            let outcome = try await registry.runIsolated(RemoveBlankPagesTool(), on: pdf, helper: script.path)
            #expect(outcome == .noted(URL(fileURLWithPath: "/tmp/x (no blanks).pdf"), "removed 1 of 2 pages"))
        }
    }
}
