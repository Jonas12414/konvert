import KonvertCore
import ServiceManagement
import SwiftUI

enum Prefs {
    static let qualityKey = "quality"
    static let playSoundKey = "playSound"
    static let revealKey = "revealInFinder"

    static var quality: Double { UserDefaults.standard.object(forKey: qualityKey) as? Double ?? 0.85 }
    static var playSound: Bool { UserDefaults.standard.object(forKey: playSoundKey) as? Bool ?? true }
    static var revealInFinder: Bool { UserDefaults.standard.bool(forKey: revealKey) }
}

struct SettingsView: View {
    @AppStorage(Prefs.qualityKey) private var quality = 0.85
    @AppStorage(Prefs.playSoundKey) private var playSound = true
    @AppStorage(Prefs.revealKey) private var revealInFinder = false
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var libreOfficeInstalled = OfficeConverter.isInstalled

    var body: some View {
        Form {
            Section("Gesture") {
                LabeledContent("Convert", value: "Hold ⇧ Shift while dragging files")
                LabeledContent("Tools", value: "Hold ⇧⌥ Shift-Option while dragging files")
            }
            Section("App") {
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, enabled in setOpenAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Output") {
                LabeledContent("Quality (JPG, HEIC, WebP)") {
                    HStack {
                        Slider(value: $quality, in: 0.4...1, step: 0.05)
                        Text("\(Int((quality * 100).rounded())) %")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle("Reveal converted files in Finder", isOn: $revealInFinder)
                Toggle("Play a sound when done", isOn: $playSound)
                if !libreOfficeInstalled {
                    // A hint only: Konvert never installs or downloads LibreOffice itself.
                    Text("Install LibreOffice for exact PPTX/XLSX/DOCX → PDF")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { libreOfficeInstalled = OfficeConverter.isInstalled }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize()
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't change the login item: \(error.localizedDescription). Install Konvert in /Applications first."
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
