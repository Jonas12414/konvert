import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import KonvertCore

/// Fit for… (T17y), the pure rules: sizes typed in, names, notes, the video plan. No encoding, so in parallel.
@Suite struct FitRuleTests {
    @Test func parsesTypedSizesInDecimalUnits() {
        #expect(FitTool.parseSize("5MB") == 5_000_000)
        #expect(FitTool.parseSize(" 5 mb ") == 5_000_000)
        #expect(FitTool.parseSize("1,5 GB") == 1_500_000_000)
        #expect(FitTool.parseSize("1.5GB") == 1_500_000_000)
        #expect(FitTool.parseSize("200KB") == 200_000)
        #expect(FitTool.parseSize("200k") == 200_000)
        #expect(FitTool.parseSize("12 b") == 12)
        // A bare number is megabytes, unless it's clearly bytes.
        #expect(FitTool.parseSize("16") == 16_000_000)
        #expect(FitTool.parseSize("300000") == 300_000)
        for bad in ["", "0", "-3MB", "5 TB", "MB", "five", "0.0000001"] {
            #expect(FitTool.parseSize(bad) == nil, "\(bad)")
        }
    }

    @Test func presetsNameTheirResultsAndNotes() {
        let whatsapp = FitTool(.whatsapp), mail = FitTool(.mail), custom = FitTool(.custom, bytes: 5_000_000)
        #expect([whatsapp.id, mail.id, custom.id] == ["fit-whatsapp", "fit-mail", "fit-custom"])
        #expect(whatsapp.bytes == 16_000_000 && mail.bytes == 20_000_000 && custom.bytes == 5_000_000)
        #expect(FitTool(.whatsapp, bytes: 1).bytes == 16_000_000)
        #expect(whatsapp.nameSuffix == " (WhatsApp)" && mail.nameSuffix == " (Mail)")
        #expect(custom.nameSuffix == " (\(FileSize.formatted(5_000_000)))")
        // Custom… asks for the size (once for the whole selection); the presets just run.
        #expect(!whatsapp.isInteractive && !mail.isInteractive && custom.isInteractive && custom.opensForSelection)
        // Photos (not GIF: animation), PDFs, video. No audio.
        for input in [ToolInput.image(.jpg), .image(.heic), .image(.png), .image(nil), .pdf, .video] {
            #expect(whatsapp.applies(to: input) && custom.applies(to: input), "\(input)")
        }
        #expect(!whatsapp.applies(to: .image(.gif)) && !whatsapp.applies(to: .audio))

        let url = URL(fileURLWithPath: "/tmp/clip (WhatsApp).mp4")
        #expect(whatsapp.note(FitResult(url: url, size: 14_800_000, fits: true)) == "\(FileSize.formatted(14_800_000)) ✓ fits")
        #expect(whatsapp.note(FitResult(url: url, size: 17_200_000, fits: false))
            == "\(FileSize.formatted(17_200_000)) ✗ still over WhatsApp's 16 MB at the lowest quality")
        #expect(custom.note(FitResult(url: url, size: 9_000_000, fits: false)).hasSuffix("✗ still over \(FileSize.formatted(5_000_000)) at the lowest quality"))
    }

    @Test func videoPlanKeepsTheSizeWhileThereAreBitsEnough() {
        // 10 s of 1080p into 16 MB: (16 MB × 8 × 0.96) / 10 s − 96 kbit/s audio ≈ 12.2 Mbit/s, plenty for 1080p.
        let short = FitVideo.plans(bytes: FitTool.whatsappBytes, duration: 10, width: 1920, height: 1080, frameRate: 30,
                                   hasAudio: true)
        #expect(short.first == .init(shortSide: nil, frameRate: nil, videoBitRate: 12_192_000))
        // The smaller sizes only as fallbacks, if VideoToolbox can't get there.
        #expect(short.map(\.shortSide) == [nil, 720, 480, 360, 240])

        // A minute of 1080p60: ≈ 1.95 Mbit/s is 0.016 bits per pixel. 720p at 30 fps (0.07) first, the smaller after it.
        let minute = FitVideo.plans(bytes: FitTool.whatsappBytes, duration: 60, width: 1920, height: 1080, frameRate: 60,
                                    hasAudio: true)
        #expect(minute.map(\.shortSide) == [720, 480, 360, 240])
        #expect(minute.allSatisfy { $0.frameRate == 30 && $0.videoBitRate == 1_952_000 })

        // Portrait (as displayed): the short side is the width; 30 fps stays as it is.
        let portrait = FitVideo.plans(bytes: FitTool.whatsappBytes, duration: 60, width: 1080, height: 1920, frameRate: 30,
                                      hasAudio: true)
        #expect(portrait.map(\.shortSide) == [720, 480, 360, 240] && portrait.allSatisfy { $0.frameRate == nil })

        // Half an hour: not even 240p gets 0.05 bits per pixel. The smallest it is; the note says so if it still misses.
        let long = FitVideo.plans(bytes: FitTool.whatsappBytes, duration: 1800, width: 1920, height: 1080, frameRate: 30,
                                  hasAudio: true)
        #expect(long == [.init(shortSide: 240, frameRate: nil, videoBitRate: 50_000)])
        // Ten minutes: ≈ 109 kbit/s, 0.035 bits per pixel even at 240p. 240p it is.
        let tenMinutes = FitVideo.plans(bytes: FitTool.whatsappBytes, duration: 600, width: 1920, height: 1080, frameRate: 30,
                                        hasAudio: true)
        #expect(tenMinutes == [.init(shortSide: 240, frameRate: nil, videoBitRate: 108_800)])

        // A tiny limit on a silent 240p clip: no smaller size to go to, and VideoToolbox is never asked for < 50 kbit/s.
        let tiny = FitVideo.plans(bytes: 1_000, duration: 10, width: 320, height: 240, frameRate: 30, hasAudio: false)
        #expect(tiny == [.init(shortSide: nil, frameRate: nil, videoBitRate: 50_000)])
    }

    /// VideoToolbox's sizes grow slower than the rate: the next pass assumes size ∝ rate^0.7 after one miss, then
    /// measures the exponent from two.
    @Test func secondPassCorrectsByHowFarTheLastOneMissed() {
        let budget = 1_000_000.0
        // One miss, twice the budget: (1/2)^(1/0.7) × 0.97 of the rate.
        #expect(FitVideo.nextBitRate(after: [(800_000, 2_000_000)], budget: budget) == Int(800_000 * pow(0.5, 1 / 0.7) * 0.97))
        // Two misses where halving the rate cut the size by a quarter only: k = log(0.75)/log(0.5) ≈ 0.415.
        let k = log(0.75) / log(0.5)
        let next = FitVideo.nextBitRate(after: [(800_000, 2_000_000), (400_000, 1_500_000)], budget: budget)
        #expect(next == Int(400_000 * pow(budget / 1_500_000, 1 / k) * 0.97))
        // No budget left (the audio alone is too big): the floor.
        #expect(FitVideo.nextBitRate(after: [(800_000, 2_000_000)], budget: -5) == FitVideo.minimumVideoBitRate)
    }

    /// WhatsApp and Mail only show up for files that don't fit yet (a stat; promised files: by type, so always);
    /// Fit to size… always. A sparse file stands in for a big one.
    @Test func presetsShowOnlyForFilesThatDontFit() throws {
        let dir = try Fixture.directory()
        let big = dir.appendingPathComponent("Scan.pdf")
        #expect(FileManager.default.createFile(atPath: big.path, contents: Data("%PDF-1.4\n".utf8)))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 17_000_000)
        try handle.close()
        #expect(FitTool(.whatsapp).applies(to: big))
        #expect(!FitTool(.mail).applies(to: big))
        #expect(FitTool(.custom).applies(to: big))

        let small = try Fixture.image(.jpg, name: "small", in: dir)
        #expect(!FitTool(.whatsapp).applies(to: small) && !FitTool(.mail).applies(to: small))
        #expect(FitTool(.custom).applies(to: small))
        #expect(ToolRegistry.shared.tools(for: [big]).map(\.id).filter { $0.hasPrefix("fit-") } == ["fit-whatsapp", "fit-custom"])
        #expect(ToolRegistry.shared.tools(forTypes: [.jpeg]).map(\.id).filter { $0.hasPrefix("fit-") } == ["fit-whatsapp", "fit-mail"])
    }
}

