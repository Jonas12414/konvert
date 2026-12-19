import Foundation

/// What moving items to the Trash did: each moved original with its place in the Trash. An item missing from `moved`
/// stayed where it was, `error` says why.
public struct TrashResult: Sendable {
    public var moved: [URL: URL]
    public var error: String?

    public init(moved: [URL: URL], error: String? = nil) {
        self.moved = moved
        self.error = error
    }
}

/// Where Undo puts files. The app's is `NSWorkspace.recycle`: the real Trash, so everything can be put back from
/// there. Tests use a folder of their own and never reach the real Trash (the app's implementation isn't in Core).
public protocol TrashCan: Sendable {
    func recycle(_ urls: [URL]) async -> TrashResult
}

/// What Undo did, for the toast and the log.
public struct UndoReport: Sendable, Equatable {
    public struct Skip: Sendable, Equatable {
        public var name: String
        /// "changed since", "moved or deleted since".
        public var reason: String

        public init(name: String, reason: String) {
            self.name = name
            self.reason = reason
        }
    }

    /// Outputs now in the Trash.
    public var trashed: [URL] = []
    /// Originals put back: those of in-place tools (their changed versions are in the Trash) and those a folder rule
    /// had moved to the Trash (T17o).
    public var restored: [URL] = []
    /// Files Rename… renamed that have their old names again (T17s), under those.
    public var renamedBack: [URL] = []
    /// Files left alone because they aren't what Konvert made any more.
    public var skipped: [Skip] = []
    public var failed: [String] = []
    /// Entries to mark as undone in the log.
    public var undone: [UUID] = []
    /// Nothing left to undo because it was undone before.
    public var alreadyUndone = false

    public init() {}

    /// Everything that was to undo is undone.
    public var isClean: Bool {
        skipped.isEmpty && failed.isEmpty && !(trashed.isEmpty && restored.isEmpty && renamedBack.isEmpty)
    }

    /// "Moved 40 files to the Trash", "Moved 39 files to the Trash · left alone: IMG_2041.jpg (changed since)".
    public var toast: String {
        if alreadyUndone { return "Already undone" }
        var done: [String] = []
        if !trashed.isEmpty {
            done.append(trashed.count == 1 ? "Moved \(trashed[0].lastPathComponent) to the Trash"
                : "Moved \(trashed.count) files to the Trash")
        }
        if !restored.isEmpty {
            let what = restored.count == 1 ? restored[0].lastPathComponent : "\(restored.count) originals"
            done.append(done.isEmpty ? "Restored \(what)" : "restored \(what)")
        }
        if !renamedBack.isEmpty {
            let what = renamedBack.count == 1 ? renamedBack[0].lastPathComponent : "\(renamedBack.count) files"
            done.append(done.isEmpty ? "Renamed \(what) back" : "renamed \(what) back")
        }
        var parts = done.isEmpty ? [] : [done.joined(separator: ", ")]
        parts += failed.prefix(1)
        if let skip = skipped.first {
            if done.isEmpty, failed.isEmpty {
                parts.append(skipped.count == 1 ? "Nothing undone: \(skip.name) was \(skip.reason)"
                    : "Nothing undone: \(skipped.count) files were changed or moved since")
            } else {
                let more = skipped.count == 1 ? "" : " and \(skipped.count - 1) more"
                parts.append("left alone: \(skip.name) (\(skip.reason))\(more)")
            }
        }
        return parts.isEmpty ? "Nothing to undo" : parts.joined(separator: " · ")
    }
}

