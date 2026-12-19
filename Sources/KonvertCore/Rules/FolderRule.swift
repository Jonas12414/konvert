import Darwin
import Foundation
import UniformTypeIdentifiers

/// T17o: a folder rule. Konvert watches `folder` (its own files, not subfolders) and runs `action` on each new file that
/// matches `filter`. Nothing is watched until someone adds a rule: there are no default rules.
public struct FolderRule: Codable, Sendable, Equatable, Identifiable {
    /// What happens to the original after a successful run.
    public enum Original: String, Codable, Sendable, CaseIterable {
        /// The default.
        case keep
        /// Moved to the Trash through the same path as Undo (`TrashCan`), and Undo puts it back.
        case trash
    }

    public var id: UUID
    /// Absolute path of the watched folder.
    public var folder: String
    public var filter: RuleFilter
    /// A ⇧ wheel format or a ⇧⌥ tool, by id (`jpg`, `compress`, `ocr-pdf`).
    public var action: HistoryEntry.Action
    public var output: RuleOutput
    public var isEnabled: Bool
    /// Only files that arrived in the folder after `created` (by Finder's "Date Added"): renaming an old file in the
    /// folder doesn't convert it. "Run on existing files now" ignores this.
    public var onlyNewFiles: Bool
    public var original: Original
    /// Whole seconds: "Date Added" has no fractions.
    public var created: Date
    /// T17s: the template of a Rename action ("Scan {date} {n:2}", `RenameActions`). The files are renamed in place:
    /// output and original don't apply.
    public var renameTemplate: String?

    public init(id: UUID = UUID(), folder: URL, filter: RuleFilter = RuleFilter(), action: HistoryEntry.Action,
                output: RuleOutput = .nextToOriginal, isEnabled: Bool = true, onlyNewFiles: Bool = true,
                original: Original = .keep, created: Date = Date(), renameTemplate: String? = nil) {
        self.id = id
        self.folder = RulePaths.canonical(folder).path
        self.filter = filter
        self.action = action
        self.output = output
        self.isEnabled = isEnabled
        self.onlyNewFiles = onlyNewFiles
        self.original = original
        self.created = Date(timeIntervalSince1970: created.timeIntervalSince1970.rounded(.down))
        self.renameTemplate = renameTemplate
    }

    /// A Rename rule (T17s).
    public var renames: Bool { RuleActions.isRename(action) }

    /// What a Rename rule does: its template, counting by date taken; a name that's taken gets the next free number
    /// (`{n}`) or Finder's " 2". The extension stays.
    public var renameSpec: RenameSpec? {
        guard renames, let renameTemplate else { return nil }
        var spec = RenameSpec.template(renameTemplate, sort: .date)
        spec.numberConflicts = true
        return spec
    }

    public var folderURL: URL { URL(fileURLWithPath: folder, isDirectory: true) }

    /// Where outputs go: the folder itself, or the subfolder in it.
    public var outputDirectory: URL {
        switch output {
        case .nextToOriginal: folderURL
        case .subfolder(let name): folderURL.appendingPathComponent(name, isDirectory: true)
        }
    }

    /// "HEIC → JPG", "Screenshot* · PNG → Compress", "Scan* → Rename “Scan {date} {n:2}”".
    public var title: String {
        renames ? "\(filter.summary) → Rename “\(renameTemplate ?? "")”" : "\(filter.summary) → \(action.name)"
    }

    /// "~/Downloads", "~/Desktop · into Converted/ · original to the Trash".
    public var detail: String {
        var parts = [RulePaths.abbreviated(folderURL)]
        if case .subfolder(let name) = output, !renames { parts.append("into \(name)/") }
        if original == .trash, !renames { parts.append("original to the Trash") }
        if !isEnabled { parts.append("off") }
        return parts.joined(separator: " · ")
    }

    /// Why this rule can't be saved, or nil.
    public func problem(registry: ToolRegistry = .shared) -> String? {
        guard folder.hasPrefix("/"), folder != "/" else { return "Choose a folder" }
        if let problem = RuleActions.problem(action, registry: registry) { return problem }
        if renames {
            guard let spec = renameSpec, !(renameTemplate ?? "").trimmingCharacters(in: .whitespaces).isEmpty else {
                return "Type a rename template, e.g. Scan {date} {n:2}"
            }
            if let problem = spec.problem { return problem }
        }
        if case .subfolder(let name) = output, let problem = RuleOutput.problem(subfolder: name) { return problem }
        if let problem = filter.problem { return problem }
        return nil
    }
}

