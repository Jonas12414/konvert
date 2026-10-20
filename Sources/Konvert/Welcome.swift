import AppKit
import ApplicationServices
import IOKit.hid
import KonvertCore
import SwiftUI
import UniformTypeIdentifiers

// T17u: the first-run welcome (three pages: the gesture, other ways in, make it yours), the permission check and the
// windows behind the menu's "How to use Konvert…" and "Show Welcome Again…".

/// The real permission answers: preflight only, never a prompt. With `GesturePermissions.required` empty (today) it
/// isn't called at all.
struct SystemPermissionProbe: PermissionProbe {
    func access(to permission: PrivacyPermission) -> PermissionAccess {
        switch permission {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .inputMonitoring:
            let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
            if access == kIOHIDAccessTypeGranted { return .granted }
            if access == kIOHIDAccessTypeDenied { return .denied }
            return .notDetermined
        }
    }

    /// What the welcome and Settings → General show.
    static var gestureState: PermissionState { GesturePermissions.state(probe: SystemPermissionProbe()) }
}

// MARK: gesture demo

/// The welcome's animated demo, drawn with the real `WheelView`: hold ⇧ and drag a photo → the wheel opens → JPG
/// arms → the JPG lands next to the original; then ⇧⌥ for the tools.
@MainActor
enum GestureDemo {
    enum Step: Int, CaseIterable {
        case drag, wheel, armed, dropped, tools

        var next: Step { Step(rawValue: rawValue + 1) ?? .drag }
    }

    /// The wheels as images, rendered once per window.
    struct Frames {
        var formats: NSImage
        var formatsArmed: NSImage
        var tools: NSImage
        var click: NSImage
        /// Drawn wheel diameter / image side, to scale the images to a drawn size.
        var drawnFraction: CGFloat
        var toolsDrawnFraction: CGFloat
        var clickDrawnFraction: CGFloat
        var armedLabel: String
        var toolLabel: String
        /// Where the armed slices' labels sit, as a fraction of the drawn radius (x right, y up).
        var armedOffset: CGPoint
        var toolOffset: CGPoint
    }

    /// - Parameter filter: Settings → Wheel (the app passes the user's; the snapshot the defaults).
    static func frames(filter: WheelFilter) -> Frames {
        let engine = ConversionEngine.shared
        let formats = filter.formats(engine.formats(for: .heic) + engine.packFormats(forTypes: [.heic]), for: [.heic])
        let labels = formats.items.map(\.name)
        let tools = filter.tools(ToolRegistry.shared.tools(forTypes: [.heic]), for: [.heic])
        let toolLabels = tools.items.map(\.name)
        let armed = labels.firstIndex(of: "JPG") ?? 0
        let tool = toolLabels.firstIndex(of: "Compress") ?? 0
        let layout = WheelLayout(sliceCount: labels.count, pinned: formats.pinned)
        let toolLayout = WheelLayout(sliceCount: toolLabels.count, pinned: tools.pinned)
        let clickLabels = Array(labels.prefix(WheelLayout.maxSingleRing))
        let clickLayout = WheelLayout(sliceCount: clickLabels.count)
        func offset(_ layout: WheelLayout, _ index: Int) -> CGPoint {
            guard layout.sliceCount > 0 else { return .zero }
            let point = layout.labelCenter(of: index)
            return CGPoint(x: point.x / layout.outerRadius, y: point.y / layout.outerRadius)
        }
        return Frames(
            formats: image(labels, pinned: formats.pinned, caption: "1 file", armed: nil),
            formatsArmed: image(labels, pinned: formats.pinned, caption: "1 file", armed: armed),
            tools: image(toolLabels, pinned: tools.pinned, caption: "Tools · 1 file", armed: tool),
            click: image(clickLabels, pinned: 0, caption: "1 file", armed: nil, clickMode: true),
            drawnFraction: layout.outerRadius * 2 / layout.diameter,
            toolsDrawnFraction: toolLayout.outerRadius * 2 / toolLayout.diameter,
            clickDrawnFraction: clickLayout.outerRadius * 2 / clickLayout.diameter,
            armedLabel: labels.indices.contains(armed) ? labels[armed] : "",
            toolLabel: toolLabels.indices.contains(tool) ? toolLabels[tool] : "",
            armedOffset: offset(layout, armed),
            toolOffset: offset(toolLayout, tool))
    }

