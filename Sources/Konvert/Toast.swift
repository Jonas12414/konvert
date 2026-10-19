import AppKit
import SwiftUI

enum ToastStyle {
    /// `info`: nothing went wrong and nothing was made ("already as small as it gets").
    case working, done, failed, info
}

/// Small status capsule near the bottom of the screen the cursor is on.
@MainActor
final class ToastController {
    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }()
    private var hideTask: Task<Void, Never>?
    private var workingText = ""
    private var shownPercent = -1

    /// Updates the running toast with a percentage, at most once per percent.
    func progress(_ value: Double) {
        let percent = Int((value * 100).rounded(.down))
        guard percent != shownPercent, panel.isVisible, !workingText.isEmpty else { return }
        shownPercent = percent
        render("\(workingText) \(percent) %", style: .working)
    }

    func show(_ text: String, style: ToastStyle) {
        workingText = style == .working ? text : ""
        shownPercent = -1
        render(text, style: style)

        hideTask?.cancel()
        guard style != .working else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(style == .failed ? 5 : style == .info ? 4 : 2))
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }

    private func render(_ text: String, style: ToastStyle) {
        let host = NSHostingView(rootView: ToastView(text: text, style: style))
        panel.contentView = host
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + 72, width: size.width, height: size.height),
                       display: true)
        panel.orderFrontRegardless()
    }
}

struct ToastView: View {
    let text: String
    let style: ToastStyle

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
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
        .padding(8)
    }
}