extension ImageToolTests {
    /// Photos → JPEG, the best quality under the limit (T17y).
    @Suite struct FitImageTests {
        let registry = ToolRegistry.shared

        @Test func photoFitsTheLimitAtTheBestQualityThatDoes() async throws {
            let dir = try Fixture.directory()
            let photo = try ToolFixture.photo(.png, name: "Beach", width: 1200, height: 900, in: dir)
            let before = FileSize.total(of: photo)
            let outcome = try await registry.run(FitTool(.custom, bytes: 200_000), on: photo)
            let out = try #require(outcome.file)
            #expect(out.lastPathComponent == "Beach (\(FileSize.formatted(200_000))).jpg")
            let size = FileSize.total(of: out)
            #expect(size <= 200_000, "\(before) → \(size)")
            // The quality search ends close under the limit, not at the floor.
            #expect(size > 150_000, "\(before) → \(size)")
            #expect(outcome.note == "\(FileSize.formatted(size)) ✓ fits")
        }

        @Test func longSideStaysWithin2560() async throws {
            let photo = try ToolFixture.photo(.jpg, name: "Pano", width: 3200, height: 1600, quality: 0.9)
            let outcome = try await registry.run(FitTool(.custom, bytes: 1_500_000), on: photo)
            let out = try #require(outcome.file)
            #expect(FileSize.total(of: out) <= 1_500_000)
            let side = try #require(ImageOps.pixelSize(out).map { max($0.width, $0.height) })
            #expect(side <= 2560, "\(side)")
            #expect(outcome.note?.hasSuffix("✓ fits") == true)
        }

