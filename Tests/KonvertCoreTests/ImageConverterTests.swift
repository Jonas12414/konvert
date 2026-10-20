import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import KonvertCore

/// Synthetic fixtures: left half translucent orange, right half opaque blue.
enum Fixture {
    /// `KONVERT_PERF=1 Scripts/test.sh` also enforces speed budgets. Without it, timing tests only bound hangs: a loaded
    /// Mac (the parallel suite, other builds) misses a wall-clock budget now and then, and that hid real failures.
    static let checksPerformance = ProcessInfo.processInfo.environment["KONVERT_PERF"] == "1"

    static func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KonvertTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func image(_ format: Format, name: String = "fixture", width: Int = 64, height: Int = 48,
                      orientation: Int = 1, in dir: URL? = nil) throws -> URL {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(red: 0, green: 0.4, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let url = try (dir ?? directory()).appendingPathComponent(name).appendingPathExtension(format.fileExtension)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    static func pixel(_ url: URL, x: Int, y: Int) throws -> (r: Int, g: Int, b: Int) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }
}

@Suite struct ImageConverterTests {
    let engine = ConversionEngine.shared

    @Test func pngOffersCommonTargetsButNotItself() throws {
        let formats = engine.formats(for: [try Fixture.image(.png)])
        for expected in [Format.jpg, .heic, .pdf, .tiff, .gif] {
            #expect(formats.contains(expected), "missing \(expected)")
        }
        #expect(!formats.contains(.png))
    }

    @Test func convertsPNGToEveryOfferedFormat() async throws {
        let png = try Fixture.image(.png)
        let formats = engine.formats(for: [png])
        #expect(formats.count >= 8)
        for format in formats {
            let output = try await engine.convert(png, to: format)
            #expect(output.pathExtension == format.fileExtension)
            #expect(output.deletingLastPathComponent() == png.deletingLastPathComponent())
            if format == .pdf {
                let pdf = try #require(CGPDFDocument(output as CFURL), "\(format) unreadable")
                #expect(pdf.numberOfPages == 1)
            } else {
                let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil), "\(format) unreadable")
                #expect(CGImageSourceGetType(source) as String? == format.typeIdentifier, "\(format) has wrong type")
            }
        }
    }

    @Test func jpegFlattensTransparencyOntoWhite() async throws {
        let jpg = try await engine.convert(try Fixture.image(.png), to: .jpg, options: .init(quality: 1))
        let pixel = try Fixture.pixel(jpg, x: 8, y: 24)
        // 50% orange over white ≈ (255, 191, 128); over black it would be ≈ (128, 64, 0).
        #expect(pixel.r > 230 && pixel.g > 160 && pixel.b > 100, "got \(pixel)")
    }

    @Test func appliesExifOrientation() async throws {
        let rotated = try Fixture.image(.jpg, width: 64, height: 48, orientation: 6)
        let png = try await engine.convert(rotated, to: .png)
        let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 48)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 64)
    }

    @Test func neverOverwritesExistingFiles() async throws {
        let png = try Fixture.image(.png, name: "photo")
        let first = try await engine.convert(png, to: .jpg)
        let second = try await engine.convert(png, to: .jpg)
        #expect(first.lastPathComponent == "photo.jpg")
        #expect(second.lastPathComponent == "photo 2.jpg")
    }

    @Test func mixedSelectionOffersEachOthersFormat() throws {
        let dir = try Fixture.directory()
        let files = [try Fixture.image(.png, name: "a", in: dir), try Fixture.image(.jpg, name: "b", in: dir)]
        let formats = engine.formats(for: files)
        #expect(formats.contains(.png))
        #expect(formats.contains(.jpg))
        #expect(formats.contains(.heic))
    }

    @Test func unknownFilesOfferNothing() throws {
        let url = try Fixture.directory().appendingPathComponent("notes.xyz123")
        try Data("hi".utf8).write(to: url)
        #expect(engine.formats(for: [url]).isEmpty)
    }

    @Test func pdfPageIsCappedToA4ForLargeImages() throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CGContext(data: nil, width: 4032, height: 3024, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let page = Imaging.pageRect(for: image, dpi: 72)
        #expect(Int(page.width.rounded()) == 842)
        #expect(Int(page.height.rounded()) == 632)
    }
}