public enum HistoryUndo {
    /// Moves the entries' outputs to `trash` and puts back the originals of in-place tools and the originals a folder
    /// rule moved to the Trash (T17o). Only touches a file that is
    /// still exactly what Konvert made (`FileIdentity`); anything changed or moved since is skipped and named. Never
    /// deletes. Undo for a batch passes all of its entries.
    public static func undo(_ entries: [HistoryEntry], trash: some TrashCan) async -> UndoReport {
        var report = UndoReport()
        let pending = entries.filter(\.isUndoable)
        guard !pending.isEmpty else {
            report.alreadyUndone = entries.contains { $0.undone != nil }
            return report
        }

        var toTrash: [(entry: UUID, url: URL)] = []
        var restores: [(entry: UUID, current: URL, preImage: URL)] = []
        for entry in pending {
            for output in entry.outputs {
                let url = URL(fileURLWithPath: output.path)
                if let reason = output.file.mismatch(at: url) {
                    report.skipped.append(.init(name: url.lastPathComponent, reason: reason))
                } else {
                    toTrash.append((entry.id, url))
                }
            }
            for replaced in entry.replaced {
                let url = URL(fileURLWithPath: replaced.path)
                let preImage = URL(fileURLWithPath: replaced.preImage)
                if let reason = replaced.file.mismatch(at: url) {
                    report.skipped.append(.init(name: url.lastPathComponent, reason: reason))
                } else if !FileManager.default.fileExists(atPath: preImage.path) {
                    report.skipped.append(.init(name: url.lastPathComponent,
                                                reason: "the copy of its original is gone; Konvert keeps it until it restarts"))
                } else {
                    toTrash.append((entry.id, url))
                    restores.append((entry.id, url, preImage))
                }
            }
        }

        let result = toTrash.isEmpty ? TrashResult(moved: [:]) : await trash.recycle(toTrash.map(\.url))
        // NSWorkspace may hand folders back with or without the trailing slash.
        let movedPaths = Set(result.moved.keys.map(\.standardizedFileURL.path))
        let moved = { (url: URL) in movedPaths.contains(url.standardizedFileURL.path) }
        var failedEntries = Set<UUID>()
        let restoring = Set(restores.map(\.current.path))
        for (entry, url) in toTrash {
            if !moved(url) {
                failedEntries.insert(entry)
                report.failed.append("Couldn't move \(url.lastPathComponent) to the Trash" + (result.error.map { ": \($0)" } ?? ""))
            } else if !restoring.contains(url.path) {
                report.trashed.append(url)
            }
        }
        for (entry, current, preImage) in restores where moved(current) {
            do {
                try FileManager.default.moveItem(at: preImage, to: current)
                report.restored.append(current)
            } catch {
                failedEntries.insert(entry)
                report.failed.append("Couldn't put back \(current.lastPathComponent): \(error.localizedDescription)")
            }
        }
        // Originals a folder rule moved to the Trash come back, if they're still there as they were and their place is
        // free (T17o). Independent of the outputs: an output changed since stays, and the original comes back anyway.
        for entry in pending {
            for trashed in entry.trashedInputs {
                let original = URL(fileURLWithPath: trashed.path)
                let inTrash = URL(fileURLWithPath: trashed.trashPath)
                if trashed.file.mismatch(at: inTrash) != nil {
                    report.skipped.append(.init(name: original.lastPathComponent, reason: "no longer in the Trash"))
                } else if FileManager.default.fileExists(atPath: original.path) {
                    report.skipped.append(.init(name: original.lastPathComponent,
                                                reason: "not put back: a file of that name is there again"))
                } else {
                    do {
                        try FileManager.default.moveItem(at: inTrash, to: original)
                        report.restored.append(original)
                    } catch {
                        failedEntries.insert(entry.id)
                        report.failed.append("Couldn't put back \(original.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
        }
        // Renamed files get their old names back (T17s), all of an entry's at once (swaps and chains included), while
        // they're still the files Konvert renamed and their old names are free.
        for entry in pending where !entry.renamed.isEmpty {
            var moves: [RenameMove] = []
            for renamed in entry.renamed {
                let current = URL(fileURLWithPath: renamed.to)
                if let reason = renamed.file.mismatch(at: current) {
                    report.skipped.append(.init(name: current.lastPathComponent, reason: reason))
                } else {
                    moves.append(RenameMove(from: current, to: URL(fileURLWithPath: renamed.from)))
                }
            }
            let outcome = RenameBatch.apply(moves, stopOnBlocked: false)
            for move in outcome.blocked {
                report.skipped.append(.init(name: move.from.lastPathComponent,
                                            reason: "not renamed back: “\(move.to.lastPathComponent)” is taken"))
            }
            if let error = outcome.error {
                failedEntries.insert(entry.id)
                report.failed.append(error)
            } else {
                report.renamedBack += outcome.done.map(\.move.to)
            }
        }
        // A skipped file stays skipped on a second try, so its entry counts as undone; a failure may be retried.
        report.undone = pending.map(\.id).filter { !failedEntries.contains($0) }
        return report
    }
}

/// Copies of originals that an in-place tool is about to replace, so Undo can put them back: a private folder (0700)
/// in the temporary directory, emptied when the app starts. No current tool works in place (Rotate and Strip
/// metadata write "(rotated)" / "(no metadata)" copies next to the original); a tool that does calls `preserve` first
/// and reports the copy in its `BatchItem.replaced`.
public struct PreImageStore: Sendable {
    public static let shared = PreImageStore(
        folder: FileManager.default.temporaryDirectory.appendingPathComponent("Konvert-preimages", isDirectory: true))

    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// Copies `url` (an APFS clone: instant, no space until one side changes) and returns the copy.
    public func preserve(_ url: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let slot = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: slot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let copy = slot.appendingPathComponent(url.lastPathComponent)
        try fm.copyItem(at: url, to: copy)
        return copy
    }

    /// Deletes every copy: at app start, so originals are kept until the next one.
    public func clear() {
        try? FileManager.default.removeItem(at: folder)
    }
}
