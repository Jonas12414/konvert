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

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let folder = ProcessInfo.processInfo.environment["KONVERT_UI_SNAPSHOT"] {
            UISnapshot.render(into: URL(fileURLWithPath: folder, isDirectory: true))
            exit(0)
        }
        model.start()
    }
}

struct MenuContent: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @AppStorage(Prefs.modifierKey) private var modifier = GestureModifier.shift.rawValue

    private var gesture: GestureModifier { GestureModifier(rawValue: modifier) ?? .shift }

    var body: some View {
        Toggle("Enabled", isOn: $model.isEnabled)
        Text("Hold \(gesture.title) while dragging files")
        Text("Hold \(gesture.toolsTitle) for tools")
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
