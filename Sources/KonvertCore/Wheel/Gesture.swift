import Foundation

/// Modifier keys held during a drag, independent of AppKit (`NSEvent.ModifierFlags` maps onto it in the app).
public struct ModifierKeys: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = ModifierKeys(rawValue: 1 << 0)
    public static let control = ModifierKeys(rawValue: 1 << 1)
    public static let option = ModifierKeys(rawValue: 1 << 2)
    public static let command = ModifierKeys(rawValue: 1 << 3)
}

/// Which wheel a drag asks for.
public enum WheelMode: String, Sendable {
    case formats, tools
}

/// The keys that turn a file drag into a Konvert gesture (Settings → Gesture). ⇧ is the default; ⇧⌃ lets Konvert
/// run next to Tangerine, which listens to ⇧. The tools wheel is always the same keys plus ⌥.
public enum GestureModifier: String, CaseIterable, Sendable, Identifiable {
    case shift
    case shiftControl

    public var id: String { rawValue }

    public var keys: ModifierKeys {
        switch self {
        case .shift: .shift
        case .shiftControl: [.shift, .control]
        }
    }

    /// "⇧" or "⇧⌃".
    public var symbol: String {
        switch self {
        case .shift: "⇧"
        case .shiftControl: "⇧⌃"
        }
    }

    /// "⇧ Shift" or "⇧⌃ Shift-Control".
    public var title: String {
        switch self {
        case .shift: "⇧ Shift"
        case .shiftControl: "⇧⌃ Shift-Control"
        }
    }

    /// "⇧⌥ Shift-Option" or "⇧⌃⌥ Shift-Control-Option".
    public var toolsTitle: String {
        switch self {
        case .shift: "⇧⌥ Shift-Option"
        case .shiftControl: "⇧⌃⌥ Shift-Control-Option"
        }
    }

    /// The wheel a drag with `held` keys asks for: nil unless all of this gesture's keys are down; tools with ⌥.
    public func mode(for held: ModifierKeys) -> WheelMode? {
        guard held.isSuperset(of: keys) else { return nil }
        return held.contains(.option) ? .tools : .formats
    }
}
