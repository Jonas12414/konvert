import Foundation
import UniformTypeIdentifiers

/// The kinds of dragged file Settings → Wheel lists, each with its own formats wheel and tools wheel (T17t). Like
/// `FormatKind`, but PDFs are a kind of their own: their wheels (page tools, PDF → JPG/TXT) have little in common with
/// a DOCX's.
public enum WheelKind: String, Sendable, CaseIterable, Codable, Identifiable {
    case image, pdf, video, audio, document, data, archive

    public var id: String { rawValue }

    /// The kind a dragged file counts as: CSV, TSV, JSON and XLSX are data; archives and folders are archives; text and
    /// Office files documents.
    public static func of(_ type: UTType) -> WheelKind {
        if type.conforms(to: .pdf) { return .pdf }
        switch WheelFilter.sourceKind(of: type) {
        case .image: return .image
        case .video: return .video
        case .audio: return .audio
        case .archive: return .archive
        case .data: return .data
        case .document: return .document
        }
    }

    /// For a path the history logged (the file may be gone): by its extension; none (a folder) counts as an archive.
    public static func of(path: String) -> WheelKind {
        let ext = (path as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return .archive }
        return of(type)
    }

    /// The `FormatKind` the old hidden-formats setting (before T17t) used for this kind: PDFs were documents.
    var legacyKind: FormatKind {
        switch self {
        case .image: .image
        case .pdf, .document: .document
        case .video: .video
        case .audio: .audio
        case .data: .data
        case .archive: .archive
        }
    }

    /// The file Settings previews the wheel for: one dragged file of this kind.
    public var sampleType: UTType {
        switch self {
        case .image: .jpeg
        case .pdf: .pdf
        case .video: .quickTimeMovie
        case .audio: .mp3
        case .document: UTType(filenameExtension: "docx") ?? .rtf
        case .data: UTType(filenameExtension: "csv") ?? .commaSeparatedText
        case .archive: UTType(filenameExtension: "zip") ?? .zip
        }
    }
}

/// One wheel (formats or tools) for one kind of file, as Settings → Wheel leaves it: the user's order, the slices
/// hidden and the ones pinned to the inner ring, all by id (format or tool id). Empty = the default wheel.
public struct WheelSlicePrefs: Codable, Equatable, Sendable {
    /// The user's order. Ids the wheel offers that aren't in it (a tool added later) follow it, in default order.
    public var order: [String]
    /// Never on the wheel, whatever comes later: a hidden id stays hidden until it's ticked again.
    public var hidden: Set<String>
    /// Go first, and onto the inner ring when the wheel has two (`WheelLayout(sliceCount:pinned:)`).
    public var pinned: Set<String>

    public init(order: [String] = [], hidden: Set<String> = [], pinned: Set<String> = []) {
        self.order = order
        self.hidden = hidden
        self.pinned = pinned
    }

    public var isDefault: Bool { order.isEmpty && hidden.isEmpty && pinned.isEmpty }

