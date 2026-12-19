import AppKit
import KonvertCore
import ServiceManagement
import SwiftUI

enum Prefs {
    /// Photo quality keeps the old single "quality" key, so an existing setting carries over.
    static let photoQualityKey = "quality"
    static let videoQualityKey = "videoQuality"
    static let playSoundKey = "playSound"
    /// The soft tick when a wheel slice lights up.
    static let wheelSoundKey = "wheelSound"
    static let revealKey = "revealInFinder"
    static let modifierKey = "gestureModifier"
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
    /// Scans → searchable PDF (T17v): crop photos to the page, straighten them, a little contrast. On by default.
    static let scanCleanupKey = "scanCleanup"

    static let defaultQuality = 0.85

    static var photoQuality: Double { UserDefaults.standard.object(forKey: photoQualityKey) as? Double ?? defaultQuality }
    static var videoQuality: Double { UserDefaults.standard.object(forKey: videoQualityKey) as? Double ?? defaultQuality }
    static var playSound: Bool { UserDefaults.standard.object(forKey: playSoundKey) as? Bool ?? true }
    static var wheelSound: Bool { UserDefaults.standard.object(forKey: wheelSoundKey) as? Bool ?? true }
    static var revealInFinder: Bool { UserDefaults.standard.bool(forKey: revealKey) }
    static var escapeCancels: Bool { UserDefaults.standard.object(forKey: escapeCancelsKey) as? Bool ?? true }
    static var gestureEnabled: Bool { UserDefaults.standard.object(forKey: gestureEnabledKey) as? Bool ?? true }
    static var servicesEnabled: Bool { UserDefaults.standard.object(forKey: servicesEnabledKey) as? Bool ?? true }
    static var menuBarDropEnabled: Bool { UserDefaults.standard.object(forKey: menuBarDropEnabledKey) as? Bool ?? true }
    static var historyEnabled: Bool { UserDefaults.standard.object(forKey: historyEnabledKey) as? Bool ?? true }
    static var rulesPauseOnBattery: Bool { flag(rulesPauseOnBatteryKey, default: true) }
    static var rulesPauseInLowPowerMode: Bool { flag(rulesPauseInLowPowerModeKey, default: true) }
    static var scanCleanup: Bool { flag(scanCleanupKey, default: true) }

    /// `bool(forKey:)` with a default for "never set"; also reads `-key NO` from the command line (a string there).
    private static func flag(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? value : UserDefaults.standard.bool(forKey: key)
    }

    static var gestureModifier: GestureModifier {
        UserDefaults.standard.string(forKey: modifierKey).flatMap(GestureModifier.init(rawValue:)) ?? .shift
    }

    /// Settings → Wheel (T17t): order, hidden and pinned slices per kind of file, formats and tools wheel. Stored as
    /// versioned JSON under `wheelConfig`; the pre-T17t `hiddenFormats` is taken over on first read.
    static var wheelConfig: WheelConfig {
        get { WheelConfig.load(from: .standard) }
        set { newValue.save(to: .standard) }
    }

    static var wheelFilter: WheelFilter { WheelFilter(config: wheelConfig) }

    /// Video targets (MP4/MOV/MKV re-encodes, SDR MP4) use the video quality, everything else the photo quality (AVIF
    /// too). WebM is VP9 at a fixed CRF 32.
    static func quality(for format: Format) -> Double {
        format.kind == .video ? videoQuality : photoQuality
    }

    /// Only the image tools (resize, rotate, strip metadata) use a quality; video tools pick bit rates themselves.
    static var toolQuality: Double { photoQuality }

    /// T17x: the Slideshow… window opens with the settings of the last show made.
    /// Fit to size… (T17y): the last size typed into its prompt ("10 MB" the first time).
    static let fitCustomSizeKey = "fitCustomSize"
    static var fitCustomSize: String {
        get { UserDefaults.standard.string(forKey: fitCustomSizeKey) ?? FitTool.formatted(FitTool.defaultCustomBytes) }
        set { UserDefaults.standard.set(newValue, forKey: fitCustomSizeKey) }
    }