        @Test func impossibleLimitKeepsTheSmallestAndSaysSo() async throws {
            let photo = try ToolFixture.photo(.jpg, name: "Tiny", width: 800, height: 600)
            let outcome = try await registry.run(FitTool(.custom, bytes: 2_000), on: photo)
            let out = try #require(outcome.file)
            let size = FileSize.total(of: out)
            #expect(size > 2_000 && size < FileSize.total(of: photo))
            #expect(outcome.note == "\(FileSize.formatted(size)) ✗ still over \(FileSize.formatted(2_000)) at the lowest quality")
            // The smallest attempt: 640 px at quality 0.1.
            #expect(ImageOps.pixelSize(out).map { max($0.width, $0.height) } == 640)
        }

        @Test func aFileThatAlreadyFitsIsNothingToGain() async throws {
            let photo = try ToolFixture.photo(.jpg, name: "Small")
            do {
                _ = try await registry.run(FitTool(.whatsapp), on: photo)
                Issue.record("expected nothingToGain")
            } catch ConversionError.nothingToGain(let message) {
                #expect(message.hasPrefix("Small.jpg already fits WhatsApp's 16 MB ("))
            }
        }
    }
}

extension ToolRegistryTests {
    /// PDFs: "Smaller PDF", then images downsampled; the text stays text (T17y).
    @Suite struct FitPDFTests {
        let registry = ToolRegistry.shared

        /// A heading over a big noisy photo: shrinks only when its image does.
        static func photoPDF(name: String = "Report", in dir: URL) throws -> URL {
            let url = dir.appendingPathComponent(name).appendingPathExtension("pdf")
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
            context.beginPDFPage(nil)
            let photo = try #require(Imaging.jpegBacked(try ToolFixture.noise(width: 1600, height: 1200, alpha: false), quality: 0.95))
            context.draw(photo, in: CGRect(x: 40, y: 300, width: 515, height: 386))
            PDFToolFixture.draw("Quarterly report", in: context, at: CGPoint(x: 40, y: 760), size: 24, gray: 0)
            context.endPDFPage()
            context.closePDF()
            return url
        }

