import AppKit
import KonvertCore
import ServiceManagement
import SwiftUI

enum Prefs {
    /// Photo quality keeps the old single "quality" key, so an existing setting carries over.
    static let photoQualityKey = "quality"
    static let videoQualityKey = "videoQuality"
    static let playSoundKey = "playSound"
    static let revealKey = "revealInFinder"
    static let modifierKey = "gestureModifier"
    static let hiddenFormatsKey = "hiddenFormats"
    static let escapeCancelsKey = "escapeCancels"
    /// Ways in (Settings → Ways in), all on by default.
    static let gestureEnabledKey = "entryGesture"
    static let servicesEnabledKey = "entryServices"
    static let menuBarDropEnabledKey = "entryMenuBarDrop"
    /// The history behind the Recent menu (`history.jsonl`), on by default.
    static let historyEnabledKey = "historyEnabled"
    /// Folder rules (T17o): "Pause all" from the menu bar, and the power pauses (both on by default).
    static let rulesPausedKey = "rulesPaused"
    static let rulesPauseOnBatteryKey = "rulesPauseOnBattery"
    static let rulesPauseInLowPowerModeKey = "rulesPauseInLowPowerMode"

    static let defaultQuality = 0.85

    static var photoQuality: Double { UserDefaults.standard.object(forKey: photoQualityKey) as? Double ?? defaultQuality }
    static var videoQuality: Double { UserDefaults.standard.object(forKey: videoQualityKey) as? Double ?? defaultQuality }
    static var playSound: Bool { UserDefaults.standard.object(forKey: playSoundKey) as? Bool ?? true }
    static var revealInFinder: Bool { UserDefaults.standard.bool(forKey: revealKey) }
    static var escapeCancels: Bool { UserDefaults.standard.object(forKey: escapeCancelsKey) as? Bool ?? true }
    static var gestureEnabled: Bool { UserDefaults.standard.object(forKey: gestureEnabledKey) as? Bool ?? true }
    static var servicesEnabled: Bool { UserDefaults.standard.object(forKey: servicesEnabledKey) as? Bool ?? true }
    static var menuBarDropEnabled: Bool { UserDefaults.standard.object(forKey: menuBarDropEnabledKey) as? Bool ?? true }
    static var historyEnabled: Bool { UserDefaults.standard.object(forKey: historyEnabledKey) as? Bool ?? true }
    static var rulesPauseOnBattery: Bool { flag(rulesPauseOnBatteryKey, default: true) }
    static var rulesPauseInLowPowerMode: Bool { flag(rulesPauseInLowPowerModeKey, default: true) }

    /// `bool(forKey:)` with a default for "never set"; also reads `-key NO` from the command line (a string there).
    private static func flag(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? value : UserDefaults.standard.bool(forKey: key)
    }

    static var gestureModifier: GestureModifier {
        UserDefaults.standard.string(forKey: modifierKey).flatMap(GestureModifier.init(rawValue:)) ?? .shift
    }

    static var wheelFilter: WheelFilter {
        get { WheelFilter(storage: UserDefaults.standard.dictionary(forKey: hiddenFormatsKey) as? [String: [String]] ?? [:]) }
        set { UserDefaults.standard.set(newValue.storage, forKey: hiddenFormatsKey) }
    }

    /// Video targets (MP4/MOV/MKV re-encodes, SDR MP4) use the video quality, everything else the photo quality (AVIF
    /// too). WebM is VP9 at a fixed CRF 32.
    static func quality(for format: Format) -> Double {
        format.kind == .video ? videoQuality : photoQuality
    }

    /// Only the image tools (resize, rotate, strip metadata) use a quality; video tools pick bit rates themselves.
    static var toolQuality: Double { photoQuality }

    /// T17s: the Rename… window opens with the last spec that renamed something (template, fields, extension, order);
    /// "Add “ 2”" isn't remembered.
    static let renameSpecKey = "renameSpec"
    static var renameSpec: RenameSpec {
        get {
            UserDefaults.standard.data(forKey: renameSpecKey).flatMap { try? JSONDecoder().decode(RenameSpec.self, from: $0) }
                ?? RenameSpec()
        }
        set {
            var spec = newValue
            spec.numberConflicts = false
            UserDefaults.standard.set(try? JSONEncoder().encode(spec), forKey: renameSpecKey)
        }
    }
}

extension ModifierKeys {
    init(_ flags: NSEvent.ModifierFlags) {
        var keys: ModifierKeys = []
        if flags.contains(.shift) { keys.insert(.shift) }
        if flags.contains(.control) { keys.insert(.control) }
        if flags.contains(.option) { keys.insert(.option) }
        if flags.contains(.command) { keys.insert(.command) }
        self = keys
    }
}

extension FormatKind {
    /// Settings label for files of this kind being dragged.
    var draggedTitle: String {
        switch self {
        case .image: "Photos and images"
        case .video: "Videos"
        case .audio: "Audio"
        case .document: "Documents and PDFs"
        case .archive: "Archives and folders"
        case .data: "Spreadsheets and data (CSV, JSON, XLSX)"
        }
    }
}

/// Settings: General (everything before T17o) and Rules (folder rules).
struct SettingsView: View {
    /// Turning the history off also clears it (the app passes the model's `clearHistory`).
    var onHistoryOff: () -> Void = {}
    let rules: RulesController

