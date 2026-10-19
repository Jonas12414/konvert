import Foundation

/// A slice must stay under the cursor for a short dwell before it is "armed", i.e. before a drop on it does
/// something. Until then the slice that was armed before stays the drop target, so a drop that slips onto a
/// neighbouring slice while the mouse button goes up still lands where the cursor rested (Jonas once hit GIF while
/// aiming for JPG). The cancel hole disarms at once: moving to the centre must always cancel.
/// Times are seconds on any monotonic clock (`ProcessInfo.systemUptime` in the app).
public struct SliceArming: Sendable, Equatable {
    public static let defaultDwell: TimeInterval = 0.15

    public let dwell: TimeInterval
    /// The slice a drop goes to right now (drawn highlighted), nil = a drop does nothing.
    public private(set) var armed: Int?
    /// The slice under the cursor while it waits out the dwell; nil when that is the armed slice or the hole.
    public private(set) var pending: Int?
    private var pendingSince: TimeInterval = 0
    /// The dwell on `pending` is over but it couldn't arm (greyed out): don't wait for it again.
    private var pendingSettled = false

    public init(dwell: TimeInterval = SliceArming.defaultDwell) {
        self.dwell = dwell
    }

    /// Feeds the slice under the cursor: nil for the cancel hole (or nothing at all). A greyed-out slice
    /// (`enabled: false`) never arms, but it takes over from the armed one only after the dwell, like any slice.
    /// - Returns: whether `armed` changed.
    @discardableResult
    public mutating func update(hovering slice: Int?, enabled: Bool = true, at time: TimeInterval) -> Bool {
        let before = armed
        guard let slice else {
            armed = nil
            pending = nil
            return before != nil
        }
        if slice == armed, !enabled { armed = nil } // greyed out while armed: the probe just answered
        if slice == armed {
            pending = nil
        } else {
            if slice != pending {
                pending = slice
                pendingSince = time
                pendingSettled = false
            }
            if !pendingSettled, time - pendingSince >= dwell {
                armed = enabled ? slice : nil
                pending = enabled ? nil : slice
                pendingSettled = !enabled
            }
        }
        return armed != before
    }

    /// When the pending slice arms if the cursor stays on it (for a timer); nil when nothing is waiting.
    public var armsAt: TimeInterval? {
        pending == nil || pendingSettled ? nil : pendingSince + dwell
    }

    public mutating func reset() {
        armed = nil
        pending = nil
        pendingSettled = false
    }
}
