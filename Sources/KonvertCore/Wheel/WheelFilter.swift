import Foundation
import UniformTypeIdentifiers

/// Settings → Wheel applied to a wheel's slices, after the type filter (T17t): per kind of file being dragged
/// (`WheelKind`), formats and tools can be hidden (e.g. no ICO/ICNS for photos while GIF stays on for videos),
/// reordered and pinned to the inner ring (`WheelConfig`). A mixed selection hides what any of its kinds hides and
/// keeps the default order. The CLI and folder rules don't go through it: they list everything.
/// Also places the archive slices ("→ ZIP / 7z / TAR.GZ", which any file or folder gets): after the file's own
/// formats and only while the wheel stays one ring, so a photo's ten formats keep their ring and a CSV or a folder
/// gets them. TAR.XZ only for folders (and archives, where these are conversions and always shown).
public struct WheelFilter: Sendable, Equatable {
    /// The kinds Settings lists, in order.
    public static let kinds: [WheelKind] = WheelKind.allCases

    public var config: WheelConfig

    public init(config: WheelConfig = WheelConfig()) {
        self.config = config
    }

    public func isHidden(_ format: Format, for kind: WheelKind) -> Bool {
        config[.formats, kind].hidden.contains(format.id)
    }

    public mutating func setHidden(_ isHidden: Bool, _ format: Format, for kind: WheelKind) {
        config[.formats, kind].setHidden(isHidden, format.id)
    }

    /// `ids` (one wheel's slices for files of these kinds, default order) as Settings arranges them, and which of them
    /// are pinned.
    func arrange(_ ids: [String], wheel: WheelMode, kinds: [WheelKind]) -> (ids: [String], pinned: Set<String>) {
        let distinct = Set(kinds)
        let hidden = distinct.reduce(into: Set<String>()) { $0.formUnion(config[wheel, $1].hidden) }
        guard distinct.count == 1, let kind = distinct.first else { return (ids.filter { !hidden.contains($0) }, []) }
        let prefs = config[wheel, kind]
        return (prefs.listed(ids).filter { !hidden.contains($0) }, prefs.pinned)
    }

    /// The formats wheel: `formats` (default order) arranged for the kinds of the dragged files, then the archive
    /// slices as far as they fit into one ring.
    public func formats(_ formats: [Format], for types: [UTType]) -> WheelArrangement<Format> {
        let (ids, pins) = arrange(formats.map(\.id), wheel: .formats, kinds: types.map(WheelKind.of))
        let byID = Dictionary(formats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var shown = ids.compactMap { byID[$0] }
        // Archives only: ZIP/7z/TAR.GZ/TAR.XZ convert between each other, a short wheel that shows them all.
        if !types.isEmpty, !types.allSatisfy(ArchiveConverter.isArchive) {
            let conversions = shown.filter { !$0.isPack }
            let foldersOnly = types.allSatisfy { $0.conforms(to: .folder) }
            let room = max(0, WheelLayout.maxSingleRing - conversions.count)
            let packs = shown.filter { $0.isPack && (foldersOnly || $0 != .tarXz) }.prefix(room)
            shown = shown.filter { !$0.isPack || packs.contains($0) }
        }
        return WheelArrangement(items: shown, pinned: shown.prefix { pins.contains($0.id) }.count)
    }

    /// `formats(_:for:)` without the pins: the formats in wheel order.
    public func visible(_ formats: [Format], for types: [UTType]) -> [Format] {
        self.formats(formats, for: types).items
    }

    /// The tools wheel: `tools` (registry order, already filtered by type) arranged for the dragged files' kinds.
    public func tools(_ tools: [any Tool], for types: [UTType]) -> WheelArrangement<any Tool> {
        let (ids, pins) = arrange(tools.map(\.id), wheel: .tools, kinds: types.map(WheelKind.of))
        var byID: [String: any Tool] = [:]
        for tool in tools where byID[tool.id] == nil { byID[tool.id] = tool }
        let shown = ids.compactMap { byID[$0] }
        return WheelArrangement(items: shown, pinned: shown.prefix { pins.contains($0.id) }.count)
    }

    /// The kind a dragged file counts as: PDFs, text and Office documents are documents; CSV, TSV, JSON and XLSX are
    /// data; archives and folders are archives.
    public static func sourceKind(of type: UTType) -> FormatKind {
        if type.conforms(to: .pdf) { return .document }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .folder) || ArchiveConverter.isArchive(type) { return .archive }
        if DataConverter.isTabular(type) { return .data }
        return .document
    }
}

