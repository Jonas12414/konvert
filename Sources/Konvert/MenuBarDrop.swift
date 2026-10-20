import AppKit
import KonvertCore

/// Files dropped on the menu-bar icon open the click wheel just below it: a way in that doesn't depend on the global
/// ⇧-drag gesture. No modifier needed; ⌥ held at the drop opens the tools wheel. File URLs only: the files Photos,
/// Mail and Safari promise are handed over only during a drop on the wheel itself, so those need the gesture.
///
/// SwiftUI's `MenuBarExtra` doesn't expose its `NSStatusItem`. This finds the status bar window holding the
/// `NSStatusBarButton`, registers that window for file drags and becomes its delegate: a window passes the drag
/// destination messages to its delegate ("either a window object or its delegate may implement these methods;
/// the delegate's implementation takes precedence", `NSDraggingDestination`). A delegate the window already had
/// keeps getting every other message.
@MainActor
final class MenuBarDrop: NSObject, NSWindowDelegate, NSDraggingDestination {
    /// The dropped files, the wheel they asked for, and the icon's frame on screen.
    var onDrop: (([URL], WheelMode, NSRect) -> Void)?

    private weak var window: NSWindow?
    private weak var button: NSStatusBarButton?
    /// The status bar window's delegate before us, if it had one. Read from AppKit's message forwarding, which can
    /// ask from any context; it is only written on the main thread before we become the delegate.
    nonisolated(unsafe) private weak var forwardee: AnyObject?
    private var recheck: Timer?
    private var reportedMissing = false

    /// Hooks into the status item, which appears shortly after launch, and checks again every few seconds: the
    /// menu bar can be rebuilt (screens change, the icon is hidden and shown) and SwiftUI could set its own delegate.
    /// A check that finds everything in place does nothing.
    func start() {
        attach()
        recheck = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.attach() }
        }
    }

    private func attach() {
        guard let (window, button) = Self.statusItem() else {
            if !reportedMissing {
                reportedMissing = true
                Log.drag.error("menu-bar icon not found yet: dropping files on it doesn't work until it is")
            }
            return
        }
        let changed = self.window !== window || window.delegate !== self
        if window.delegate !== self {
            forwardee = window.delegate
            window.delegate = self
        }
        if changed {
            window.registerForDraggedTypes([.fileURL])
            Log.drag.notice("menu-bar icon takes dropped files (window delegate before: \(self.forwardee.map { String(describing: type(of: $0)) } ?? "none", privacy: .public))")
        }
        self.window = window
        self.button = button
    }

    /// The window and button of Konvert's status item: the one window whose content holds an `NSStatusBarButton`.
    static func statusItem() -> (NSWindow, NSStatusBarButton)? {
        for window in NSApp.windows {
            if let content = window.contentView, let button = statusBarButton(in: content) {
                return (window, button)
            }
        }
        return nil
    }

    private static func statusBarButton(in view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        for subview in view.subviews {
            if let button = statusBarButton(in: subview) { return button }
        }
        return nil
    }

    // MARK: drag destination

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }
    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }

    func draggingExited(_ sender: (any NSDraggingInfo)?) {
        button?.highlight(false)
    }

    func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        Prefs.menuBarDropEnabled && carriesFiles(sender)
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        button?.highlight(false)
        let urls = ServicePasteboard.fileURLs(on: sender.draggingPasteboard)
        guard Prefs.menuBarDropEnabled, !urls.isEmpty, let button, let window = button.window else { return false }
        let iconFrame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let mode: WheelMode = NSEvent.modifierFlags.contains(.option) ? .tools : .formats
        Log.drag.notice("\(urls.count) file(s) dropped on the menu-bar icon (\(mode.rawValue, privacy: .public))")
        // After the drop returns, so Finder ends its drag before the wheel takes the keys.
        DispatchQueue.main.async { [weak self] in self?.onDrop?(urls, mode, iconFrame) }
        return true
    }

    func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        button?.highlight(false)
    }

    /// Copy: the files stay where they are. Nothing for promises, text or a switched-off entry point.
    private func operation(for sender: any NSDraggingInfo) -> NSDragOperation {
        guard Prefs.menuBarDropEnabled, carriesFiles(sender) else {
            button?.highlight(false)
            return []
        }
        button?.highlight(true)
        return .copy
    }

    /// Cheap enough for every mouse move of the drag; the drop itself reads and checks the files.
    private func carriesFiles(_ sender: any NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    // MARK: forwarding to the window's previous delegate

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || forwardee?.responds(to: selector) == true
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        if let forwardee, forwardee.responds(to: selector) { return forwardee }
        return super.forwardingTarget(for: selector)
    }
}
