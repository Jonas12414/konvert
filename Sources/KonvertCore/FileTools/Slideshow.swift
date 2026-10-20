import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// T17x "Slideshow": a selection of photos (and short clips) → one MP4 (H.264 through VideoToolbox) or GIF (palettegen,
// ≤ 15 fps) for sharing a trip in WhatsApp. Photos are drawn upright onto the frame by ImageIO/CoreGraphics first (HEIC,
// EXIF orientation, any size), so ffmpeg only ever sees JPEG frames of the exact output size; clips are scaled and
// letterboxed by ffmpeg. One ffmpeg run renders everything, so progress and Cancel are ffmpeg's (`Tools.run` kills it).

/// What the slideshow looks like. The ⇧⌥ slice runs `.default`; `konvert-cli slideshow` sets every field.
public struct SlideshowSpec: Sendable, Equatable, Codable {
    public enum Order: String, Sendable, Codable, CaseIterable {
        /// EXIF capture time when every file has one, else by name.
        case captureDate = "date"
        case name
    }

    public enum Transition: String, Sendable, Codable, CaseIterable {
        case cut
        /// A 0.5 s fade from one picture into the next (the show gets 0.5 s shorter per transition).
        case crossfade
    }

    public enum Size: String, Sendable, Codable, CaseIterable {
        case hd1080 = "1080p"
        case hd720 = "720p"
        /// 1080×1080 for WhatsApp status / Instagram.
        case square = "square"

        public var width: Int {
            switch self {
            case .hd1080: 1920
            case .hd720: 1280
            case .square: 1080
            }
        }

        public var height: Int {
            switch self {
            case .hd1080, .square: 1080
            case .hd720: 720
            }
        }
    }

    public enum Output: String, Sendable, Codable, CaseIterable {
        case mp4
        case gif

        public var fileExtension: String { rawValue }
    }

    public var order: Order
    /// How long each photo stays on screen. Clips keep their own length.
    public var seconds: Double
    public var transition: Transition
    /// A slow zoom on each photo, alternating in and out (the photo then fills the frame instead of being letterboxed).
    public var kenBurns: Bool
    public var size: Size
    public var output: Output

    public init(order: Order = .captureDate, seconds: Double = 3, transition: Transition = .cut, kenBurns: Bool = false,
                size: Size = .hd1080, output: Output = .mp4) {
        self.order = order
        self.seconds = min(max(seconds, 0.5), 60)
        self.transition = transition
        self.kenBurns = kenBurns
        self.size = size
        self.output = output
    }

    public static let `default` = SlideshowSpec()

    /// The window's estimate before the clips are probed: the photos' part of the show, minus the fades.
    public func estimatedPhotoSeconds(photos: Int, clips: Int) -> Double {
        let segments = photos + clips
        let fades = transition == .crossfade && segments > 1 ? Double(segments - 1) * Self.crossfadeSeconds : 0
        return max(Double(photos) * seconds - fades, 0)
    }
    /// The window's choices.
    public static let secondsChoices: [Double] = [2, 3, 5]
    public static let crossfadeSeconds = 0.5
    /// MP4 frame rate; GIF gets at most `gifFrameRate`.
    public static let frameRate = 30
    public static let gifFrameRate = 15
    /// How far Ken Burns zooms over one photo (1.0 → 1.12 or back).
    public static let kenBurnsZoom = 0.12
}

/// ⇧⌥ "Slideshow…" for two or more photos and/or clips: the app opens a small window for the settings (order, seconds,
/// transition, Ken Burns, size, MP4/GIF), then makes one `<first name> (slideshow).mp4` (or `.gif`) next to the first file
/// in show order, toast note "12 photos · 0:36". Like Scans → searchable PDF it takes the whole selection at once, so the
/// batch is one history entry and Undo moves the one result to the Trash. Without the window (`konvert-cli tool
/// slideshow`, `registry.run`) it runs `spec`, the defaults unless set.
public struct SlideshowTool: Tool {
    public static let toolID = "slideshow"
    public let id = SlideshowTool.toolID
    public let name = "Slideshow…"
    public let nameSuffix = " (slideshow)"
    public let spec: SlideshowSpec

    public init(_ spec: SlideshowSpec = .default) {
        self.spec = spec
    }

    public var combinesSelection: Bool { true }
    /// The window takes the whole selection (like Rename…); so no promised files and no folder rules.
    public var isInteractive: Bool { true }
    public var opensForSelection: Bool { true }
    /// One photo isn't a slideshow, and the slice would sit on every single photo's wheel.
    public var minimumSelection: Int { 2 }

    public func applies(to input: ToolInput) -> Bool {
        switch input {
        case .image, .video: true
        case .pdf, .audio: false
        }
    }

    public func ordered(_ inputs: [URL]) -> [URL] { SlideshowOrder.sorted(inputs, by: spec.order) }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let output = request.workDirectory
            .appendingPathComponent(request.input.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(spec.output.fileExtension)
        let report = try await SlideshowRender.make(request.inputs, spec: spec, to: output,
                                                    workDirectory: request.workDirectory, progress: request.options.progress)
        return .noted(output, report.note)
    }
}