    var body: some View {
        TabView {
            GeneralSettingsView(onHistoryOff: onHistoryOff)
                .tabItem { Label("General", systemImage: "gearshape") }
            RulesSettingsView(rules: rules)
                .tabItem { Label("Rules", systemImage: "folder.badge.gearshape") }
        }
    }
}

struct GeneralSettingsView: View {
    /// Turning the history off also clears it (the app passes the model's `clearHistory`).
    var onHistoryOff: () -> Void = {}

    @AppStorage(Prefs.photoQualityKey) private var photoQuality = Prefs.defaultQuality
    @AppStorage(Prefs.videoQualityKey) private var videoQuality = Prefs.defaultQuality
    @AppStorage(Prefs.playSoundKey) private var playSound = true
    @AppStorage(Prefs.revealKey) private var revealInFinder = false
    @AppStorage(Prefs.modifierKey) private var modifier = GestureModifier.shift.rawValue
    @AppStorage(Prefs.escapeCancelsKey) private var escapeCancels = true
    @AppStorage(Prefs.gestureEnabledKey) private var gestureEnabled = true
    @AppStorage(Prefs.servicesEnabledKey) private var servicesEnabled = true
    @AppStorage(Prefs.menuBarDropEnabledKey) private var menuBarDropEnabled = true
    @AppStorage(Prefs.historyEnabledKey) private var historyEnabled = true
    @State private var filter = Prefs.wheelFilter
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var libreOfficeInstalled = OfficeConverter.isInstalled

    private var gesture: GestureModifier { GestureModifier(rawValue: modifier) ?? .shift }

    var body: some View {
        Form {
            Section("Ways in") {
                Toggle("Hold \(gesture.symbol) while dragging files", isOn: $gestureEnabled)
                Toggle("Finder: right-click files → Services", isOn: $servicesEnabled)
                Toggle("Drop files on the menu-bar icon (⌥ for tools)", isOn: $menuBarDropEnabled)
                Text("The services and the icon open the wheel without a drag: click a slice, or use the arrow keys and Return, or type 1–9. Esc closes it. The services are Convert with Konvert…, Konvert Tools… and Konvert: Copy Text (OCR). To take them out of Finder's menu as well, untick them in System Settings → Keyboard → Keyboard Shortcuts → Services → Files and Folders.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Gesture") {
                Picker("Hold while dragging files", selection: $modifier) {
                    ForEach(GestureModifier.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                LabeledContent("Tools", value: "Hold \(gesture.toolsTitle)")
                Text("⇧⌃ lets Konvert run next to Tangerine, which listens to ⇧.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Esc cancels a running conversion", isOn: $escapeCancels)
                Text("While a conversion runs, Esc goes to Konvert instead of the app in front. Clicking the toast cancels too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("App") {
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, enabled in setOpenAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Output") {
                qualitySlider("Photo quality (JPG, HEIC, WebP, AVIF)", value: $photoQuality)
                qualitySlider("Video quality (MP4, MOV, SDR MP4)", value: $videoQuality)
                Toggle("Reveal converted files in Finder", isOn: $revealInFinder)
                Toggle("Play a sound when done", isOn: $playSound)
                if !libreOfficeInstalled {
                    // A hint only: Konvert never installs or downloads LibreOffice itself.
                    Text("Install LibreOffice for exact PPTX/XLSX/DOCX → PDF")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Section("History") {
                Toggle("Keep a history (menu bar → Recent)", isOn: $historyEnabled)
                    .onChange(of: historyEnabled) { _, enabled in
                        if !enabled { onHistoryOff() }
                    }
                LabeledContent("Undo", value: "Moves to the Trash")
                Text("Undo (the toast's button, ⌘Z while it's up, or Recent) moves the files Konvert made to the Trash and never deletes them, so you can put them back from there. A file you changed or moved since is left alone. Recent keeps the last 200 runs on this Mac only, in ~/Library/Application Support/Konvert/history.jsonl. Turning the history off clears it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Wheel") {
                Text("Untick a format to hide it from the wheel when you drag that kind of file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(WheelFilter.sourceKinds, id: \.self) { kind in
                    let catalog = ConversionEngine.shared.catalog(for: kind)
                    if !catalog.isEmpty {
                        DisclosureGroup(disclosureTitle(kind, catalog)) {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4),
                                      alignment: .leading, spacing: 6) {
                                ForEach(catalog) { format in
                                    Toggle(format.name, isOn: shown(format, for: kind))
                                        .toggleStyle(.checkbox)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
        .onAppear {
            libreOfficeInstalled = OfficeConverter.isInstalled
            filter = Prefs.wheelFilter
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize()
    }

    private func qualitySlider(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: 0.4...1, step: 0.05)
                Text("\(Int((value.wrappedValue * 100).rounded())) %")
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
            }
        }
    }

    private func disclosureTitle(_ kind: FormatKind, _ catalog: [Format]) -> String {
        let hidden = catalog.filter { filter.isHidden($0, for: kind) }.count
        return hidden == 0 ? kind.draggedTitle : "\(kind.draggedTitle) (\(hidden) hidden)"
    }

    private func shown(_ format: Format, for kind: FormatKind) -> Binding<Bool> {
        Binding(
            get: { !filter.isHidden(format, for: kind) },
            set: { shown in
                filter.setHidden(!shown, format, for: kind)
                Prefs.wheelFilter = filter
            })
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