/// Which files of the folder a rule takes. Empty kinds and extensions: any file the action works on.
public struct RuleFilter: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Identifiable {
        case images, pdfs, videos, audio, documents

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .images: "Photos and images"
            case .pdfs: "PDFs"
            case .videos: "Videos"
            case .audio: "Audio"
            case .documents: "Documents (Word, RTF, text, …)"
            }
        }

        func matches(_ type: UTType, fileExtension: String) -> Bool {
            switch self {
            case .images: type.conforms(to: .image)
            case .pdfs: type.conforms(to: .pdf)
            case .videos: type.conforms(to: .movie) || type.conforms(to: .video)
            case .audio: type.conforms(to: .audio)
            case .documents:
                !type.conforms(to: .pdf) && (type.conforms(to: .text) || type.conforms(to: .rtf)
                    || ["doc", "docx", "odt", "pages", "rtfd"].contains(fileExtension))
            }
        }
    }

    public var kinds: [Kind]
    /// Lowercased, without the dot: `heic`, `png`.
    public var extensions: [String]
    /// Glob patterns on the whole file name, case-insensitive, separated by commas: "Screenshot*, Bildschirmfoto*".
    /// Empty: every name.
    public var namePattern: String

    public init(kinds: [Kind] = [], extensions: [String] = [], namePattern: String = "") {
        self.kinds = kinds
        self.extensions = Self.normalized(extensions)
        self.namePattern = namePattern.trimmingCharacters(in: .whitespaces)
    }

    /// "heic, .HEIF jpg" → ["heic", "heif", "jpg"].
    public static func extensions(from text: String) -> [String] {
        normalized(text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }).map(String.init))
    }

    static func normalized(_ extensions: [String]) -> [String] {
        var seen = Set<String>()
        return extensions.map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public var patterns: [String] {
        namePattern.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// By name and type only (the type from the extension, so it works for files that are still arriving).
    public func matches(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let patterns = patterns
        if !patterns.isEmpty, !patterns.contains(where: { Self.glob($0, matches: name) }) { return false }
        if kinds.isEmpty, extensions.isEmpty { return true }
        let ext = url.pathExtension.lowercased()
        if extensions.contains(ext) { return true }
        guard !kinds.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return kinds.contains { $0.matches(type, fileExtension: ext) }
    }

    /// `*`, `?` and `[…]` like the shell, case-insensitive.
    static func glob(_ pattern: String, matches name: String) -> Bool {
        fnmatch(pattern, name, FNM_CASEFOLD) == 0
    }

    /// "HEIC", "Screenshot* · PNG", "Photos and images", "any file".
    public var summary: String {
        var parts: [String] = []
        if !patterns.isEmpty { parts.append(patterns.joined(separator: ", ")) }
        let types = kinds.map(\.shortTitle) + extensions.map { $0.uppercased() }
        if !types.isEmpty { parts.append(types.joined(separator: "/")) }
        return parts.isEmpty ? "Any file" : parts.joined(separator: " · ")
    }

    var problem: String? {
        patterns.contains { $0.contains("/") } ? "A name pattern can't contain “/”" : nil
    }
}

extension RuleFilter.Kind {
    var shortTitle: String {
        switch self {
        case .images: "Images"
        case .pdfs: "PDFs"
        case .videos: "Videos"
        case .audio: "Audio"
        case .documents: "Documents"
        }
    }
}

/// Where a rule's outputs go.
public enum RuleOutput: Codable, Sendable, Equatable, Hashable {
    case nextToOriginal
    /// A folder inside the watched folder ("Converted"), made when needed. Its files are never picked up: rules only
    /// look at the watched folder's own files.
    case subfolder(String)

    public static let defaultSubfolder = "Converted"

    private enum CodingKeys: String, CodingKey { case place, name }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .place) {
        case "subfolder": self = .subfolder(try container.decode(String.self, forKey: .name))
        default: self = .nextToOriginal
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .nextToOriginal: try container.encode("next", forKey: .place)
        case .subfolder(let name):
            try container.encode("subfolder", forKey: .place)
            try container.encode(name, forKey: .name)
        }
    }

    /// One folder name: not empty, no "/", not "." or "..", not hidden.
    public static func problem(subfolder name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Name the subfolder" }
        if trimmed.contains("/") || trimmed.contains(":") { return "The subfolder is one folder name, without “/”" }
        if trimmed.hasPrefix(".") { return "The subfolder can't start with “.”" }
        return nil
    }
}

