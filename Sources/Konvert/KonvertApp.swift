import KonvertCore
import SwiftUI

@main
struct KonvertApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: appDelegate.model)
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.circle")
        }
        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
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
    }
}

struct MenuContent: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @AppStorage(Prefs.modifierKey) private var modifier = GestureModifier.shift.rawValue
    @AppStorage(Prefs.gestureEnabledKey) private var gestureEnabled = true
    @AppStorage(Prefs.servicesEnabledKey) private var servicesEnabled = true
    @AppStorage(Prefs.menuBarDropEnabledKey) private var menuBarDropEnabled = true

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
        if !model.recent.isEmpty {
            Section("Recent") {
                ForEach(model.recent.prefix(8)) { item in
                    Button(item.title) {
                        NSWorkspace.shared.activateFileViewerSelecting([item.output])
                    }
                }
            }
            Divider()
        }
        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
        Button("Quit Konvert") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
