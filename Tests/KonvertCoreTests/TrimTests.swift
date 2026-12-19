import Foundation
import Testing
@testable import KonvertCore

/// The trim window's model: handles, playhead, keys (T17p). No media.
@Suite struct TrimEditorTests {
    /// 10 s at 25 fps with a 2 s GOP.
    func editor(mode: TrimMode = .fast) -> TrimEditor {
        TrimEditor(duration: 10, frameRate: 25, keyframes: [0, 2, 4, 6, 8], mode: mode)
    }

    func close(_ a: Double, _ b: Double, _ tolerance: Double = 0.000_001) -> Bool { abs(a - b) <= tolerance }

    @Test func startsWithTheWholeClipAndNothingToExport() {
        var editor = editor()
        #expect(editor.inPoint == 0 && editor.outPoint == 10 && editor.playhead == 0)
        #expect(!editor.trimsAnything)
        #expect(editor.press(.export) == .nothing)
        editor.setOut(9)
        #expect(editor.trimsAnything && editor.press(.export) == .export)
    }

    @Test func handlesClampToTheClipAndKeepAMinimumApart() {
        var editor = editor()
        editor.setIn(-3)
        #expect(editor.inPoint == 0)
        editor.setOut(42)
        #expect(editor.outPoint == 10)
        editor.setOut(5)
        editor.setIn(7) // past the out point: stops a tenth of a second before it
        #expect(close(editor.inPoint, 4.9))
        editor.setOut(1) // before the in point: stops a tenth of a second after it
        #expect(close(editor.outPoint, 5.0))
        #expect(editor.length >= editor.minimumLength - 0.000_001)
    }

    @Test func handlesSnapToFrames() {
        var editor = editor()
        editor.setIn(1.013) // 25.3 frames
        #expect(close(editor.inPoint, 1.0))
        editor.setOut(8.519) // 212.97 frames
        #expect(close(editor.outPoint, 8.52))
        editor.setOut(9.99) // half a frame from the end is the end
        #expect(editor.outPoint == 10)
    }

    @Test func arrowsStepFramesAndShiftArrowsSeconds() {
        var editor = editor()
        #expect(editor.press(.right) == .seek(0.04))
        _ = editor.press(.right)
        #expect(close(editor.playhead, 0.08))
        _ = editor.press(.left)
        #expect(close(editor.playhead, 0.04))
        _ = editor.press(.shiftRight)
        #expect(close(editor.playhead, 1.04))
        _ = editor.press(.shiftLeft)
        _ = editor.press(.shiftLeft) // clamps at the start
        #expect(editor.playhead == 0)
        _ = editor.press(.left)
        #expect(editor.playhead == 0)
        editor.seek(9.98)
        _ = editor.press(.shiftRight) // and at the end
        #expect(editor.playhead == 10)
        _ = editor.press(.right)
        #expect(editor.playhead == 10)
    }

    @Test func iAndOMarkAtThePlayhead() {
        var editor = editor()
        editor.seek(3.1)
        #expect(editor.press(.markIn) == .handlesChanged)
        editor.seek(8.5)
        _ = editor.press(.markOut)
        #expect(close(editor.inPoint, 3.12) && close(editor.outPoint, 8.52)) // 3.1 and 8.5 are between frames: nearest
        // In past the out point: the out point goes back to the end.
        editor.seek(9)
        _ = editor.press(.markIn)
        #expect(close(editor.inPoint, 9) && editor.outPoint == 10)
        // Out before the in point: the in point goes back to the start.
        editor.seek(2)
        _ = editor.press(.markOut)
        #expect(editor.inPoint == 0 && close(editor.outPoint, 2))
    }

    @Test func otherKeys() {
        var editor = editor()
        #expect(editor.press(.playPause) == .togglePlayback)
        #expect(editor.press(.cancel) == .cancel)
    }

