import Foundation

/// T17u: the privacy permissions a global input monitor can need, and the System Settings pane for each (the
/// documented `x-apple.systempreferences:` URLs, which only open the pane and never show a prompt).
public enum PrivacyPermission: String, CaseIterable, Sendable {
    /// Global monitors for key events, event taps that change events.
    case accessibility
    /// Listen-only event taps and raw HID input (`kTCCServiceListenEvent`).
    case inputMonitoring

    public var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        }
    }

    public var paneURL: URL {
        switch self {
        case .accessibility: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        case .inputMonitoring: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
        }
    }

    /// Where to switch Konvert on.
    public var settingsPath: String { "System Settings → Privacy & Security → \(title)" }
}

/// What macOS answers for one permission. Accessibility only knows granted or not.
public enum PermissionAccess: Sendable, Equatable {
    case granted, denied, notDetermined
}

/// Reads the current answer. Implementations must only preflight (`AXIsProcessTrusted()`, `IOHIDCheckAccess`), never
/// request: Konvert doesn't prompt, it only opens the pane when asked to.
public protocol PermissionProbe: Sendable {
    func access(to permission: PrivacyPermission) -> PermissionAccess
}

/// What the welcome and Settings show about the gesture's permissions.
public enum PermissionState: Sendable, Equatable {
    /// The gesture needs none (today's `DragMonitor`).
    case notNeeded
    case granted([PrivacyPermission])
    /// Needed and not granted, in `required` order.
    case missing([PrivacyPermission])

    public var isMissing: Bool {
        if case .missing = self { return true }
        return false
    }

    /// The pane the button opens: the first missing permission's. Nil when nothing is missing (no button).
    public var paneToOpen: URL? {
        if case .missing(let permissions) = self { return permissions.first?.paneURL }
        return nil
    }

    public var headline: String {
        switch self {
        case .notNeeded: "No permission needed"
        case .granted: "Permissions granted"
        case .missing(let permissions): "The gesture needs \(Self.names(permissions))"
        }
    }

    public var explanation: String {
        switch self {
        case .notNeeded:
            "The gesture only watches mouse drags and reads the drag's files, so Konvert needs no Accessibility or "
                + "Input Monitoring access and never sees what you type."
        case .granted(let permissions):
            "Konvert has \(Self.names(permissions)) access, which the gesture needs."
        case .missing(let permissions):
            "macOS only lets Konvert see drags in other apps with \(Self.names(permissions)) access. Open "
                + "\(permissions.first?.settingsPath ?? "System Settings"), switch Konvert on, then try the gesture "
                + "again. Konvert doesn't ask by itself: the button only opens that page."
        }
    }

    private static func names(_ permissions: [PrivacyPermission]) -> String {
        ListFormatter.localizedString(byJoining: permissions.map(\.title))
    }
}

public enum GesturePermissions {
    /// What the ⇧ gesture needs today: nothing. `DragMonitor` uses global monitors for mouse-down and mouse-dragged
    /// only (key events would need Accessibility), reads the drag pasteboard (open to every app) and the modifier
    /// state (`NSEvent.modifierFlags`); Esc and ⌘Z are Carbon hot keys, and the wheel polls the mouse buttons. None
    /// of these is gated by Accessibility or Input Monitoring. A future key monitor or event tap adds its permission
    /// here, and the welcome and Settings then explain it with a button to the pane.
    public static let required: [PrivacyPermission] = []

    /// Missing = anything the probe doesn't report as granted. With nothing required the probe isn't asked at all.
    public static func state(required: [PrivacyPermission] = required, probe: any PermissionProbe) -> PermissionState {
        guard !required.isEmpty else { return .notNeeded }
        let missing = required.filter { probe.access(to: $0) != .granted }
        return missing.isEmpty ? .granted(required) : .missing(missing)
    }
}
