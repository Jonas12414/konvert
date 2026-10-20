import Carbon.HIToolbox

/// Esc as a system-wide hot key, to cancel running conversions and to close the click wheel. A global key monitor
/// would need the Accessibility permission; a Carbon hot key doesn't, but it takes Esc away from the app in front
/// while it is registered. So it's only registered while something needs it (`Reason`), and Settings can turn it
/// off for running conversions.
@MainActor
final class EscapeKey {
    static let shared = EscapeKey()
    static let hotKeyID: UInt32 = 1

    enum Reason {
        /// Conversions are running (Settings → "Esc cancels a running conversion").
        case jobs
        /// The click wheel is up (a Finder service, a drop on the menu-bar icon); its panel usually has the keys
        /// itself, this covers the case where it couldn't take them.
        case wheel
    }

    var onPress: (() -> Void)?
    private var hotKey: EventHotKeyRef?
    private var reasons: Set<Reason> = []

    var isRegistered: Bool { hotKey != nil }

    func register(for reason: Reason) {
        reasons.insert(reason)
        guard hotKey == nil else { return }
        hotKey = HotKeys.register(keyCode: UInt32(kVK_Escape), modifiers: 0, id: Self.hotKeyID, name: "Esc")
    }

    func unregister(for reason: Reason) {
        reasons.remove(reason)
        guard reasons.isEmpty, let hotKey else { return }
        UnregisterEventHotKey(hotKey)
        self.hotKey = nil
    }
}

/// ⌘Z while the done toast offers Undo. Like Esc it's a Carbon hot key, so it takes ⌘Z from the app in front while
/// registered: only while that toast is up (a few seconds). The key is the one that types "z" in the current keyboard
/// layout (on a German keyboard the key right of T), like ⌘Z in any menu.
@MainActor
final class UndoKey {
    static let shared = UndoKey()
    static let hotKeyID: UInt32 = 2

    var onPress: (() -> Void)?
    private var hotKey: EventHotKeyRef?

    func register() {
        guard hotKey == nil else { return }
        hotKey = HotKeys.register(keyCode: Self.keyCode(typing: "z") ?? UInt32(kVK_ANSI_Z), modifiers: UInt32(cmdKey),
                                  id: Self.hotKeyID, name: "⌘Z")
    }

    func unregister() {
        guard let hotKey else { return }
        UnregisterEventHotKey(hotKey)
        self.hotKey = nil
    }

    /// The virtual key code that types `character` without modifiers in the current keyboard layout.
    static func keyCode(typing character: String) -> UInt32? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return nil }
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout -> UInt32? in
            for code in 0..<UInt16(128) {
                var deadKeys: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
                if status == noErr, length == 1, String(utf16CodeUnits: chars, count: 1) == character { return UInt32(code) }
            }
            return nil
        }
    }
}

/// The one Carbon handler for Konvert's hot keys; it tells them apart by id.
@MainActor
enum HotKeys {
    private static var handler: EventHandlerRef?

    static func register(keyCode: UInt32, modifiers: UInt32, id: UInt32, name: String) -> EventHotKeyRef? {
        installHandler()
        var hotKey: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4B4E_5654), id: id) // "KNVT"
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKey)
        guard status == noErr else {
            Log.convert.error("couldn't register \(name, privacy: .public) (\(status))")
            return nil
        }
        return hotKey
    }

    private static func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Hot key events arrive on the main thread's event loop.
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let id = pressed.id
            MainActor.assumeIsolated {
                switch id {
                case UndoKey.hotKeyID: UndoKey.shared.onPress?()
                default: EscapeKey.shared.onPress?()
                }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}