    private static func image(_ labels: [String], pinned: Int, caption: String, armed: Int?, clickMode: Bool = false) -> NSImage {
        let side = WheelLayout(sliceCount: labels.count, pinned: pinned).diameter
        let view = WheelView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        view.appearance = NSAppearance(named: .darkAqua)
        view.configure(labels: labels, caption: caption, clickMode: clickMode, pinned: pinned)
        if clickMode {
            view.simulateClickMode(hovering: 0)
        } else {
            view.simulateHover(armed)
        }
        let image = NSImage(size: view.bounds.size)
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }
}

/// A key cap, lit while "held".
private struct KeyCap: View {
    let symbol: String
    let held: Bool

    var body: some View {
        Text(symbol)
            .font(.system(size: 15, weight: .semibold))
            .frame(minWidth: 30, minHeight: 26)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(held ? Color.accentColor : Color.secondary.opacity(0.18)))
            .foregroundStyle(held ? Color.white : Color.secondary)
    }
}

struct GestureDemoView: View {
    let frames: GestureDemo.Frames
    let gesture: GestureModifier
    var animates = true
    @State private var step: GestureDemo.Step

    private let size = CGSize(width: 500, height: 236)
    private let wheelCenter = CGPoint(x: 330, y: 118)
    private let drawnDiameter: CGFloat = 214

    init(frames: GestureDemo.Frames, gesture: GestureModifier, animates: Bool = true, step: GestureDemo.Step = .drag) {
        self.frames = frames
        self.gesture = gesture
        self.animates = animates
        _step = State(initialValue: step)
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1))
                file(.heic, "IMG_2041.HEIC", at: CGPoint(x: 80, y: step == .dropped ? 78 : 118))
                if step == .dropped {
                    file(.jpeg, "IMG_2041.jpg", at: CGPoint(x: 80, y: 168))
                    toast.position(x: 320, y: 118)
                }
                if let wheel {
                    Image(nsImage: wheel.image)
                        .resizable()
                        .frame(width: drawnDiameter / wheel.fraction, height: drawnDiameter / wheel.fraction)
                        .position(wheelCenter)
                }
                if step != .dropped { cursor }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 6) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in KeyCap(symbol: key.symbol, held: key.held) }
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
                Spacer(minLength: 0)
            }
            .frame(width: size.width)
        }
        .task(id: animates) {
            guard animates else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(step == .armed || step == .tools ? 2.2 : 1.6))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.25)) { step = step.next }
            }
        }
    }

    private var wheel: (image: NSImage, fraction: CGFloat)? {
        switch step {
        case .drag, .dropped: nil
        case .wheel: (frames.formats, frames.drawnFraction)
        case .armed: (frames.formatsArmed, frames.drawnFraction)
        case .tools: (frames.tools, frames.toolsDrawnFraction)
        }
    }

    /// The cursor and the dragged file: halfway at first, then at the wheel's centre, then on the armed slice.
    private var cursor: some View {
        let radius = drawnDiameter / 2
        let point: CGPoint = switch step {
        case .drag: CGPoint(x: 200, y: 112)
        case .wheel, .dropped: wheelCenter
        // On the slice, just right of and below its label, so the label stays readable.
        case .armed: CGPoint(x: wheelCenter.x + frames.armedOffset.x * radius + 12,
                             y: wheelCenter.y - frames.armedOffset.y * radius + 7)
        case .tools: CGPoint(x: wheelCenter.x + frames.toolOffset.x * radius + 12,
                             y: wheelCenter.y - frames.toolOffset.y * radius + 7)
        }
        return ZStack(alignment: .topLeading) {
            Image(nsImage: NSWorkspace.shared.icon(for: .heic))
                .resizable()
                .frame(width: 26, height: 26)
                .opacity(0.75)
                .offset(x: 0, y: 17)
            Image(systemName: "cursorarrow")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.primary)
                .shadow(color: .white.opacity(0.8), radius: 1)
        }
        .frame(width: 44, height: 44, alignment: .topLeading)
        .position(x: point.x + 18, y: point.y + 18)
    }

    private func file(_ type: UTType, _ name: String, at point: CGPoint) -> some View {
        VStack(spacing: 2) {
            Image(nsImage: NSWorkspace.shared.icon(for: type))
                .resizable()
                .frame(width: 52, height: 52)
            Text(name).font(.caption2)
        }
        .position(point)
    }

    private var toast: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text("IMG_2041.jpg · 2.4 MB").font(.callout.weight(.medium))
            Text("Undo").font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Capsule().fill(Color(white: 0.12).opacity(0.94)))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var keys: [(symbol: String, held: Bool)] {
        let held = step != .dropped
        var keys = gesture.symbol.map { (symbol: String($0), held: held) }
        keys.append((symbol: "⌥", held: step == .tools))
        return keys
    }

    private var caption: String {
        switch step {
        case .drag: "Hold \(gesture.symbol) and drag a file"
        case .wheel: "The wheel opens at the cursor"
        case .armed: "Rest on \(frames.armedLabel) for a moment, then let go"
        case .dropped: "The JPG lands next to the original"
        case .tools: "Hold \(gesture.symbol)⌥ instead for the tools (\(frames.toolLabel), …)"
        }
    }
}

