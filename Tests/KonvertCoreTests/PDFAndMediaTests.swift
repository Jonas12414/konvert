import Foundation
import ImageIO
import PDFKit
import Testing
@testable import KonvertCore

@Suite struct PDFConverterTests {
    let engine = ConversionEngine.shared

    /// A text PDF with one page per form feed, made by Konvert itself.
    func textPDF(pages: Int, name: String = "doc") async throws -> URL {
        let text = (1...pages).map { "Page \($0) says hello" }.joined(separator: "\u{0C}")
        let txt = try Fixture.directory().appendingPathComponent(name).appendingPathExtension("txt")
        try Data(text.utf8).write(to: txt)
        return try await engine.convert(txt, to: .pdf)
    }

    @Test func pdfOffersImagesTextAndSmaller() async throws {
        #expect(engine.formats(for: [try await textPDF(pages: 1)]) == [.jpg, .png, .smallerPDF, .txt])
    }

    @Test func singlePageBecomesOneImageAt200DPI() async throws {
        let png = try await engine.convert(try await textPDF(pages: 1), to: .png)
        #expect(png.pathExtension == "png")
        let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let expected = Int((PageLayout.localPaper.width * 200 / 72).rounded())
        #expect(props[kCGImagePropertyPixelWidth] as? Int == expected)
    }

    @Test func multiPageBecomesAFolderOfNumberedImages() async throws {
        let folder = try await engine.convert(try await textPDF(pages: 3, name: "report"), to: .jpg)
        #expect(folder.lastPathComponent == "report JPG")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files == ["report 1.jpg", "report 2.jpg", "report 3.jpg"])
    }

    @Test func pdfToText() async throws {
        let txt = try await engine.convert(try await textPDF(pages: 2), to: .txt)
        let text = try String(contentsOf: txt, encoding: .utf8)
        #expect(text.contains("Page 1 says hello") && text.contains("Page 2 says hello"))
    }

    @Test func smallerPDFShrinksImagesAndRefusesNoGain() async throws {
        // A raw-pixel noise image drawn into a PDF is stored uncompressed-ish (Flate) and shrinks a lot as JPEG.
        let dir = try Fixture.directory()
        let big = dir.appendingPathComponent("scan.pdf")
        let side = 1200
        var noise = [UInt8](repeating: 0, count: side * side * 4)
        for i in stride(from: 0, to: noise.count, by: 4) {
            let v = UInt8.random(in: 100...160)
            noise[i] = v; noise[i + 1] = v; noise[i + 2] = UInt8.random(in: 0...255); noise[i + 3] = 255
        }
        let provider = try #require(CGDataProvider(data: Data(noise) as CFData))
        let image = try #require(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
        var box = CGRect(x: 0, y: 0, width: 595, height: 595)
        let context = try #require(CGContext(big as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()

        let smaller = try await engine.convert(big, to: .smallerPDF)
        #expect(smaller.lastPathComponent == "scan (smaller).pdf")
        let before = try #require(try big.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let after = try #require(try smaller.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(after < before / 2, "\(before) → \(after)")

        await #expect(throws: ConversionError.self) {
            _ = try await engine.convert(try await textPDF(pages: 1), to: .smallerPDF)
        }
    }

    @Test func combineMixesImagesDocumentsAndPDFsInOrder() async throws {
        let dir = try Fixture.directory()
        let png = try Fixture.image(.png, name: "a", in: dir)
        let txt = dir.appendingPathComponent("b.txt")
        try Data("Middle document".utf8).write(to: txt)
        let pdf = try await textPDF(pages: 2)
        let files = [png, txt, pdf]

        let formats = engine.formats(for: [png, txt])
        #expect(formats == [.pdf, .combinedPDF])

        let combined = try await engine.combineToPDF(files)
        #expect(combined.lastPathComponent == "Combined.pdf")
        #expect(combined.deletingLastPathComponent() == dir)
        let document = try #require(PDFDocument(url: combined))
        #expect(document.pageCount == 4)
        #expect(document.page(at: 1)?.string?.contains("Middle document") == true)
        #expect(document.page(at: 3)?.string?.contains("Page 2 says hello") == true)
    }
}

@Suite(.enabled(if: MediaConverter.available, "needs ffmpeg + ffprobe"))
struct MediaConverterTests {
    let engine = ConversionEngine.shared