    @Test func keyCodesMapToKeys() {
        typealias Key = TrimEditor.Key
        #expect(Key(keyCode: 123, characters: nil, shift: false) == .left)
        #expect(Key(keyCode: 123, characters: nil, shift: true) == .shiftLeft)
        #expect(Key(keyCode: 124, characters: nil, shift: true) == .shiftRight)
        #expect(Key(keyCode: 49, characters: " ", shift: false) == .playPause)
        #expect(Key(keyCode: 36, characters: "\r", shift: false) == .export)
        #expect(Key(keyCode: 53, characters: nil, shift: false) == .cancel)
        #expect(Key(keyCode: 34, characters: "i", shift: false) == .markIn)
        #expect(Key(keyCode: 31, characters: "O", shift: true) == .markOut)
        #expect(Key(keyCode: 34, characters: nil, shift: false) == .markIn) // by position
        #expect(Key(keyCode: 12, characters: "q", shift: false) == nil)
    }

    @Test func fastModeStartsAtTheKeyframeBeforeTheInPoint() {
        var editor = editor()
        editor.setIn(3.1)
        #expect(editor.exportStart == 2)
        #expect(close(editor.fastLead, 1.12))
        #expect(editor.modeNote.contains("starts 1.12 s early"))
        editor.setIn(4)
        #expect(editor.exportStart == 4 && editor.fastLead == 0)
        editor.mode = .exact
        editor.setIn(3.1)
        #expect(close(editor.exportStart, 3.12))
        #expect(editor.spec == TrimSpec(start: editor.inPoint, end: 10, mode: .exact))
    }

    @Test func audioStepsInHundredthsWithoutKeyframes() {
        var editor = TrimEditor(duration: 4, frameRate: nil)
        _ = editor.press(.right)
        #expect(close(editor.playhead, 0.01))
        editor.setIn(1.234)
        #expect(close(editor.inPoint, 1.23) && editor.exportStart == editor.inPoint)
    }

    @Test func playbackStartsAtTheInPointWhenOutside() {
        var editor = editor()
        editor.setIn(2)
        editor.setOut(5)
        #expect(editor.playbackStart == 2) // playhead at 0, before the in point
        editor.seek(3)
        #expect(editor.playbackStart == 3)
        editor.seek(5)
        #expect(editor.playbackStart == 2)
    }

    @Test func clockText() {
        #expect(TrimEditor.clock(0) == "0:00.00")
        #expect(TrimEditor.clock(8.5) == "0:08.50")
        #expect(TrimEditor.clock(75.123) == "1:15.12")
        #expect(TrimEditor.clock(3723.4) == "1:02:03.40")
    }

    @Test func keyframeLookup() {
        #expect(MediaTrim.keyframe(atOrBefore: 3.1, in: [0, 2, 4]) == 2)
        #expect(MediaTrim.keyframe(atOrBefore: 4, in: [0, 2, 4]) == 4)
        #expect(MediaTrim.keyframe(atOrBefore: 3.9999999, in: [0, 2, 4]) == 4) // a microsecond of slack
        #expect(MediaTrim.keyframe(atOrBefore: 1.5, in: []) == 1.5)
        #expect(MediaTrim.microseconds("2.002344") == 2_002_344)
        #expect(MediaTrim.microseconds("-0.5") == -500_000)
        #expect(MediaTrim.seconds(2_002_344) == "2.002344")
        #expect(MediaTrim.seconds(80_000) == "0.080000")
    }
}

/// Trim… and Speed on generated clips: a 10 s video at 25 fps with a keyframe every 2 s whose frames carry their own
/// number (left half: luma 16 + 10 × (n mod 20), right half: 16 + 10 × ⌊n / 20⌋), and a 440 Hz tone.
/// Hangs off the serialized `MediaToolTests`, so its ffmpeg runs never overlap the other video tools' (as its own
/// suite it ran next to them at the start and starved `partialDeliveryConvertsWhatArrived` three runs out of three).
extension MediaToolTests {
    @Suite struct TrimAndSpeedTests {
        let registry = ToolRegistry.shared

