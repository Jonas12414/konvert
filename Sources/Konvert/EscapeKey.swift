import Carbon.HIToolbox

/// Esc as a system-wide hot key, to cancel running conversions and to close the click wheel. A global key monitor
/// would need the Accessibility permission; a Carbon hot key doesn't, but it takes Esc away from the app in front
/// while it is registered. So it's only registered while something needs it (`Reason`), and Settings can turn it
/// off for running conversions.
@MainActor
final class EscapeKey {
    static let shared = EscapeKey()

    enum Reason {
        /// Conversions are running (Settings → "Esc cancels a running conversion").
        case jobs
        /// The click wheel is up (a Finder service, a drop on the menu-bar icon); its panel usually has the keys
        /// itself, this covers the case where it couldn't take them.
        case wheel
    }

    var onPress: (() -> Void)?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var reasons: Set<Reason> = []

    var isRegistered: Bool { hotKey != nil }

    func register(for reason: Reason) {
        reasons.insert(reason)
        guard hotKey == nil else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            // Hot key events arrive on the main thread's event loop.
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { EscapeKey.shared.onPress?() }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x4B4E_5654), id: 1) // "KNVT"
        let status = RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr {
            hotKey = nil
            Log.convert.error("couldn't register Esc (\(status))")
        }
    }

    func unregister(for reason: Reason) {
        reasons.remove(reason)
        guard reasons.isEmpty, let hotKey else { return }
        UnregisterEventHotKey(hotKey)
        self.hotKey = nil
    }
}
