import Foundation
import UniformTypeIdentifiers

/// One run of a rule on the files that arrived together: what it made, the history entries (with the originals it moved
/// to the Trash), and the toast.
public struct RuleRun: Sendable {
    public let rule: FolderRule
    public let inputs: [URL]
    public let result: BatchResult
    /// One per item, as the history logs them; the toast's Undo and Recent work from these.
    public let entries: [HistoryEntry]
    /// Originals moved to the Trash (only with "move the original to the Trash", only after a successful run).
    public let trashed: [URL]
    /// Why some originals couldn't be moved to the Trash (they stay where they were).
    public let trashError: String?

    public init(rule: FolderRule, inputs: [URL], result: BatchResult, entries: [HistoryEntry], trashed: [URL],
                trashError: String?) {
        self.rule = rule
        self.inputs = inputs
        self.result = result
        self.entries = entries
        self.trashed = trashed
        self.trashError = trashError
    }

    /// "3 photos → JPG in Downloads", "Compress: 2 screenshots on Desktop · originals in the Trash",
    /// "Downloads rule: 2 done, 1 failed: Couldn't read IMG_7.HEIC". Nil when there's nothing to say (every file had
    /// nothing to gain): rules work quietly.
    public var toast: String? {
        let made = result.outputs.count
        let folder = rule.folderURL.lastPathComponent
        if rule.renames, result.errors.isEmpty, made > 0 {
            // "Renamed 3 PDFs in Scans", "Renamed scan.pdf → Scan 2026-10-20 01.pdf in Scans".
            let renamed = inputs.filter { input in result.items.contains { $0.inputs.contains(input) && !$0.outputs.isEmpty } }
            return made == 1 ? "Renamed \(renamed.first?.lastPathComponent ?? "1 file") → \(result.outputs[0].lastPathComponent) in \(folder)"
                : "Renamed \(Self.describe(renamed)) in \(folder)"
        }
        if let error = result.errors.first {
            let prefix = made == 0 ? "" : "\(made) done, \(result.errors.count) failed: "
            return "\(folder) rule: \(prefix)\(error)"
        }
        guard made > 0 else { return nil }
        let subject = Self.describe(inputs.filter { input in
            result.items.contains { $0.inputs.contains(input) && !$0.outputs.isEmpty }
        })
        let place: String
        switch rule.output {
        case .nextToOriginal: place = "in \(folder)"
        case .subfolder(let name): place = "in \(folder)/\(name)"
        }
        var text = rule.action.kind == .format ? "\(subject) → \(rule.action.name) \(place)"
            : "\(rule.action.name): \(subject) \(place)"
        // Remove blank pages: "removed 2 of 10 pages" (one file; a batch would need one per file).
        if result.notes.count == 1 { text += " · \(result.notes[0])" }
        if !trashed.isEmpty { text += trashed.count == 1 ? " · original in the Trash" : " · originals in the Trash" }
        if trashError != nil { text += " · some originals stayed" }
        return text
    }

    /// "IMG_2041.HEIC", "3 photos" (HEIC/JPG), "2 screenshots", "4 images", "4 PDFs", "5 files".
    static func describe(_ inputs: [URL]) -> String {
        guard inputs.count != 1 else { return inputs.first?.lastPathComponent ?? "nothing" }
        let names = inputs.map(\.lastPathComponent)
        let types = inputs.compactMap { UTType(filenameExtension: $0.pathExtension) }
        let noun: String
        if !names.isEmpty, names.allSatisfy({ $0.lowercased().hasPrefix("screenshot") || $0.hasPrefix("Bildschirmfoto") }) {
            noun = "screenshots"
        } else if inputs.allSatisfy({ ["heic", "heif", "jpg", "jpeg", "dng"].contains($0.pathExtension.lowercased()) }) {
            noun = "photos"
        } else if types.count == inputs.count, types.allSatisfy({ $0.conforms(to: .image) }) {
            noun = "images"
        } else if types.count == inputs.count, types.allSatisfy({ $0.conforms(to: .pdf) }) {
            noun = "PDFs"
        } else if types.count == inputs.count, types.allSatisfy({ $0.conforms(to: .movie) }) {
            noun = "videos"
        } else {
            noun = "files"
        }
        return "\(inputs.count) \(noun)"
    }
}