        static func numberedClip(_ name: String = "clip.mov", seconds: Int = 10, in dir: URL? = nil) async throws -> URL {
            let url = try (dir ?? Fixture.directory()).appendingPathComponent(name)
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                           "-f", "lavfi", "-i", "color=c=black:s=160x120:r=25:d=\(seconds),format=yuv420p,"
                                               + "geq=lum='if(lt(X,W/2),16+10*mod(N,20),16+10*floor(N/20))':cb=128:cr=128",
                                           "-f", "lavfi", "-i", "sine=frequency=440:duration=\(seconds)",
                                           "-c:v", "libx264", "-g", "50", "-keyint_min", "50", "-sc_threshold", "0",
                                           "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest",
                                           "-metadata", "title=Fixture", url.path])
            return url
        }

        static func tone(_ name: String, seconds: Int = 4, codec: [String] = ["-c:a", "pcm_s16le"]) async throws -> URL {
            let url = try Fixture.directory().appendingPathComponent(name)
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
                                           "-i", "sine=frequency=440:duration=\(seconds):sample_rate=44100"] + codec + [url.path])
            return url
        }

        /// The frame number drawn into the first (or last) frame.
        static func frameNumber(_ url: URL, last: Bool = false) async throws -> Int {
            let pgm = try Fixture.directory().appendingPathComponent("frame.pgm")
            let seek = last ? ["-sseof", "-0.2"] : []
            try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y"] + seek + ["-i", url.path]
                + (last ? ["-update", "1"] : ["-frames:v", "1"]) + ["-vf", "scale=2:1:flags=area", "-pix_fmt", "gray", pgm.path])
            let bytes = [UInt8](try Data(contentsOf: pgm).suffix(2))
            // gray is full range: back to the limited-range luma the fixture drew.
            let luma = bytes.map { (Double($0) * 219 / 255 + 16 - 16) / 10 }
            return Int(luma[0].rounded()) + 20 * Int(luma[1].rounded())
        }

        struct Streams {
            var video: Double?
            var audio: Double?
            var frames: Int?
            var videoStart: Double?
            var audioStart: Double?
        }

        static func streams(_ url: URL) async throws -> Streams {
            let json = try await Tools.capture("ffprobe", ["-v", "error", "-count_packets", "-show_entries",
                                                           "stream=codec_type,duration,start_time,nb_read_packets", "-of", "json", url.path])
            struct Output: Decodable {
                struct Stream: Decodable { let codec_type: String; let duration: String?; let start_time: String?; let nb_read_packets: String? }
                let streams: [Stream]
            }
            var result = Streams()
            for stream in try JSONDecoder().decode(Output.self, from: Data(json.utf8)).streams {
                if stream.codec_type == "video" {
                    result.video = stream.duration.flatMap(Double.init)
                    result.frames = stream.nb_read_packets.flatMap(Int.init)
                    result.videoStart = stream.start_time.flatMap(Double.init)
                } else if stream.codec_type == "audio" {
                    result.audio = stream.duration.flatMap(Double.init)
                    result.audioStart = stream.start_time.flatMap(Double.init)
                }
            }
            return result
        }

        /// Zero crossings per second / 2 of a WAV's 16-bit samples: the tone's frequency.
        static func frequency(ofWAV url: URL) throws -> Double {
            let data = try Data(contentsOf: url)
            guard let range = data.range(of: Data("data".utf8)) else { return 0 }
            let samples = data[(range.upperBound + 4)...].withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            var crossings = 0
            for i in 1..<samples.count where (samples[i - 1] < 0) != (samples[i] < 0) { crossings += 1 }
            return Double(crossings) / 2 / (Double(samples.count) / 44100)
        }

        @Test func keyframesComeFromThePackets() async throws {
            let clip = try await Self.numberedClip()
            let keyframes = try await MediaTrim.keyframes(of: clip)
            #expect(keyframes == [0, 2, 4, 6, 8])
            #expect(try await Self.frameNumber(clip) == 0)
            #expect(try await MediaTrim.keyframes(of: try await Self.tone("tone.wav")).isEmpty)
        }

        @Test func fastCutStartsOnTheKeyframeBeforeTheInPoint() async throws {
            let clip = try await Self.numberedClip()
            let result = try await MediaTrim.run(clip, TrimSpec(start: 3.1, end: 8.5, mode: .fast))
            #expect(result.output.lastPathComponent == "clip (trimmed).mov")
            #expect(result.mode == .fast && !result.fellBack)
            #expect(result.start == 2 && result.end == 8.5)
            // Lossless: the first frame is frame 50 (2.00 s) itself, and the keyframes are the source's, moved to 0.
            #expect(try await Self.frameNumber(result.output) == 50)
            #expect(try await MediaTrim.keyframes(of: result.output) == [0, 2, 4, 6])
            let streams = try await Self.streams(result.output)
            let video = try #require(streams.video), audio = try #require(streams.audio)
            #expect(abs(video - 6.5) <= 0.12, "video \(video) s") // within three frames of out − keyframe
            #expect(abs(audio - video) <= 0.1, "audio \(audio) s vs video \(video) s")
            #expect(streams.videoStart == 0 && streams.audioStart == 0)
            // An in point on a keyframe starts right there.
            let onKeyframe = try await MediaTrim.run(clip, TrimSpec(start: 4, end: 6, mode: .fast))
            #expect(onKeyframe.start == 4)
            #expect(try await Self.frameNumber(onKeyframe.output) == 100)
        }

        @Test func exactCutIsWithinAFrame() async throws {
            let clip = try await Self.numberedClip("clip.mp4")
            let result = try await MediaTrim.run(clip, TrimSpec(start: 3.1, end: 8.5, mode: .exact))
            #expect(result.output.lastPathComponent == "clip (trimmed).mp4")
            // 3.1 s is between frames 77 (3.08) and 78 (3.12): the first frame kept is 78, and the cut starts right on it.
            #expect(result.mode == .exact && abs(result.start - 3.12) < 0.000_001)
            // 8.5 s is frame 212.5.
            let first = try await Self.frameNumber(result.output)
            #expect((77...79).contains(first), "first frame \(first)")
            let last = try await Self.frameNumber(result.output, last: true)
            #expect((211...213).contains(last), "last frame \(last)")
            let streams = try await Self.streams(result.output)
            let frames = try #require(streams.frames), video = try #require(streams.video), audio = try #require(streams.audio)
            #expect(abs(frames - 135) <= 1, "\(frames) frames")
            #expect(abs(video - 5.4) <= 0.04 + 0.001, "video \(video) s")
            #expect(abs(audio - video) <= 0.05, "audio \(audio) s vs video \(video) s")
            #expect(streams.videoStart == 0 && streams.audioStart == 0)
        }

        @Test func wholeClipAndBackwardsRangesAreRefused() async throws {
            let clip = try await Self.numberedClip(seconds: 2)
            await #expect(throws: ConversionError.self) { try await MediaTrim.run(clip, TrimSpec(start: 0, end: 2, mode: .fast)) }
            await #expect(throws: ConversionError.self) { try await MediaTrim.run(clip, TrimSpec(start: 1.5, end: 1, mode: .exact)) }
            // The tool without the window's choice is "nothing to do", not a failure (the matrix skips it).
            do {
                _ = try await registry.run(MediaTrimTool(), on: clip)
                Issue.record("ran without in/out points")
            } catch ConversionError.nothingToGain {
            } catch {
                Issue.record("\(error)")
            }
        }

        @Test func theAppRunsTrimThroughTheRegistry() async throws {
            let clip = try await Self.numberedClip(seconds: 6)
            let result = await registry.runAll(MediaTrimTool(), on: [clip],
                                               options: ConversionOptions(trim: TrimSpec(start: 1, end: 3, mode: .exact)))
            #expect(result.errors.isEmpty, "\(result.errors)")
            let output = try #require(result.outputs.first)
            #expect(output.lastPathComponent == "clip (trimmed).mov")
            #expect(result.items.first?.status == .ok && result.items.first?.inputs == [clip])
            let video = try #require(try await Self.streams(output).video)
            #expect(abs(video - 2) <= 0.041)
        }

        @Test func audioTrimsFastAndExact() async throws {
            // WAV: lossless either way, so "fast" re-encodes PCM to the sample (a copy would end on a whole packet).
            let wav = try await Self.tone("tone.wav")
            for mode in TrimMode.allCases {
                let result = try await MediaTrim.run(wav, TrimSpec(start: 1, end: 3, mode: mode))
                let audio = try #require(try await Self.streams(result.output).audio)
                #expect(abs(audio - 2) <= 0.001, "\(mode): \(audio) s")
                #expect(result.start == 1 && result.mode == .exact)
                #expect(try await Probe.inspect(result.output).audioCodec == "pcm_s16le")
            }
            // MP3/AAC: fast is a stream copy, packet-accurate (an MP3 frame is 26 ms); exact re-encodes.
            for (name, codec) in [("tone.mp3", "libmp3lame"), ("tone.m4a", "aac")] {
                let file = try await Self.tone(name, codec: ["-c:a", codec])
                for mode in TrimMode.allCases {
                    let result = try await MediaTrim.run(file, TrimSpec(start: 0.5, end: 2.5, mode: mode))
                    #expect(result.mode == mode)
                    let audio = try #require(try await Self.streams(result.output).audio)
                    #expect(abs(audio - 2) <= 0.06, "\(name) \(mode): \(audio) s")
                }
            }
        }

        @Test func speedChangesTheDurationAndKeepsSoundInSync() async throws {
            let clip = try await Self.numberedClip(seconds: 6)
            for (factor, expected) in [(2.0, 3.0), (1.5, 4.0), (0.5, 12.0)] {
                let tool = try #require(registry.tool(id: SpeedTool(factor).id))
                guard case .file(let output) = try await registry.run(tool, on: clip) else { Issue.record("no file"); continue }
                #expect(output.lastPathComponent == "clip (\(SpeedTool(factor).factorText)x speed).mov")
                let streams = try await Self.streams(output)
                let video = try #require(streams.video), audio = try #require(streams.audio)
                #expect(abs(video - expected) <= 0.1, "\(factor)×: video \(video) s")
                #expect(abs(audio - video) <= 0.1, "\(factor)×: audio \(audio) s vs video \(video) s")
                // The frame rate stays 25: 2× keeps every other frame, 0.5× shows each twice.
                let frames = try #require(streams.frames)
                #expect(abs(Double(frames) - expected * 25) <= 2, "\(factor)×: \(frames) frames")
            }
        }

        @Test func speedKeepsThePitchOfAudio() async throws {
            let wav = try await Self.tone("tone.wav", seconds: 4)
            #expect(abs(try Self.frequency(ofWAV: wav) - 440) < 5)
            guard case .file(let fast) = try await registry.run(SpeedTool(2), on: wav) else { Issue.record("no file"); return }
            let audio = try #require(try await Self.streams(fast).audio)
            #expect(abs(audio - 2) <= 0.05)
            #expect(try await Probe.inspect(fast).audioCodec == "pcm_s16le") // a WAV stays lossless PCM
            let frequency = try Self.frequency(ofWAV: fast)
            #expect(abs(frequency - 440) < 10, "\(frequency) Hz") // atempo, not a pitch shift (that would be 880)
            guard case .file(let slow) = try await registry.run(SpeedTool(0.5), on: wav) else { Issue.record("no file"); return }
            #expect(abs((try await Self.streams(slow).audio ?? 0) - 8) <= 0.05)
        }

        @Test func trimIsOfferedForOneFileAndNeverInRulesOrPromises() async throws {
            let dir = try Fixture.directory()
            let a = try await Self.numberedClip("a.mov", seconds: 1, in: dir)
            let b = try await Self.numberedClip("b.mov", seconds: 1, in: dir)
            let one = registry.tools(for: [a]).map(\.id)
            #expect(one == ["compress", "resize-1080p", "resize-720p", "rotate-right", "strip-metadata",
                            "trim-media", "speed-0.5x", "speed-1.5x", "speed-2x", "fit-custom", "rename"])
            // Two rings since Fit to size… (T17y), with Trim… still on the inner one.
            let layout = WheelLayout(sliceCount: one.count)
            let trim = try #require(one.firstIndex(of: "trim-media"))
            #expect(layout.rings.count == 2 && layout.rings[0].slices.contains(trim))
            let two = registry.tools(for: [a, b]).map(\.id)
            #expect(!two.contains("trim-media") && two.contains("speed-2x"))
            #expect(registry.tools(for: [try await Self.tone("t.mp3", codec: ["-c:a", "libmp3lame"])]).map(\.id)
                == ["strip-metadata", "trim-media", "speed-0.5x", "speed-1.5x", "speed-2x", "rename"])
            #expect(!registry.tools(forTypes: [.quickTimeMovie]).map(\.id).contains("trim-media"))
            #expect(!RuleActions.tools().map(\.id).contains("trim-media"))
            #expect(RuleActions.tools().map(\.id).contains("speed-2x"))
            #expect(RuleActions.problem(.tool(MediaTrimTool())) != nil)
        }
    }
}
