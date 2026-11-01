import KonvertCore
import SwiftUI

@main
struct KonvertApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // A new status item goes leftmost, which on a notched MacBook with a full menu bar is behind the notch:
        // macOS hides it and Konvert looks like it never opened. Until the icon is ⌘-dragged somewhere (AppKit then
        // saves the real position under this key), start it this many points from the right edge, right of any notch.
        UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position Item-0": 420.0])
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: appDelegate.model)
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.circle")
        }
        Settings {
            SettingsView(onHistoryOff: { [model = appDelegate.model] in model.clearHistory() }, rules: appDelegate.model.rules,
                         wheel: appDelegate.wheelSettings)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    /// Settings → Wheel; "Use my most-used" reads the model's history.
    lazy var wheelSettings = WheelSettingsModel.live(usage: { [model] in await model.wheelUsage() })
    private lazy var services = ServiceProvider(model: model)
    private let menuBarDrop = MenuBarDrop()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let folder = ProcessInfo.processInfo.environment["KONVERT_UI_SNAPSHOT"] {
            UISnapshot.render(into: URL(fileURLWithPath: folder, isDirectory: true))
            exit(0)
        }
        model.start()
        // What the installed ffmpeg encodes (WebM, AVIF, SDR MP4 slices), probed once in the background so the first
        // image or video wheel doesn't wait for it.
        FFmpegCapabilities.warmUp()
        // Ways in besides the gesture: Finder services (Info.plist NSServices) and drops on the menu-bar icon.
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        menuBarDrop.onDrop = { [weak model] urls, mode, iconFrame in
            model?.droppedOnMenuBarIcon(urls, mode: mode, iconFrame: iconFrame)
        }
        menuBarDrop.start()
        // T17u/T17w: the welcome on a first install (once per version family), What's new once after an update
        // (menu bar → Show Welcome Again… / About Konvert any time).
        HelpWindows.shared.showAtLaunch()
        // SwiftUI's app delegate keeps applicationShouldHandleReopen to itself, so the reopen event is taken here.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleReopen(_:withReplyEvent:)),
                                                     forEventClass: AEEventClass(kCoreEventClass),
                                                     andEventID: AEEventID(kAEReopenApplication))
    }

    /// Opening Konvert again (Finder, Spotlight, Launchpad) while it runs: a menu-bar app has no Dock icon or window,
    /// so without this nothing visible happens. Shows "How to use Konvert", or brings an open window forward.
    @objc private func handleReopen(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        let open = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }
        Log.app.info("reopen, \(open.count) window(s) open")
        if open.isEmpty {
            HelpWindows.shared.showCheatSheet()
        } else {
            NSApp.activate()
            open.first?.makeKeyAndOrderFront(nil)
        }
    }
}

struct MenuContent: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @AppStorage(Prefs.modifierKey) private var modifier = GestureModifier.shift.rawValue
    @AppStorage(Prefs.gestureEnabledKey) private var gestureEnabled = true
    @AppStorage(Prefs.servicesEnabledKey) private var servicesEnabled = true
    @AppStorage(Prefs.menuBarDropEnabledKey) private var menuBarDropEnabled = true
    @AppStorage(Prefs.historyEnabledKey) private var historyEnabled = true

    private var gesture: GestureModifier { GestureModifier(rawValue: modifier) ?? .shift }

    var body: some View {
        Toggle("Enabled", isOn: $model.isEnabled)
        if gestureEnabled {
            Text("Hold \(gesture.title) while dragging files")
            Text("Hold \(gesture.toolsTitle) for tools")
        }
        if servicesEnabled {
            Text("Or right-click files → Services → Convert with Konvert…")
        }
        if menuBarDropEnabled {
            Text("Or drop files on this icon (⌥ for tools)")
        }
        if model.runningJobs > 0 {
            Button("Cancel running conversion") { model.cancelAll() }
        }
        Divider()
        if !model.rules.rules.isEmpty {
            // "Rules: 2 active · Pause all" / "Rules paused · Resume" (T17o; no line until a rule exists).
            Button(model.rules.menuTitle) { model.rules.togglePause() }
            Divider()
        }
        if historyEnabled, !model.runs.isEmpty {
            // "IMG_2041.HEIC → JPG · 2 min ago" ▸ Reveal in Finder / Undo / Retry (failed runs show their error).
            Menu(RecentMenu.title) {
                ForEach(model.runs.prefix(RecentMenu.maxRuns)) { run in
                    Menu(run.menuTitle(now: model.clock)) {
                        if let detail = RecentMenu.detail(for: run) {
                            Text(detail)
                        }
                        ForEach(RecentMenu.actions(for: run), id: \.self) { action in
                            Button(action.rawValue) { model.perform(action, on: run) }
                                .disabled(!RecentMenu.isEnabled(action, for: run))
                        }
                    }
                }
                Divider()
                Button(RecentMenu.clear) { model.clearHistory() }
            }
            Divider()
        }
        // T17u: the cheat sheet (from the catalogs) and the first-run welcome.
        Button("How to use Konvert…") { HelpWindows.shared.showCheatSheet() }
        Button("Show Welcome Again…") { HelpWindows.shared.showWelcome() }
        Button("About Konvert") { HelpWindows.shared.showAbout() }
        Divider()
        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
        Button("Quit Konvert") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