    /// `ids` (what the wheel offers for the file, already filtered by type, in default order) in the user's order,
    /// pinned ones first, hidden ones still in: the list Settings shows.
    public func listed(_ ids: [String]) -> [String] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let known = ids.filter { rank[$0] != nil }.sorted { rank[$0]! < rank[$1]! }
        let ordered = known + ids.filter { rank[$0] == nil }
        return ordered.filter(pinned.contains) + ordered.filter { !pinned.contains($0) }
    }

    /// The wheel's slices: `listed` without the hidden ones.
    public func arranged(_ ids: [String]) -> [String] {
        listed(ids).filter { !hidden.contains($0) }
    }

    /// Settings: the list after a drag (`listed` with rows moved). Pins stay first, so where a row lands decides its
    /// pin: among the pinned rows it gets pinned, below them it doesn't, right at the border it keeps what it had.
    public mutating func move(_ ids: [String], from source: IndexSet, to destination: Int) {
        var list = listed(ids)
        let rows = source.filter { list.indices.contains($0) }.sorted()
        let moving = rows.map { list[$0] }
        for row in rows.reversed() { list.remove(at: row) }
        let target = min(max(destination - rows.filter { $0 < destination }.count, 0), list.count)
        let pinsLeft = list.filter(pinned.contains).count
        for id in moving where target != pinsLeft {
            if target < pinsLeft { pinned.insert(id) } else { pinned.remove(id) }
        }
        list.insert(contentsOf: moving, at: target)
        order = keepingUnlisted(list.filter(pinned.contains) + list.filter { !pinned.contains($0) })
    }

    /// `list`, then the ids of the old order it doesn't have (a format whose encoder is missing right now), so they keep
    /// their place among each other when they come back.
    private func keepingUnlisted(_ list: [String]) -> [String] {
        let listed = Set(list)
        return list + order.filter { !listed.contains($0) }
    }

    /// Settings: pins or unpins one slice. Either way it lands at the border: last of the pinned rows, or first after them.
    public mutating func setPinned(_ isPinned: Bool, _ id: String, in ids: [String]) {
        let list = listed(ids).filter { $0 != id }
        if isPinned { pinned.insert(id) } else { pinned.remove(id) }
        order = keepingUnlisted(list.filter(pinned.contains) + [id] + list.filter { !pinned.contains($0) })
    }

    public mutating func setHidden(_ isHidden: Bool, _ id: String) {
        if isHidden { hidden.insert(id) } else { hidden.remove(id) }
    }

    /// "Use my most-used": the slices used most (`uses`, by id, from the history) first, busiest first, ties in the
    /// current order; the rest keep theirs. When the wheel has two rings (`sliceCount` > `WheelLayout.maxSingleRing`) the
    /// top `WheelLayout.innerRingCount` are pinned to the inner ring; on one ring the order is enough, so no pins.
    /// Hidden slices stay hidden and don't count. Unchanged when nothing on this wheel was ever used.
    public func usingMostUsed(_ uses: [String: Int], ids: [String], sliceCount: Int) -> WheelSlicePrefs {
        let current = listed(ids)
        let used = current.filter { !hidden.contains($0) && (uses[$0] ?? 0) > 0 }
        guard !used.isEmpty else { return self }
        let position = Dictionary(uniqueKeysWithValues: current.enumerated().map { ($1, $0) })
        let ranked = used.sorted { (uses[$0]!, -position[$0]!) > (uses[$1]!, -position[$1]!) }
        var result = self
        result.pinned = sliceCount > WheelLayout.maxSingleRing ? Set(ranked.prefix(WheelLayout.innerRingCount)) : []
        let rest = current.filter { !ranked.contains($0) }
        result.order = keepingUnlisted(ranked.filter(result.pinned.contains) + ranked.filter { !result.pinned.contains($0) } + rest)
        return result
    }

    // Sets as sorted arrays, so the stored value is stable.
    private enum CodingKeys: String, CodingKey { case order, hidden, pinned }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        order = try container.decodeIfPresent([String].self, forKey: .order) ?? []
        hidden = Set(try container.decodeIfPresent([String].self, forKey: .hidden) ?? [])
        pinned = Set(try container.decodeIfPresent([String].self, forKey: .pinned) ?? [])
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !order.isEmpty { try container.encode(order, forKey: .order) }
        if !hidden.isEmpty { try container.encode(hidden.sorted(), forKey: .hidden) }
        if !pinned.isEmpty { try container.encode(pinned.sorted(), forKey: .pinned) }
    }
}

/// Settings → Wheel (T17t): per kind of file, the formats wheel and the tools wheel, each reordered, thinned out and
/// pinned (`WheelSlicePrefs`). Stored as JSON in UserDefaults under `WheelConfig.defaultsKey`,
/// `{"version":1,"formats":{"image":{…}},"tools":{"pdf":{…}}}`. Before T17t only formats could be hidden
/// (`hiddenFormats`, `["image": ["ico"]]`); `load` takes that over once, PDFs inheriting the documents' choice.
public struct WheelConfig: Codable, Equatable, Sendable {
    public static let defaultsKey = "wheelConfig"
    /// The setting before T17t: hidden formats per `FormatKind`.
    public static let legacyHiddenFormatsKey = "hiddenFormats"
    public static let currentVersion = 1

    public var version: Int
    /// By `WheelKind` raw value.
    public var formats: [String: WheelSlicePrefs]
    public var tools: [String: WheelSlicePrefs]

    public init(formats: [WheelKind: WheelSlicePrefs] = [:], tools: [WheelKind: WheelSlicePrefs] = [:]) {
        version = Self.currentVersion
        self.formats = Dictionary(uniqueKeysWithValues: formats.map { ($0.key.rawValue, $0.value) })
        self.tools = Dictionary(uniqueKeysWithValues: tools.map { ($0.key.rawValue, $0.value) })
    }

    public subscript(wheel: WheelMode, kind: WheelKind) -> WheelSlicePrefs {
        get { (wheel == .formats ? formats : tools)[kind.rawValue] ?? WheelSlicePrefs() }
        set {
            let value = newValue.isDefault ? nil : newValue
            if wheel == .formats { formats[kind.rawValue] = value } else { tools[kind.rawValue] = value }
        }
    }

    /// The old setting's hidden formats, PDFs getting what documents had.
    public init(legacyHidden storage: [String: [String]]) {
        self.init()
        for kind in WheelKind.allCases {
            let ids = storage[kind.legacyKind.rawValue] ?? []
            if !ids.isEmpty { self[.formats, kind] = WheelSlicePrefs(hidden: Set(ids)) }
        }
    }

