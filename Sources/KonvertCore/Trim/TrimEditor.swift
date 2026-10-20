import Foundation

/// The trim window's state without the window (T17p): in and out handles, the playhead, fast or exact, and what each
/// key does. Times are seconds from the clip's start; video times sit on the frame grid.
public struct TrimEditor: Sendable, Equatable {
    public let duration: Double
    /// One frame (video), or a hundredth of a second (audio): what ←/→ step and handles snap to.
    public let frameDuration: Double
    /// Keyframes, ascending (empty for audio): where fast mode really starts.
    public let keyframes: [Double]
    /// No picture: handles step in hundredths, and "fast" copies the sound packet by packet.
    public let isAudio: Bool
    public private(set) var inPoint: Double
    public private(set) var outPoint: Double
    public private(set) var playhead: Double
    public var mode: TrimMode

    /// - Parameters:
    ///   - frameRate: the video's; nil for audio.
    public init(duration: Double, frameRate: Double?, keyframes: [Double] = [], mode: TrimMode = .fast) {
        self.duration = max(duration, 0)
        frameDuration = frameRate.flatMap { $0 > 0 && $0 <= 1000 ? 1 / $0 : nil } ?? 0.01
        self.keyframes = keyframes.sorted()
        isAudio = frameRate == nil
        inPoint = 0
        outPoint = self.duration
        playhead = 0
        self.mode = mode
    }

    /// The shortest selection: a tenth of a second (a few frames), or the whole clip when it's shorter.
    public var minimumLength: Double { min(max(frameDuration, 0.1), duration) }
    public var length: Double { outPoint - inPoint }

    /// Whether the selection leaves anything out (Export is off otherwise).
    public var trimsAnything: Bool {
        inPoint > frameDuration / 2 || outPoint < duration - frameDuration / 2
    }

    /// Where the result will start: the in point, or in fast mode the keyframe at or before it.
    public var exportStart: Double {
        mode == .fast && !keyframes.isEmpty ? MediaTrim.keyframe(atOrBefore: inPoint, in: keyframes) : inPoint
    }

    /// How far before the in point fast mode starts (0 when the in point is on a keyframe, or for audio).
    public var fastLead: Double { max(inPoint - MediaTrim.keyframe(atOrBefore: inPoint, in: keyframes), 0) }

    public var spec: TrimSpec { TrimSpec(start: inPoint, end: outPoint, mode: mode) }

    // MARK: handles and playhead

    /// The nearest frame boundary (the end of the clip stays the end).
    func snapped(_ time: Double) -> Double {
        let clamped = min(max(time, 0), duration)
        if duration - clamped < frameDuration / 2 { return duration }
        return min((clamped / frameDuration).rounded() * frameDuration, duration)
    }

    /// Drags the in handle: on the frame grid, never closer than `minimumLength` to the out point.
    public mutating func setIn(_ time: Double) {
        inPoint = max(min(snapped(time), outPoint - minimumLength), 0)
    }

    /// Drags the out handle: on the frame grid, never closer than `minimumLength` to the in point.
    public mutating func setOut(_ time: Double) {
        outPoint = min(max(snapped(time), inPoint + minimumLength), duration)
    }

    /// Moves the playhead (click or drag on the filmstrip, the player playing).
    public mutating func seek(_ time: Double) {
        playhead = snapped(time)
    }

    /// ←/→: one frame from the playhead's frame.
    public mutating func step(frames: Int) {
        seek((playhead / frameDuration).rounded() * frameDuration + Double(frames) * frameDuration)
    }

    /// ⇧←/⇧→: one second.
    public mutating func step(seconds: Double) {
        seek(playhead + seconds)
    }

    /// I: the in point at the playhead. Past the out point, the out point goes back to the end first.
    public mutating func markIn() {
        if playhead > outPoint - minimumLength { outPoint = duration }
        setIn(playhead)
    }

