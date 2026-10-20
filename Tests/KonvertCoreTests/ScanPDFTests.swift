import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import KonvertCore

/// Phone-photo-like scans, all generated: text pages as JPEGs, one stored upside down (no EXIF to fix it), one stored
/// turned with EXIF orientation 3, one photographed at an angle (the page warped into a quadrilateral on a dark desk),
/// and a blank sheet. Never a real photo.
enum ScanFixture {
    /// A third kind of page, so every page of a scan can be told apart by its words.
    static let notice: [OCRFixture.Line] = [
        OCRFixture.Line(text: "Hausverwaltung Sonnenhof", x: 70, baseline: 110, size: 18, bold: true),
        OCRFixture.Line(text: "Mitteilung an alle Mieter", x: 70, baseline: 150, size: 14),
        OCRFixture.Line(text: "Am Montag wird das Wasser im ganzen Haus", x: 70, baseline: 200, size: 14),
        OCRFixture.Line(text: "zwischen acht und zwölf Uhr abgestellt.", x: 70, baseline: 222, size: 14),
        OCRFixture.Line(text: "Bitte füllen Sie vorher einen Eimer.", x: 70, baseline: 244, size: 14),
        OCRFixture.Line(text: "The water will be turned off on Monday", x: 70, baseline: 290, size: 14),
        OCRFixture.Line(text: "between eight and twelve in the morning.", x: 70, baseline: 312, size: 14),
        OCRFixture.Line(text: "Thank you for your patience and help.", x: 70, baseline: 334, size: 14),
        OCRFixture.Line(text: "Ihre Hausverwaltung", x: 70, baseline: 390, size: 14),
    ]

    static let dpi: CGFloat = 200

    static func page(_ lines: [OCRFixture.Line]) throws -> CGImage { try OCRFixture.render(lines, dpi: dpi) }

    /// A white sheet (a duplex back, a skipped page).
    static func blank() throws -> CGImage { try page([]) }

    /// The pixels turned by 180°.
    static func upsideDown(_ image: CGImage) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.translateBy(x: CGFloat(image.width), y: CGFloat(image.height))
        context.rotate(by: .pi)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try #require(context.makeImage())
    }

    /// The page as if photographed at an angle: warped into `corners` (pixels, origin bottom left) on a dark desk.
    static func photographed(_ page: CGImage, canvas: CGSize, corners: [CGPoint]) throws -> CGImage {
        let warp = CIFilter.perspectiveTransform()
        warp.inputImage = CIImage(cgImage: page)
        warp.topLeft = corners[0]
        warp.topRight = corners[1]
        warp.bottomRight = corners[2]
        warp.bottomLeft = corners[3]
        let desk = CIImage(color: CIColor(red: 0.22, green: 0.18, blue: 0.15)).cropped(to: CGRect(origin: .zero, size: canvas))
        let photo = try #require(warp.outputImage).composited(over: desk).cropped(to: CGRect(origin: .zero, size: canvas))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CIContext().createCGImage(photo, from: photo.extent, format: .RGBA8, colorSpace: space))
    }

    /// A JPEG like a phone's, with an EXIF orientation and capture time when given.
    @discardableResult
    static func jpeg(_ image: CGImage, name: String, orientation: Int = 1, captured: String? = nil, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name).appendingPathExtension("jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, Format.jpg.typeIdentifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation,
                                           kCGImageDestinationLossyCompressionQuality: 0.9]
        if let captured { properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: captured] }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// The canvas and corners of the photographed page: about 70 % of a square photo, clearly skewed.
    static let canvas = CGSize(width: 2000, height: 2000)
    static let corners = [CGPoint(x: 420, y: 1880), CGPoint(x: 1560, y: 1800), CGPoint(x: 1700, y: 160), CGPoint(x: 330, y: 230)]
}