/// The show's order: by EXIF capture time when every file has one (name breaks ties), else by name, natural sort like
/// Finder. Clips have no EXIF time, so a selection with clips goes by name (an iPhone's IMG_ numbers count up anyway).
public enum SlideshowOrder {
    public static func sorted(_ inputs: [URL], by order: SlideshowSpec.Order,
                              captureTime: (URL) -> Date? = { CaptureDate.exif($0) }) -> [URL] {
        let byName = inputs.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard order == .captureDate, inputs.count > 1 else { return byName }
        let times = byName.map(captureTime)
        guard !times.contains(nil) else { return byName }
        return zip(byName, times).enumerated()
            .sorted { ($0.element.1!, $0.offset) < ($1.element.1!, $1.offset) }
            .map(\.element.0)
    }
}

/// The steps, UI-free and testable.
enum SlideshowRender {
    struct Report: Sendable, Equatable {
        var photos: Int
        var clips: Int
        /// The show's length in seconds (transitions overlap).
        var duration: Double

        /// "12 photos · 2 clips · 0:36".
        var note: String {
            var parts: [String] = []
            if photos > 0 { parts.append(photos == 1 ? "1 photo" : "\(photos) photos") }
            if clips > 0 { parts.append(clips == 1 ? "1 clip" : "\(clips) clips") }
            let total = Int(duration.rounded())
            parts.append(String(format: "%d:%02d", total / 60, total % 60))
            return parts.joined(separator: " · ")
        }
    }

    /// One picture of the show: a photo drawn to a frame, or a clip.
    struct Segment: Equatable {
        enum Kind: Equatable {
            case photo(frame: URL)
            case clip(URL)
        }

        var kind: Kind
        var duration: Double
    }

    /// The show's length: every segment, minus the overlap of each crossfade.
    static func totalDuration(_ durations: [Double], transition: SlideshowSpec.Transition) -> Double {
        let sum = durations.reduce(0, +)
        guard transition == .crossfade, durations.count > 1 else { return sum }
        return sum - Double(durations.count - 1) * SlideshowSpec.crossfadeSeconds
    }

    static func make(_ inputs: [URL], spec: SlideshowSpec, to output: URL, workDirectory: URL,
                     progress: (@Sendable (Double) -> Void)?) async throws -> Report {
        guard !inputs.isEmpty else { throw ConversionError.unsupported("an empty selection") }
        let frames = workDirectory.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        // Preparing the frames is the first 10 %, ffmpeg the rest.
        var segments: [Segment] = []
        for (index, input) in inputs.enumerated() {
            try Task.checkCancellation()
            switch ToolInput.of(input) {
            case .image:
                let frame = frames.appendingPathComponent(String(format: "%05d.jpg", index))
                try drawFrame(input, spec: spec, to: frame)
                segments.append(Segment(kind: .photo(frame: frame), duration: spec.seconds))
            case .video:
                let probe = try await Probe.inspect(input)
                _ = try MediaOps.requireVideo(probe, input)
                guard let duration = probe.duration, duration > 0 else {
                    throw ConversionError.unsupported("\(input.lastPathComponent): unknown length")
                }
                segments.append(Segment(kind: .clip(input), duration: duration))
            default:
                throw ConversionError.unsupported("\(input.lastPathComponent) in a slideshow")
            }
            progress?(0.1 * Double(index + 1) / Double(inputs.count))
        }
        // A crossfade needs both sides longer than the fade; a clip that short gets cut to instead.
        let transition: SlideshowSpec.Transition =
            spec.transition == .crossfade && segments.allSatisfy({ $0.duration > SlideshowSpec.crossfadeSeconds * 2 })
            ? .crossfade : .cut
        let duration = totalDuration(segments.map(\.duration), transition: transition)
        let arguments = ffmpegArguments(segments, spec: spec, transition: transition, output: output)
        try await MediaConverter.runFFmpeg(arguments, duration: duration, progress: progress.map { report in
            { @Sendable value in report(0.1 + 0.9 * value) }
        })
        let photos = segments.filter { if case .photo = $0.kind { true } else { false } }.count
        return Report(photos: photos, clips: segments.count - photos, duration: duration)
    }

