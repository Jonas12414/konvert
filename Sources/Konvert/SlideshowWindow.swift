import AppKit
import KonvertCore
import SwiftUI

/// The Slideshow… window's state (T17x): the selection in show order and the settings the controls edit. Making the show
/// is a job like any tool's (toast with progress and Cancel, history, Undo); the window only picks the `SlideshowSpec`.
@MainActor
@Observable
final class SlideshowSession {
    let urls: [URL]
    var spec: SlideshowSpec
    @ObservationIgnored var onMake: ((SlideshowSpec) -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?

    init(urls: [URL], spec: SlideshowSpec) {
        self.urls = urls
        self.spec = spec
    }

    var photos: Int { urls.filter { if case .image = ToolInput.of($0) { true } else { false } }.count }
    var clips: Int { urls.count - photos }

    /// "<first> (slideshow).mp4" for the current order and output.
    var outputName: String {
        let tool = SlideshowTool(spec)
        let first = tool.ordered(urls).first?.deletingPathExtension().lastPathComponent ?? "Slideshow"
        return first + tool.nameSuffix + "." + spec.output.fileExtension
    }

    /// "12 photos · 2 clips · about 0:36 + clips".
    var summary: String {
        var parts: [String] = []
        if photos > 0 { parts.append(photos == 1 ? "1 photo" : "\(photos) photos") }
        if clips > 0 { parts.append(clips == 1 ? "1 clip" : "\(clips) clips") }
        if photos > 0 {
            let seconds = Int(spec.estimatedPhotoSeconds(photos: photos, clips: clips).rounded())
            parts.append(String(format: "about %d:%02d", seconds / 60, seconds % 60) + (clips > 0 ? " + clips" : ""))
        }
        return parts.joined(separator: " · ")
    }

    func make() { onMake?(spec) }
}

/// One titled window at a time, like Rename…: Return makes the show, Esc cancels.
@MainActor
final class SlideshowWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var session: SlideshowSession?

    var isOpen: Bool { window != nil }

    /// Opens the window for `urls`; `onMake` gets the chosen settings after the window closed.
    func show(_ urls: [URL], spec: SlideshowSpec, onMake: @escaping (SlideshowSpec) -> Void) {
        close()
        let session = SlideshowSession(urls: urls, spec: spec)
        session.onMake = { [weak self] spec in
            self?.close()
            onMake(spec)
        }
        session.onCancel = { [weak self] in self?.close() }
        self.session = session

        let host = NSHostingView(rootView: SlideshowView(session: session))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "Slideshow of \(urls.count) Items"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.delegate = self
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// - Parameter closingWindow: false when the window is already closing (its close button, ⌘W).
    func close(closingWindow: Bool = true) {
        session = nil
        guard let window else { return }
        self.window = nil
        window.delegate = nil
        if closingWindow { window.close() }
        // A menu-bar app: with no other window of its own up, hand the keys back to the app in front before.
        let others = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && $0 !== window }
        if others.isEmpty { NSApp.deactivate() }
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        close(closingWindow: false)
    }
}

struct SlideshowView: View {
    @Bindable var session: SlideshowSession

    static let width: CGFloat = 420

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Picker("Order", selection: $session.spec.order) {
                    Text("Capture date").tag(SlideshowSpec.Order.captureDate)
                    Text("Name").tag(SlideshowSpec.Order.name)
                }
                Picker("Each photo", selection: $session.spec.seconds) {
                    ForEach(SlideshowSpec.secondsChoices, id: \.self) { seconds in
                        Text("\(Int(seconds)) s").tag(seconds)
                    }
                }
                Picker("Transition", selection: $session.spec.transition) {
                    Text("Cut").tag(SlideshowSpec.Transition.cut)
                    Text("Crossfade").tag(SlideshowSpec.Transition.crossfade)
                }
                Toggle("Ken Burns pan and zoom", isOn: $session.spec.kenBurns)
                Picker("Size", selection: $session.spec.size) {
                    Text("1080p").tag(SlideshowSpec.Size.hd1080)
                    Text("720p").tag(SlideshowSpec.Size.hd720)
                    Text("Square").tag(SlideshowSpec.Size.square)
                }
                Picker("Output", selection: $session.spec.output) {
                    Text("MP4").tag(SlideshowSpec.Output.mp4)
                    Text("GIF").tag(SlideshowSpec.Output.gif)
                }
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.summary)
                Text(session.outputName)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.callout)
            HStack {
                Spacer()
                Button("Cancel") { session.onCancel?() }
                    .keyboardShortcut(.cancelAction)
                Button("Make Slideshow") { session.make() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: Self.width)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
