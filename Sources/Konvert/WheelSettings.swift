import AppKit
import KonvertCore
import Observation
import SwiftUI

/// Settings → Wheel (T17t): one list per wheel (formats ⇧, tools ⇧⌥) and kind of file: drag to reorder, tick to show,
/// ★ to pin to the inner ring; "Reset to defaults" and "Use my most-used" per kind; a live preview drawn by the real
/// `WheelView` from the UI-free `WheelLayout`. Everything lands in `WheelConfig` (`Prefs.wheelConfig`), which
/// `WheelFilter` applies to every wheel after the type filter.
@MainActor
@Observable
final class WheelSettingsModel {
    struct Row: Identifiable, Equatable {
        let id: String
        let name: String
        let isHidden: Bool
        let isPinned: Bool
    }

    var wheel: WheelMode = .tools {
        didSet { note = nil }
    }
    var kind: WheelKind = .image {
        didSet { note = nil }
    }
    /// What happened after "Use my most-used" ("No history for PDFs yet").
    var note: String?
    private(set) var config: WheelConfig

    @ObservationIgnored private let persist: (WheelConfig) -> Void
    @ObservationIgnored private let loadUsage: () async -> WheelUsage
    @ObservationIgnored private var catalogs: [String: [(id: String, name: String)]] = [:]

    /// - Parameters:
    ///   - persist: called with every change (the app: `Prefs.wheelConfig`; the snapshot: nothing).
    ///   - loadUsage: the history's picks, for "Use my most-used".
    init(config: WheelConfig, persist: @escaping (WheelConfig) -> Void,
         loadUsage: @escaping () async -> WheelUsage) {
        self.config = config
        self.persist = persist
        self.loadUsage = loadUsage
    }

    /// The live model: `Prefs.wheelConfig`, usage from the app's history.
    static func live(usage: @escaping () async -> WheelUsage) -> WheelSettingsModel {
        WheelSettingsModel(config: Prefs.wheelConfig, persist: { Prefs.wheelConfig = $0 }, loadUsage: usage)
    }

    /// Picks up a change made elsewhere (another Konvert, `defaults write`) when the tab appears.
    func reload() {
        config = Prefs.wheelConfig
    }

    /// The kinds that have slices on this wheel (no ffmpeg: no video/audio formats; tools: always Rename…).
    var kinds: [WheelKind] {
        WheelFilter.kinds.filter { !catalog(wheel, $0).isEmpty }
    }

    private var prefs: WheelSlicePrefs {
        get { config[wheel, kind] }
        set {
            config[wheel, kind] = newValue
            persist(config)
        }
    }

    /// Every slice this wheel can have for this kind, default order; what's installed decides (ffmpeg, LibreOffice).
    private func catalog(_ wheel: WheelMode, _ kind: WheelKind) -> [(id: String, name: String)] {
        let key = "\(wheel.rawValue).\(kind.rawValue)"
        if let cached = catalogs[key] { return cached }
        let items: [(id: String, name: String)] = wheel == .formats
            ? ConversionEngine.shared.catalog(for: kind).map { ($0.id, $0.name) }
            : ToolRegistry.shared.catalog(for: kind).map { ($0.id, $0.name) }
        catalogs[key] = items
        return items
    }

    private var ids: [String] { catalog(wheel, kind).map(\.id) }

