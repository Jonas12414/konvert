import Foundation

/// One conversion or tool run of one input (or of the inputs that became one file: "1 PDF", packing), as the history
/// logs it. A drop of 40 photos is 40 entries with the same `batch`.
public struct HistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public enum Result: String, Codable, Sendable {
        case ok, failed, cancelled
    }

    /// The format or tool, by id (Retry looks it up again) and by name (the menu shows it).
    public struct Action: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            case format, tool
        }

        public var kind: Kind
        public var id: String
        public var name: String

        public init(kind: Kind, id: String, name: String) {
            self.kind = kind
            self.id = id
            self.name = name
        }

        public static func format(_ format: Format) -> Action { Action(kind: .format, id: format.id, name: format.name) }
        public static func tool(_ tool: any Tool) -> Action { Action(kind: .tool, id: tool.id, name: tool.name) }
    }

    /// A file the run made, as it was right after.
    public struct Output: Codable, Sendable, Equatable {
        public var path: String
        public var file: FileIdentity

        public init(path: String, file: FileIdentity) {
            self.path = path
            self.file = file
        }
    }

    /// A file an in-place tool changed: where the original's copy is, and the changed file as it was right after.
    public struct Replaced: Codable, Sendable, Equatable {
        public var path: String
        public var preImage: String
        public var file: FileIdentity

        public init(path: String, preImage: String, file: FileIdentity) {
            self.path = path
            self.preImage = preImage
            self.file = file
        }
    }

    /// An original a folder rule moved to the Trash after converting it (T17o, "move the original to the Trash"): where
    /// it was, where it went, and the Trash copy as it was right after. Undo puts it back.
    public struct Trashed: Codable, Sendable, Equatable {
        public var path: String
        public var trashPath: String
        public var file: FileIdentity

        public init(path: String, trashPath: String, file: FileIdentity) {
            self.path = path
            self.trashPath = trashPath
            self.file = file
        }
    }

    /// A file Rename… renamed (T17s): its old and new path, and the renamed file as it was right after. Undo renames it
    /// back while it's still that file and the old name is free.
    public struct Renamed: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var file: FileIdentity

        public init(from: String, to: String, file: FileIdentity) {
            self.from = from
            self.to = to
            self.file = file
        }
    }

    public var id: UUID
    public var time: Date
    public var batch: UUID
    public var action: Action
    public var inputs: [String]
    public var outputs: [Output]
    public var replaced: [Replaced]
    public var result: Result
    /// The error of a failed run, or why an ok run made nothing ("already as small as it gets").
    public var message: String?
    /// Where the outputs went when it isn't next to the inputs ("Downloads").
    public var place: String?
    /// The inputs were Konvert's temporary copies of files promised by Photos, Mail or Safari: gone, so no Retry.
    public var promised: Bool
    /// When Undo moved the outputs to the Trash (an "undone" line in the log).
    public var undone: Date?
    /// Originals a folder rule moved to the Trash after this run (T17o).
    public var trashedInputs: [Trashed]
    /// The folder rule that ran this, if any (T17o); nil for a drop, a service or the menu-bar icon.
    public var rule: UUID?
    /// Files Rename… renamed (T17s): the whole batch is one entry.
    public var renamed: [Renamed]

    public init(id: UUID = UUID(), time: Date = Date(), batch: UUID, action: Action, inputs: [String],
                outputs: [Output] = [], replaced: [Replaced] = [], result: Result, message: String? = nil,
                place: String? = nil, promised: Bool = false, undone: Date? = nil, trashedInputs: [Trashed] = [],
                renamed: [Renamed] = [], rule: UUID? = nil) {
        self.id = id
        self.time = time
        self.batch = batch
        self.action = action
        self.inputs = inputs
        self.outputs = outputs
        self.replaced = replaced
        self.result = result
        self.message = message
        self.place = place
        self.promised = promised
        self.undone = undone
        self.trashedInputs = trashedInputs
        self.renamed = renamed
        self.rule = rule
    }

    enum CodingKeys: String, CodingKey {
        case id, time, batch, action, inputs, outputs, replaced, result, message, place, promised, undone
        case trashedInputs = "trashed", rule, renamed
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        time = try container.decode(Date.self, forKey: .time)
        batch = try container.decode(UUID.self, forKey: .batch)
        action = try container.decode(Action.self, forKey: .action)
        inputs = try container.decode([String].self, forKey: .inputs)
        outputs = try container.decodeIfPresent([Output].self, forKey: .outputs) ?? []
        replaced = try container.decodeIfPresent([Replaced].self, forKey: .replaced) ?? []
        result = try container.decode(Result.self, forKey: .result)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        place = try container.decodeIfPresent(String.self, forKey: .place)
        promised = try container.decodeIfPresent(Bool.self, forKey: .promised) ?? false
        undone = try container.decodeIfPresent(Date.self, forKey: .undone)
        trashedInputs = try container.decodeIfPresent([Trashed].self, forKey: .trashedInputs) ?? []
        rule = try container.decodeIfPresent(UUID.self, forKey: .rule)
        renamed = try container.decodeIfPresent([Renamed].self, forKey: .renamed) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(time, forKey: .time)
        try container.encode(batch, forKey: .batch)
        try container.encode(action, forKey: .action)
        try container.encode(inputs, forKey: .inputs)
        try container.encode(outputs, forKey: .outputs)
        try container.encode(replaced, forKey: .replaced)
        try container.encode(result, forKey: .result)
        try container.encodeIfPresent(message, forKey: .message)
        try container.encodeIfPresent(place, forKey: .place)
        try container.encode(promised, forKey: .promised)
        try container.encodeIfPresent(undone, forKey: .undone)
        // Only rule runs carry these, so the lines of ordinary runs stay as they were.
        if !trashedInputs.isEmpty { try container.encode(trashedInputs, forKey: .trashedInputs) }
        try container.encodeIfPresent(rule, forKey: .rule)
        if !renamed.isEmpty { try container.encode(renamed, forKey: .renamed) }
    }

    /// Whether Undo has anything to act on: files made, originals to put back, or names to give back.
    public var isUndoable: Bool {
        undone == nil && (!outputs.isEmpty || !replaced.isEmpty || !trashedInputs.isEmpty || !renamed.isEmpty)
    }

    /// One entry per item of `result`, the outputs' identities read now (right after the run). Reads every output's
    /// metadata (and walks folders), so call it off the main thread.
    public static func make(_ result: BatchResult, action: Action, batch: UUID = UUID(), time: Date = Date(),
                            place: String? = nil, promised: Bool = false) -> [HistoryEntry] {
        result.items.map { item in
            let (status, message): (Result, String?) = switch item.status {
            case .ok: (.ok, item.note)
            case .skipped(let reason): (.ok, reason)
            case .failed(let error): (.failed, error)
            case .cancelled: (.cancelled, nil)
            }
            return HistoryEntry(
                time: time, batch: batch, action: action, inputs: item.inputs.map(\.path),
                outputs: item.outputs.compactMap { url in FileIdentity.of(url).map { Output(path: url.path, file: $0) } },
                replaced: item.replaced.compactMap { replacement in
                    FileIdentity.of(replacement.original).map {
                        Replaced(path: replacement.original.path, preImage: replacement.preImage.path, file: $0)
                    }
                },
                result: status, message: message, place: place, promised: promised)
        }
    }
}