public extension ConversionEngine {
    /// Every format the ⇧ wheel can offer for dragged files of `kind`, in catalog order: the list Settings shows
    /// to hide formats from. Depends on what's installed (ffmpeg, LibreOffice), like the wheel itself.
    func catalog(for kind: FormatKind) -> [Format] {
        let types: [UTType] = switch kind {
        case .image: [.png, .jpeg, .heic, .gif]
        case .video: [.quickTimeMovie, .mpeg4Movie]
        case .audio: [.wav, .mp3]
        case .document: [.pdf, .rtf, .plainText] + ["md", "docx", "pptx", "srt", "vtt"].compactMap { UTType(filenameExtension: $0) }
        case .data: ["csv", "json", "xlsx"].compactMap { UTType(filenameExtension: $0) }
        case .archive: [.folder] + ["zip", "7z", "tgz"].compactMap { UTType(filenameExtension: $0) }
        }
        var formats = Set(types.flatMap { self.formats(for: $0) })
        if formats.contains(.pdf), kind == .image || kind == .document { formats.insert(.combinedPDF) }
        // The archive slices any file gets; TAR.XZ only shows for folders and archives.
        formats.formUnion(packFormats(forTypes: types).filter { kind == .archive || $0 != .tarXz })
        return Format.all.filter(formats.contains)
    }
}

public extension ConversionEngine {
    /// Settings → Wheel (T17t): every format the ⇧ wheel can offer for dragged files of this kind, in catalog order.
    /// Depends on what's installed (ffmpeg, LibreOffice), like the wheel itself.
    func catalog(for kind: WheelKind) -> [Format] {
        let types: [UTType] = switch kind {
        case .image: [.png, .jpeg, .heic, .gif]
        case .pdf: [.pdf]
        case .video: [.quickTimeMovie, .mpeg4Movie]
        case .audio: [.wav, .mp3]
        case .document: [.rtf, .plainText] + ["md", "docx", "pptx", "srt", "vtt"].compactMap { UTType(filenameExtension: $0) }
        case .data: ["csv", "json", "xlsx"].compactMap { UTType(filenameExtension: $0) }
        case .archive: [.folder] + ["zip", "7z", "tgz"].compactMap { UTType(filenameExtension: $0) }
        }
        var formats = Set(types.flatMap { self.formats(for: $0) })
        // Several files that can all become a PDF (PDFs included) also get "1 PDF".
        if formats.contains(.pdf) || kind == .pdf { formats.insert(.combinedPDF) }
        formats.formUnion(packFormats(forTypes: types).filter { kind == .archive || $0 != .tarXz })
        return Format.all.filter(formats.contains)
    }

    /// The ⇧ wheel of one dragged file of this kind (`WheelKind.sampleType`) before Settings → Wheel: the preview's.
    func sampleWheel(for kind: WheelKind) -> [Format] {
        formats(for: kind.sampleType) + packFormats(forTypes: [kind.sampleType]).filter { $0 != .tarXz }
    }
}

public extension ToolRegistry {
    /// Settings → Wheel (T17t): every tool the ⇧⌥ wheel can offer for files of this kind, in wheel order (Trim… too:
    /// it's offered for one file). Rename… is the only one for documents, data and archives.
    func catalog(for kind: WheelKind) -> [any Tool] {
        let inputs: [ToolInput] = switch kind {
        case .image: [Format.jpg, .png, .heic, .webp, .tiff, .gif, .bmp].map { ToolInput.image($0) } + [.image(nil)]
        case .pdf: [.pdf]
        case .video: MediaConverter.available ? [.video] : []
        case .audio: MediaConverter.available ? [.audio] : []
        case .document, .data, .archive: []
        }
        return tools.filter { tool in tool.takesAnyFile || inputs.contains { tool.applies(to: $0) } }
    }

    /// The ⇧⌥ wheel of one file of this kind on disk (`WheelKind.sampleType`) before Settings → Wheel: the preview's.
    func sampleWheel(for kind: WheelKind) -> [any Tool] {
        let input = ToolInput.of(type: kind.sampleType)
        return tools.filter { tool in tool.takesAnyFile || input.map(tool.applies(to:)) == true }
    }
}
