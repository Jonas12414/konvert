import AppKit
import KonvertCore
import UniformTypeIdentifiers

/// Which wheel a drag asks for: ⇧ converts, ⇧⌥ shows the tools.
enum WheelMode: String {
    case formats, tools

    static var current: WheelMode { NSEvent.modifierFlags.contains(.option) ? .tools : .formats }
}

/// Watches system-wide mouse drags and fires once per drag when files are being
/// dragged with Shift held. Mouse monitors need no Accessibility permission.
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
        guard isEnabled, !firedForCurrentDrag,
              NSEvent.modifierFlags.contains(.shift),
              // A new drag session rewrites the drag pasteboard; same count = not a file drag.
              dragPasteboard.changeCount != changeCountAtMouseDown
        else { return }
        let mode = WheelMode.current
        let urls = dragPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else {
            firedForCurrentDrag = true
            let promised = FilePromise.contentTypes(on: dragPasteboard)
            guard !promised.isEmpty else {
                Log.drag.notice("shift-drag without file URLs (types: \(self.dragPasteboard.types?.map(\.rawValue) ?? [], privacy: .public); promised: \(FilePromise.promisedTypes(on: self.dragPasteboard), privacy: .public))")
                return
            }
            Log.drag.notice("shift-drag (\(mode.rawValue, privacy: .public)) with \(promised.count) promised file(s): \(promised.map(\.identifier).joined(separator: " "), privacy: .public)")
            onPromiseDrag?(promised, mode, NSEvent.mouseLocation)
            return
        }
        Log.drag.notice("shift-drag (\(mode.rawValue, privacy: .public)) with \(urls.count) file(s)")
        firedForCurrentDrag = true
        onFileDrag?(urls, mode, NSEvent.mouseLocation)
    }
}
