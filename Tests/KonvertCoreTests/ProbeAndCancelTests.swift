import Foundation
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// Counts probes and answers with a fixed result (after an optional delay), standing in for ffprobe.
final class FakeProber: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [MediaStreams?]
    private(set) var calls = 0
    let delay: Duration

    init(_ answers: [MediaStreams?], delay: Duration = .zero) {
        self.answers = answers
        self.delay = delay
    }

    var count: Int { lock.withLock { calls } }

    func probe(_ url: URL) async -> MediaStreams? {
        let answer = lock.withLock { () -> MediaStreams? in
            calls += 1
            return answers.count > 1 ? answers.removeFirst() : answers.first ?? nil
        }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return answer
    }

    var cache: MediaProbeCache { MediaProbeCache { [self] in await self.probe($0) } }
}

let silent = MediaStreams(hasAudio: false, hasVideo: true)
let soundOnly = MediaStreams(hasAudio: true, hasVideo: false)

@Suite struct MediaProbeCacheTests {
    func file(_ name: String = "clip.mov") throws -> URL {
        let url = try Fixture.directory().appendingPathComponent(name)
        try Data("not really a movie".utf8).write(to: url)
        return url
    }

    @Test func probesEachFileVersionOnce() async throws {
        let prober = FakeProber([silent])
        let cache = prober.cache
        let url = try file()
        #expect(await cache.cached(url) == nil)
        #expect(await cache.streams(for: url) == silent)
        #expect(await cache.streams(for: url) == silent)
        // The same file by another spelling of its path.
        let samePath = url.deletingLastPathComponent().appendingPathComponent(".").appendingPathComponent(url.lastPathComponent)
        #expect(await cache.streams(for: samePath) == silent)
        #expect(prober.count == 1)
        #expect(await cache.cached(url) == silent)
    }

    @Test func aChangedFileIsProbedAgain() async throws {
        let prober = FakeProber([silent, soundOnly])
        let cache = prober.cache
        let url = try file()
        #expect(await cache.streams(for: url) == silent)
        // Re-saved: new modification date.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: url.path)
        #expect(await cache.streams(for: url) == soundOnly)
        #expect(prober.count == 2)
        // Same date, different size (rewritten within the same second).
        let date = try #require(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        try Data("a longer not-really-a-movie".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        _ = await cache.streams(for: url)
        #expect(prober.count == 3)
    }

    @Test func concurrentRequestsShareOneProbe() async throws {
        let prober = FakeProber([silent], delay: .milliseconds(200))
        let cache = prober.cache
        let url = try file()
        let answers = await withTaskGroup(of: MediaStreams?.self) { group in
            for _ in 0..<8 { group.addTask { await cache.streams(for: url) } }
            return await group.reduce(into: [MediaStreams?]()) { $0.append($1) }
        }
        #expect(answers == Array(repeating: silent, count: 8))
        #expect(prober.count == 1)
    }

    @Test func aFailedProbeIsNotRemembered() async throws {
        let prober = FakeProber([nil, silent])
        let cache = prober.cache
        let url = try file()
        #expect(await cache.streams(for: url) == nil)
        #expect(await cache.cached(url) == nil)
        #expect(await cache.streams(for: url) == silent)
        #expect(prober.count == 2)
    }

    @Test func missingFilesAndFoldersAreNotProbed() async throws {
        let prober = FakeProber([silent])
        let cache = prober.cache
        #expect(await cache.streams(for: URL(fileURLWithPath: "/nonexistent/clip.mov")) == nil)
        #expect(await cache.streams(for: try Fixture.directory()) == nil)
        #expect(prober.count == 0)
    }