extension OCRTests {
    /// T17v: Scans → searchable PDF. Hangs off the serialized `OCRTests`: Vision recognition is the heavy part.
    @Suite struct ScanPDFTests {
        let registry = ToolRegistry.shared

        // MARK: the whole pipeline

        @Test func fourPhotosBecomeOneSearchablePDFInOrderUprightStraightAndWithoutTheBlank() async throws {
            let dir = try Fixture.directory()
            let letter = try ScanFixture.jpeg(try ScanFixture.page(OCRFixture.letter), name: "Brief 1", in: dir)
            let blank = try ScanFixture.jpeg(try ScanFixture.blank(), name: "Brief 2", in: dir)
            let turned = try ScanFixture.jpeg(try ScanFixture.upsideDown(try ScanFixture.page(OCRFixture.twoColumns)),
                                              name: "Brief 3", in: dir)
            let photo = try ScanFixture.jpeg(try ScanFixture.photographed(try ScanFixture.page(ScanFixture.notice),
                                                                          canvas: ScanFixture.canvas, corners: ScanFixture.corners),
                                             name: "Brief 10", in: dir)

            // Selected in any order: natural sort puts "Brief 10" last (not after "Brief 1").
            let result = await registry.runAll(ScanPDFTool(), on: [photo, blank, turned, letter])
            #expect(result.errors.isEmpty, "\(result.errors)")
            let output = try #require(result.outputs.first)
            #expect(result.outputs.count == 1)
            #expect(output.lastPathComponent == "Brief 1 (scan).pdf")
            #expect(output.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
            #expect(result.notes == ["3 pages · 1 blank removed · searchable"])
            // One history item for the whole selection, in page order.
            #expect(result.items.count == 1)
            #expect(result.items.first?.inputs == [letter, blank, turned, photo])

            let document = try #require(PDFDocument(url: output))
            #expect(document.pageCount == 3)
            for index in 0..<document.pageCount {
                let width = try #require(document.page(at: index)).bounds(for: .mediaBox).width
                #expect(abs(width - 595.276) < 0.5, "page \(index + 1) is \(width) pt wide, not A4")
            }
            let texts = (0..<3).map { document.page(at: $0)?.string ?? "" }
            // Order: the letter, the two columns (was upside down), the notice (was photographed at an angle).
            #expect(texts[0].contains("Stadtwerke"), "\(texts[0])")
            #expect(texts[1].contains("Wochenende"), "\(texts[1])")
            #expect(texts[2].contains("Hausverwaltung"), "\(texts[2])")

            // The upside-down page is upright now: the heading reads first and the footer last, and Vision's fast
            // reader finds it the right way up.
            #expect(OCRFixture.inOrder(["Bericht", "linke Spalte", "Seite 1 von 1"], in: texts[1]), "\(texts[1])")
            let rendered = try PDFConverter.renderImage(try #require(document.page(at: 1)), dpi: 100, gray: true)
            #expect(try await !TextOrientation.isUpsideDown(rendered))

            // The photographed page: cropped to the sheet (A4's 1.414, not the square photo) and read well.
            let notice = try #require(document.page(at: 2)).bounds(for: .mediaBox)
            #expect(abs(notice.height / notice.width - 842.0 / 595) < 0.08, "aspect \(notice.height / notice.width)")
            let (recall, missing) = OCRFixture.recall(of: ScanFixture.notice, in: texts[2])
            print("Scan PDF, photographed page: word recall \(String(format: "%.1f", recall * 100)) %, missing \(missing)")
            #expect(recall >= 0.95, "missing: \(missing)\n\(texts[2])")
            let (letterRecall, letterMissing) = OCRFixture.recall(of: OCRFixture.letter, in: texts[0])
            print("Scan PDF, letter page: word recall \(String(format: "%.1f", letterRecall * 100)) %, missing \(letterMissing)")

            // Searchable: PDFKit finds words on the pages they're on.
            let hits = document.findString("Wasser", withOptions: .caseInsensitive)
            #expect(hits.contains { $0.pages.first.map(document.index(for:)) == 2 }, "\(hits.count) hits")
            #expect(!document.findString("Kündigung", withOptions: .caseInsensitive).isEmpty)

            // One Undo: the PDF goes to the Trash, the photos stay.
            let trash = try FolderTrash()
            let entries = HistoryEntry.make(result, action: .tool(ScanPDFTool()), batch: UUID(), time: Date())
            #expect(entries.count == 1)
            let report = await HistoryUndo.undo(entries, trash: trash)
            #expect(report.trashed.map(\.lastPathComponent) == [output.lastPathComponent], "\(report)")
            #expect(!FileManager.default.fileExists(atPath: output.path))
            for input in [letter, blank, turned, photo] { #expect(FileManager.default.fileExists(atPath: input.path)) }
        }

        @Test func oneTurnedPhotoIsStoodUpByItsEXIFAndNamedAfterItself() async throws {
            let dir = try Fixture.directory()
            // Pixels stored upside down, EXIF orientation 3 says "turn 180°": EXIF does it, Vision has nothing to add.
            let photo = try ScanFixture.jpeg(try ScanFixture.upsideDown(try ScanFixture.page(ScanFixture.notice)),
                                             name: "IMG_0412", orientation: 3, in: dir)
            let outcome = try await registry.run(ScanPDFTool(), on: [photo])
            let output = try #require(outcome.file)
            #expect(output.lastPathComponent == "IMG_0412 (scan).pdf")
            #expect(outcome.note == "1 page · searchable")
            let text = try #require(PDFDocument(url: output)?.page(at: 0)?.string)
            #expect(OCRFixture.inOrder(["Hausverwaltung Sonnenhof", "Mitteilung", "Ihre Hausverwaltung"], in: text), "\(text)")
            #expect(ScanPDFTool().label(for: 1) == "Scan → searchable PDF")
            #expect(ScanPDFTool().label(for: 4) == "Scans → searchable PDF")
        }

        @Test func scannedPDFPagesJoinPhotosAndAnUpsideDownScanIsTurned() async throws {
            let dir = try Fixture.directory()
            let photo = try ScanFixture.jpeg(try ScanFixture.page(ScanFixture.notice), name: "a Aushang", in: dir)
            // An image-only "scan" PDF whose second page lies upside down in its pixels (not by /Rotate).
            let scan = try OCRFixture.pdf([.scanned(OCRFixture.letter), .scanned(OCRFixture.twoColumns)], name: "b Post",
                                          dpi: 150, in: dir)
            let upsideDown = try #require(PDFDocument(url: scan))
            let second = try #require(upsideDown.page(at: 1))
            second.rotation = 180
            #expect(upsideDown.write(to: scan))

            let outcome = try await registry.run(ScanPDFTool(), on: [scan, photo])
            let output = try #require(outcome.file)
            #expect(output.lastPathComponent == "a Aushang (scan).pdf")
            #expect(outcome.note == "3 pages · searchable")
            let document = try #require(PDFDocument(url: output))
            #expect(document.pageCount == 3)
            #expect(document.page(at: 0)?.string?.contains("Hausverwaltung") == true)
            #expect(document.page(at: 1)?.string?.contains("Stadtwerke") == true)
            let columns = try #require(document.page(at: 2)?.string)
            #expect(OCRFixture.inOrder(["Bericht", "linke Spalte", "Seite 1 von 1"], in: columns), "\(columns)")
            #expect(document.page(at: 2)?.rotation == 0)
        }

        // MARK: the steps

        @Test func documentEdgeIsFoundOnAPhotoAndNotOnAFlatScan() throws {
            let photo = try ScanFixture.photographed(try ScanFixture.page(ScanFixture.notice), canvas: ScanFixture.canvas,
                                                     corners: ScanFixture.corners)
            let quad = try #require(DocumentCleanup.detect(photo))
            let found = [quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft]
            for (corner, drawn) in zip(found, ScanFixture.corners) {
                let expected = CGPoint(x: drawn.x / ScanFixture.canvas.width, y: drawn.y / ScanFixture.canvas.height)
                #expect(hypot(corner.x - expected.x, corner.y - expected.y) < 0.03, "\(corner) vs \(expected)")
            }
            let straight = try #require(DocumentCleanup.straighten(photo))
            #expect(abs(Double(straight.height) / Double(straight.width) - 842.0 / 595) < 0.08)
            // A page that already fills the frame (a flatbed scan) and an empty desk: nothing to crop.
            #expect(DocumentCleanup.straighten(try ScanFixture.page(OCRFixture.letter)) == nil)
            #expect(DocumentCleanup.detect(try ScanFixture.blank()) == nil)
        }

        @Test func upsideDownTextIsRecognizedAsSuch() async throws {
            let page = try ScanFixture.page(OCRFixture.letter)
            #expect(try await !TextOrientation.isUpsideDown(page))
            #expect(try await TextOrientation.isUpsideDown(try ScanFixture.upsideDown(page)))
            // No text at all: left as it is.
            #expect(try await !TextOrientation.isUpsideDown(try ScanFixture.blank()))
        }

        @Test func orderIsNaturalByNameOrByCaptureTimeForCameraNames() throws {
            func urls(_ names: [String]) -> [URL] { names.map { URL(fileURLWithPath: "/tmp/scan/\($0)") } }
            func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }
            // Natural: 2 before 10, case doesn't matter.
            #expect(names(ScanOrder.sorted(urls(["Seite 10.jpg", "seite 2.jpg", "Seite 1.png"]), captureTime: { _ in nil }))
                    == ["Seite 1.png", "seite 2.jpg", "Seite 10.jpg"])
            // Camera names with capture times: by time (a photo taken first comes first even with a higher number).
            let times = ["IMG_0010.HEIC": 300.0, "IMG_0009.HEIC": 200, "IMG_0011.HEIC": 100]
            let byTime: (URL) -> Date? = { times[$0.lastPathComponent].map(Date.init(timeIntervalSince1970:)) }
            #expect(names(ScanOrder.sorted(urls(["IMG_0010.HEIC", "IMG_0009.HEIC", "IMG_0011.HEIC"]), captureTime: byTime))
                    == ["IMG_0011.HEIC", "IMG_0009.HEIC", "IMG_0010.HEIC"])
            // One without a time, or one that isn't a camera name: by name.
            #expect(names(ScanOrder.sorted(urls(["IMG_0010.HEIC", "IMG_0009.HEIC", "IMG_0012.HEIC"]), captureTime: byTime))
                    == ["IMG_0009.HEIC", "IMG_0010.HEIC", "IMG_0012.HEIC"])
            #expect(names(ScanOrder.sorted(urls(["IMG_0010.HEIC", "Brief.pdf"]), captureTime: { _ in Date() }))
                    == ["Brief.pdf", "IMG_0010.HEIC"])
            for name in ["IMG_0412", "IMG-20261020-WA0001", "DSC01234", "DSCF0042", "PXL_20261020_093012345", "P1000123",
                         "Photo 2026-10-20 09.41.12"] {
                #expect(ScanOrder.isCameraName(URL(fileURLWithPath: "/tmp/\(name).jpg")), "\(name)")
            }
            for name in ["Brief 1", "Page 12", "Scan", "Rechnung 2026"] {
                #expect(!ScanOrder.isCameraName(URL(fileURLWithPath: "/tmp/\(name).jpg")), "\(name)")
            }
        }

        @Test func captureTimeComesFromEXIF() throws {
            let dir = try Fixture.directory()
            let tiny = try ScanFixture.blank()
            let late = try ScanFixture.jpeg(tiny, name: "IMG_0001", captured: "2026:10:20 09:15:00", in: dir)
            let early = try ScanFixture.jpeg(tiny, name: "IMG_0002", captured: "2026:10:20 09:14:00", in: dir)
            #expect(ScanOrder.sorted([late, early]) == [early, late])
        }

        @Test func offeredForImagesAndPDFsTogetherAndInRules() throws {
            let dir = try Fixture.directory()
            let jpg = try Fixture.image(.jpg, name: "a", in: dir)
            let png = try Fixture.image(.png, name: "b", in: dir)
            let pdf = try ToolFixture.scanPDF(in: dir)
            #expect(registry.tools(for: [jpg, png, pdf]).contains { $0.id == ScanPDFTool.toolID })
            #expect(registry.tools(for: [jpg]).contains { $0.id == ScanPDFTool.toolID })
            #expect(ScanPDFTool().combinesSelection && !SearchablePDFTool().combinesSelection)
            #expect(RuleActions.tools().contains { $0.id == ScanPDFTool.toolID })
            #expect(registry.tool(id: "scan-pdf") != nil)
        }

        /// `KONVERT_SCAN_SAMPLES=<dir> Scripts/test.sh --filter writesScanSamplesWhenAsked`: generated "phone photos" to run
        /// `konvert-cli tool scan-pdf` on: a letter, a blank sheet, an upside-down page, one photographed at an angle
        /// (`Brief 1/2/3/10.jpg`), camera-named photos with EXIF times out of name order, and a scanned PDF with a page
        /// at /Rotate 180.
        @Test func writesScanSamplesWhenAsked() throws {
            guard let folder = ProcessInfo.processInfo.environment["KONVERT_SCAN_SAMPLES"] else { return }
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try ScanFixture.jpeg(try ScanFixture.page(OCRFixture.letter), name: "Brief 1", in: dir)
            try ScanFixture.jpeg(try ScanFixture.blank(), name: "Brief 2", in: dir)
            try ScanFixture.jpeg(try ScanFixture.upsideDown(try ScanFixture.page(OCRFixture.twoColumns)), name: "Brief 3", in: dir)
            try ScanFixture.jpeg(try ScanFixture.photographed(try ScanFixture.page(ScanFixture.notice), canvas: ScanFixture.canvas,
                                                              corners: ScanFixture.corners), name: "Brief 10", in: dir)
            let camera = dir.appendingPathComponent("camera", isDirectory: true)
            try FileManager.default.createDirectory(at: camera, withIntermediateDirectories: true)
            // Taken in the order notice, letter, columns; numbered the other way round.
            try ScanFixture.jpeg(try ScanFixture.page(OCRFixture.letter), name: "IMG_0103", captured: "2026:10:20 09:15:02", in: camera)
            try ScanFixture.jpeg(try ScanFixture.page(ScanFixture.notice), name: "IMG_0104", captured: "2026:10:20 09:14:40", in: camera)
            try ScanFixture.jpeg(try ScanFixture.page(OCRFixture.twoColumns), name: "IMG_0102", captured: "2026:10:20 09:15:30", in: camera)
            let scan = try OCRFixture.pdf([.scanned(OCRFixture.letter), .scanned(OCRFixture.twoColumns)], name: "Post", dpi: 150,
                                          in: dir)
            let document = try #require(PDFDocument(url: scan))
            try #require(document.page(at: 1)).rotation = 180
            #expect(document.write(to: scan))
        }

        @Test func noteSaysPagesBlanksAndWhetherItIsSearchable() {
            #expect(ScanPipeline.Report(pages: 4, blanksRemoved: 1, searchable: true).note == "4 pages · 1 blank removed · searchable")
            #expect(ScanPipeline.Report(pages: 1, blanksRemoved: 0, searchable: true).note == "1 page · searchable")
            #expect(ScanPipeline.Report(pages: 2, blanksRemoved: 3, searchable: false).note == "2 pages · 3 blanks removed · no text found")
        }
    }
}
