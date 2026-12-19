import Foundation
import Testing
@testable import KonvertCore

/// T17x Slideshow: order and length rules (no media), then real shows from ffmpeg `testsrc` photos. The rendering tests
/// hang off the serialized `MediaToolTests` (CLAUDE.md: a media suite of its own starves the timing tests).
@Suite struct SlideshowRuleTests {
    func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/\(name)") }

    @Test func ordersByCaptureTimeWhenEveryFileHasOneElseByName() {
        let (a, b, c) = (url("IMG_0002.jpg"), url("IMG_0010.jpg"), url("beach.jpg"))
        let times: [URL: Date] = [a: Date(timeIntervalSince1970: 300), b: Date(timeIntervalSince1970: 100),
                                  c: Date(timeIntervalSince1970: 200)]
        #expect(SlideshowOrder.sorted([a, b, c], by: .captureDate) { times[$0] } == [b, c, a])
        // By name: natural sort (2 before 10), case-insensitive ("beach" before "IMG").
        #expect(SlideshowOrder.sorted([b, a, c], by: .name) { times[$0] } == [c, a, b])
        // One file without a time (a clip, a screenshot): the whole show goes by name.
        #expect(SlideshowOrder.sorted([a, b, c], by: .captureDate) { $0 == c ? nil : times[$0] } == [c, a, b])
        // Equal times keep the name order.
        #expect(SlideshowOrder.sorted([b, a], by: .captureDate) { _ in Date(timeIntervalSince1970: 0) } == [a, b])
    }

    @Test func lengthIsEveryPictureMinusTheCrossfadeOverlaps() {
        #expect(SlideshowRender.totalDuration([3, 3, 3], transition: .cut) == 9)
        #expect(SlideshowRender.totalDuration([3, 3, 3], transition: .crossfade) == 8)
        #expect(SlideshowRender.totalDuration([2, 4.5], transition: .crossfade) == 6)
        #expect(SlideshowRender.totalDuration([3], transition: .crossfade) == 3)
    }

    @Test func photosAreFittedOrForKenBurnsFillTheFrame() {
        let frame = CGSize(width: 1920, height: 1080)
        // A 4:3 photo in 16:9: pillarboxed, full height.
        #expect(SlideshowRender.placement(of: CGSize(width: 1600, height: 1200), in: frame, fill: false)
            == CGRect(x: 240, y: 0, width: 1440, height: 1080))
        // Filling: full width, cropped top and bottom.
        #expect(SlideshowRender.placement(of: CGSize(width: 1600, height: 1200), in: frame, fill: true)
            == CGRect(x: 0, y: -180, width: 1920, height: 1440))
    }

    @Test func specDefaultsAndSizes() throws {
        let spec = SlideshowSpec.default
        #expect(spec.seconds == 3 && spec.transition == .cut && !spec.kenBurns && spec.size == .hd1080 && spec.output == .mp4)
        #expect(spec.order == .captureDate)
        #expect([SlideshowSpec.Size.hd1080, .hd720, .square].map { [$0.width, $0.height] }
            == [[1920, 1080], [1280, 720], [1080, 1080]])
        #expect(SlideshowSpec(seconds: 0).seconds == 0.5)
        #expect(SlideshowRender.Report(photos: 12, clips: 2, duration: 36.2).note == "12 photos · 2 clips · 0:36")
        #expect(SlideshowRender.Report(photos: 1, clips: 0, duration: 75).note == "1 photo · 1:15")
        #expect(SlideshowSpec(seconds: 3, transition: .crossfade).estimatedPhotoSeconds(photos: 4, clips: 0) == 10.5)
        #expect(SlideshowSpec(seconds: 2).estimatedPhotoSeconds(photos: 3, clips: 1) == 6)
        // Remembered by the app as JSON.
        let custom = SlideshowSpec(order: .name, seconds: 5, transition: .crossfade, kenBurns: true, size: .square, output: .gif)
        let decoded = try? JSONDecoder().decode(SlideshowSpec.self, from: try JSONEncoder().encode(custom))
        #expect(decoded == custom)
    }

    @Test func offeredForTwoOrMorePhotosOrClipsButNotInRules() throws {
        let registry = ToolRegistry.shared
        let dir = try Fixture.directory()
        let a = try Fixture.image(.jpg, name: "a", in: dir)
        let b = try Fixture.image(.png, name: "b", in: dir)
        #expect(!registry.tools(for: [a]).contains { $0.id == SlideshowTool.toolID })
        let two = registry.tools(for: [a, b]).map(\.id)
        #expect(two.contains(SlideshowTool.toolID))
        // Before Rename…, which stays last on the wheel.
        #expect(two.last == "rename")
        #expect(two.firstIndex(of: SlideshowTool.toolID)! > two.firstIndex(of: "scan-pdf")!)
        #expect(!registry.tools(for: [a, try ToolFixture.scanPDF(in: dir)]).contains { $0.id == SlideshowTool.toolID })
        // It opens a window, so promised files (they only arrive at the drop) don't get it.
        #expect(!registry.tools(forTypes: [.jpeg, .png]).contains { $0.id == SlideshowTool.toolID })
        #expect(!RuleActions.tools().contains { $0.id == SlideshowTool.toolID })
        #expect(RuleActions.problem(.tool(SlideshowTool())) != nil)
        #expect(registry.tool(id: "slideshow")?.combinesSelection == true)
    }
}

