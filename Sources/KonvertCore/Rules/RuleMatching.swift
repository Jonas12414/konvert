import Foundation

/// Loop protection: the files Konvert made, so no rule ever picks one up (a JPG made by "HEIC → JPG" is no new JPG for a
/// "JPG → Compress" rule, and "shot (compressed).png" doesn't get compressed again). Fed from the history (#260 knows
/// every output, with its device + inode, so a renamed output is still known) and from each rule run as it ends.
public struct LoopGuard: Sendable {
    private struct FileKey: Hashable, Sendable {
        var device: Int64
        var inode: UInt64
    }

    private var paths: Set<String> = []
    private var files: Set<FileKey> = []

    public init() {}

    public mutating func remember(_ entries: [HistoryEntry]) {
        for entry in entries {
            // A Rename rule's files under their new names (T17s): never picked up again, or "Scan*" → "Scan {n}" loops.
            // Renames of Jonas's own (the window) stay his files.
            for renamed in entry.renamed where entry.rule != nil && entry.undone == nil {
                paths.insert(RulePaths.canonical(URL(fileURLWithPath: renamed.to)).path)
                files.insert(FileKey(device: renamed.file.device, inode: renamed.file.inode))
            }
            for output in entry.outputs {
                paths.insert(RulePaths.canonical(URL(fileURLWithPath: output.path)).path)
                files.insert(FileKey(device: output.file.device, inode: output.file.inode))
            }
        }
    }

    public mutating func remember(outputs urls: [URL]) {
        for url in urls {
            paths.insert(RulePaths.canonical(url).path)
            if let file = FileIdentity.of(url) { files.insert(FileKey(device: file.device, inode: file.inode)) }
        }
    }

    public func isKonvertOutput(_ url: URL, file: FileIdentity? = nil) -> Bool {
        if paths.contains(RulePaths.canonical(url).path) { return true }
        guard let file = file ?? FileIdentity.of(url) else { return false }
        return files.contains(FileKey(device: file.device, inode: file.inode))
    }

    public var count: Int { paths.count }
}

/// Why a file isn't for a rule. `nil` from `RuleMatcher.skipReason` means: run the rule on it.
public enum RuleSkip: String, Equatable, Sendable {
    case notInFolder
    case ignored // hidden, partial download, a folder
    case filter
    case madeByKonvert
    case inOutputFolder
    case notApplicable // the action doesn't take this file, or it already is that format
    case alreadyConverted // its output is already there
    case olderThanRule
}

public struct RuleMatcher: Sendable {
    public let engine: ConversionEngine
    public let registry: ToolRegistry

    public init(engine: ConversionEngine = .shared, registry: ToolRegistry = .shared) {
        self.engine = engine
        self.registry = registry
    }

    /// Checks in the order of cost: path and name first, the file's metadata last.
    /// - Parameter includingOld: "Run on existing files now" takes files that were there before the rule.
    public func skipReason(_ url: URL, for rule: FolderRule, loopGuard: LoopGuard, includingOld: Bool = false) -> RuleSkip? {
        let url = RulePaths.canonical(url)
        let parent = url.deletingLastPathComponent().path
        // `rule.folder` is canonical already, so its subfolder is too (even before it exists). No `standardizedFileURL`:
        // it strips `/private` again.
        if case .subfolder = rule.output, parent == rule.outputDirectory.path { return .inOutputFolder }
        guard parent == rule.folder else { return .notInFolder }
        if SettleDetector.isIgnored(url) { return .ignored }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .creationDateKey, .addedToDirectoryDateKey]),
              values.isRegularFile == true
        else { return .ignored }
        guard rule.filter.matches(url) else { return .filter }
        if loopGuard.isKonvertOutput(url) || hasOutputSuffix(url, rule: rule) { return .madeByKonvert }
        guard applies(rule.action, to: url) else { return .notApplicable }
        if outputExists(for: url, rule: rule) { return .alreadyConverted }
        if rule.onlyNewFiles, !includingOld {
            // Finder's "Date Added" says when it came into this folder (a copy keeps its old creation date).
            let arrived = values.addedToDirectoryDate ?? values.creationDate ?? .distantPast
            if arrived < rule.created { return .olderThanRule }
        }
        return nil
    }

    /// The folder's own files a rule would take now, in name order: what "Run on existing files now" runs and counts.
    public func existingFiles(for rule: FolderRule, loopGuard: LoopGuard) -> (files: [URL], alreadyConverted: Int) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: rule.folder) else { return ([], 0) }
        var files: [URL] = []
        var converted = 0
        for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let url = rule.folderURL.appendingPathComponent(name)
            switch skipReason(url, for: rule, loopGuard: loopGuard, includingOld: true) {
            case nil: files.append(RulePaths.canonical(url))
            case .alreadyConverted: converted += 1
            default: continue
            }
        }
        return (files, converted)
    }

    func applies(_ action: HistoryEntry.Action, to url: URL) -> Bool {
        switch action.kind {
        case .format:
            guard let format = Format.with(id: action.id) else { return false }
            return engine.formats(for: [url]).contains(format) || (format.isPack && engine.packFormats(for: [url]).contains(format))
        case .tool:
            guard let tool = registry.tool(id: action.id) else { return false }
            return tool.applies(to: url)
        }
    }

    /// A tool's own output ("shot (compressed).png") even when the history doesn't know it (history off, made before
    /// this start).
    func hasOutputSuffix(_ url: URL, rule: FolderRule) -> Bool {
        let suffix: String
        switch rule.action.kind {
        case .tool: suffix = registry.tool(id: rule.action.id)?.nameSuffix ?? ""
        case .format: suffix = Format.with(id: rule.action.id)?.nameSuffix ?? ""
        }
        guard !suffix.isEmpty else { return false }
        let base = url.deletingPathExtension().lastPathComponent
        // "shot (compressed).png", "shot (compressed) 2.png"
        return base.hasSuffix(suffix) || base.range(of: suffix + " ", options: .backwards).map { range in
            base[range.upperBound...].allSatisfy(\.isNumber)
        } ?? false
    }

    /// Whether this file's output is already where the rule would put it ("IMG_1.jpg" for "IMG_1.HEIC"), so running
    /// it again would only make "IMG_1 2.jpg".
    func outputExists(for url: URL, rule: FolderRule) -> Bool {
        let base = url.deletingPathExtension().lastPathComponent
        let directory = rule.outputDirectory
        let fm = FileManager.default
        switch rule.action.kind {
        case .format:
            guard let format = Format.with(id: rule.action.id), !format.isPack, format != .extract else { return false }
            let name = base + format.nameSuffix + "." + format.fileExtension
            let candidate = directory.appendingPathComponent(name)
            // On a case-insensitive volume "IMG_1.JPG" is the input itself when converting JPG → JPG; never the case
            // here (the action wouldn't apply), but compare paths to be safe.
            return candidate.path.lowercased() != url.path.lowercased() && fm.fileExists(atPath: candidate.path)
        case .tool:
            guard let tool = registry.tool(id: rule.action.id), !tool.nameSuffix.isEmpty,
                  let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return false }
            let made = (base + tool.nameSuffix).lowercased()
            // "IMG_1 (compressed).jpg", or the folder Split pages / Extract images make: "Scan pages".
            return names.contains { name in
                let name = name.lowercased()
                return name.hasPrefix(made + ".") || name == made
            }
        }
    }
}