    /// The engine side, with a fake probe: the wheel's slices come instantly by type, the probe greys some out.
    @Test(.enabled(if: MediaConverter.available, "needs ffmpeg + ffprobe for the media formats"))
    func engineGreysOutWhatTheProbeRulesOut() async throws {
        let ffmpeg = SmallerFilesTests.MediaTests.everything
        let silentEngine = ConversionEngine(converters: [MediaConverter(probes: FakeProber([silent]).cache, capabilities: ffmpeg)])
        let movie = try file("silent.mov")
        #expect(silentEngine.formats(for: [movie]) == [.mp4, .sdrMP4, .webm, .gif, .mp3, .m4a, .wav, .mkv])
        #expect(await silentEngine.unavailableFormats(for: [movie]).keys.sorted(by: { $0.id < $1.id }) == [.m4a, .mp3, .sdrMP4, .wav])
        #expect(await silentEngine.unavailableFormats(for: [movie])[.sdrMP4] == "not HDR")
        #expect(await silentEngine.availableFormats(for: [movie]) == [.mp4, .webm, .gif, .mkv])

        let voiceEngine = ConversionEngine(converters: [MediaConverter(probes: FakeProber([soundOnly]).cache, capabilities: ffmpeg)])
        let voice = try file("voice.mp4")
        #expect(await voiceEngine.availableFormats(for: [voice]) == [.mp3, .m4a, .wav])
        #expect(await voiceEngine.unavailableFormats(for: [voice])[.mov] == "no video track")
        #expect(await voiceEngine.unavailableFormats(for: [voice])[.webm] == "no video track")

        // An HDR clip keeps its SDR slice.
        let hdrEngine = ConversionEngine(converters: [MediaConverter(
            probes: FakeProber([MediaStreams(hasAudio: true, hasVideo: true, isHDR: true)]).cache, capabilities: ffmpeg)])
        #expect(await hdrEngine.availableFormats(for: [try file("IMG_0001.mov")]).contains(.sdrMP4))

        // Unknown streams (no ffprobe answer) grey out nothing.
        let unknownEngine = ConversionEngine(converters: [MediaConverter(probes: FakeProber([nil]).cache, capabilities: ffmpeg)])
        #expect(await unknownEngine.unavailableFormats(for: [movie]).isEmpty)

        let tools = ToolRegistry(tools: ToolRegistry.shared.tools, probes: FakeProber([soundOnly]).cache)
        #expect(await tools.unavailableTools(for: [voice])["compress"] == "no video track")
        let silentTools = ToolRegistry(tools: ToolRegistry.shared.tools, probes: FakeProber([silent]).cache)
        #expect(await silentTools.unavailableTools(for: [movie]).isEmpty, "a silent video still has a picture")
    }
}

/// Stands in for a slow converter: every conversion runs `sleep 600` through `Tools` (so only a kill ends it within a
/// test's time limit). Takes `.slow` files, which aren't documents, so they run in-process like images and media (no
/// `konvert-cli` child).
struct SleepingConverter: Converter {
    func outputs(for type: UTType) -> [Format] { type.preferredFilenameExtension == "slow" ? [.rtf] : [] }

    func convert(_ request: ConversionRequest) async throws -> URL {
        try Data("partial".utf8).write(to: request.output)
        try await Tools.run("/bin/sleep", ["600"])
        return request.output
    }
}

@Suite struct CancelTests {
    func texts(_ count: Int) throws -> (dir: URL, files: [URL]) {
        let dir = try Fixture.directory()
        let files = try (1...count).map { index in
            let url = dir.appendingPathComponent("note \(index).slow")
            try Data("hello".utf8).write(to: url)
            return url
        }
        return (dir, files)
    }