    /// The formats each kind's wheel starts without (Jonas, 2026-11-01): the wheel ships with what people pick most of
    /// the time, the long tail starts unticked in Settings → Wheel, where a tick or "Show all" brings it back. Never a
    /// kind's only way out (SRT ↔ VTT stay, archives keep Extract and ZIP); tools all start ticked.
    public static let essentialsHidden: [WheelKind: Set<String>] = [
        .image: ["avif", "tiff", "gif", "bmp", "jp2", "ico", "icns", "7z", "tar.gz"],
        .pdf: ["7z", "tar.gz"],
        .video: ["mp4-sdr", "webm", "mkv", "m4a", "wav", "avif", "7z", "tar.gz"],
        .audio: ["aiff", "flac", "7z", "tar.gz"],
        .document: ["rtf", "odt", "html", "7z", "tar.gz"],
        .data: ["7z", "tar.gz"],
        .archive: ["7z", "tar.gz", "tar.xz"],
    ]

    /// The wheels as they ship: `essentialsHidden` unticked, nothing reordered or pinned. "Reset to defaults" goes
    /// back to this.
    public static let essentials: WheelConfig = {
        var config = WheelConfig()
        for (kind, hidden) in essentialsHidden { config[.formats, kind] = WheelSlicePrefs(hidden: hidden) }
        return config
    }()

    /// What's stored, else the pre-T17t hidden formats, else the wheels as they ship (`essentials`). Unreadable JSON →
    /// `essentials`. Once anything is stored it wins as it is: a kind ticked back to everything stays that way.
    public static func load(from defaults: UserDefaults) -> WheelConfig {
        if let data = defaults.data(forKey: defaultsKey) {
            return (try? JSONDecoder().decode(WheelConfig.self, from: data)) ?? .essentials
        }
        if let legacy = defaults.dictionary(forKey: legacyHiddenFormatsKey) as? [String: [String]] {
            return WheelConfig(legacyHidden: legacy)
        }
        return .essentials
    }

    /// Writes it (the old key stays as it was, for an older Konvert).
    public func save(to defaults: UserDefaults) {
        var config = self
        config.version = Self.currentVersion
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(config) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    private enum CodingKeys: String, CodingKey { case version, formats, tools }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        // Unknown kinds (from a later version) are dropped.
        let known = Set(WheelKind.allCases.map(\.rawValue))
        formats = (try container.decodeIfPresent([String: WheelSlicePrefs].self, forKey: .formats) ?? [:])
            .filter { known.contains($0.key) && !$0.value.isDefault }
        tools = (try container.decodeIfPresent([String: WheelSlicePrefs].self, forKey: .tools) ?? [:])
            .filter { known.contains($0.key) && !$0.value.isDefault }
    }
}

/// A wheel's slices after Settings → Wheel: the items in wheel order, and how many at the front are pinned (the inner
/// ring's when there are two rings; `WheelLayout(sliceCount:pinned:)`).
public struct WheelArrangement<Item> {
    public var items: [Item]
    public var pinned: Int

    public init(items: [Item], pinned: Int) {
        self.items = items
        self.pinned = pinned
    }
}

/// How often each format and tool was picked, per kind of file, from the history (T17n): what "Use my most-used"
/// ranks by. One drop (a batch) counts once, however many files it had; folder-rule runs and cancelled ones don't
/// count (nobody picked a slice).
public struct WheelUsage: Equatable, Sendable {
    /// By wheel, `WheelKind`, then format or tool id.
    public var counts: [WheelMode: [WheelKind: [String: Int]]]

    public init(counts: [WheelMode: [WheelKind: [String: Int]]] = [:]) {
        self.counts = counts
    }

    public init(_ entries: [HistoryEntry]) {
        var seen = Set<String>()
        var counts: [WheelMode: [WheelKind: [String: Int]]] = [:]
        for entry in entries where entry.rule == nil && entry.result != .cancelled {
            guard let input = entry.inputs.first else { continue }
            let kind = WheelKind.of(path: input)
            let wheel: WheelMode = entry.action.kind == .format ? .formats : .tools
            // One pick per batch, kind and slice.
            guard seen.insert("\(entry.batch)|\(kind.rawValue)|\(wheel.rawValue)|\(entry.action.id)").inserted else { continue }
            counts[wheel, default: [:]][kind, default: [:]][entry.action.id, default: 0] += 1
        }
        self.init(counts: counts)
    }

    public func uses(_ wheel: WheelMode, _ kind: WheelKind) -> [String: Int] {
        counts[wheel]?[kind] ?? [:]
    }
}
