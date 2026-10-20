@preconcurrency import AVFoundation
import AppKit
import KonvertCore
import SwiftUI

/// The trim window's live state (T17p): `TrimEditor` (handles, playhead, mode; UI-free, tested in Core) plus what the
/// window shows of the clip (filmstrip or waveform, the player).
@MainActor
@Observable
final class TrimSession {
    let url: URL
    var editor: TrimEditor
    let isAudio: Bool
    /// Filmstrip frames, evenly spaced over the clip (video).
    var thumbnails: [NSImage] = []
    /// Peaks 0...1, evenly spaced over the clip (audio).
    var waveform: [Float] = []
    private(set) var isPlaying = false
    /// Drawn instead of the player where AVPlayerLayer can't be captured (the UI snapshot).
    var still: NSImage?

    @ObservationIgnored let player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored var onExport: ((TrimSpec) -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?

    /// How many filmstrip frames, and waveform peaks.
    static let thumbnailCount = 12
    static let waveformBuckets = 320

    init(url: URL, editor: TrimEditor, isAudio: Bool, player: AVPlayer?) {
        self.url = url
        self.editor = editor
        self.isAudio = isAudio
        self.player = player
        player?.actionAtItemEnd = .pause
        timeObserver = player?.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.playerMoved(to: time.seconds) }
        }
    }

    /// Reads the clip: duration, frame rate, keyframes (ffprobe, for fast mode), then the filmstrip or waveform.
    static func load(_ url: URL, withPlayer: Bool = true) async throws -> TrimSession {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw ConversionError.unreadable(url.lastPathComponent) }
        let video = try await asset.loadTracks(withMediaType: .video).first
        let frameRate = try await video?.load(.nominalFrameRate)
        let keyframes = video == nil ? [] : (try? await MediaTrim.keyframes(of: url)) ?? []
        let editor = TrimEditor(duration: duration, frameRate: frameRate.map(Double.init), keyframes: keyframes)
        let session = TrimSession(url: url, editor: editor, isAudio: video == nil,
                                  player: withPlayer ? AVPlayer(url: url) : nil)
        if video != nil {
            session.thumbnails = await thumbnails(url, count: thumbnailCount, duration: duration)
                .map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        } else {
            session.waveform = await waveform(url, buckets: waveformBuckets)
        }
        return session
    }

    func close() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        isPlaying = false
    }

    // MARK: keys, buttons, drags

    /// A key from the window (arrows, I/O, Space, Return, Esc).
    func handle(_ key: TrimEditor.Key) {
        if isPlaying, key != .playPause, key != .export, key != .cancel { pause() }
        switch editor.press(key) {
        case .seek(let time): seekPlayer(time)
        case .handlesChanged: break
        case .togglePlayback: togglePlayback()
        case .export: export()
        case .cancel: onCancel?()
        case .nothing: NSSound.beep()
        }
    }

    func export() {
        guard editor.trimsAnything else { return NSSound.beep() }
        pause()
        onExport?(editor.spec)
    }

    func togglePlayback() {
        guard let player else { return }
        if isPlaying { return pause() }
        let start = editor.playbackStart
        editor.seek(start)
        player.seek(to: Self.time(start), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    enum Part { case inHandle, outHandle, playhead }

    /// A drag on the timeline: a handle moves its point (and the player shows that frame), elsewhere it scrubs.
    func drag(_ part: Part, to time: Double) {
        if isPlaying { pause() }
        switch part {
        case .inHandle:
            editor.setIn(time)
            editor.seek(editor.inPoint)
        case .outHandle:
            editor.setOut(time)
            editor.seek(editor.outPoint)
        case .playhead:
            editor.seek(time)
        }
        seekPlayer(editor.playhead)
    }

    func markIn() { handle(.markIn) }
    func markOut() { handle(.markOut) }

    private func seekPlayer(_ time: Double) {
        player?.seek(to: Self.time(time), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func playerMoved(to seconds: Double) {
        guard isPlaying, seconds.isFinite else { return }
        editor.seek(seconds)
        if seconds >= editor.outPoint - editor.frameDuration / 2 {
            pause()
            editor.seek(editor.outPoint)
        }
    }

    nonisolated static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    // MARK: filmstrip, waveform

    nonisolated static func thumbnails(_ url: URL, count: Int, duration: Double) async -> [CGImage] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 192, height: 108)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        var images: [CGImage] = []
        for index in 0..<count {
            let time = time(duration * (Double(index) + 0.5) / Double(count))
            if let image = try? await generator.image(at: time).image { images.append(image) }
        }
        return images
    }

    /// Peak level per bucket, from 8 kHz mono 16-bit PCM read with AVAssetReader.
    nonisolated static func waveform(_ url: URL, buckets: Int) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration).seconds, duration > 0,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let rate = 8000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1, AVSampleRateKey: rate,
        ])
        reader.add(output)
        guard reader.startReading() else { return [] }
        let total = max(Int(duration * rate), 1)
        var peaks = [Float](repeating: 0, count: buckets)
        var index = 0
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            let length = CMBlockBufferGetDataLength(block)
            var samples = [Int16](repeating: 0, count: length / 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 2, destination: &samples)
            for sample in samples {
                let bucket = min(index * buckets / total, buckets - 1)
                peaks[bucket] = max(peaks[bucket], Float(abs(Int(sample))) / 32768)
                index += 1
            }
        }
        // Scaled to the loudest peak: a quiet memo still shows its shape.
        let loudest = peaks.max() ?? 0
        return loudest > 0 ? peaks.map { $0 / loudest } : peaks
    }
}

