import Foundation
import UniformTypeIdentifiers

/// Formats hidden from the ⇧ wheel, per kind of file being dragged (Settings → Wheel), e.g. no ICO/ICNS for photos
/// while GIF stays on for videos. Only the format wheel is filtered; the tools wheel is short anyway.
public struct WheelFilter: Sendable, Equatable {
    /// The kinds Settings lists, in order.
    public static let sourceKinds: [FormatKind] = [.image, .video, .audio, .document]

    /// Hidden format ids per kind of dragged file.
    public var hidden: [FormatKind: Set<String>]

    public init(hidden: [FormatKind: Set<String>] = [:]) {
        self.hidden = hidden.filter { !$0.value.isEmpty }
    }

    /// From the UserDefaults dictionary, e.g. `["image": ["ico", "icns"]]`. Unknown kinds are dropped.
    public init(storage: [String: [String]]) {
        var hidden: [FormatKind: Set<String>] = [:]
        for (key, ids) in storage {
            if let kind = FormatKind(rawValue: key) { hidden[kind] = Set(ids) }
        }
        self.init(hidden: hidden)
    }

    /// For UserDefaults; ids sorted so the stored value is stable.
    public var storage: [String: [String]] {
        Dictionary(uniqueKeysWithValues: hidden.filter { !$0.value.isEmpty }.map { ($0.key.rawValue, $0.value.sorted()) })
    }

    public func isHidden(_ format: Format, for kind: FormatKind) -> Bool {
        hidden[kind]?.contains(format.id) == true
    }

    public mutating func setHidden(_ isHidden: Bool, _ format: Format, for kind: FormatKind) {
        var ids = hidden[kind] ?? []
        if isHidden { ids.insert(format.id) } else { ids.remove(format.id) }
        hidden[kind] = ids.isEmpty ? nil : ids
    }

    /// The kind a dragged file counts as: PDFs, text and Office files are documents.
    public static func sourceKind(of type: UTType) -> FormatKind {
        if type.conforms(to: .pdf) { return .document }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return .document
    }

    /// `formats` minus the ones hidden for the kind of any dragged file, order kept.
    public func visible(_ formats: [Format], for types: [UTType]) -> [Format] {
        let kinds = Set(types.map(Self.sourceKind))
        return formats.filter { format in !kinds.contains { isHidden(format, for: $0) } }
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
        case .document: [.pdf, .rtf, .plainText] + ["md", "docx", "pptx", "xlsx"].compactMap { UTType(filenameExtension: $0) }
        default: []
        }
        var formats = Set(types.flatMap { self.formats(for: $0) })
        if formats.contains(.pdf), kind == .image || kind == .document { formats.insert(.combinedPDF) }
        return Format.all.filter(formats.contains)
    }
}