/// What a rule can do: every ⇧ wheel format except "1 PDF" (a rule handles files one by one), and every ⇧⌥ tool that
/// makes a file (not Read QR or Copy text, which only fill the clipboard) without asking (not Trim…, which opens a window).
public enum RuleActions {
    static let excludedFormats: Set<String> = [Format.combinedPDF.id]
    static let textOnlyTools: Set<String> = [ReadQRTool().id, CopyTextTool.toolID]

    /// The formats Settings offers, in catalog order: what the wheel offers for files of these kinds (all kinds
    /// when empty), from the same catalog as the wheel.
    public static func formats(for kinds: [FormatKind], engine: ConversionEngine = .shared) -> [Format] {
        let kinds = kinds.isEmpty ? FormatKind.allCases : kinds
        let offered = Set(kinds.flatMap { engine.catalog(for: $0) })
        return Format.all.filter { offered.contains($0) && !excludedFormats.contains($0.id) }
    }

    /// The tools Settings offers, in wheel order.
    public static func tools(registry: ToolRegistry = .shared) -> [any Tool] {
        // Slideshow (T17x) wants a hand-picked selection, not whatever lands in a folder.
        registry.tools.filter { !textOnlyTools.contains($0.id) && !$0.isInteractive && $0.minimumSelection <= 1 }
    }

    /// T17s: rename the new files with a template (`FolderRule.renameTemplate`), in place.
    public static let rename = HistoryEntry.Action(kind: .tool, id: RenameTool.toolID, name: "Rename")

    public static func isRename(_ action: HistoryEntry.Action) -> Bool {
        action.kind == .tool && action.id == RenameTool.toolID
    }

    public static func problem(_ action: HistoryEntry.Action, registry: ToolRegistry = .shared) -> String? {
        if isRename(action) { return nil }
        switch action.kind {
        case .format:
            guard let format = Format.with(id: action.id) else { return "Unknown format \(action.id)" }
            return excludedFormats.contains(format.id) ? "\(format.name) works on several files at once, not in a rule" : nil
        case .tool:
            guard let tool = registry.tool(id: action.id) else { return "Unknown tool \(action.id)" }
            if tool.minimumSelection > 1 { return "\(tool.name) works on a selection you pick, not in a rule" }
            if tool.isInteractive { return "\(tool.name) asks for in and out points; it can't run in a rule" }
            return textOnlyTools.contains(action.id) ? "That tool only copies text; pick one that makes a file" : nil
        }
    }

    /// The kinds of file an action works on, for a new rule's filter ("JPG" → images).
    public static func formatKinds(for kind: RuleFilter.Kind) -> [FormatKind] {
        switch kind {
        case .images: [.image]
        case .pdfs, .documents: [.document]
        case .videos: [.video]
        case .audio: [.audio]
        }
    }
}

public enum RulePaths {
    /// The path FSEvents reports: symlinks resolved by `realpath` (`/var/folders/…` and `/tmp` → `/private/…`; Foundation's
    /// `resolvingSymlinksInPath` strips `/private` instead), no trailing slash. For a path that doesn't exist yet, its
    /// folder is resolved and the name kept.
    public static func canonical(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if let resolved = realpath(standardized.path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved))
        }
        let parent = standardized.deletingLastPathComponent()
        guard parent.path != standardized.path, let folder = realpath(parent.path, nil) else { return standardized }
        defer { free(folder) }
        return URL(fileURLWithPath: String(cString: folder)).appendingPathComponent(standardized.lastPathComponent)
    }

    /// "~/Downloads" for paths in the home folder.
    public static func abbreviated(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