    /// 2 s test pattern + 440 Hz tone, encoded by ffmpeg itself.
    func clip(_ name: String, videoCodec: String = "libx264", audioCodec: String = "aac") async throws -> URL {
        let url = try Fixture.directory().appendingPathComponent(name)
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                       "-f", "lavfi", "-i", "testsrc=duration=2:size=320x240:rate=30",
                                       "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
                                       "-c:v", videoCodec, "-pix_fmt", "yuv420p", "-c:a", audioCodec, "-shortest", url.path])
        return url
    }

    func tone(_ name: String) async throws -> URL {
        let url = try Fixture.directory().appendingPathComponent(name)
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                       "-i", "sine=frequency=440:duration=2", url.path])
        return url
    }

    /// The slices that need nothing beyond ffmpeg itself; WebM, SDR MP4 and MKV depend on its encoders
    /// (`SmallerFilesTests.MediaTests.slicesWhoseEncoderIsMissingAreHidden` pins the full list).
    static let basic: [Format] = [.mp4, .mov, .gif, .mp3, .m4a, .wav, .aiff, .flac]

    @Test func videoAndAudioOffers() async throws {
        #expect(engine.formats(for: [try await clip("a.mov")]).filter(Self.basic.contains) == [.mp4, .gif, .mp3, .m4a, .wav])
        #expect(engine.formats(for: [try await tone("a.wav")]) == [.mp3, .m4a, .aiff, .flac])
    }

    @Test func silentVideoOffersNoAudioTargets() async throws {
        let url = try Fixture.directory().appendingPathComponent("silent.mp4")
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                       "-i", "testsrc=duration=1:size=160x120:rate=10", "-c:v", "libx264",
                                       "-pix_fmt", "yuv420p", "-an", url.path])
        #expect(await MediaProbeCache.ffprobe(url) == MediaStreams(hasAudio: false, hasVideo: true))
        // The wheel shows every slice at once (by type) and greys out the audio ones when the probe answers
        // (and SDR MP4: this clip isn't HDR).
        #expect(engine.formats(for: [url]).filter(Self.basic.contains) == [.mov, .gif, .mp3, .m4a, .wav])
        #expect(await engine.unavailableFormats(for: [url]).filter { $0.key != .sdrMP4 }
            == [.mp3: "no audio track", .m4a: "no audio track", .wav: "no audio track"])
        #expect(await engine.availableFormats(for: [url]).filter(Self.basic.contains) == [.mov, .gif])
        // A video with sound keeps them; a silent + a sounding selection offers only the shared formats.
        let loud = try await clip("loud.mp4")
        #expect(await engine.availableFormats(for: [loud]).contains(.mp3))
        #expect(await !engine.availableFormats(for: [url, loud]).contains(.mp3))
    }

    @Test func audioOnlyMP4OffersNoVideoTargetsOrTools() async throws {
        let url = try Fixture.directory().appendingPathComponent("voice memo.mp4")
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                       "-i", "sine=frequency=440:duration=1", "-c:a", "aac", url.path])
        #expect(await MediaProbeCache.ffprobe(url) == MediaStreams(hasAudio: true, hasVideo: false))
        #expect(await engine.availableFormats(for: [url]) == [.mp3, .m4a, .wav])
        let unavailable = await engine.unavailableFormats(for: [url])
        #expect(unavailable[.gif] == "no video track" && unavailable[.mov] == "no video track")
        // Its own format isn't ruled out: with a real video, MP4 is still offered (and the MP4 itself skipped).
        let movie = try await clip("movie.mov")
        #expect(await engine.availableFormats(for: [url, movie]).contains(.mp4))

        let registry = ToolRegistry.shared
        let tools = registry.tools(for: [url]).map(\.id)
        #expect(!tools.isEmpty)
        // Every tool but Rename… (T17s), which doesn't care about the picture.
        #expect(await registry.unavailableTools(for: [url]).keys.sorted() == tools.filter { $0 != "rename" }.sorted())
        #expect(await registry.unavailableTools(for: [movie]).isEmpty)
    }

    @Test func movToMP4IsALosslessRewrap() async throws {
        let mp4 = try await engine.convert(try await clip("phone.mov"), to: .mp4)
        let probe = try await Probe.inspect(mp4)
        #expect(probe.videoCodec == "h264" && probe.audioCodec == "aac")
        #expect(abs((probe.duration ?? 0) - 2) < 0.2)
    }

    @Test func webmIsTranscodedToH264WithProgress() async throws {
        let webm = try await clip("screen.webm", videoCodec: "libvpx-vp9", audioCodec: "libopus")
        let seen = Seen()
        let mp4 = try await engine.convert(webm, to: .mp4, options: .init(progress: { seen.record($0) }))
        let probe = try await Probe.inspect(mp4)
        #expect(probe.videoCodec == "h264" && probe.audioCodec == "aac")
        #expect(seen.maximum >= 0.9, "progress peaked at \(seen.maximum)")
    }

    @Test func videoToAnimatedGIFAndAudio() async throws {
        let video = try await clip("clip.mp4")
        let gif = try await engine.convert(video, to: .gif)
        let source = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(source) > 10)
        let mp3 = try await engine.convert(video, to: .mp3)
        #expect(try await Probe.inspect(mp3).audioCodec == "mp3")
    }

    @Test func audioConversions() async throws {
        let wav = try await tone("voice.wav")
        #expect(try await Probe.inspect(try await engine.convert(wav, to: .flac)).audioCodec == "flac")
        let m4a = try await engine.convert(wav, to: .m4a)
        #expect(try await Probe.inspect(m4a).audioCodec == "aac")
    }

    @Test func audioOnlyFileHasNoVideoTargets() async throws {
        await #expect(throws: ConversionError.self) {
            _ = try await MediaConverter().convert(ConversionRequest(
                input: try await tone("x.mp3"), format: .mp4,
                output: FileManager.default.temporaryDirectory.appendingPathComponent("x.mp4"),
                workDirectory: FileManager.default.temporaryDirectory, baseName: "x", options: .init()))
        }
    }
}

/// Thread-safe max tracker for progress callbacks.
final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0
    var maximum: Double { lock.withLock { value } }
    func record(_ progress: Double) { lock.withLock { value = max(value, progress) } }
}