/// One trim window at a time: a titled window with the player, the timeline and the export row. Keys go to the
/// session through a local key monitor while it's the key window (⌘-shortcuts pass, so ⌘W closes it).
@MainActor
final class TrimWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var session: TrimSession?
    private var monitor: Any?

    var isOpen: Bool { window != nil }

    /// Opens `url`; `onExport` gets the chosen range after the window closed.
    /// - Parameter offScreen: the UI snapshot's key check: far off screen, Konvert not activated.
    func show(_ url: URL, offScreen: Bool = false, onExport: @escaping (TrimSpec) -> Void) async throws {
        close()
        let session = try await TrimSession.load(url)
        session.onExport = { [weak self] spec in
            self?.close()
            onExport(spec)
        }
        session.onCancel = { [weak self] in self?.close() }
        self.session = session

        let host = NSHostingView(rootView: TrimView(session: session))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "Trim “\(url.lastPathComponent)”"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.delegate = self
        window.center()
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  !event.modifierFlags.contains(.command),
                  let key = TrimEditor.Key(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                           shift: event.modifierFlags.contains(.shift))
            else { return event }
            self.session?.handle(key)
            return nil
        }
        if offScreen {
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderFront(nil)
            return
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// - Parameter closingWindow: false when the window is already closing (its close button, ⌘W).
    func close(closingWindow: Bool = true) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        session?.close()
        session = nil
        guard let window else { return }
        self.window = nil
        window.delegate = nil
        if closingWindow { window.close() }
        // Konvert is a menu-bar app: with no other window of its own up, hand the keys back to the app in front before.
        let others = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && $0 !== window }
        if others.isEmpty { NSApp.deactivate() }
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        close(closingWindow: false)
    }
}

// MARK: views

struct TrimView: View {
    @Bindable var session: TrimSession

    static let width: CGFloat = 640

    private var editor: TrimEditor { session.editor }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            preview
                .frame(width: Self.width - 32, height: session.isAudio ? 120 : 306)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            TrimTimeline(session: session)
                .frame(width: Self.width - 32, height: TrimTimeline.height)
            HStack(spacing: 10) {
                point("In", editor.inPoint, button: "Set In (I)", action: session.markIn)
                Spacer()
                Button {
                    session.togglePlayback()
                } label: {
                    Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
                }
                .help("Play the selection (Space)")
                Text(TrimEditor.clock(editor.playhead)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                point("Out", editor.outPoint, button: "Set Out (O)", action: session.markOut)
            }
            HStack(alignment: .firstTextBaseline) {
                Picker("Cut", selection: $session.editor.mode) {
                    ForEach(TrimMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 290)
                Spacer()
                Text("Length \(String(format: "%.2f", editor.length)) s").monospacedDigit()
            }
            Text(editor.modeNote).font(.callout).foregroundStyle(.secondary)
            Text("← → one frame · ⇧← ⇧→ one second · I / O set in / out · Space play · Return export · Esc cancel")
                .font(.caption).foregroundStyle(.tertiary)
            HStack {
                Text("Saves “\(Self.outputName(session.url))” next to the original")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Cancel") { session.onCancel?() }
                Button("Export") { session.export() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!editor.trimsAnything)
            }
        }
        .padding(16)
        .frame(width: Self.width)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var preview: some View {
        if let still = session.still {
            Image(nsImage: still).resizable().aspectRatio(contentMode: .fit)
        } else if session.isAudio {
            Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(.secondary)
        } else if let player = session.player {
            PlayerLayerView(player: player)
        }
    }

    private func point(_ label: String, _ time: Double, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(TrimEditor.clock(time)).monospacedDigit().fontWeight(.medium)
            Button(button, action: action).controlSize(.small)
        }
    }

