import Foundation

/// One rename: an item and its new path, in the same folder.
public struct RenameMove: Sendable, Equatable, Codable {
    public var from: URL
    public var to: URL

    public init(from: URL, to: URL) {
        self.from = from
        self.to = to
    }
}

/// What a batch of renames did.
public struct RenameOutcome: Sendable {
    /// Renames that happened, each with the renamed item's identity right after.
    public var done: [(move: RenameMove, file: FileIdentity)]
    /// Moves that didn't run because their new name was taken by a file outside the batch (Undo skips these).
    public var blocked: [RenameMove]
    /// Why the batch stopped; everything done before was renamed back.
    public var error: String?

    public init(done: [(move: RenameMove, file: FileIdentity)] = [], blocked: [RenameMove] = [], error: String? = nil) {
        self.done = done
        self.blocked = blocked
        self.error = error
    }

    /// "Renamed 12 files", "Renamed IMG_1.jpg → Lisbon 01.jpg", or the error.
    public var toast: String {
        if let error { return error }
        if done.count == 1 { return "Renamed \(done[0].move.from.lastPathComponent) → \(done[0].move.to.lastPathComponent)" }
        return done.isEmpty ? "Nothing renamed" : "Renamed \(done.count) files"
    }
}

/// T17s: renames files in place, never overwriting anything, and logs the batch as one history entry that Undo renames
/// back. Uses `FileManager.moveItem` within each item's folder, which refuses to replace an existing item.
public enum RenameBatch {
    public static let action = HistoryEntry.Action(kind: .tool, id: RenameTool.toolID, name: "Rename")

    /// Renames `moves`. Items whose new name is held by another item of the batch (a → b while b → c, a swap, a case-only
    /// change on APFS) first step aside to a hidden temporary name in their folder, so the order never matters. A move
    /// whose new name is taken by anything else is not done: with `stopOnBlocked` (a fresh rename: the preview said it
    /// was free) nothing at all is renamed, otherwise (Undo) the others go ahead. If a move fails, every rename done so
    /// far is undone, so the batch is all or nothing.
    public static func apply(_ moves: [RenameMove], stopOnBlocked: Bool = true) -> RenameOutcome {
        let fm = FileManager.default
        let moves = moves.filter { $0.from.standardizedFileURL.path != $0.to.standardizedFileURL.path }
        let sources = Set(moves.map { RenamePlan.key($0.from) })
        var targets = Set<String>()
        var runnable: [RenameMove] = []
        var blocked: [RenameMove] = []
        for move in moves {
            let target = RenamePlan.key(move.to)
            let taken = targets.contains(target)
                || (fm.fileExists(atPath: move.to.path) && !sources.contains(target))
                || move.from.deletingLastPathComponent().standardizedFileURL.path
                    != move.to.deletingLastPathComponent().standardizedFileURL.path
            if taken { blocked.append(move) } else {
                targets.insert(target)
                runnable.append(move)
            }
        }
        if !blocked.isEmpty, stopOnBlocked {
            let name = blocked[0].to.lastPathComponent
            return RenameOutcome(blocked: blocked,
                                 error: "Nothing renamed: “\(name)” is taken now" + (blocked.count > 1 ? " (and \(blocked.count - 1) more)" : ""))
        }

        // Steps that ran, to undo in reverse on a failure.
        var steps: [(from: URL, to: URL)] = []
        func rollBack() {
            for step in steps.reversed() { try? fm.moveItem(at: step.to, to: step.from) }
        }
        // Phase 1: items whose name another item wants step aside.
        var current: [URL] = runnable.map(\.from)
        for (index, move) in runnable.enumerated() where targets.contains(RenamePlan.key(move.from)) {
            let aside = move.from.deletingLastPathComponent()
                .appendingPathComponent(".konvert-rename-\(UUID().uuidString.prefix(8))-\(index)")
            do {
                try fm.moveItem(at: move.from, to: aside)
                steps.append((move.from, aside))
                current[index] = aside
            } catch {
                rollBack()
                return RenameOutcome(blocked: blocked, error: "Nothing renamed: \(move.from.lastPathComponent): \(error.localizedDescription)")
            }
        }
        // Phase 2: everything to its new name.
        var done: [(move: RenameMove, file: FileIdentity)] = []
        for (index, move) in runnable.enumerated() {
            do {
                try fm.moveItem(at: current[index], to: move.to)
                steps.append((current[index], move.to))
            } catch {
                rollBack()
                return RenameOutcome(blocked: blocked,
                                     error: "Nothing renamed: couldn't rename \(move.from.lastPathComponent): \(error.localizedDescription)")
            }
        }
        for move in runnable {
            if let file = FileIdentity.of(move.to) { done.append((move, file)) }
        }
        return RenameOutcome(done: done, blocked: blocked)
    }

    /// The batch as one history entry: inputs are the old paths, `renamed` the pairs (Undo renames back).
    public static func entry(_ moves: [RenameMove], outcome: RenameOutcome, batch: UUID = UUID(), time: Date = Date(),
                             rule: UUID? = nil) -> HistoryEntry {
        HistoryEntry(time: time, batch: batch, action: action, inputs: moves.map(\.from.path),
                     result: outcome.error == nil ? .ok : .failed, message: outcome.error,
                     renamed: outcome.done.map { HistoryEntry.Renamed(from: $0.move.from.path, to: $0.move.to.path, file: $0.file) },
                     rule: rule)
    }
}

/// The ⇧⌥ wheel's "Rename…": for any selection of files and folders, one window for all of them (the app opens it; the
/// renames go through `RenameBatch`). `konvert-cli rename` does the same without the window.
public struct RenameTool: Tool {
    public static let toolID = "rename"

    public init() {}

    public var id: String { Self.toolID }
    public var name: String { "Rename…" }
    public var nameSuffix: String { "" }
    public var isInteractive: Bool { true }
    public var opensForSelection: Bool { true }
    public var takesAnyFile: Bool { true }

    public func applies(to input: ToolInput) -> Bool { true }
    public func applies(to url: URL) -> Bool { true }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        throw ConversionError.nothingToGain("Rename… opens a window; konvert-cli rename does it without one")
    }
}