extension MediaToolTests {
    @Suite struct SlideshowRenderTests {
        let registry = ToolRegistry.shared

        /// A test-card photo (asymmetric, so a zoom moves things), tinted per photo.
        static func photo(_ name: String, hue: Int = 0, width: Int = 640, height: Int = 480, in dir: URL) async throws -> URL {
            let url = dir.appendingPathComponent(name)
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                           "-i", "testsrc=size=\(width)x\(height):rate=1", "-frames:v", "1",
                                           "-vf", "hue=h=\(hue)", url.path])
            return url
        }

        static func clip(_ name: String, seconds: Int, in dir: URL) async throws -> URL {
            let url = dir.appendingPathComponent(name)
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                           "-i", "testsrc=size=320x240:rate=25:d=\(seconds)", "-c:v", "libx264",
                                           "-pix_fmt", "yuv420p", url.path])
            return url
        }

        struct Shape: Equatable {
            var codec: String
            var width: Int
            var height: Int
            var frames: Int
            var duration: Double
        }

        static func shape(_ url: URL) async throws -> Shape {
            let text = try await Tools.capture("ffprobe", ["-v", "error", "-count_frames", "-select_streams", "v:0",
                                                           "-show_entries", "stream=codec_name,width,height,nb_read_frames:format=duration",
                                                           "-of", "default=noprint_wrappers=1", url.path])
            var values: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 { values[parts[0]] = parts[1] }
            }
            return Shape(codec: values["codec_name"] ?? "", width: Int(values["width"] ?? "") ?? 0,
                         height: Int(values["height"] ?? "") ?? 0, frames: Int(values["nb_read_frames"] ?? "") ?? 0,
                         duration: Double(values["duration"] ?? "") ?? 0)
        }

        /// A 32×18 grey thumbnail of the frame at `time`.
        static func thumbnail(_ url: URL, at time: Double) async throws -> [UInt8] {
            let raw = try Fixture.directory().appendingPathComponent("frame.gray")
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-ss", String(time), "-i", url.path,
                                           "-frames:v", "1", "-vf", "scale=32:18:flags=area", "-pix_fmt", "gray",
                                           "-f", "rawvideo", raw.path])
            return [UInt8](try Data(contentsOf: raw))
        }

        static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            guard a.count == b.count, !a.isEmpty else { return .infinity }
            return Double(zip(a, b).map { abs(Int($0) - Int($1)) }.reduce(0, +)) / Double(a.count)
        }

        @Test func photosBecomeAnMP4OfNTimesTheSecondsAtTheSize() async throws {
            let dir = try Fixture.directory()
            let a = try await Self.photo("Lisbon 2.jpg", hue: 0, in: dir)
            let b = try await Self.photo("Lisbon 10.jpg", hue: 120, in: dir)
            let c = try await Self.photo("Lisbon 1.png", hue: 240, width: 480, height: 640, in: dir)
            let progress = ProgressLog()
            let tool = SlideshowTool(SlideshowSpec(seconds: 2, size: .hd720))
            let result = await registry.runAll(tool, on: [a, b, c], options: .init(progress: { @Sendable value in progress.record(value) }))
            #expect(result.errors.isEmpty, "\(result.errors)")
            let output = try #require(result.outputs.first)
            // No EXIF times: by name, so "Lisbon 1" names it; next to the photos.
            #expect(output.lastPathComponent == "Lisbon 1 (slideshow).mp4")
            #expect(output.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
            #expect(result.notes == ["3 photos · 0:06"])
            #expect(result.items.count == 1 && result.items.first?.inputs == [c, a, b])
            let shape = try await Self.shape(output)
            #expect(shape.codec == "h264" && shape.width == 1280 && shape.height == 720)
            #expect(abs(shape.duration - 6) <= 0.1, "\(shape)")
            #expect(shape.frames == 180, "\(shape)")
            // Progress: frames first, then ffmpeg, ending at the end.
            #expect(progress.all.count > 3 && (progress.all.last ?? 0) > 0.95, "\(progress.all)")

            // One history entry; Undo moves only the show to the Trash.
            let trash = try FolderTrash()
            let entries = HistoryEntry.make(result, action: .tool(tool), batch: UUID(), time: Date())
            #expect(entries.count == 1)
            let report = await HistoryUndo.undo(entries, trash: trash)
            #expect(report.trashed.map(\.lastPathComponent) == [output.lastPathComponent], "\(report)")
            #expect(!FileManager.default.fileExists(atPath: output.path))
            for input in [a, b, c] { #expect(FileManager.default.fileExists(atPath: input.path)) }
        }

        @Test func crossfadesOverlapAndSquareIsSquare() async throws {
            let dir = try Fixture.directory()
            let photos = [try await Self.photo("a.jpg", hue: 0, in: dir), try await Self.photo("b.jpg", hue: 90, in: dir),
                          try await Self.photo("c.jpg", hue: 180, in: dir)]
            let clip = try await Self.clip("d.mov", seconds: 2, in: dir)
            let spec = SlideshowSpec(seconds: 2, transition: .crossfade, size: .square)
            let outcome = try await registry.run(SlideshowTool(spec), on: photos + [clip])
            let output = try #require(outcome.file)
            #expect(outcome.note == "3 photos · 1 clip · 0:07")
            let shape = try await Self.shape(output)
            #expect(shape.width == 1080 && shape.height == 1080)
            // 4 × 2 s minus 3 fades of 0.5 s.
            #expect(abs(shape.duration - 6.5) <= 0.1, "\(shape)")
        }

        @Test func gifHasFifteenFramesPerSecond() async throws {
            let dir = try Fixture.directory()
            let a = try await Self.photo("a.jpg", in: dir)
            let b = try await Self.photo("b.jpg", hue: 200, in: dir)
            let spec = SlideshowSpec(seconds: 2, size: .hd720, output: .gif)
            let output = try #require(try await registry.run(SlideshowTool(spec), on: [a, b]).file)
            #expect(output.lastPathComponent == "a (slideshow).gif")
            let shape = try await Self.shape(output)
            #expect(shape.codec == "gif" && shape.width == 1280 && shape.height == 720)
            #expect(shape.frames == 60, "\(shape)")
            #expect(abs(shape.duration - 4) <= 0.15, "\(shape)")
        }

        @Test func kenBurnsMovesAndCutsHoldStill() async throws {
            let dir = try Fixture.directory()
            let a = try await Self.photo("a.jpg", in: dir)
            let b = try await Self.photo("b.jpg", hue: 200, in: dir)
            let still = try #require(try await registry.run(SlideshowTool(SlideshowSpec(seconds: 2, size: .hd720)),
                                                            on: [a, b]).file)
            let moving = try #require(try await registry.run(
                SlideshowTool(SlideshowSpec(seconds: 2, kenBurns: true, size: .hd720)), on: [a, b]).file)
            let stillChange = Self.difference(try await Self.thumbnail(still, at: 0.1), try await Self.thumbnail(still, at: 1.8))
            let movingChange = Self.difference(try await Self.thumbnail(moving, at: 0.1), try await Self.thumbnail(moving, at: 1.8))
            #expect(stillChange < 1, "a still photo changed by \(stillChange)")
            #expect(movingChange > 2, "Ken Burns moved by only \(movingChange)")
            #expect(abs(try await Self.shape(moving).duration - 4) <= 0.1)
        }

        @Test(.timeLimit(.minutes(2))) func cancellingKillsFFmpegAndLeavesNothing() async throws {
            let dir = try Fixture.directory()
            let a = try await Self.photo("a.jpg", in: dir)
            let b = try await Self.photo("b.jpg", hue: 200, in: dir)
            // Two minutes of show; cancelled at ffmpeg's first report (the frames are the first 10 %).
            let canceller = CancelOnFirstProgress()
            let options = ConversionOptions(progress: { @Sendable value in if value > 0.1 { canceller.progress(value) } })
            let tool = SlideshowTool(SlideshowSpec(seconds: 60, size: .hd720))
            let task = Task { await ToolRegistry.shared.runAll(tool, on: [a, b], options: options) }
            canceller.watch(task)
            let result = await task.value
            #expect(canceller.reports > 0, "ffmpeg reported progress")
            #expect(canceller.highestProgress < 0.9, "ffmpeg got to \(canceller.highestProgress)")
            #expect(result.outputs.isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["a.jpg", "b.jpg"])
        }
    }
}