    /// The whole show as one ffmpeg command: one input per segment, a filter graph that brings each to the frame size
    /// and rate, then concat (cuts) or a chain of xfade (crossfades), then H.264 or the GIF palette pair.
    static func ffmpegArguments(_ segments: [Segment], spec: SlideshowSpec, transition: SlideshowSpec.Transition,
                                output: URL) -> [String] {
        let (width, height) = (spec.size.width, spec.size.height)
        let rate = SlideshowSpec.frameRate
        var arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y"]
        var graph: [String] = []
        for (index, segment) in segments.enumerated() {
            let frameCount = max(Int((segment.duration * Double(rate)).rounded()), 1)
            switch segment.kind {
            case .photo(let frame) where spec.kenBurns:
                // One input frame; zoompan makes all of them. The frame is drawn at twice the size so the zoom moves
                // in half-pixel steps rather than jittering a whole pixel at a time.
                arguments += ["-i", frame.path]
                let zoom = SlideshowSpec.kenBurnsZoom
                let z = index.isMultiple(of: 2) ? "1+\(zoom)*on/\(frameCount)" : "\(1 + zoom)-\(zoom)*on/\(frameCount)"
                graph.append("[\(index):v]zoompan=z='\(z)':x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)'"
                    + ":d=\(frameCount):s=\(width)x\(height):fps=\(rate),setsar=1,format=yuv420p,settb=AVTB[v\(index)]")
            case .photo(let frame):
                arguments += ["-loop", "1", "-framerate", String(rate), "-t", seconds(segment.duration), "-i", frame.path]
                graph.append("[\(index):v]fps=\(rate),setsar=1,format=yuv420p,settb=AVTB[v\(index)]")
            case .clip(let clip):
                arguments += ["-i", clip.path]
                graph.append("[\(index):v]scale=\(width):\(height):force_original_aspect_ratio=decrease:flags=lanczos,"
                    + "pad=\(width):\(height):(ow-iw)/2:(oh-ih)/2:color=black,setsar=1,fps=\(rate),format=yuv420p,"
                    + "trim=duration=\(seconds(segment.duration)),setpts=PTS-STARTPTS,settb=AVTB[v\(index)]")
            }
        }
        if segments.count == 1 {
            graph.append("[v0]null[show]")
        } else if transition == .crossfade {
            let fade = SlideshowSpec.crossfadeSeconds
            var previous = "v0"
            var offset = 0.0
            for index in 1..<segments.count {
                offset += segments[index - 1].duration - fade
                let label = index == segments.count - 1 ? "show" : "x\(index)"
                graph.append("[\(previous)][v\(index)]xfade=transition=fade:duration=\(seconds(fade))"
                    + ":offset=\(seconds(offset))[\(label)]")
                previous = label
            }
        } else {
            graph.append(segments.indices.map { "[v\($0)]" }.joined() + "concat=n=\(segments.count):v=1:a=0[show]")
        }
        switch spec.output {
        case .mp4:
            arguments += ["-filter_complex", graph.joined(separator: ";"), "-map", "[show]", "-an",
                          "-c:v", "h264_videotoolbox", "-b:v", String(bitRate(spec.size)), "-pix_fmt", "yuv420p",
                          "-tag:v", "avc1", "-r", String(rate), "-movflags", "+faststart"]
        case .gif:
            // palettegen over the whole show, then paletteuse: far better colour than ffmpeg's default GIF palette.
            graph.append("[show]fps=\(SlideshowSpec.gifFrameRate),split[g1][g2];[g1]palettegen=stats_mode=diff[palette];"
                + "[g2][palette]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle[gif]")
            arguments += ["-filter_complex", graph.joined(separator: ";"), "-map", "[gif]", "-an", "-loop", "0"]
        }
        return arguments + ["-progress", "pipe:1", "-nostats", output.path]
    }

    /// The H.264 rate for this size: a slideshow is mostly still pictures, so 0.08 bits per pixel per frame is plenty.
    static func bitRate(_ size: SlideshowSpec.Size) -> Int {
        Int(Double(size.width * size.height * SlideshowSpec.frameRate) * 0.08)
    }

    static func seconds(_ value: Double) -> String { String(format: "%.3f", value) }

    /// Draws the photo upright onto a black frame of the output size (fitted, letterboxed), or for Ken Burns at twice
    /// the size and filling it (cropped to the frame's aspect ratio), as JPEG.
    static func drawFrame(_ input: URL, spec: SlideshowSpec, to url: URL) throws {
        let source = try ImageOps.source(input)
        let image = try Imaging.uprightImage(source, at: 0)
        let scale = spec.kenBurns ? 2 : 1
        let (width, height) = (spec.size.width * scale, spec.size.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ConversionError.encodeFailed("slideshow frame")
        }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: placement(of: CGSize(width: image.width, height: image.height),
                                          in: CGSize(width: width, height: height), fill: spec.kenBurns))
        guard let frame = context.makeImage() else { throw ConversionError.encodeFailed("slideshow frame") }
        try Imaging.encode(frame, as: .jpg, quality: 0.92, to: url)
    }

    /// Where a picture of `size` goes in a frame: centred, fitted inside it, or filling it.
    static func placement(of size: CGSize, in frame: CGSize, fill: Bool) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: frame) }
        let ratios = (frame.width / size.width, frame.height / size.height)
        let scale = fill ? max(ratios.0, ratios.1) : min(ratios.0, ratios.1)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: (frame.width - drawn.width) / 2, y: (frame.height - drawn.height) / 2,
                      width: drawn.width, height: drawn.height)
    }
}