        @Test func pdfFitsAndKeepsItsText() async throws {
            let pdf = try Self.photoPDF(in: try Fixture.directory())
            let before = FileSize.total(of: pdf)
            let outcome = try await registry.run(FitTool(.custom, bytes: 150_000), on: pdf)
            let out = try #require(outcome.file)
            #expect(out.lastPathComponent == "Report (\(FileSize.formatted(150_000))).pdf")
            let size = FileSize.total(of: out)
            #expect(size <= 150_000, "\(before) → \(size)")
            #expect(outcome.note == "\(FileSize.formatted(size)) ✓ fits")
            let document = try #require(PDFDocument(url: out))
            #expect(document.pageCount == 1)
            #expect(document.string?.contains("Quarterly report") == true)
        }

        @Test func impossibleLimitKeepsTheSmallestPDF() async throws {
            let pdf = try Self.photoPDF(name: "Brochure", in: try Fixture.directory())
            let outcome = try await registry.run(FitTool(.custom, bytes: 3_000), on: pdf)
            let out = try #require(outcome.file)
            let size = FileSize.total(of: out)
            #expect(size > 3_000 && size < FileSize.total(of: pdf))
            #expect(outcome.note?.contains("✗ still over") == true)
            #expect(PDFDocument(url: out)?.pageCount == 1)
        }

        /// In the app PDFs run in the `konvert-cli tool … --json` child: the size typed in goes along as `--target`.
        @Test func childGetsTheTypedSize() async throws {
            let dir = try Fixture.directory()
            let argsFile = dir.appendingPathComponent("args.txt")
            let script = dir.appendingPathComponent("fake-konvert-cli")
            try Data(("#!/bin/sh\necho \"$@\" > '\(argsFile.path)'\n"
                + #"echo '{"ok":true,"output":"/tmp/x (5 MB).pdf","note":"4.2 MB ✓ fits","ms":3}'"# + "\n").utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            let pdf = try PDFToolFixture.pdf([.text("Page 1")], name: "One", in: dir)
            let outcome = try await registry.runIsolated(FitTool(.custom, bytes: 5_000_000), on: pdf, helper: script.path)
            #expect(outcome == .noted(URL(fileURLWithPath: "/tmp/x (5 MB).pdf"), "4.2 MB ✓ fits"))
            let args = try String(contentsOf: argsFile, encoding: .utf8)
            #expect(args.hasPrefix("tool fit-custom ") && args.contains("--target 5000000"), "\(args)")
            // The presets need nothing extra.
            _ = try await registry.runIsolated(FitTool(.whatsapp), on: pdf, helper: script.path)
            #expect(try !String(contentsOf: argsFile, encoding: .utf8).contains("--target"))
        }
    }
}

extension MediaToolTests {
    /// Video → H.264 MP4 under the limit (T17y). Tiny clips and limits: a few VideoToolbox passes of 2 s each.
    @Suite struct FitVideoTests {
        let registry = ToolRegistry.shared

        @Test func clipFitsTheLimitAsH264AndAAC() async throws {
            let mov = try await MediaToolTests().clip("phone.mov", noisy: true)
            let before = FileSize.total(of: mov)
            let outcome = try await registry.run(FitTool(.custom, bytes: 250_000), on: mov)
            let out = try #require(outcome.file)
            #expect(out.lastPathComponent == "phone (\(FileSize.formatted(250_000))).mp4")
            let size = FileSize.total(of: out)
            #expect(size <= 250_000, "\(before) → \(size)")
            #expect(outcome.note == "\(FileSize.formatted(size)) ✓ fits")
            let probe = try await Probe.inspect(out)
            #expect(probe.videoCodec == "h264" && probe.audioCodec == "aac")
            #expect(probe.width == 640 && probe.height == 480)
            #expect(abs((probe.duration ?? 0) - 2) < 0.2)
        }

        @Test func impossibleLimitKeepsTheSmallestClip() async throws {
            let mov = try await MediaToolTests().clip("long.mov", noisy: true)
            let outcome = try await registry.run(FitTool(.custom, bytes: 10_000), on: mov)
            let out = try #require(outcome.file)
            let size = FileSize.total(of: out)
            #expect(size > 10_000 && size < FileSize.total(of: mov))
            #expect(outcome.note == "\(FileSize.formatted(size)) ✗ still over \(FileSize.formatted(10_000)) at the lowest quality")
            #expect(try await Probe.inspect(out).videoCodec == "h264")
        }
    }
}