/// One drop (a batch: every entry with the same `batch`) as the Recent menu and Undo see it.
public struct HistoryRun: Sendable, Equatable, Identifiable {
    public let entries: [HistoryEntry]

    public var id: UUID { batch }
    public var batch: UUID { entries[0].batch }
    public var time: Date { entries[0].time }
    public var action: HistoryEntry.Action { entries[0].action }

    /// Groups entries (oldest first, as in the log) into runs, newest first.
    public static func runs(_ entries: [HistoryEntry]) -> [HistoryRun] {
        var order: [UUID] = []
        var groups: [UUID: [HistoryEntry]] = [:]
        for entry in entries {
            if groups[entry.batch] == nil { order.append(entry.batch) }
            groups[entry.batch, default: []].append(entry)
        }
        return order.reversed().compactMap { groups[$0].map(HistoryRun.init(entries:)) }
    }

    init(entries: [HistoryEntry]) {
        precondition(!entries.isEmpty)
        self.entries = entries
    }

    /// "IMG_2041.HEIC → JPG", "40 files → JPG", "Compress: shot.png".
    public var title: String {
        let inputs = entries.flatMap(\.inputs)
        let subject = switch inputs.count {
        case 0: entries.count == 1 ? "the dragged file" : "\(entries.count) dragged files"
        case 1: URL(fileURLWithPath: inputs[0]).lastPathComponent
        default: "\(inputs.count) files"
        }
        return action.kind == .format ? "\(subject) → \(action.name)" : "\(action.name): \(subject)"
    }