    /// "clip (trimmed).mov" (the registry adds " 2" when that exists).
    static func outputName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent + MediaTrimTool().nameSuffix + "." + url.pathExtension
    }
}

/// Filmstrip (video) or waveform (audio) with the selection in a yellow frame, its handles, the part outside dimmed,
/// fast mode's real start (the keyframe) dashed, and the playhead.
struct TrimTimeline: View {
    @Bindable var session: TrimSession
    @State private var dragging: TrimSession.Part?

    static let height: CGFloat = 58
    static let handleWidth: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let editor = session.editor
            let x = { (time: Double) -> CGFloat in CGFloat(time / max(editor.duration, 0.001)) * width }
            let (inX, outX) = (x(editor.inPoint), x(editor.outPoint))
            ZStack(alignment: .topLeading) {
                strip(width: width)
                    .frame(width: width, height: Self.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Rectangle().fill(.black.opacity(0.6)).frame(width: inX, height: Self.height)
                Rectangle().fill(.black.opacity(0.6)).frame(width: max(width - outX, 0), height: Self.height).offset(x: outX)
                if editor.mode == .fast, editor.fastLead >= editor.frameDuration / 2 {
                    let keyX = x(editor.exportStart)
                    Path { path in
                        path.move(to: CGPoint(x: keyX, y: 0))
                        path.addLine(to: CGPoint(x: keyX, y: Self.height))
                    }
                    .stroke(.yellow.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    Rectangle().fill(.yellow.opacity(0.18)).frame(width: max(inX - keyX, 0), height: Self.height).offset(x: keyX)
                }
                RoundedRectangle(cornerRadius: 5)
                    .stroke(.yellow, lineWidth: 3)
                    .frame(width: max(outX - inX, 1), height: Self.height)
                    .offset(x: inX)
                handle(chevron: "chevron.compact.left").offset(x: inX - Self.handleWidth / 2)
                handle(chevron: "chevron.compact.right").offset(x: outX - Self.handleWidth / 2)
                Capsule().fill(.white).shadow(radius: 1)
                    .frame(width: 3, height: Self.height + 10)
                    .offset(x: x(editor.playhead) - 1.5, y: -5)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let part = dragging ?? Self.part(at: value.startLocation.x, inX: inX, outX: outX)
                    dragging = part
                    session.drag(part, to: Double(value.location.x / width) * editor.duration)
                }
                .onEnded { _ in dragging = nil })
        }
        .frame(height: Self.height)
    }

    /// Which part a drag starting at `x` grabs: a handle within 10 pt, else the playhead.
    static func part(at x: CGFloat, inX: CGFloat, outX: CGFloat) -> TrimSession.Part {
        let (toIn, toOut) = (abs(x - inX), abs(x - outX))
        if min(toIn, toOut) <= 10 { return toIn <= toOut ? .inHandle : .outHandle }
        return .playhead
    }

    private func handle(chevron: String) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(.yellow)
            .frame(width: Self.handleWidth, height: Self.height)
            .overlay(Image(systemName: chevron).font(.system(size: 12, weight: .bold)).foregroundStyle(.black.opacity(0.7)))
    }

    @ViewBuilder private func strip(width: CGFloat) -> some View {
        if !session.thumbnails.isEmpty {
            HStack(spacing: 0) {
                ForEach(session.thumbnails.indices, id: \.self) { index in
                    Image(nsImage: session.thumbnails[index])
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width / CGFloat(session.thumbnails.count), height: Self.height)
                        .clipped()
                }
            }
        } else if !session.waveform.isEmpty {
            Canvas { context, size in
                let peaks = session.waveform
                let step = size.width / CGFloat(peaks.count)
                var path = Path()
                for (index, peak) in peaks.enumerated() {
                    let height = max(CGFloat(peak) * size.height * 0.9, 1)
                    path.addRect(CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2,
                                        width: max(step - 0.5, 0.5), height: height))
                }
                context.fill(path, with: .color(.accentColor))
            }
            .background(Color(white: 0.12))
        } else {
            Color(white: 0.15)
        }
    }
}

/// AVPlayerLayer in a plain view: no controls of its own, so it never takes the window's keys.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: PlayerHostView, context: Context) {
        view.playerLayer.player = player
    }
}

final class PlayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
}