    /// The tool would sleep 10 minutes: the task returning within the time limit means it was killed, not waited for.
    @Test(.timeLimit(.minutes(1))) func cancellingKillsTheRunningTool() async throws {
        let task = Task { try await Tools.run("/bin/sleep", ["600"]) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func aCancelledTaskDoesntStartTheTool() async throws {
        let marker = try Fixture.directory().appendingPathComponent("touched")
        let task = Task {
            try? await Task.sleep(for: .seconds(10)) // returns at once when cancelled
            try await Tools.run("/usr/bin/touch", [marker.path])
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test(.timeLimit(.minutes(1))) func cancellingABatchLeavesNoPartialOutput() async throws {
        let (dir, files) = try texts(3)
        let engine = ConversionEngine(converters: [SleepingConverter()])
        let task = Task { await engine.convertAll(files, to: .rtf, maxParallel: 2) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let result = await task.value
        #expect(result == BatchResult(cancelled: 3))
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(left == ["note 1.slow", "note 2.slow", "note 3.slow"])
    }

    @Test func anInProcessConversionFinishingAfterTheCancelIsNotPlaced() async throws {
        let png = try Fixture.image(.png, name: "late")
        let task = Task {
            try? await Task.sleep(for: .seconds(10))
            return try await ConversionEngine.shared.convert(png, to: .jpg)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: png.deletingPathExtension().appendingPathExtension("jpg").path))
    }

    /// The app runs documents in a `konvert-cli` child. Cancelling kills it and whatever it started (LibreOffice),
    /// found by the private scratch folder in their arguments.
    @Test func cancellingAnIsolatedConversionKillsTheChildAndItsHelpers() async throws {
        let dir = try Fixture.directory()
        let note = dir.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: note)
        let scratchFile = dir.appendingPathComponent("scratch-path")
        let script = dir.appendingPathComponent("fake-konvert-cli")
        // A helper whose arguments name the child's scratch folder, like soffice's private profile.
        try Data("""
        #!/bin/sh
        echo "$TMPDIR" > '\(scratchFile.path)'
        /bin/sh -c 'sleep 30; true' helper "$TMPDIR" &
        sleep 30
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let task = Task { try await ConversionEngine.shared.convertIsolated(note, to: .pdf, tool: script.path, timeout: 60) }
        var scratch = ""
        for _ in 0..<400 where scratch.isEmpty { // up to 20 s for the child to start on a loaded Mac
            try await Task.sleep(for: .milliseconds(50))
            scratch = (try? String(contentsOf: scratchFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let marker = URL(fileURLWithPath: scratch).lastPathComponent
        #expect(marker.hasPrefix("Konvert-child-"))
        #expect(await running(matching: marker, untilItIs: true), "the helper is up")
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await !running(matching: marker, untilItIs: false), "the helper was killed with the child")
        #expect(!FileManager.default.fileExists(atPath: scratch), "the scratch folder is gone")
    }

    /// Whether a process with `pattern` in its arguments runs, waiting up to 10 s for the `expected` answer: generous
    /// for a loaded Mac, and still well short of the 30 s the fake helper would live if the cancel didn't kill it.
    func running(matching pattern: String, untilItIs expected: Bool) async -> Bool {
        var found = !expected
        for _ in 0..<200 {
            let pgrep = Process()
            pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            pgrep.arguments = ["-f", pattern]
            pgrep.standardOutput = FileHandle.nullDevice
            try? pgrep.run()
            pgrep.waitUntilExit()
            found = pgrep.terminationStatus == 0
            if found == expected { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return found
    }

    @Test(.timeLimit(.minutes(1))) func cancellingAPromisedDropStopsWaiting() async throws {
        let root = try Fixture.directory()
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let drop = try PromisedDrop(source: FixtureSource(files: [], unwritten: 2), scratchRoot: root)
        // A deadline that never passes: if the run returns within the time limit, the cancel ended the wait.
        let task = Task { await drop.run(to: .jpg, into: downloads, deadline: .after(.seconds(3600))) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let result = await task.value
        #expect(result == BatchResult(cancelled: 2), "no \"didn't arrive in time\" error")
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path))
    }
}

@Suite(.enabled(if: MediaConverter.available, "needs ffmpeg + ffprobe"), .serialized)
struct MediaCancelTests {
    /// A long MPEG-4 Part 2 clip (MP4 needs a re-encode, so it takes a while): 2 s encoded, then looped by stream copy.
    func longClip(in dir: URL) async throws -> URL {
        let short = dir.appendingPathComponent("short.mov"), long = dir.appendingPathComponent("long.mov")
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                       "-f", "lavfi", "-i", "testsrc=duration=2:size=640x480:rate=30",
                                       "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
                                       "-c:v", "mpeg4", "-q:v", "5", "-c:a", "aac", "-shortest", short.path])
        try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-stream_loop", "150", "-i", short.path,
                                       "-c", "copy", long.path])
        try FileManager.default.removeItem(at: short)
        return long
    }

    @Test(.timeLimit(.minutes(2))) func cancellingKillsFFmpegAndDeletesItsPartialFile() async throws {
        let dir = try Fixture.directory()
        let video = try await longClip(in: dir)
        // Cancelled inside ffmpeg's first progress report, so a busy Mac can't delay the cancel itself.
        let canceller = CancelOnFirstProgress()
        let task = Task { await ConversionEngine.shared.convertAll([video], to: .mp4, options: .init(progress: canceller.progress)) }
        canceller.watch(task)
        let result = await task.value
        #expect(canceller.reports > 0, "ffmpeg reported progress")
        // Killed, not left to finish: an ffmpeg that ran on reports the clip's end (1.0). Measured in the clip, not in
        // seconds; the seconds are a performance check (`KONVERT_PERF=1`), a loaded Mac takes longer to reap a process.
        #expect(canceller.highestProgress < 0.9, "ffmpeg got to \(canceller.highestProgress)")
        if Fixture.checksPerformance, let cancelled = canceller.cancelledAt { #expect(.now - cancelled < .seconds(4)) }
        #expect(result == BatchResult(cancelled: 1))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["long.mov"], "no partial long.mp4")
    }
}