    var rows: [Row] {
        let names = Dictionary(catalog(wheel, kind).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let prefs = prefs
        return prefs.listed(ids).map { id in
            Row(id: id, name: names[id] ?? id, isHidden: prefs.hidden.contains(id), isPinned: prefs.pinned.contains(id))
        }
    }

    /// The preview: the sample file's wheel as `WheelFilter` arranges it (the archive slices' one-ring rule included).
    var preview: (labels: [String], pinned: Int) {
        let filter = WheelFilter(config: config)
        let type = kind.sampleType
        if wheel == .formats {
            let arranged = filter.formats(ConversionEngine.shared.sampleWheel(for: kind), for: [type])
            let items = Array(arranged.items.prefix(WheelLayout.maxSlices))
            return (items.map(\.name), min(arranged.pinned, items.count))
        }
        let arranged = filter.tools(ToolRegistry.shared.sampleWheel(for: kind), for: [type])
        let items = Array(arranged.items.prefix(WheelLayout.maxSlices))
        return (items.map(\.name), min(arranged.pinned, items.count))
    }

    var previewCaption: String {
        let (labels, pinned) = preview
        let layout = WheelLayout(sliceCount: labels.count, pinned: pinned)
        let slices = labels.count == 1 ? "1 slice" : "\(labels.count) slices"
        let rings = layout.rings.count == 1 ? "one ring" : "two rings, \(layout.rings[0].slices.count) inside"
        return "Preview: \(kind.sampleTitle) · \(slices), \(rings)"
    }

    /// This wheel as it ships (`WheelConfig.essentials`: formats used most, the rest unticked): what "Reset to
    /// defaults" goes back to.
    private var shipped: WheelSlicePrefs { WheelConfig.essentials[wheel, kind] }

    var isDefault: Bool { prefs == shipped }

    /// "7 of 16 ticked".
    var shownSummary: String {
        let rows = rows
        return "\(rows.filter { !$0.isHidden }.count) of \(rows.count) ticked"
    }

    var hidesAny: Bool { rows.contains(where: \.isHidden) }

    func setHidden(_ isHidden: Bool, _ id: String) {
        prefs.setHidden(isHidden, id)
    }

    func togglePin(_ id: String) {
        prefs.setPinned(!prefs.pinned.contains(id), id, in: ids)
    }

    func move(from source: IndexSet, to destination: Int) {
        prefs.move(ids, from: source, to: destination)
    }

    func reset() {
        prefs = shipped
        note = nil
    }

    /// Ticks every slice of this kind's wheel; order and pins stay.
    func showAll() {
        var all = prefs
        all.hidden = []
        prefs = all
        note = nil
    }

    /// "Use my most-used": a suggestion from the history, never applied by itself.
    func useMostUsed() async {
        let (wheel, kind) = (wheel, kind)
        let usage = await loadUsage().uses(wheel, kind)
        guard wheel == self.wheel, kind == self.kind else { return }
        let suggested = prefs.usingMostUsed(usage, ids: ids, sliceCount: preview.labels.count)
        guard suggested != prefs else {
            note = "Nothing in the history for \(kind.draggedTitle.lowercased()) on this wheel yet."
            return
        }
        prefs = suggested
        let used = suggested.listed(ids).filter { (usage[$0] ?? 0) > 0 && !suggested.hidden.contains($0) }.count
        note = suggested.pinned.isEmpty
            ? "Your \(used) most-used first, from the history."
            : "Your \(suggested.pinned.count) most-used pinned to the inner ring, from the history."
    }
}

struct WheelSettingsView: View {
    @Bindable var model: WheelSettingsModel
    /// Re-reads the stored settings when the tab appears (off for the snapshot's made-up settings).
    var reloads = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Picker("Wheel", selection: $model.wheel) {
                    Text("Formats (⇧)").tag(WheelMode.formats)
                    Text("Tools (⇧⌥)").tag(WheelMode.tools)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 230)
                Picker("Files", selection: $model.kind) {
                    ForEach(model.kinds) { kind in
                        Text(kind.draggedTitle).tag(kind)
                    }
                }
                .frame(width: 330)
            }
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    List {
                        ForEach(model.rows) { row in
                            WheelSettingsRow(row: row,
                                             shown: Binding(get: { !row.isHidden },
                                                            set: { model.setHidden(!$0, row.id) }),
                                             onPin: { model.togglePin(row.id) })
                        }
                        .onMove { model.move(from: $0, to: $1) }
                    }
                    .listStyle(.bordered(alternatesRowBackgrounds: true))
                    .frame(width: 300, height: 330)
                    HStack {
                        Text(model.shownSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Show all") { model.showAll() }
                            .controlSize(.small)
                            .disabled(!model.hidesAny)
                            .help("Ticks every format or tool for this kind of file. Reset to defaults goes back to the everyday set.")
                    }
                    .frame(width: 300)
                    HStack {
                        Button("Reset to defaults") { model.reset() }
                            .disabled(model.isDefault)
                        Button("Use my most-used") { Task { await model.useMostUsed() } }
                            .help("Puts the formats or tools you picked most often (from the history) first, and on the inner ring when this wheel has two rings.")
                    }
                    if let note = model.note {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 300, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(spacing: 6) {
                    let preview = model.preview
                    WheelPreview(labels: preview.labels, pinned: preview.pinned,
                                 caption: model.wheel == .tools ? "Tools · 1 file" : "1 file")
                        .frame(width: 300, height: 300)
                    Text(model.previewCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("The formats wheels start with the everyday formats; the rest start unticked (tick one, or Show all). Drag to reorder, untick to hide. ★ pins a slice to the inner ring when the wheel has two rings (more than 10 slices); on one ring pinned slices come first. Formats and tools added in a later version show up at the end. Each kind of file has its own wheels; a mix of kinds hides what any of them hides, in the default order. The command line and folder rules always list everything.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 660)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { if reloads { model.reload() } }
    }
}

private struct WheelSettingsRow: View {
    let row: WheelSettingsModel.Row
    @Binding var shown: Bool
    let onPin: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .help("Drag to reorder")
            Toggle(row.name, isOn: $shown)
                .toggleStyle(.checkbox)
                .foregroundStyle(row.isHidden ? .secondary : .primary)
            Spacer()
            Button(action: onPin) {
                Image(systemName: row.isPinned ? "star.fill" : "star")
                    .foregroundStyle(row.isPinned ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(row.isPinned ? "Pinned to the inner ring: click to unpin" : "Pin to the inner ring")
        }
        .padding(.vertical, 1)
    }
}

/// The real `WheelView`, scaled into the settings: its bounds are the wheel's own size, its frame the preview's.
struct WheelPreview: NSViewRepresentable {
    let labels: [String]
    let pinned: Int
    let caption: String

    final class Box: NSView {
        let wheel = WheelView(frame: .zero)

        override init(frame: NSRect) {
            super.init(frame: frame)
            wheel.unregisterDraggedTypes() // a preview, not a drop target
            wheel.appearance = NSAppearance(named: .darkAqua)
            addSubview(wheel)
        }

        required init?(coder: NSCoder) { fatalError("code-only") }

        override func layout() {
            super.layout()
            fit()
        }

        func fit() {
            wheel.frame = bounds
            let side = wheel.layout.diameter
            wheel.bounds = NSRect(x: 0, y: 0, width: side, height: side)
            wheel.needsDisplay = true
        }
    }

    func makeNSView(context: Context) -> Box { Box(frame: .zero) }

    func updateNSView(_ box: Box, context: Context) {
        box.wheel.configure(labels: labels, caption: caption, pinned: pinned)
        box.fit()
    }
}
