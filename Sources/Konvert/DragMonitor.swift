import AppKit
import KonvertCore
import UniformTypeIdentifiers

/// Watches system-wide mouse drags and fires once per drag when files are being dragged with the gesture's keys
/// held (⇧ or ⇧⌃, Settings; plus ⌥ for the tools). Mouse monitors need no Accessibility permission, and neither do
/// the drag pasteboard or `NSEvent.modifierFlags`: `GesturePermissions.required` is empty (T17u). A key-event global
/// monitor or an event tap here would need Accessibility / Input Monitoring: add it there, and the welcome and
/// Settings → General explain it with a button that opens the pane.
/// `isEnabled` is the menu's Enabled toggle; Settings → Ways in can switch the gesture off for good.
@MainActor
final class DragMonitor {
    var isEnabled = true
    var onFileDrag: (([URL], WheelMode, NSPoint) -> Void)?
    /// Photos, Mail and Safari drag file promises: only the promised types are known until the drop.
    var onPromiseDrag: (([UTType], WheelMode, NSPoint) -> Void)?

    private let dragPasteboard = NSPasteboard(name: .drag)
    private var monitors: [Any] = []
    private var changeCountAtMouseDown = 0
    private var firedForCurrentDrag = false

    func start() {
        guard monitors.isEmpty else { return }
        let handlers: [(NSEvent.EventTypeMask, (NSEvent) -> Void)] = [
            (.leftMouseDown, { [weak self] _ in self?.mouseDown() }),
            (.leftMouseDragged, { [weak self] _ in self?.mouseDragged() }),
        ]
        for (mask, handler) in handlers {
            if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) {
                monitors.append(monitor)
            }
        }
    }

    private func mouseDown() {
        changeCountAtMouseDown = dragPasteboard.changeCount
        firedForCurrentDrag = false
    }

    private func mouseDragged() {
        guard isEnabled, Prefs.gestureEnabled, !firedForCurrentDrag,
              let mode = Prefs.gestureModifier.mode(for: ModifierKeys(NSEvent.modifierFlags)),
              // A new drag session rewrites the drag pasteboard; same count = not a file drag.
              dragPasteboard.changeCount != changeCountAtMouseDown
        else { return }
        let urls = dragPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else {
            firedForCurrentDrag = true
            let promised = FilePromise.contentTypes(on: dragPasteboard)
            guard !promised.isEmpty else {
                Log.drag.notice("gesture drag without file URLs (types: \(self.dragPasteboard.types?.map(\.rawValue) ?? [], privacy: .public); promised: \(FilePromise.promisedTypes(on: self.dragPasteboard), privacy: .public))")
                return
            }
            Log.drag.notice("gesture drag (\(mode.rawValue, privacy: .public)) with \(promised.count) promised file(s): \(promised.map(\.identifier).joined(separator: " "), privacy: .public)")
            onPromiseDrag?(promised, mode, NSEvent.mouseLocation)
            return
        }
        Log.drag.notice("gesture drag (\(mode.rawValue, privacy: .public)) with \(urls.count) file(s)")
        firedForCurrentDrag = true
        onFileDrag?(urls, mode, NSEvent.mouseLocation)
    }
}