    static let slideshowSpecKey = "slideshowSpec"
    static var slideshowSpec: SlideshowSpec {
        get {
            UserDefaults.standard.data(forKey: slideshowSpecKey)
                .flatMap { try? JSONDecoder().decode(SlideshowSpec.self, from: $0) } ?? .default
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: slideshowSpecKey) }
    }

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

extension WheelKind {
    /// Settings label for files of this kind being dragged.
    var draggedTitle: String {
        switch self {
        case .image: "Photos and images"
        case .pdf: "PDFs"
        case .video: "Videos"
        case .audio: "Audio"
        case .document: "Documents (DOCX, RTF, TXT, MD, …)"
        case .archive: "Archives and folders"
        case .data: "Spreadsheets and data (CSV, JSON, XLSX)"
        }
    }

    /// The file Settings → Wheel previews the wheel for.
    var sampleTitle: String {
        switch self {
        case .image: "one JPG photo"
        case .pdf: "one PDF"
        case .video: "one MOV video"
        case .audio: "one MP3"
        case .document: "one DOCX"
        case .archive: "one ZIP"
        case .data: "one CSV"
        }
    }
}

/// Settings: General (everything before T17o), Wheel (T17t: order, hide, pin per kind) and Rules (folder rules).
struct SettingsView: View {
    /// Turning the history off also clears it (the app passes the model's `clearHistory`).
    var onHistoryOff: () -> Void = {}
    let rules: RulesController
    let wheel: WheelSettingsModel

    var body: some View {
        TabView {
            GeneralSettingsView(onHistoryOff: onHistoryOff)
                .tabItem { Label("General", systemImage: "gearshape") }
            WheelSettingsView(model: wheel)
                .tabItem { Label("Wheel", systemImage: "circle.circle") }
            RulesSettingsView(rules: rules)
                .tabItem { Label("Rules", systemImage: "folder.badge.gearshape") }
        }
    }
}

struct GeneralSettingsView: View {
    /// Turning the history off also clears it (the app passes the model's `clearHistory`).
    var onHistoryOff: () -> Void = {}
    /// T17u: what the gesture needs (preflight only; the snapshot passes made-up states).
    var permissions: PermissionState = SystemPermissionProbe.gestureState

    @AppStorage(Prefs.photoQualityKey) private var photoQuality = Prefs.defaultQuality
    @AppStorage(Prefs.videoQualityKey) private var videoQuality = Prefs.defaultQuality
    @AppStorage(Prefs.playSoundKey) private var playSound = true
    @AppStorage(Prefs.wheelSoundKey) private var wheelSound = true
    @AppStorage(Prefs.revealKey) private var revealInFinder = false
    @AppStorage(Prefs.modifierKey) private var modifier = GestureModifier.shift.rawValue
    @AppStorage(Prefs.escapeCancelsKey) private var escapeCancels = true
    @AppStorage(Prefs.gestureEnabledKey) private var gestureEnabled = true
    @AppStorage(Prefs.servicesEnabledKey) private var servicesEnabled = true
    @AppStorage(Prefs.menuBarDropEnabledKey) private var menuBarDropEnabled = true
    @AppStorage(Prefs.historyEnabledKey) private var historyEnabled = true
    @AppStorage(Prefs.scanCleanupKey) private var scanCleanup = true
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
            Section("Permissions") {
                PermissionStatusView(state: permissions, compact: true)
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
                Toggle("Tick when a slice lights up", isOn: $wheelSound)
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
                Toggle("Scans → PDF: crop photos to the page and straighten them", isOn: $scanCleanup)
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
                Text("Order, hide and pin the slices of each wheel in the Wheel tab.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Help") {
                HStack {
                    Button("How to use Konvert…") { HelpWindows.shared.showCheatSheet() }
                    Button("Show Welcome Again…") { HelpWindows.shared.showWelcome() }
                    Button("About Konvert") { HelpWindows.shared.showAbout() }
                }
            }
        }
        .onAppear {
            libreOfficeInstalled = OfficeConverter.isInstalled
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