    /// O: the out point at the playhead. Before the in point, the in point goes back to the start first.
    public mutating func markOut() {
        if playhead < inPoint + minimumLength { inPoint = 0 }
        setOut(playhead)
    }

    // MARK: keys

    public enum Key: Sendable, Equatable {
        case left, right, shiftLeft, shiftRight
        case markIn, markOut, playPause, export, cancel
    }

    /// What the window does after a key.
    public enum Command: Sendable, Equatable {
        /// The playhead moved: seek the player there.
        case seek(Double)
        /// A handle moved (the player stays).
        case handlesChanged
        case togglePlayback
        case export
        case cancel
        /// Return with nothing to trim.
        case nothing
    }

    public mutating func press(_ key: Key) -> Command {
        switch key {
        case .left: step(frames: -1); return .seek(playhead)
        case .right: step(frames: 1); return .seek(playhead)
        case .shiftLeft: step(seconds: -1); return .seek(playhead)
        case .shiftRight: step(seconds: 1); return .seek(playhead)
        case .markIn: markIn(); return .handlesChanged
        case .markOut: markOut(); return .handlesChanged
        case .playPause: return .togglePlayback
        case .export: return trimsAnything ? .export : .nothing
        case .cancel: return .cancel
        }
    }

    /// Where playback starts on Space: the playhead, unless it's at or past the out point (then the in point).
    public var playbackStart: Double {
        playhead >= outPoint - frameDuration / 2 || playhead < inPoint ? inPoint : playhead
    }

    // MARK: text

    /// "0:01.20", "1:02:03.40".
    public static func clock(_ time: Double) -> String {
        let hundredths = Int((max(time, 0) * 100).rounded())
        let (seconds, centis) = hundredths.quotientAndRemainder(dividingBy: 100)
        let (minutes, secs) = seconds.quotientAndRemainder(dividingBy: 60)
        let (hours, mins) = minutes.quotientAndRemainder(dividingBy: 60)
        let tail = String(format: "%02d.%02d", secs, centis)
        return hours > 0 ? String(format: "%d:%02d:", hours, mins) + tail : "\(mins):" + tail
    }

    /// Below the toggle: what the export will do.
    public var modeNote: String {
        switch mode {
        case .fast where isAudio:
            return "Copies the sound as it is, instant · cuts within about 1/40 s (WAV, AIFF, FLAC: to the sample)"
        case .exact where isAudio:
            return "Re-encodes the selection · cuts on the sample (WAV, AIFF, FLAC stay lossless)"
        case .fast where keyframes.isEmpty:
            return "Lossless copy, instant"
        case .fast:
            let lead = fastLead
            return lead < frameDuration / 2 ? "Lossless copy, instant · in point is on a keyframe"
                : "Lossless copy, instant · starts \(String(format: "%.2f", lead)) s early, at the keyframe \(Self.clock(exportStart))"
        case .exact:
            return "Re-encodes the selection · starts on the frame you chose"
        }
    }
}

public extension TrimEditor.Key {
    /// From a key-down: the virtual key code, the characters typed without modifiers, whether ⇧ is held. I and O come
    /// from the characters (any layout), else from the key position. Nil for keys the window ignores.
    init?(keyCode: UInt16, characters: String?, shift: Bool) {
        switch keyCode {
        case 123: self = shift ? .shiftLeft : .left
        case 124: self = shift ? .shiftRight : .right
        case 49: self = .playPause // Space
        case 36, 76: self = .export // Return, keypad Enter
        case 53: self = .cancel // Esc
        default:
            switch characters?.lowercased() {
            case "i": self = .markIn
            case "o": self = .markOut
            case nil, "": // no characters: the key position (kVK_ANSI_I = 34, kVK_ANSI_O = 31)
                if keyCode == 34 { self = .markIn } else if keyCode == 31 { self = .markOut } else { return nil }
            default: return nil
            }
        }
    }
}
