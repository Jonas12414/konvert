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

    var body: some View {
        Form {
            Section("Gesture") {
                LabeledContent("Convert", value: "Hold ⇧ Shift while dragging files")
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
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize()
    }
}
