import Carbon.HIToolbox

/// Esc as a system-wide hot key while a conversion runs, to cancel it. A global key monitor would need the
/// Accessibility permission; a Carbon hot key doesn't, but it takes Esc away from the app in front while it is
/// registered. So it's only registered while something is running, and Settings can turn it off.
@MainActor
final class EscapeKey {
    static let shared = EscapeKey()

    var onPress: (() -> Void)?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    var isRegistered: Bool { hotKey != nil }

    func register() {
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
            Log.convert.error("couldn't register Esc to cancel (\(status))")
        }
    }

    func unregister() {
        guard let hotKey else { return }
        UnregisterEventHotKey(hotKey)
        self.hotKey = nil
    }
}