public enum RuleRunner {
    /// Runs `rule` on `inputs` through the same engine as the wheel (documents and PDFs in the isolated child, up to
    /// `maxParallel` at once, `options.progress` for the toast), into the rule's output folder. Then, if the rule says
    /// so, moves the originals of the files that worked to `trash` (the same Trash path as Undo) and records them in the
    /// history entries, so Undo puts them back. Never throws.
    public static func run(
        _ rule: FolderRule,
        on inputs: [URL],
        engine: ConversionEngine = .shared,
        registry: ToolRegistry = .shared,
        trash: some TrashCan,
        options: ConversionOptions = .init(),
        maxParallel: Int = 4,
        helper: String = "konvert-cli",
        batch: UUID = UUID(),
        now: @Sendable () -> Date = { Date() }
    ) async -> RuleRun {
        if let spec = rule.renameSpec { return await rename(rule, inputs, spec: spec, batch: batch, time: now()) }
        let directory = rule.outputDirectory
        var result: BatchResult
        if case .subfolder = rule.output, let error = makeFolder(directory) {
            result = BatchResult(errors: inputs.map { _ in error },
                                 items: inputs.map { BatchItem(inputs: [$0], status: .failed(error)) })
        } else {
            result = await convert(rule, inputs, engine: engine, registry: registry, options: options,
                                   directory: directory, maxParallel: maxParallel, helper: helper)
        }

        var trashed: [URL: URL] = [:]
        var trashError: String?
        if rule.original == .trash {
            // Only originals whose item made a file: a failure or "nothing to gain" keeps its original.
            let done = result.items.filter { $0.status == .ok && !$0.outputs.isEmpty }.flatMap(\.inputs)
            if !done.isEmpty, !Task.isCancelled {
                let moved = await trash.recycle(done)
                trashed = moved.moved
                trashError = moved.error
            }
        }

        let place: String? = if case .subfolder(let name) = rule.output { name } else { nil }
        let entries = HistoryEntry.make(result, action: rule.action, batch: batch, time: now(), place: place).map { entry in
            var entry = entry
            entry.rule = rule.id
            entry.trashedInputs = entry.inputs.compactMap { path in
                let original = URL(fileURLWithPath: path)
                guard let inTrash = trashed.first(where: { $0.key.standardizedFileURL.path == original.standardizedFileURL.path })?.value,
                      let file = FileIdentity.of(inTrash) else { return nil }
                return HistoryEntry.Trashed(path: path, trashPath: inTrash.path, file: file)
            }
            return entry
        }
        let trashedInputs = inputs.filter { input in trashed.keys.contains { $0.standardizedFileURL.path == input.standardizedFileURL.path } }
        return RuleRun(rule: rule, inputs: inputs, result: result, entries: entries, trashed: trashedInputs, trashError: trashError)
    }

    private static func convert(_ rule: FolderRule, _ inputs: [URL], engine: ConversionEngine, registry: ToolRegistry,
                                options: ConversionOptions, directory: URL, maxParallel: Int, helper: String) async -> BatchResult {
        let failed = { (message: String) in
            BatchResult(errors: inputs.map { _ in message }, items: inputs.map { BatchItem(inputs: [$0], status: .failed(message)) })
        }
        switch rule.action.kind {
        case .format:
            guard let format = Format.with(id: rule.action.id), format != .combinedPDF else {
                return failed("Konvert doesn't know the format \(rule.action.name) any more")
            }
            if format.isPack {
                // One archive per file: the files of a rule are separate arrivals, not one selection.
                var result = BatchResult()
                for input in inputs where !Task.isCancelled {
                    result.append(await engine.convertAll([input], to: format, options: options, into: directory))
                }
                return result
            }
            return await engine.convertAll(inputs, to: format, options: options, into: directory, maxParallel: maxParallel)
        case .tool:
            guard let tool = registry.tool(id: rule.action.id) else {
                return failed("Konvert doesn't have the tool \(rule.action.name) any more")
            }
            return await registry.runAll(tool, on: inputs, options: options, into: directory, maxParallel: maxParallel,
                                         helper: helper)
        }
    }

    /// A Rename rule (T17s): each file in place, in date order. With `{n}` in the template a file takes the next number
    /// whose name is free (a later scan becomes "Scan 2026-10-20 03", not "Scan 2026-10-20 01 2"); without it, a name
    /// that's taken gets Finder's " 2". One history entry for the run, which Undo renames back. Never overwrites.
    static func rename(_ rule: FolderRule, _ inputs: [URL], spec: RenameSpec, batch: UUID, time: Date) async -> RuleRun {
        let counting = (try? RenameTemplate(spec.template))?.usesCounter ?? false
        let ordered = RenamePlan.sorted(await RenameItem.load(inputs, dates: spec.needsDates), by: spec.sort)
        var result = BatchResult()
        var renamed: [HistoryEntry.Renamed] = []
        var counter = spec.start
        for item in ordered {
            guard !Task.isCancelled else {
                result.cancelled += 1
                result.items.append(BatchItem(inputs: [item.url], status: .cancelled))
                continue
            }
            var plan: RenamePlan
            var single = spec
            single.numberConflicts = !counting
            repeat {
                single.start = counter
                plan = RenamePlan.make([item], spec: single)
                if counting, plan.conflicts > 0 { counter += 1 } else { break }
            } while counter < spec.start + 10_000
            if counting { counter += 1 }
            let row = plan.rows[0]
            if let problem = row.problem {
                let message = "\(item.name): \(problem.text)"
                result.errors.append(message)
                result.items.append(BatchItem(inputs: [item.url], status: .failed(message)))
            } else if !row.isChange {
                result.skipped.append("\(item.name) already has that name")
                result.items.append(BatchItem(inputs: [item.url], status: .skipped("already has that name")))
            } else {
                let outcome = RenameBatch.apply(plan.moves)
                if let error = outcome.error {
                    result.errors.append(error)
                    result.items.append(BatchItem(inputs: [item.url], status: .failed(error)))
                } else {
                    result.outputs.append(row.target)
                    result.items.append(BatchItem(inputs: [item.url], outputs: [row.target], status: .ok))
                    renamed += outcome.done.map { HistoryEntry.Renamed(from: $0.move.from.path, to: $0.move.to.path, file: $0.file) }
                }
            }
        }
        let entry = HistoryEntry(time: time, batch: batch, action: rule.action, inputs: ordered.map(\.url.path),
                                 result: result.errors.isEmpty ? (result.cancelled > 0 ? .cancelled : .ok) : .failed,
                                 message: result.errors.first, renamed: renamed, rule: rule.id)
        return RuleRun(rule: rule, inputs: inputs, result: result, entries: [entry], trashed: [], trashError: nil)
    }

    /// Makes the rule's subfolder; the message when that fails.
    private static func makeFolder(_ directory: URL) -> String? {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return nil
        } catch {
            return "Couldn't make the folder \(directory.lastPathComponent): \(error.localizedDescription)"
        }
    }
}
