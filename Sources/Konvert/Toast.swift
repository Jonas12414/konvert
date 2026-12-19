import AppKit
import SwiftUI

enum ToastStyle {
    /// `info`: nothing went wrong and nothing was made ("already as small as it gets").
    case working, done, failed, info
}

/// Small status capsule near the bottom of the screen the cursor is on. Clickable without activating Konvert:
/// a running conversion cancels, a finished one shows its files in Finder, anything else goes away. A finished one
/// can also offer Undo (its button, or ⌘Z while the toast is up).
@MainActor
final class ToastController {
    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = clickView
        return panel
    }()
    private let clickView = ToastClickView()
    private var hideTask: Task<Void, Never>?
    private var workingText = ""
    private var shownPercent = -1
    private var action: (() -> Void)?
    private var undoAction: (() -> Void)?
    private var undoKeyShown = true
    private var hint: ToastHint?
    /// The second line of a done toast: where the files went ("in Documents › KAS").
    private var detail: String?

    /// Updates the running toast with a percentage, at most once per percent.
    func progress(_ value: Double) {
        let percent = Int((value * 100).rounded(.down))
        guard percent != shownPercent, panel.isVisible, !workingText.isEmpty else { return }
        shownPercent = percent
        render("\(workingText) \(percent) %", style: .working)
    }

    /// - Parameters:
    ///   - onClick: what a click does (cancel, reveal in Finder); without one a click just hides the toast.
    ///   - onUndo: shows an Undo button, and ⌘Z does the same while the toast is up.
    ///   - undoShortcut: false for toasts nobody asked for (a folder rule ran): only the button, so ⌘Z keeps going to
    ///     the app in front.
    ///   - escapeCancels: false for a folder rule's run, which doesn't hold the Esc hot key: the hint says "Click".
    ///   - detail: a second, smaller line: where the files went (`OutputLocation`).
    func show(_ text: String, style: ToastStyle, onClick: (() -> Void)? = nil, onUndo: (() -> Void)? = nil,
              undoShortcut: Bool = true, escapeCancels: Bool = true, detail: String? = nil) {
        self.detail = style == .working ? nil : detail
        workingText = style == .working ? text : ""
        shownPercent = -1
        action = onClick
        undoAction = onUndo
        undoKeyShown = undoShortcut
        if onUndo != nil, undoShortcut {
            UndoKey.shared.onPress = { [weak self] in self?.undoPressed() }
            UndoKey.shared.register()
        } else {
            UndoKey.shared.unregister()
        }
        hint = onClick == nil ? nil : style == .working ? (escapeCancels ? .cancel : .clickToCancel)
            : style == .done ? .reveal : nil
        render(text, style: style)

        hideTask?.cancel()
        guard style != .working else { return }
        scheduleHide(after: style == .failed ? 5 : style == .info ? 4 : onUndo != nil ? 6 : onClick == nil ? 2 : 4)
    }

    func hide() {
        hideTask?.cancel()
        action = nil
        undoAction = nil
        UndoKey.shared.unregister()
        workingText = ""
        panel.orderOut(nil)
    }

    private func undoPressed() {
        let undo = undoAction
        hide()
        undo?()
    }

    /// Stays up while the cursor is on it, so there's time to click.
    private func scheduleHide(after seconds: Double) {
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            if NSMouseInRect(NSEvent.mouseLocation, self.panel.frame, false) {
                self.scheduleHide(after: 1)
            } else {
                self.hide()
            }
        }
    }

    private func clicked() {
        let action = action
        hide()
        action?()
    }

    private func render(_ text: String, style: ToastStyle) {
        let clickView = clickView
        let host = NSHostingView(rootView: ToastView(text: text, style: style, hint: hint, detail: detail,
                                                     showsUndo: undoAction != nil, showsUndoKey: undoKeyShown,
                                                     onUndoFrame: { [weak clickView] frame in clickView?.undoFrame = frame }))
        let size = host.fittingSize
        clickView.onClick = { [weak self] in self?.clicked() }
        clickView.onUndo = undoAction == nil ? nil : { [weak self] in self?.undoPressed() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        Self.place(host, size: size, in: clickView, window: panel,
                   at: NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 72))
        panel.orderFrontRegardless()
    }

    /// Puts the toast's content into the window at its size (`UISnapshot` checks it).
    static func place(_ content: NSView, size: NSSize, in clickView: ToastClickView, window: NSWindow, at origin: NSPoint) {
        clickView.setContent(content, size: size)
        window.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

enum ToastHint {
    /// "Esc or click to cancel" (just "Click to cancel" with Esc switched off).
    case cancel
    /// "Click to cancel": a folder rule's run, which doesn't take Esc from the app in front.
    case clickToCancel
    case reveal
}

/// Takes the clicks for the whole toast (the SwiftUI content only draws), including the first click into a panel of
/// an app that isn't active. A click on the Undo button (its frame comes from `ToastView`) undoes instead.
final class ToastClickView: NSView {
    var onClick: (() -> Void)?
    var onUndo: (() -> Void)?
    /// The Undo button in the content's coordinates (origin top left, like SwiftUI's).
    var undoFrame: CGRect?

    func setContent(_ content: NSView, size: NSSize) {
        undoFrame = nil
        subviews.forEach { $0.removeFromSuperview() }
        content.frame = NSRect(origin: .zero, size: size)
        addSubview(content)
    }

    /// The content always fills the view. Autoresizing added the window's change in size to the new content's own
    /// size, so a toast that grew ("Converting… 34 %" → a done one with Undo) was cut off on the right.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        subviews.forEach { $0.frame = bounds }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        let fromTop = CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
        if let onUndo, let undoFrame, undoFrame.insetBy(dx: -4, dy: -6).contains(fromTop) {
            onUndo()
        } else {
            onClick?()
        }
    }
}

private struct UndoFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}

struct ToastView: View {
    let text: String
    let style: ToastStyle
    let hint: ToastHint?
    /// A second, smaller line under the text ("in Documents › KAS").
    var detail: String? = nil
    var showsUndo = false
    /// "⌘Z" next to Undo, when the shortcut is live.
    var showsUndoKey = true
    /// Where the Undo button ended up, for `ToastClickView`'s hit test.
    var onUndoFrame: (@MainActor (CGRect) -> Void)?

    private static let space = "toast"

    var body: some View {
        HStack(spacing: 10) {
            switch style {
            case .working:
                ProgressView().controlSize(.small)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .info:
                Image(systemName: "info.circle.fill").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            switch hint {
            case .cancel, .clickToCancel:
                Text(hint == .cancel && Prefs.escapeCancels ? "Esc or click to cancel" : "Click to cancel")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            case .reveal:
                // The whole toast reveals; the button says so.
                Text("Show in Finder")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.12), in: Capsule())
            case nil:
                EmptyView()
            }
            if showsUndo {
                HStack(spacing: 5) {
                    Text("Undo").font(.system(size: 12, weight: .semibold))
                    if showsUndoKey {
                        Text("⌘Z").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.12), in: Capsule())
                .help("Move what this made to the Trash")
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: UndoFrameKey.self, value: proxy.frame(in: .named(Self.space)))
                })
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
        .padding(8)
        .coordinateSpace(.named(Self.space))
        .onPreferenceChange(UndoFrameKey.self) { frame in
            guard let frame else { return }
            MainActor.assumeIsolated { onUndoFrame?(frame) }
        }
    }
}
