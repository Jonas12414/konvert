import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

// All three suites are `.serialized`: ImageIO, Vision, PDFKit and ffmpeg work is CPU-bound, much of it synchronous
// on the cooperative pool. Run in parallel it saturates every core, and GCD then holds back the 50 ms deliveries that
// `PromisedDropTests.partialDeliveryConvertsWhatArrived` gives 300 ms (it failed in 2 of 3 full runs otherwise).

/// Synthetic inputs for the ⇧⌥ tools.
enum ToolFixture {
    /// A noisy photo (incompressible, like a real one) with camera, date and GPS metadata.
    static func photo(_ format: Format, name: String = "photo", width: Int = 640, height: Int = 480,
                      orientation: Int = 1, quality: Double = 1, alpha: Bool = false, in dir: URL? = nil) throws -> URL {
        let url = try (dir ?? Fixture.directory()).appendingPathComponent(name).appendingPathExtension(format.fileExtension)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, 1, nil))
        var properties = metadata
        properties[kCGImagePropertyOrientation] = orientation
        properties[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(destination, try noise(width: width, height: height, alpha: alpha), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    static var metadata: [CFString: Any] { [
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 52.52, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 13.405, kCGImagePropertyGPSLongitudeRef: "E",
        ] as [CFString: Any],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2026:10:19 12:00:00",
            kCGImagePropertyExifLensModel: "Test Lens 26mm",
        ] as [CFString: Any],
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "Konvert", kCGImagePropertyTIFFModel: "Fixture Cam",
        ] as [CFString: Any],
    ] }

    /// Grey-blue noise; left third redder. Alpha (if any) is fully opaque. A cheap LCG and raw buffer
    /// access keep this fast in debug builds: slow synchronous fixtures starve the timing tests of threads.
    static func noise(width: Int, height: Int, alpha: Bool) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        bytes.withUnsafeMutableBufferPointer { buffer in
            for y in 0..<height {
                for x in 0..<width {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    let i = (y &* width &+ x) &* 4
                    let v = 90 &+ UInt8(truncatingIfNeeded: state >> 57) // 90...217
                    buffer[i] = x < width / 3 ? 230 : v
                    buffer[i &+ 1] = v
                    buffer[i &+ 2] = UInt8(truncatingIfNeeded: state >> 40)
                }
            }
        }
        let info = alpha ? CGImageAlphaInfo.last : .noneSkipLast
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
    }

    /// A smooth RGBA gradient with an alpha channel that is opaque everywhere, saved without PNG row
    /// filters: what a careless exporter writes, and what a plain re-encode shrinks.
    static func carelessPNG(width: Int = 640, height: Int = 480) throws -> URL {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                bytes[i] = UInt8(x * 255 / width); bytes[i + 1] = UInt8(y * 255 / height); bytes[i + 2] = UInt8((x + y) % 256)
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
        let url = try Fixture.directory().appendingPathComponent("export.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, Format.png.typeIdentifier as CFString, 1, nil))
        let unfiltered: [CFString: Any] = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_NONE]]
        CGImageDestinationAddImage(destination, image, unfiltered as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// A QR code for `message` as a PNG (white quiet zone, 10 px per module).
    static func qrCode(_ message: String, name: String = "ticket", in dir: URL? = nil) throws -> URL {
        let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(message.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let code = try #require(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let padded = code.transformed(by: CGAffineTransform(translationX: 40, y: 40))
            .composited(over: CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -40, dy: -40).offsetBy(dx: 40, dy: 40)))
        let context = CIContext()
        let image = try #require(context.createCGImage(padded, from: padded.extent))
        let url = try (dir ?? Fixture.directory()).appendingPathComponent(name).appendingPathExtension("png")
        try Imaging.encode(image, as: .png, quality: 1, to: url)
        return url
    }

    static func properties(_ url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any] ?? [:]
    }

    /// Stored pixel size (before orientation) and the orientation tag.
    static func geometry(_ url: URL) throws -> (width: Int, height: Int, orientation: Int) {
        let props = try properties(url)
        return (props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0,
                props[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    /// Raw decoded pixel bytes (to prove a copy was lossless).
    static func pixelData(_ url: URL) throws -> Data {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try #require(image.dataProvider?.data as Data?)
    }

    static func size(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    /// Like `smallerPDFShrinksImagesAndRefusesNoGain`'s: one page with a raw noise image. Made once, copied.
    static func scanPDF(name: String = "scan", in dir: URL? = nil) throws -> URL {
        let url = try (dir ?? Fixture.directory()).appendingPathComponent(name).appendingPathExtension("pdf")
        try FileManager.default.copyItem(at: try #require(scanTemplate), to: url)
        return url
    }

    private static let scanTemplate: URL? = {
        guard let url = try? Fixture.directory().appendingPathComponent("template.pdf"),
              let image = try? noise(width: 800, height: 800, alpha: false) else { return nil }
        var box = CGRect(x: 0, y: 0, width: 595, height: 595)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        return url
    }()
}

@Suite(.serialized) struct ToolRegistryTests {
    let registry = ToolRegistry.shared

    func ids(_ urls: [URL]) -> [String] { registry.tools(for: urls).map(\.id) }

    @Test func idsAreUniqueAndLookupIgnoresCase() {
        let ids = registry.tools.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(registry.tool(id: "Compress")?.id == "compress")
        #expect(registry.tool(id: "nope") == nil)
    }

    /// Images and PDFs end with Read QR, the three OCR tools and Scans → searchable PDF (T17v); every file on disk then
    /// gets Rename… (T17s, not for promised files: it opens a window).
    static let textTools = ["read-qr", "ocr-copy", "ocr-txt", "ocr-pdf", "scan-pdf", "rename"]
    static let promisedTextTools = ["read-qr", "ocr-copy", "ocr-txt", "ocr-pdf", "scan-pdf"]

    @Test func offersToolsByKindAndSize() async throws {
        let dir = try Fixture.directory()
        let small = try Fixture.image(.png, name: "small", in: dir)
        // Fit to size… (T17y) for every photo, PDF and video; WhatsApp/Mail only once a file is too big for them.
        #expect(ids([small]) == ["compress", "resize-50", "rotate-right", "strip-metadata", "trim", "fit-custom"] + Self.textTools)

        let big = try Fixture.image(.jpg, name: "big", width: 3000, height: 2000, in: dir)
        #expect(ids([big]) == ["compress", "resize-50", "resize-2048", "resize-1080", "rotate-right", "strip-metadata",
                               "fit-custom"] + Self.textTools)
        // The fullest photo wheel: 13 slices since Rename… (T17s), Scans → searchable PDF (T17v) and Fit to size… (T17y),
        // so two rings.
        #expect(ids([big]).count == 13)

        let pdf = try ToolFixture.scanPDF(in: dir)
        // T17q's page tools: 13 slices, two rings (see PDFPageToolTests).
        #expect(ids([pdf]) == ["compress", "split-pages", "rotate-right", "rotate-180", "remove-blank", "reverse-pages",
                               "extract-images", "strip-metadata", "trim", "fit-custom"] + Self.textTools)
        // A selection gets the tools every file supports.
        #expect(ids([small, pdf]) == ["compress", "rotate-right", "strip-metadata", "trim", "fit-custom"] + Self.textTools)
        // BMP can be resized, rotated, trimmed and made a smaller PNG, but there is nothing to compress or strip.
        #expect(ids([try Fixture.image(.bmp, name: "old", in: dir)]) == ["png-smaller", "resize-50", "rotate-right", "trim",
                                                                          "fit-custom"] + Self.textTools)

        let txt = dir.appendingPathComponent("notes.txt")
        try Data("hi".utf8).write(to: txt)
        // Any file gets Rename… (T17s), nothing else.
        #expect(ids([txt]) == ["rename"])
        #expect(ids([small, txt]) == ["rename"])
        #expect(ids([]).isEmpty)
    }

    /// A promised file's size is unknown until the drop: Fit for WhatsApp and Mail are offered (and skip a file that
    /// already fits), Fit to size… isn't (it asks first).
    @Test func promisedTypesGetToolsWithoutAFile() {
        #expect(registry.tools(forTypes: [.jpeg]).map(\.id)
            == ["compress", "resize-50", "resize-2048", "resize-1080", "rotate-right", "strip-metadata", "fit-whatsapp",
                "fit-mail"] + Self.promisedTextTools)
        #expect(registry.tools(forTypes: [.plainText]).isEmpty)
        #expect(registry.tools(forTypes: [.jpeg, .pdf]).map(\.id)
            == ["compress", "rotate-right", "strip-metadata", "fit-whatsapp", "fit-mail"] + Self.promisedTextTools)
        if MediaConverter.available {
            // Trim… opens a window, so a promised clip (it only arrives at the drop) doesn't get it; Speed it does.
            #expect(registry.tools(forTypes: [.quickTimeMovie]).map(\.id)
                == ["compress", "resize-1080p", "resize-720p", "rotate-right", "strip-metadata",
                    "speed-0.5x", "speed-1.5x", "speed-2x", "fit-whatsapp", "fit-mail"])
        }
    }

    @Test func outputIsNamedWithTheSuffixAndNeverOverwrites() async throws {
        let photo = try ToolFixture.photo(.jpg, name: "holiday")
        let tool = try #require(registry.tool(id: "rotate-right"))
        let first = try await registry.run(tool, on: photo)
        let second = try await registry.run(tool, on: photo)
        #expect(first == .file(photo.deletingLastPathComponent().appendingPathComponent("holiday (rotated).jpg")))
        #expect(second == .file(photo.deletingLastPathComponent().appendingPathComponent("holiday (rotated) 2.jpg")))
        // Into another folder, the original untouched.
        let out = try Fixture.directory()
        guard case .file(let moved) = try await registry.run(tool, on: photo, into: out) else { Issue.record("no file"); return }
        #expect(moved.deletingLastPathComponent() == out)
        #expect(try ToolFixture.geometry(photo).orientation == 1)
    }

    @Test func promisedFilesGetToolsIntoTheDestination() async throws {
        let photo = try ToolFixture.photo(.jpg, name: "IMG_0001")
        let destination = try Fixture.directory()
        let drop = try PromisedDrop(source: FixtureSource(files: [photo]))
        let result = await drop.run(CompressTool(), into: destination)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.outputs == [destination.appendingPathComponent("IMG_0001 (compressed).jpg")])
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path))

        // Read QR from a promised file: text only, nothing lands in the destination.
        let qrDrop = try PromisedDrop(source: FixtureSource(files: [try ToolFixture.qrCode("boarding pass 7A")]))
        let read = await qrDrop.run(ReadQRTool(), into: destination)
        #expect(read.texts == ["boarding pass 7A"] && read.outputs.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["IMG_0001 (compressed).jpg"])
    }

    @Test func unsupportedFileIsRefused() async throws {
        let txt = try Fixture.directory().appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: txt)
        await #expect(throws: ConversionError.self) {
            _ = try await registry.run(CompressTool(), on: txt)
        }
    }

    @Test func batchKeepsOrderAndSeparatesSkipsFromErrors() async throws {
        let dir = try Fixture.directory()
        let qr = try ToolFixture.qrCode("first", name: "a", in: dir)
        let plain = try Fixture.image(.png, name: "b", in: dir)
        let qr2 = try ToolFixture.qrCode("third", name: "c", in: dir)
        let missing = dir.appendingPathComponent("gone.png")
        let result = await registry.runAll(ReadQRTool(), on: [qr, plain, qr2, missing], helper: "/nonexistent")
        #expect(result.texts == ["first", "third"])
        #expect(result.skipped == ["No QR code found in b.png"])
        #expect(result.errors.count == 1)
        #expect(result.outputs.isEmpty)
    }

    @Test func childProtocolCarriesTextAndSkips() async throws {
        func fake(_ line: String) throws -> String {
            let script = try Fixture.directory().appendingPathComponent("fake-konvert-cli")
            try Data("#!/bin/sh\necho '\(line)'\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            return script.path
        }
        let pdf = try ToolFixture.scanPDF()
        let text = try await registry.runIsolated(ReadQRTool(), on: pdf, helper: try fake(#"{"ok":true,"text":"hello","ms":3}"#))
        #expect(text == .text("hello"))
        let file = try await registry.runIsolated(CompressTool(), on: pdf, helper: try fake(#"{"ok":true,"output":"/tmp/x.pdf","ms":3}"#))
        #expect(file == .file(URL(fileURLWithPath: "/tmp/x.pdf")))
        do {
            _ = try await registry.runIsolated(CompressTool(), on: pdf,
                                               helper: try fake(#"{"ok":false,"error":"already small","skipped":true,"ms":3}"#))
            Issue.record("expected nothingToGain")
        } catch ConversionError.nothingToGain(let message) {
            #expect(message == "already small")
        }
        // The JSON line the CLI prints for a skip round-trips.
        let line = try JSONEncoder().encode(ChildResult.failure(ConversionError.nothingToGain("x"), ms: 1))
        #expect(try JSONDecoder().decode(ChildResult.self, from: line).skipped == true)
        #expect(ChildResult.failure(ConversionError.unreadable("y"), ms: 1).skipped == nil)
    }
}

@Suite(.serialized) struct ImageToolTests {
    let registry = ToolRegistry.shared

    func file(_ outcome: ToolOutcome) throws -> URL {
        guard case .file(let url) = outcome else { throw ConversionError.encodeFailed("expected a file, got \(outcome)") }
        return url
    }

    // MARK: compress

    @Test func compressReencodesJPGAndKeepsMetadata() async throws {
        let photo = try ToolFixture.photo(.jpg, orientation: 6)
        let out = try file(try await registry.run(CompressTool(), on: photo))
        #expect(out.lastPathComponent == "photo (compressed).jpg")
        #expect(ToolFixture.size(out) < ToolFixture.size(photo) * 3 / 4, "\(ToolFixture.size(photo)) → \(ToolFixture.size(out))")
        let props = try ToolFixture.properties(out)
        #expect(props[kCGImagePropertyGPSDictionary] != nil)
        #expect((props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "Fixture Cam")
        #expect(try ToolFixture.geometry(out) == (640, 480, 6))
    }

    @Test func compressHEICKeepsTheFormat() async throws {
        let photo = try ToolFixture.photo(.heic)
        let out = try file(try await registry.run(CompressTool(), on: photo))
        #expect(out.pathExtension == "heic")
        #expect(ToolFixture.size(out) < ToolFixture.size(photo))
    }

    @Test func compressPNGStaysLosslessAndDropsAnEmptyAlphaChannel() async throws {
        let png = try ToolFixture.carelessPNG()
        #expect(try ToolFixture.properties(png)[kCGImagePropertyHasAlpha] as? Bool == true)
        let out = try file(try await registry.run(CompressTool(), on: png))
        #expect(out.lastPathComponent == "export (compressed).png")
        #expect(out.pathExtension == "png")
        #expect(ToolFixture.size(out) < ToolFixture.size(png))
        #expect(try ToolFixture.properties(out)[kCGImagePropertyHasAlpha] as? Bool != true) // RGB: the key is absent
        // Same pixels: compare a few.
        for (x, y) in [(5, 5), (300, 200), (630, 470)] {
            let a = try Fixture.pixel(png, x: x, y: y), b = try Fixture.pixel(out, x: x, y: y)
            #expect(a == b, "pixel \(x),\(y): \(a) vs \(b)")
        }
    }

    @Test func compressRefusesWhenNothingIsGained() async throws {
        let small = try ToolFixture.photo(.jpg, quality: 0.3)
        do {
            _ = try await registry.run(CompressTool(), on: small)
            Issue.record("expected nothingToGain")
        } catch ConversionError.nothingToGain(let message) {
            #expect(message.contains("already as small"))
        }
        // Nothing left behind next to the original.
        #expect(try FileManager.default.contentsOfDirectory(atPath: small.deletingLastPathComponent().path) == ["photo.jpg"])
    }

    @Test func compressPDFReusesSmaller() async throws {
        let pdf = try ToolFixture.scanPDF()
        let out = try file(try await registry.run(CompressTool(), on: pdf))
        #expect(out.lastPathComponent == "scan (compressed).pdf")
        #expect(ToolFixture.size(out) < ToolFixture.size(pdf) / 2)
        #expect(PDFDocument(url: out)?.pageCount == 1)
    }

    // MARK: resize

    @Test func resizeHalvesAndKeepsTheFormat() async throws {
        let png = try Fixture.image(.png, name: "icon", width: 64, height: 48)
        let out = try file(try await registry.run(ResizeTool(.half), on: png))
        #expect(out.lastPathComponent == "icon (half size).png")
        #expect(try ToolFixture.geometry(out) == (32, 24, 1))
        // Transparency survives.
        #expect(try ToolFixture.properties(out)[kCGImagePropertyHasAlpha] as? Bool == true)
    }

    @Test func resizeAppliesOrientationAndKeepsGPS() async throws {
        let photo = try ToolFixture.photo(.jpg, width: 640, height: 480, orientation: 6)
        let out = try file(try await registry.run(ResizeTool(.half), on: photo))
        // Upright pixels: the 640×480 sensor image displayed portrait becomes 240×320 with orientation 1.
        #expect(try ToolFixture.geometry(out) == (240, 320, 1))
        let props = try ToolFixture.properties(out)
        #expect(props[kCGImagePropertyGPSDictionary] != nil)
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifPixelXDimension] as? Int != 640)
    }

    @Test func resizeToMaxSideNeverUpscales() async throws {
        let dir = try Fixture.directory()
        let big = try Fixture.image(.jpg, name: "wide", width: 3000, height: 1500, in: dir)
        let out = try file(try await registry.run(ResizeTool(.maxSide(2048)), on: big))
        #expect(out.lastPathComponent == "wide (2048 px).jpg")
        #expect(try ToolFixture.geometry(out) == (2048, 1024, 1))

        let small = try Fixture.image(.jpg, name: "small", in: dir)
        #expect(!ResizeTool(.maxSide(1080)).applies(to: small))
        // Not offered for it, but a promised file can't be measured before the drop: a skip, not an error.
        do {
            _ = try await registry.run(ResizeTool(.maxSide(1080)), on: small)
            Issue.record("expected nothingToGain")
        } catch ConversionError.nothingToGain(let message) {
            #expect(message == "small.jpg is already 1080 px or smaller")
        }
    }

    // MARK: strip metadata

    @Test func stripJPGIsLosslessAndKeepsOrientation() async throws {
        let photo = try ToolFixture.photo(.jpg, orientation: 6, quality: 0.8)
        let out = try file(try await registry.run(StripMetadataTool(), on: photo))
        #expect(out.lastPathComponent == "photo (no metadata).jpg")
        let props = try ToolFixture.properties(out)
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] == nil && exif[kCGImagePropertyExifLensModel] == nil)
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        #expect(tiff[kCGImagePropertyTIFFMake] == nil && tiff[kCGImagePropertyTIFFModel] == nil)
        #expect(try ToolFixture.geometry(out).orientation == 6)
        #expect(try ToolFixture.pixelData(out) == ToolFixture.pixelData(photo), "JPEG data must not be re-encoded")
    }

    @Test(arguments: [Format.heic, .png, .tiff])
    func stripOtherFormatsDropsEverythingAndTurnsUpright(_ format: Format) async throws {
        let photo = try ToolFixture.photo(format, width: 64, height: 48, orientation: 6)
        let out = try file(try await registry.run(StripMetadataTool(), on: photo))
        #expect(out.pathExtension == format.fileExtension)
        let props = try ToolFixture.properties(out)
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] == nil)
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        #expect(tiff[kCGImagePropertyTIFFModel] == nil)
        #expect(try ToolFixture.geometry(out) == (48, 64, 1))
    }

    @Test func stripPDFClearsTheInfoDictionary() async throws {
        let pdf = try ToolFixture.scanPDF(name: "contract")
        let document = try #require(PDFDocument(url: pdf))
        document.documentAttributes = [PDFDocumentAttribute.authorAttribute: "Jane Doe",
                                       PDFDocumentAttribute.titleAttribute: "Secret plan",
                                       PDFDocumentAttribute.keywordsAttribute: ["alpha"]]
        #expect(document.write(to: pdf))
        let out = try file(try await registry.run(StripMetadataTool(), on: pdf))
        #expect(out.lastPathComponent == "contract (no metadata).pdf")
        let attributes = try #require(PDFDocument(url: out)).documentAttributes ?? [:]
        #expect(attributes[PDFDocumentAttribute.authorAttribute] == nil)
        #expect(attributes[PDFDocumentAttribute.titleAttribute] == nil)
        #expect(attributes[PDFDocumentAttribute.keywordsAttribute] == nil)
    }

    // MARK: rotate

    @Test func rotateJPGOnlyChangesTheOrientationTag() async throws {
        let photo = try ToolFixture.photo(.jpg, quality: 0.8)
        let once = try file(try await registry.run(RotateTool(), on: photo))
        #expect(once.lastPathComponent == "photo (rotated).jpg")
        #expect(try ToolFixture.geometry(once) == (640, 480, 6))
        #expect(try ToolFixture.pixelData(once) == ToolFixture.pixelData(photo), "JPEG data must not be re-encoded")
        #expect(try ToolFixture.properties(once)[kCGImagePropertyGPSDictionary] != nil)
        let twice = try file(try await registry.run(RotateTool(), on: once))
        #expect(try ToolFixture.geometry(twice).orientation == 3)
    }

    @Test func rotatePNGMovesThePixels() async throws {
        // Left half orange (translucent), right half blue. Turned clockwise: orange on top, blue at the bottom.
        let png = try Fixture.image(.png, name: "split", width: 64, height: 48)
        let out = try file(try await registry.run(RotateTool(), on: png))
        #expect(try ToolFixture.geometry(out) == (48, 64, 1))
        let top = try Fixture.pixel(out, x: 24, y: 60), bottom = try Fixture.pixel(out, x: 24, y: 3)
        #expect(top.r > 100 && top.b < 30, "top \(top)")
        #expect(bottom.b > 200 && bottom.r < 30, "bottom \(bottom)")
        #expect(try ToolFixture.properties(out)[kCGImagePropertyHasAlpha] as? Bool == true)
    }

    @Test func rotatePDFTurnsEveryPage() async throws {
        let pdf = try ToolFixture.scanPDF()
        let out = try file(try await registry.run(RotateTool(), on: pdf))
        let document = try #require(PDFDocument(url: out))
        #expect(document.page(at: 0)?.rotation == 90)
    }

    // MARK: read QR

    @Test func readQRFromAnImageReturnsTextAndWritesNothing() async throws {
        let png = try ToolFixture.qrCode("https://example.com/ticket/42")
        let outcome = try await registry.run(ReadQRTool(), on: png)
        #expect(outcome == .text("https://example.com/ticket/42"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: png.deletingLastPathComponent().path) == ["ticket.png"])
    }

    @Test func readQRFromAPDFPage() async throws {
        let png = try ToolFixture.qrCode("WIFI:S:Konvert;T:WPA;P:secret;;", name: "wifi")
        let pdf = try await ConversionEngine.shared.convert(png, to: .pdf)
        #expect(try await registry.run(ReadQRTool(), on: pdf) == .text("WIFI:S:Konvert;T:WPA;P:secret;;"))
    }

    @Test func readQRWithoutACodeIsASkip() async throws {
        let png = try Fixture.image(.png, name: "plain")
        do {
            _ = try await registry.run(ReadQRTool(), on: png)
            Issue.record("expected nothingToGain")
        } catch ConversionError.nothingToGain(let message) {
            #expect(message == "No QR code found in plain.png")
        }
    }
}