    /// "failed", "2 of 40 failed", "cancelled", "undone" (or two of them), or nil when it simply worked.
    public var status: String? {
        var parts: [String] = []
        let failed = entries.filter { $0.result == .failed }.count
        if failed > 0 {
            parts.append(failed == entries.count ? "failed" : "\(failed) of \(entries.count) failed")
        } else if entries.contains(where: { $0.result == .cancelled }) {
            parts.append("cancelled")
        }
        if entries.contains(where: { $0.undone != nil }), !canUndo { parts.append("undone") }
        if parts.isEmpty, entries.allSatisfy({ $0.result == .ok && $0.outputs.isEmpty && $0.message != nil }) {
            parts.append("nothing to gain")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The Recent menu's line: "IMG_2041.HEIC → JPG · 2 min ago", "3 files → JPG · by a rule · just now".
    public func menuTitle(now: Date) -> String {
        ([title] + [status].compactMap { $0 } + (isRuleRun ? ["by a rule"] : []) + [Self.relative(time, now: now)])
            .joined(separator: " · ")
    }

    /// A folder rule made this run (T17o), not a drop.
    public var isRuleRun: Bool { entries[0].rule != nil }

    /// The first failure's message, shown above Retry.
    public var error: String? {
        entries.first { $0.result == .failed }?.message
    }

    public var canUndo: Bool { entries.contains(where: \.isUndoable) }

    /// Failed or cancelled inputs that Konvert can run again: not the temporary copies of promised files.
    public var canRetry: Bool { !retryCandidates.isEmpty }

    public var retryCandidates: [URL] {
        entries.filter { ($0.result == .failed || $0.result == .cancelled) && !$0.promised }
            .flatMap(\.inputs).map { URL(fileURLWithPath: $0) }
    }

    /// What Reveal in Finder selects: the outputs (renamed files under their new names, or their old ones once undone),
    /// else (nothing made) the inputs. Not checked for existence.
    public var revealCandidates: [URL] {
        let outputs = entries.flatMap { (entry: HistoryEntry) -> [String] in
            let renamed: [String] = entry.renamed.map { entry.undone == nil ? $0.to : $0.from }
            return entry.outputs.map(\.path) + entry.replaced.map(\.path) + renamed
        }
        let inputs = entries.filter { !$0.promised }.flatMap(\.inputs)
        return (outputs.isEmpty ? inputs : outputs).map { URL(fileURLWithPath: $0) }
    }

    /// "just now", "2 min ago", "3 h ago", "yesterday", "4 days ago".
    public static func relative(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return "\(Int(seconds / 60)) min ago"
        case ..<86400: return "\(Int(seconds / 3600)) h ago"
        default:
            let days = Int(seconds / 86400)
            return days == 1 ? "yesterday" : "\(days) days ago"
        }
    }
}
