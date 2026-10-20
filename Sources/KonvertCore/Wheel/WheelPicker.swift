import Foundation

/// The wheel without a drag in progress: opened by a Finder service ("Convert with Konvert…") or by files dropped on
/// the menu-bar icon. Mouse and keyboard pick a slice instead of a drop:
/// - The slice under the mouse is selected at once, with no dwell as in `SliceArming`: a click is deliberate, a
///   release at the end of a drag isn't. A click picks the slice; a click in the cancel hole or outside cancels.
/// - Only crossing into another slice (or the hole) moves the selection, so a shaky hand doesn't undo the arrow keys.
/// - → ↓ Tab walk forward, ← ↑ ⇧Tab back, in wheel order (inner ring, then outer: the digits' order), wrapping
///   around and skipping greyed-out slices. Return (or Space) picks the selected slice.
/// - 1–9 pick slices 1–9 at once, 0 the tenth.
/// - Esc cancels.
/// Greyed-out slices (`unavailable`) can be hovered (the centre says why) but are never selected or picked.
public struct WheelPicker: Sendable, Equatable {
    public enum Key: Sendable, Equatable {
        case next, previous, confirm, cancel
        /// The digit typed: 1 = first slice … 9 = ninth, 0 = tenth.
        case digit(Int)
    }

    public enum Outcome: Sendable, Equatable {
        /// Keep the wheel open (a greyed-out slice, a digit without a slice, Return with nothing selected).
        case none
        case pick(Int)
        case cancel
    }

    /// Slices that have a digit: 1–9 and 0.
    public static let digitSlices = 10

    public let sliceCount: Int
    /// The slice Return picks, drawn highlighted; never a greyed-out one.
    public private(set) var selected: Int?
    public private(set) var unavailable: Set<Int>
    /// What the mouse was last over (nil = the hole or outside), so a move within it changes nothing.
    private var lastHovered: Int??

    public init(sliceCount: Int, unavailable: Set<Int> = []) {
        self.sliceCount = max(0, sliceCount)
        self.unavailable = unavailable
    }

    public func isEnabled(_ slice: Int) -> Bool {
        (0..<sliceCount).contains(slice) && !unavailable.contains(slice)
    }

    /// The probe answered: a selected slice that just got greyed out loses the selection.
    public mutating func setUnavailable(_ slices: Set<Int>) {
        unavailable = slices
        if let selected, !isEnabled(selected) { self.selected = nil }
    }

    /// The mouse moved; `slice` is under it (nil = the cancel hole or outside the wheel).
    public mutating func hover(_ slice: Int?) {
        if let lastHovered, lastHovered == slice { return }
        lastHovered = .some(slice)
        selected = slice.flatMap { isEnabled($0) ? $0 : nil }
    }

    /// A click on `slice` (nil = the cancel hole or outside the wheel).
    public mutating func click(_ slice: Int?) -> Outcome {
        guard let slice else { return .cancel }
        hover(slice)
        return isEnabled(slice) ? .pick(slice) : .none
    }

    public mutating func press(_ key: Key) -> Outcome {
        switch key {
        case .cancel:
            return .cancel
        case .confirm:
            return selected.map(Outcome.pick) ?? .none
        case .digit(let digit):
            guard (0...9).contains(digit) else { return .none }
            let slice = digit == 0 ? 9 : digit - 1
            guard isEnabled(slice) else { return .none }
            selected = slice
            return .pick(slice)
        case .next:
            step(by: 1)
            return .none
        case .previous:
            step(by: -1)
            return .none
        }
    }

    /// Forward from nothing selected starts at the first slice, back at the last.
    private mutating func step(by direction: Int) {
        guard sliceCount > 0 else { return }
        var index = selected ?? (direction > 0 ? -1 : sliceCount)
        for _ in 0..<sliceCount {
            index = (index + direction + sliceCount) % sliceCount
            if isEnabled(index) {
                selected = index
                return
            }
        }
    }

    /// The digit shown on `slice` in click mode ("1"…"9", "0"), nil past the tenth.
    public static func digitLabel(of slice: Int) -> String? {
        (0..<digitSlices).contains(slice) ? String((slice + 1) % 10) : nil
    }
}

public extension WheelPicker.Key {
    /// From a key-down: the macOS virtual key code (`kVK_*`), the characters typed without modifiers and whether ⇧
    /// is held. Nil for keys the wheel ignores. Digits come from the characters (any layout that types them
    /// unshifted), else from the key position (AZERTY's top row types "&é…" without ⇧).
    init?(keyCode: UInt16, characters: String?, shift: Bool) {
        switch keyCode {
        case 53: self = .cancel // Esc
        case 36, 76, 49: self = .confirm // Return, keypad Enter, Space
        case 124, 125: self = .next // → ↓
        case 123, 126: self = .previous // ← ↑
        case 48: self = shift ? .previous : .next // Tab
        default:
            if let characters, characters.count == 1, let digit = Int(characters) {
                self = .digit(digit)
            } else if let digit = Self.digitKeyCodes[keyCode] {
                self = .digit(digit)
            } else {
                return nil
            }
        }
    }

    /// `kVK_ANSI_0`…`kVK_ANSI_9` and the keypad's digits.
    private static let digitKeyCodes: [UInt16: Int] = [
        29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
        82: 0, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9,
    ]
}