@Suite(.enabled(if: MediaConverter.available, "needs ffmpeg + ffprobe"), .serialized)
struct MediaToolTests {
    let registry = ToolRegistry.shared

    func file(_ outcome: ToolOutcome) throws -> URL {
        guard case .file(let url) = outcome else { throw ConversionError.encodeFailed("expected a file, got \(outcome)") }
        return url
    }

    /// Test pattern + tone with location/title tags. `noisy`: hard to compress, like real footage.
    func clip(_ name: String, size: String = "640x480", seconds: Int = 2, noisy: Bool = false) async throws -> URL {
        let url = try Fixture.directory().appendingPathComponent(name)
        let noise = noisy ? ",noise=alls=30:allf=t" : ""
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                       "-f", "lavfi", "-i", "testsrc2=duration=\(seconds):size=\(size):rate=30\(noise)",
                                       "-f", "lavfi", "-i", "sine=frequency=440:duration=\(seconds)",
                                       "-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest",
                                       "-metadata", "title=Secret meeting", "-metadata", "location=+52.5200+013.4050/",
                                       "-movflags", "+use_metadata_tags", url.path])
        return url
    }

    func tags(_ url: URL) async throws -> [String: String] {
        let json = try await Tools.capture("ffprobe", ["-v", "error", "-show_entries", "format_tags:stream_tags", "-of", "json", url.path])
        struct Output: Decodable {
            struct Tagged: Decodable { let tags: [String: String]? }
            let format: Tagged?
            let streams: [Tagged]?
        }
        let output = try JSONDecoder().decode(Output.self, from: Data(json.utf8))
        var all = output.format?.tags ?? [:]
        for stream in output.streams ?? [] { all.merge(stream.tags ?? [:]) { a, _ in a } }
        return all
    }

    @Test func compressHalvesTheBitRateInTheSameContainer() async throws {
        let mov = try await clip("phone.mov", noisy: true)
        let out = try file(try await registry.run(CompressTool(), on: mov))
        #expect(out.lastPathComponent == "phone (compressed).mov")
        #expect(ToolFixture.size(out) < ToolFixture.size(mov) * 3 / 4, "\(ToolFixture.size(mov)) → \(ToolFixture.size(out))")
        let probe = try await Probe.inspect(out)
        #expect(probe.videoCodec == "h264" && probe.audioCodec == "aac")
        #expect(probe.width == 640 && probe.height == 480)
        #expect(abs((probe.duration ?? 0) - 2) < 0.2)
    }

    @Test func resizeTo720pKeepsPortraitAndRefusesUpscaling() async throws {
        let wide = try await clip("wide.mp4", size: "1280x960", seconds: 1)
        // An iPhone-style portrait clip: landscape frames plus a display matrix.
        let portrait = wide.deletingLastPathComponent().appendingPathComponent("portrait.mov")
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-display_rotation:v:0", "-90",
                                       "-i", wide.path, "-c", "copy", portrait.path])
        #expect(try await Probe.inspect(portrait).rotation == -90)

        let out = try file(try await registry.run(ResizeTool(.videoHeight(720)), on: portrait))
        #expect(out.lastPathComponent == "portrait (720p).mov")
        let probe = try await Probe.inspect(out)
        let (w, h) = (probe.width ?? 0, probe.height ?? 0)
        let displayed = probe.rotation % 180 == 0 ? (w, h) : (h, w)
        #expect(displayed == (720, 960), "stored \(w)×\(h) rotation \(probe.rotation)")

        let small = try await clip("small.mp4", size: "1280x720", seconds: 1)
        await #expect(throws: ConversionError.self) {
            _ = try await registry.run(ResizeTool(.videoHeight(1080)), on: small)
        }
    }

    @Test func rotateRewritesTheDisplayMatrixWithoutReencoding() async throws {
        let mov = try await clip("turn.mov")
        let once = try file(try await registry.run(RotateTool(), on: mov))
        #expect(once.lastPathComponent == "turn (rotated).mov")
        #expect(try await Probe.inspect(once).rotation == -90)
        #expect(abs(ToolFixture.size(once) - ToolFixture.size(mov)) < ToolFixture.size(mov) / 50, "stream copy, same size")
        let twice = try file(try await registry.run(RotateTool(), on: once))
        #expect(abs(try await Probe.inspect(twice).rotation) == 180)
    }

    @Test func stripMetadataDropsTagsButKeepsRotation() async throws {
        let plain = try await clip("plain.mov")
        let mov = plain.deletingLastPathComponent().appendingPathComponent("meeting.mov")
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-display_rotation:v:0", "-90", "-i", plain.path,
                                       "-c", "copy", "-map_metadata", "0", "-movflags", "+use_metadata_tags", mov.path])
        #expect(try await Probe.inspect(mov).rotation == -90)
        let before = try await tags(mov)
        #expect(before["title"] == "Secret meeting")
        let out = try file(try await registry.run(StripMetadataTool(), on: mov))
        #expect(out.lastPathComponent == "meeting (no metadata).mov")
        let after = try await tags(out)
        #expect(after["title"] == nil)
        #expect(!after.keys.contains { $0.contains("location") }, "\(after)")
        let probe = try await Probe.inspect(out)
        #expect(probe.videoCodec == "h264" && probe.audioCodec == "aac")
        #expect(probe.rotation == -90, "the display matrix is picture geometry, not metadata")
    }

    @Test func stripMetadataFromAudio() async throws {
        let mp3 = try Fixture.directory().appendingPathComponent("voice.mp3")
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "sine=duration=1",
                                       "-metadata", "title=Voice memo", "-metadata", "artist=Jane", mp3.path])
        #expect(try await tags(mp3)["title"] == "Voice memo")
        let out = try file(try await registry.run(StripMetadataTool(), on: mp3))
        #expect(out.lastPathComponent == "voice (no metadata).mp3")
        let after = try await tags(out)
        #expect(after["title"] == nil && after["artist"] == nil, "\(after)")
        #expect(try await Probe.inspect(out).audioCodec == "mp3")
    }

    @Test func promisedVideoGetsToolsIntoTheDestination() async throws {
        let mov = try await clip("live.mov", seconds: 1)
        let destination = try Fixture.directory()
        let drop = try PromisedDrop(source: FixtureSource(files: [mov]))
        let result = await drop.run(RotateTool(), into: destination)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.outputs.map(\.lastPathComponent) == ["live (rotated).mov"])
        #expect(result.outputs.first?.deletingLastPathComponent() == destination)
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path))
    }
}