// MARK: permission status

/// The welcome's and Settings' permission line: a quiet check mark when nothing is needed, else what's missing and a
/// button that only opens the System Settings pane (no prompt, ever).
struct PermissionStatusView: View {
    let state: PermissionState
    var compact = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: state.isMissing ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                .font(compact ? .body : .title3)
                .foregroundStyle(state.isMissing ? Color.orange : Color.green)
            VStack(alignment: .leading, spacing: 4) {
                Text(state.headline).font(compact ? .body : .headline)
                Text(state.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let pane = state.paneToOpen {
                    Button("Open System Settings…") { NSWorkspace.shared.open(pane) }
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: welcome

enum WelcomePage: Int, CaseIterable {
    case gesture, waysIn, makeItYours
}

struct WelcomeView: View {
    let frames: GestureDemo.Frames
    let gesture: GestureModifier
    let permissions: PermissionState
    var animates = true
    var demoStep: GestureDemo.Step = .drag
    var onOpenCheatSheet: () -> Void = {}
    var onClose: () -> Void = {}
    @State var page: WelcomePage = .gesture
    @Environment(\.openSettings) private var openSettings

    private let width: CGFloat = 560

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            content
                .frame(maxWidth: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
            tryIt
            Divider()
            buttons
        }
        .padding(24)
        .frame(width: width, height: 650, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .gesture:
            header("Hold \(gesture.symbol) while you drag", "Konvert lives in the menu bar. Drag any file with \(gesture.symbol) held "
                   + "and a wheel of formats opens at the cursor; drop on one and the converted file lands next to the original.")
            GestureDemoView(frames: frames, gesture: gesture, animates: animates, step: demoStep)
            PermissionStatusView(state: permissions)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        case .waysIn:
            header("Other ways in", "No drag needed: both of these open the same wheel for clicking.")
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    servicesMenu
                    menuBarDrop
                }
                VStack(spacing: 6) {
                    // The image includes the hit margin, where the click wheel draws its "Click a slice…" pill.
                    Image(nsImage: frames.click)
                        .resizable()
                        .frame(width: 168 / frames.clickDrawnFraction, height: 168 / frames.clickDrawnFraction)
                    Text("Click a slice, or use the arrow keys and Return, or type its number. Esc closes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(width: 190)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .makeItYours:
            header("Make it yours", "Everything below is optional and off the beaten path until you want it.")
            VStack(alignment: .leading, spacing: 14) {
                feature("circle.circle", "Your own wheels", "Settings → Wheel: per kind of file, drag slices into your order, "
                        + "untick what you never use, ★ pin favourites to the inner ring, or “Use my most-used”.")
                feature("folder.badge.gearshape", "Folder rules", "Settings → Rules: pick a folder and new files in it convert "
                        + "by themselves (say HEIC downloads → JPG). None until you add one; Pause all sits in the menu bar.")
                feature("arrow.uturn.backward.circle", "Undo and Recent", "Every done toast has Undo (⌘Z while it's up): "
                        + "what Konvert made goes to the Trash. Menu bar → Recent lists the last 10 runs with Reveal, Undo and Retry.")
                feature("questionmark.circle", "How to use Konvert…", "In the menu bar: every format and tool per kind of file, "
                        + "and the keys of the click wheel, Trim… and Rename….")
            }
            HStack {
                Button("Open Settings…") {
                    NSApp.activate()
                    openSettings()
                }
                Button("How to use Konvert…", action: onOpenCheatSheet)
            }
        }
    }

    private var tryIt: some View {
        let text: String = switch page {
        case .gesture: "Try it: hold \(gesture.symbol) and drag a photo out of a Finder window a little way. Let go over a slice, "
            + "or over the middle to cancel."
        case .waysIn: "Try it: drag a file onto Konvert's icon in the menu bar, then press 1. Or right-click a file in Finder."
        case .makeItYours: "Try it: open Settings → Wheel and pin your favourite format; the preview shows the wheel you'll get."
        }
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "hand.point.right.fill").foregroundStyle(Color.accentColor)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
    }

    private var buttons: some View {
        HStack {
            if page != .makeItYours {
                Button("Skip", action: onClose)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(WelcomePage.allCases, id: \.self) { dot in
                    Circle().fill(dot == page ? Color.accentColor : Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
                }
            }
            Spacer()
            if let previous = WelcomePage(rawValue: page.rawValue - 1) {
                Button("Back") { page = previous }
            }
            if let next = WelcomePage(rawValue: page.rawValue + 1) {
                Button("Next") { page = next }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func header(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title.bold())
            Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Finder's context menu, from the real service titles.
    private var servicesMenu: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Right-click files in Finder", systemImage: "cursorarrow.click.2").font(.headline)
            Text("Services (on some macOS versions Quick Actions), at the bottom of the menu:")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(KonvertService.allCases.enumerated()), id: \.offset) { index, service in
                    Text(service.menuTitle)
                        .font(.callout)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 4).fill(index == 0 ? Color.accentColor : .clear))
                        .foregroundStyle(index == 0 ? Color.white : Color.primary)
                }
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
        }
    }

    private var menuBarDrop: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Drop files on the menu-bar icon", systemImage: "menubar.arrow.down.rectangle").font(.headline)
            HStack(spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "wifi")
                    Image(systemName: "arrow.triangle.2.circlepath.circle")
                        .padding(3)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.3)))
                    Image(systemName: "battery.75percent")
                }
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
                Image(nsImage: NSWorkspace.shared.icon(for: .pdf)).resizable().frame(width: 28, height: 28)
            }
            Text("The wheel opens just below the icon. Hold ⌥ while dropping for the tools.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: windows

/// The welcome and the "How to use Konvert" windows, opened from the menu, Settings and the first launch.
@MainActor
final class HelpWindows: NSObject, NSWindowDelegate {
    static let shared = HelpWindows()

    private var welcome: NSWindow?
    private var cheatSheet: NSWindow?

    static var appVersion: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    /// At launch: once per version family (`WelcomeGate`).
    func showWelcomeIfFirstRun() {
        guard WelcomeGate.shouldShow(in: .standard, version: Self.appVersion) else { return }
        showWelcome()
    }

    func showWelcome() {
        // Seen as soon as it opens: a Quit halfway through doesn't bring it back at the next launch.
        WelcomeGate.markSeen(in: .standard, version: Self.appVersion)
        let view = WelcomeView(frames: GestureDemo.frames(filter: Prefs.wheelFilter), gesture: Prefs.gestureModifier,
                               permissions: SystemPermissionProbe.gestureState,
                               onOpenCheatSheet: { [weak self] in self?.showCheatSheet() },
                               onClose: { [weak self] in self?.welcome?.close() })
        welcome = present(view, title: "Welcome to Konvert", replacing: welcome)
    }

    func showCheatSheet() {
        let sheet = CheatSheet.make(gesture: Prefs.gestureModifier)
        cheatSheet = present(CheatSheetView(sheet: sheet), title: "How to use Konvert", replacing: cheatSheet,
                             resizable: true)
    }

    private func present(_ view: some View, title: String, replacing old: NSWindow?, resizable: Bool = false) -> NSWindow {
        old?.delegate = nil
        old?.close()
        let host = NSHostingView(rootView: view)
        var style: NSWindow.StyleMask = [.titled, .closable]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: style,
                              backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.delegate = self
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        window.delegate = nil
        if window === welcome { welcome = nil }
        if window === cheatSheet { cheatSheet = nil }
        // Stops the demo's animation task and frees the wheel images.
        DispatchQueue.main.async { window.contentView = nil }
        // A menu-bar app: with no other window of its own up, hand the keys back to the app in front before.
        let others = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && $0 !== window }
        if others.isEmpty { NSApp.deactivate() }
    }
}
