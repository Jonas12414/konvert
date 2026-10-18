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
        model.start()
    }
}

struct MenuContent: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Toggle("Enabled", isOn: $model.isEnabled)
        Text("Hold ⇧ Shift while dragging files")
        Divider()
        if !model.recent.isEmpty {
            Section("Recent") {
                ForEach(model.recent.prefix(8)) { item in
                    Button(item.output.lastPathComponent) {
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
