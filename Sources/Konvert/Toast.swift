import AppKit
import SwiftUI

enum ToastStyle {
    /// `info`: nothing went wrong and nothing was made ("already as small as it gets").
    case working, done, failed, info
}

/// Small status capsule near the bottom of the screen the cursor is on. Clickable without activating Konvert:
/// a running conversion cancels, a finished one shows its files in Finder, anything else goes away.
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
    private var hint: ToastHint?

    /// Updates the running toast with a percentage, at most once per percent.
    func progress(_ value: Double) {
        let percent = Int((value * 100).rounded(.down))
        guard percent != shownPercent, panel.isVisible, !workingText.isEmpty else { return }
        shownPercent = percent
        render("\(workingText) \(percent) %", style: .working)
    }

    /// - Parameter onClick: what a click does (cancel, reveal in Finder); without one a click just hides the toast.
    func show(_ text: String, style: ToastStyle, onClick: (() -> Void)? = nil) {
        workingText = style == .working ? text : ""
        shownPercent = -1
        action = onClick
        hint = onClick == nil ? nil : style == .working ? .cancel : style == .done ? .reveal : nil
        render(text, style: style)

        hideTask?.cancel()
        guard style != .working else { return }
        scheduleHide(after: style == .failed ? 5 : style == .info ? 4 : onClick == nil ? 2 : 4)
    }

    func hide() {
        hideTask?.cancel()
        action = nil
        workingText = ""
        panel.orderOut(nil)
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
        let host = NSHostingView(rootView: ToastView(text: text, style: style, hint: hint))
        let size = host.fittingSize
        clickView.setContent(host, size: size)
        clickView.onClick = { [weak self] in self?.clicked() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + 72, width: size.width, height: size.height),
                       display: true)
        panel.orderFrontRegardless()
    }
}

enum ToastHint {
    case cancel, reveal
}

/// Takes the clicks for the whole toast (the SwiftUI content only draws), including the first click into a panel of
/// an app that isn't active.
final class ToastClickView: NSView {
    var onClick: (() -> Void)?

    func setContent(_ content: NSView, size: NSSize) {
        subviews.forEach { $0.removeFromSuperview() }
        content.frame = NSRect(origin: .zero, size: size)
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

struct ToastView: View {
    let text: String
    let style: ToastStyle
    let hint: ToastHint?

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
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
                .frame(maxWidth: 420, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            switch hint {
            case .cancel:
                Text(Prefs.escapeCancels ? "Esc or click to cancel" : "Click to cancel")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            case .reveal:
                Image(systemName: "magnifyingglass.circle.fill").foregroundStyle(.secondary)
                    .help("Show in Finder")
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
        .padding(8)
    }
}
