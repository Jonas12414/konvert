import Foundation
import KonvertCore
import PDFKit

/// Headless access to the engine, for testing every conversion without the wheel.
///   konvert-cli formats <file>...
///   konvert-cli convert <file>... --to <format> [--out <dir>] [--quality 0.85]
///                                               --to zip|7z|tar.gz|tar.xz with several files (not all archives):
///                                               one archive of all of them; --to extract: unpack an archive
///   konvert-cli convert ... --json              one JSON result line (what the app's child process uses), after
///                                               {"progress":0.3} lines from converters that report progress
///   konvert-cli combine <file>... [--out <dir>] [--quality 0.85] [--json]
///   konvert-cli tools <file>...                 tool ids offered for the selection (the ⇧⌥ wheel)
///   konvert-cli tool <id> <file>... [--out <dir>] [--quality 0.85] [--json]
///                                               prints the result path, or the text (read-qr, ocr-copy); with
///                                               --json, OCR prints {"progress":0.3} lines before the result
///   konvert-cli tool fit-whatsapp|fit-mail <file>...    Fit for… (T17y): a copy under 16 MB / 20 MB, "<name> (WhatsApp).mp4"
///   konvert-cli tool fit-custom <file>... --target 5MB  (video → MP4, photos → JPEG, PDFs → PDF); prints the path and
///                                               "(14.8 MB ✓ fits)", or the smallest result with "✗ still over …"
///   konvert-cli tool scan-pdf <file>... [--no-cleanup]
///                                               Scans → searchable PDF (T17v): all files → one "<first> (scan).pdf"
///                                               (ordered by name, or by EXIF time for camera names), with its note
///                                               "4 pages · 1 blank removed · searchable"
///   konvert-cli matrix <file> [--out <dir>] [--timeout 60] [--json] [--no-tools]
///                                               every offered format (archive slices included) and tool, each in
///                                               a child process; a folder works too
///   konvert-cli promised <file>... [--to <format> | --tool <id>] [--out <dir>]
///                                               simulate a file-promise drag (Photos, Mail): both wheels for the
///                                               files' types; with --to/--tool, the drop into --out (default ~/Downloads)
///   konvert-cli watch <folder> (--to <format> | --tool <id> | --rename 'Scan {date} {n:2}') [--ext heic,heif] [--name 'Screenshot*']
///                     [--subfolder Converted] [--trash-into <dir>] [--seconds 30] [--quiet 2] [--verbose]
///                                               a folder rule (T17o) in this process: the same watcher, settle wait,
///                                               loop guard and runner as the app, one line per run; no history, and
///                                               originals only ever go to --trash-into (never the real Trash).
///                                               Refuses ~/Downloads, ~/Desktop and ~/Documents: for test folders.
///   konvert-cli trim <file> --in 1.2 --out 8.5 [--exact] [--into <dir>] [--json]
///                                               Trim… (T17p) without the window: fast = lossless copy from the keyframe
///                                               at or before --in, --exact = re-encode, starts on the frame. Prints the
///                                               result path, then where it really starts and ends.
///   (speed: konvert-cli tool speed-0.5x|speed-1.5x|speed-2x <file>)
///   konvert-cli slideshow <file>... [--seconds 3] [--size 1080p|720p|square] [--gif] [--crossfade] [--ken-burns]
///                     [--order date|name] [--out <dir>] [--json]
///                                               Slideshow (T17x): photos and/or clips → one "<first> (slideshow).mp4"
///                                               (H.264, 30 fps) or .gif (≤ 15 fps), with its note "3 photos · 0:09".
///                                               `tool slideshow <file>...` runs the defaults (3 s, 1080p, cuts, MP4).
///   konvert-cli rename <file-or-folder>... --template '{date} Lisbon {n:2}' [--start 1] [--sort name|date|selection]
///                     | --find <text> --replace <text> [--regex] [--case-sensitive]
///                     | --case lower|upper|title|sentence [--trim] [--underscores]
///                     [--ext keep|lower|<new>] [--number-conflicts] [--locale de_DE] [--dry-run] [--json]
///                                               Rename… (T17s) without the window: the preview table (old → new, conflicts
///                                               and invalid names marked), then the renames unless --dry-run. Refuses
///                                               while anything conflicts; never overwrites. No history (only the app
///                                               writes it).
///   konvert-cli version [--describe '<git describe --long>'] [--count <n>] [--fallback VERSION] [--env]
///                                               T17w: the version a package gets (tag, else the VERSION file; build =
///                                               commit count); --env prints MARKETING_VERSION=… lines for the scripts
///   konvert-cli licenses [<LICENSES dir>] [--check <tools dir>] [--source-offer <url>]
///                                               T17w: the third-party notices as text; --check fails (exit 1) when a
///                                               bundled tool has no notice
@main
struct KonvertCLI {
    static let engine = ConversionEngine.shared
    static let registry = ToolRegistry.shared

    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else { return usage() }
        let command = args.removeFirst()
        do {
            switch command {
            case "formats": try await formats(args)
            case "convert": try await convert(args)
            case "combine": try await combine(args)
            case "tools": try await toolList(args)
            case "tool": try await tool(args)
            case "matrix": try await matrix(args)
            case "promised": try await promised(args)
            case "watch": try await watch(args)
            case "trim": try await trim(args)
            case "rename": try await rename(args)
            case "slideshow": try await slideshow(args)
            case "version": try version(args)
            case "licenses": try licenses(args)
            default: usage()
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// The wheel's formats; the ones it greys out (silent video → MP3) follow on a second line.
    static func formats(_ args: [String]) async throws {
        let files = try existingFiles(args)
        let formats = engine.formats(for: files) + engine.packFormats(for: files)
        let unavailable = await engine.unavailableFormats(for: files)
        let offered = formats.filter { unavailable[$0] == nil }
        print(offered.isEmpty ? "(no conversions)" : offered.map(\.id).joined(separator: " "))
        let greyed = formats.filter { unavailable[$0] != nil }
        if !greyed.isEmpty {
            print("unavailable: " + greyed.map { "\($0.id) (\(unavailable[$0]!))" }.joined(separator: ", "))
        }
    }

    static func toolList(_ args: [String]) async throws {
        let files = try existingFiles(args)
        let unavailable = await registry.unavailableTools(for: files)
        let tools = registry.tools(for: files)
        let offered = tools.filter { unavailable[$0.id] == nil }
        print(offered.isEmpty ? "(no tools)" : offered.map(\.id).joined(separator: " "))
        let greyed = tools.filter { unavailable[$0.id] != nil }
        if !greyed.isEmpty {
            print("unavailable: " + greyed.map { "\($0.id) (\(unavailable[$0.id]!))" }.joined(separator: ", "))
        }
    }

    static func tool(_ args: [String]) async throws {
        var rest = args
        guard !rest.isEmpty else { throw CLIError("tool <id> <file>... is required") }
        let id = rest.removeFirst()
        guard var tool = registry.tool(id: id) else {
            throw CLIError("unknown tool \(id) (one of: \(registry.tools.map(\.id).joined(separator: ", ")))")
        }
        // Fit to size… (T17y): the size the app's prompt asks for. 5MB, 200KB, 1.5GB, or a bare number of MB.
        if let text = take("--target", from: &rest) {
            guard tool.id == FitTool.customID else { throw CLIError("--target <size> goes with \(FitTool.customID)") }
            guard let bytes = FitTool.parseSize(text) else { throw CLIError("\(text) isn't a size (e.g. 5MB, 200KB, 1.5GB)") }
            tool = FitTool(.custom, bytes: bytes)
        } else if tool.id == FitTool.customID {
            throw CLIError("\(FitTool.customID) needs --target <size>, e.g. --target 5MB")
        }
        let out = take("--out", from: &rest).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let quality = take("--quality", from: &rest).flatMap(Double.init) ?? 0.85
        let json = takeFlag("--json", from: &rest)
        let cleanup = !takeFlag("--no-cleanup", from: &rest)
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        // The app's child protocol: per-page progress lines (OCR), flushed at once, before the result line.
        let progress: (@Sendable (Double) -> Void)? = json ? { @Sendable value in printFlushed(ChildProgress.line(value)) } : nil
        let files = try existingFiles(rest)
        // Scans → searchable PDF takes them all at once: one run, one result.
        for group in tool.combinesSelection ? [files] : files.map({ [$0] }) {
            let start = Date()
            do {
                switch try await registry.run(tool, on: group, options: .init(quality: quality, progress: progress,
                                                                              scanCleanup: cleanup), into: out) {
                case .file(let result):
                    if json { printJSON(.init(ok: true, output: result.path, ms: millis(since: start))) } else { print(result.path) }
                case .noted(let result, let note):
                    // Remove blank pages: "removed 2 of 10 pages", Extract images: "12 images".
                    if json { printJSON(.init(ok: true, output: result.path, ms: millis(since: start), note: note)) }
                    else { print("\(result.path)  (\(note))") }
                case .text(let text):
                    if json { printJSON(.init(ok: true, ms: millis(since: start), text: text)) } else { print(text) }
                }
            } catch {
                guard json else { throw error }
                printJSON(.failure(error, ms: millis(since: start)))
            }
        }
    }

    /// `slideshow`: the Slideshow tool with every setting (the ⇧⌥ slice runs the defaults).
    static func slideshow(_ args: [String]) async throws {
        var rest = args
        let usage = "slideshow <file>... [--seconds 3] [--size 1080p|720p|square] [--gif] [--crossfade] [--ken-burns] "
            + "[--order date|name] [--out <dir>] [--json]"
        var spec = SlideshowSpec()
        if let text = take("--seconds", from: &rest) {
            guard let seconds = Double(text), seconds > 0 else { throw CLIError(usage) }
            spec.seconds = min(max(seconds, 0.5), 60)
        }
        if let text = take("--size", from: &rest) {
            guard let size = SlideshowSpec.Size(rawValue: text.lowercased()) else { throw CLIError(usage) }
            spec.size = size
        }
        if let text = take("--order", from: &rest) {
            guard let order = SlideshowSpec.Order(rawValue: text.lowercased()) else { throw CLIError(usage) }
            spec.order = order
        }
        if takeFlag("--gif", from: &rest) { spec.output = .gif }
        if takeFlag("--crossfade", from: &rest) { spec.transition = .crossfade }
        if takeFlag("--ken-burns", from: &rest) { spec.kenBurns = true }
        let out = take("--out", from: &rest).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let json = takeFlag("--json", from: &rest)
        if let flag = rest.first(where: { $0.hasPrefix("--") }) { throw CLIError("unknown option \(flag); \(usage)") }
        let files = try existingFiles(rest)
        let tool = SlideshowTool(spec)
        for file in files where !tool.applies(to: file) {
            throw CLIError("\(file.lastPathComponent): a slideshow takes photos and MOV/MP4/M4V clips")
        }
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        let progress: (@Sendable (Double) -> Void)? = json ? { @Sendable value in printFlushed(ChildProgress.line(value)) } : nil
        let start = Date()
        do {
            let outcome = try await registry.run(tool, on: files, options: .init(progress: progress), into: out)
            guard let result = outcome.file else { throw CLIError("no slideshow made") }
            if json { return printJSON(.init(ok: true, output: result.path, ms: millis(since: start), note: outcome.note)) }
            print(outcome.note.map { "\(result.path)  (\($0))" } ?? result.path)
        } catch {
            guard json else { throw error }
            printJSON(.failure(error, ms: millis(since: start)))
        }
    }

    /// `rename`: the Rename… window's preview and Rename, from the command line (same `RenamePlan`, same `RenameBatch`).
    static func rename(_ args: [String]) async throws {
        var rest = args
        let usage = "rename <file>... (--template '…' | --find <text> --replace <text> | --case lower|upper|title|sentence) "
            + "[--ext keep|lower|<new>] [--number-conflicts] [--dry-run] [--json]"
        var spec = RenameSpec()
        if let template = take("--template", from: &rest) {
            spec.mode = .template
            spec.template = template
        } else if let find = take("--find", from: &rest) {
            spec.mode = .replace
            spec.find = find
            spec.replacement = take("--replace", from: &rest) ?? ""
        } else if let letterCase = take("--case", from: &rest) {
            spec.mode = .changeCase
            guard let parsed = RenameSpec.LetterCase(rawValue: letterCase.lowercased()) else { throw CLIError(usage) }
            spec.letterCase = parsed
        } else if takeFlag("--trim", from: &rest) || takeFlag("--underscores", from: &rest) {
            // --trim / --underscores alone: case mode with the letters unchanged.
            spec.mode = .changeCase
            rest = args
        } else {
            throw CLIError(usage)
        }
        if let start = take("--start", from: &rest) {
            guard let value = Int(start), value >= 0 else { throw CLIError("--start takes a number ≥ 0") }
            spec.start = value
        }
        if let sort = take("--sort", from: &rest) {
            guard let value = RenameSpec.Sort(rawValue: sort) else { throw CLIError("--sort name|date|selection") }
            spec.sort = value
        }
        spec.regex = takeFlag("--regex", from: &rest)
        spec.caseSensitive = takeFlag("--case-sensitive", from: &rest)
        spec.trimSpaces = takeFlag("--trim", from: &rest)
        spec.underscoresToSpaces = takeFlag("--underscores", from: &rest)
        spec.numberConflicts = takeFlag("--number-conflicts", from: &rest)
        if let ext = take("--ext", from: &rest) {
            spec.fileExtension = switch ext.lowercased() {
            case "keep": .keep
            case "lower", "lowercase": .lowercase
            default: .change(ext)
            }
        }
        let locale = take("--locale", from: &rest).map(Locale.init(identifier:)) ?? .current
        let dryRun = takeFlag("--dry-run", from: &rest)
        let json = takeFlag("--json", from: &rest)
        if let flag = rest.first(where: { $0.hasPrefix("--") }) { throw CLIError("unknown option \(flag); \(usage)") }

        let items = await RenameItem.load(try existingFiles(rest), dates: spec.needsDates)
        let plan = RenamePlan.make(items, spec: spec, locale: locale)
        let renamed: RenameOutcome? = !dryRun && plan.canRename ? RenameBatch.apply(plan.moves) : nil
        if json {
            let rows: [[String: Any]] = plan.rows.map { row in
                var line: [String: Any] = ["from": row.item.url.path, "to": row.target.path, "changed": row.isChange,
                                           "date": ISO8601DateFormatter().string(from: row.item.date),
                                           "dateSource": row.item.dateSource.rawValue]
                if let problem = row.problem { line["problem"] = problem.text }
                if row.numbered { line["numbered"] = true }
                return line
            }
            var result: [String: Any] = ["rows": rows, "canRename": plan.canRename, "status": plan.status, "dryRun": dryRun]
            if let renamed { result["renamed"] = renamed.done.count; result["error"] = renamed.error }
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
        } else {
            print(previewTable(plan, locale: locale, dates: spec.needsDates))
            if dryRun { print("dry run: nothing renamed") }
            else if let renamed { print(renamed.toast) }
        }
        fflush(stdout)
        if let error = renamed?.error ?? plan.error { throw CLIError(error) }
        if !dryRun, !plan.canRename {
            throw CLIError(plan.error ?? (plan.changes == 0 && plan.conflicts == 0 && plan.invalid == 0 ? "nothing to rename"
                : "not renamed: resolve the marked names first (or --number-conflicts)"))
        }
    }

    /// The preview as a table: old name → new name, the date and its source (when the template uses it or sorts by
    /// it), and what's wrong. Several folders: the folder's name before each old name.
    static func previewTable(_ plan: RenamePlan, locale: Locale, dates showDates: Bool) -> String {
        let folders = Set(plan.rows.map(\.item.folder.path))
        let old = plan.rows.map { folders.count > 1 ? "\($0.item.folder.lastPathComponent)/\($0.oldName)" : $0.oldName }
        let width = min(48, old.map(\.count).max() ?? 0)
        let newWidth = min(48, plan.rows.map(\.newName.count).max() ?? 0)
        let dates = DateFormatter()
        dates.locale = locale
        dates.calendar = Calendar(identifier: .gregorian)
        dates.dateFormat = "yyyy-MM-dd HH:mm"
        func pad(_ text: String, _ width: Int) -> String { text + String(repeating: " ", count: max(0, width - text.count)) }
        var lines: [String] = []
        for (index, row) in plan.rows.enumerated() {
            var line = pad(old[index], width) + "  →  " + pad(row.isChange ? row.newName : "(unchanged)", newWidth)
            if showDates { line += "  \(dates.string(from: row.item.date)) \(row.item.dateSource.rawValue)" }
            switch row.problem {
            case .conflict(let reason)?: line += "  ✗ name taken: \(reason)"
            case .invalid(let reason)?: line += "  ✗ invalid: \(reason)"
            case nil: if row.numbered { line += "  (numbered: name was taken)" }
            }
            lines.append(line)
        }
        lines.append(plan.status)
        return lines.joined(separator: "\n")
    }

    /// `trim`: the trim window's export, from the command line (same `MediaTrim` code, same naming).
    static func trim(_ args: [String]) async throws {
        var rest = args
        let usage = "trim <file> --in <seconds> --out <seconds> [--exact] [--into <dir>] [--json]"
        guard let start = take("--in", from: &rest).flatMap(Double.init),
              let end = take("--out", from: &rest).flatMap(Double.init) else { throw CLIError(usage) }
        let mode: TrimMode = takeFlag("--exact", from: &rest) ? .exact : .fast
        let into = take("--into", from: &rest).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let json = takeFlag("--json", from: &rest)
        guard rest.count == 1 else { throw CLIError(usage) }
        let file = try existingFiles(rest)[0]
        guard MediaTrimTool().applies(to: file) else { throw CLIError("trim takes a video (MOV, MP4, M4V) or audio file") }
        if let into { try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true) }
        let began = Date()
        let progress: (@Sendable (Double) -> Void)? = json ? { @Sendable value in printFlushed(ChildProgress.line(value)) } : nil
        do {
            let result = try await MediaTrim.run(file, TrimSpec(start: start, end: end, mode: mode), into: into, progress: progress)
            if json { return printJSON(.init(ok: true, output: result.output.path, ms: millis(since: began))) }
            print(result.output.path)
            var line = "\(result.mode.rawValue): \(TrimEditor.clock(result.start)) – \(TrimEditor.clock(result.end))"
                + String(format: " (%.3f s), %d ms", result.end - result.start, millis(since: began))
            if result.mode == .fast, start - result.start > 0.0005 {
                line += String(format: " · started %.3f s before --in, at the keyframe", start - result.start)
            }
            if result.fellBack { line += " · the keyframe copy didn't land, re-encoded instead" }
            print(line)
        } catch {
            guard json else { throw error }
            printJSON(.failure(error, ms: millis(since: began)))
        }
    }

    static func convert(_ args: [String]) async throws {
        var rest = args
        guard let target = take("--to", from: &rest).flatMap(Format.with(id:)) else {
            throw CLIError("--to <format> is required (one of: \(Format.all.map(\.id).joined(separator: ", ")))")
        }
        let out = take("--out", from: &rest).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let quality = take("--quality", from: &rest).flatMap(Double.init) ?? 0.85
        let json = takeFlag("--json", from: &rest)
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        let progress: (@Sendable (Double) -> Void)? = json ? { @Sendable value in printFlushed(ChildProgress.line(value)) } : nil
        let files = try existingFiles(rest)
        if engine.packsTogether(files, as: target) {
            // Like the wheel: several files and folders → one archive.
            let start = Date()
            do {
                let result = try await engine.pack(files, as: target, options: .init(quality: quality), into: out)
                if json { printJSON(.init(ok: true, output: result.path, ms: millis(since: start))) } else { print(result.path) }
            } catch {
                guard json else { throw error }
                printJSON(.failure(error, ms: millis(since: start)))
            }
            return
        }
        for file in files {
            let start = Date()
            do {
                let result = try await engine.convert(file, to: target, options: .init(quality: quality, progress: progress), into: out)
                if json { printJSON(.init(ok: true, output: result.path, ms: millis(since: start))) } else { print(result.path) }
            } catch {
                guard json else { throw error }
                printJSON(.failure(error, ms: millis(since: start)))
            }
        }
    }

    static func combine(_ args: [String]) async throws {
        var rest = args
        let out = take("--out", from: &rest).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let quality = take("--quality", from: &rest).flatMap(Double.init) ?? 0.85
        let json = takeFlag("--json", from: &rest)
        let files = try existingFiles(rest)
        let start = Date()
        do {
            let result = try await engine.combineToPDF(files, options: .init(quality: quality), into: out)
            if json { printJSON(.init(ok: true, output: result.path, ms: millis(since: start))) } else { print(result.path) }
        } catch {
            guard json else { throw error }
            printJSON(.failure(error, ms: millis(since: start)))
        }
    }

    static func millis(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }

    static let stdoutLock = NSLock()

    /// stdout is block-buffered in a pipe: without the flush the parent would see progress only at the end.
    @Sendable static func printFlushed(_ line: String) {
        stdoutLock.withLock {
            print(line)
            fflush(nil)
        }
    }

    static func printJSON(_ result: ChildResult) {
        let data = (try? JSONEncoder().encode(result)) ?? Data()
        print(String(decoding: data, as: UTF8.self))
    }

    static func takeFlag(_ flag: String, from args: inout [String]) -> Bool {
        guard let i = args.firstIndex(of: flag) else { return false }
        args.remove(at: i)
        return true
    }

    /// Every offered format, then every offered tool (rows `tool:<id>`), each in its own child process
    /// (this same binary) so a hang or crash on one file costs one row, not the run. A "nothing to gain"
    /// result (already small, no QR code) is a skip, not a failure.
    static func matrix(_ args: [String]) async throws {
        var rest = args
        let outArg = take("--out", from: &rest)
        let timeout = take("--timeout", from: &rest).flatMap(Double.init) ?? ConversionEngine.isolatedTimeout
        let json = takeFlag("--json", from: &rest)
        let withTools = !takeFlag("--no-tools", from: &rest)
        guard let file = try existingFiles(rest).first else { throw CLIError("matrix needs a file") }
        let out = URL(fileURLWithPath: outArg ?? NSTemporaryDirectory() + "konvert-matrix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let helper = selfPath
        var failures = 0
        for format in await engine.availableFormats(for: [file]) + engine.packFormats(for: [file]) {
            let start = Date()
            var row: [String: Any] = ["format": format.id]
            do {
                let result = try await engine.convertIsolated(file, to: format, into: out, tool: helper, timeout: timeout,
                                                              forceIsolation: true)
                let size = totalSize(of: result)
                let pages = result.pathExtension.lowercased() == "pdf" ? PDFDocument(url: result)?.pageCount : nil
                row["ok"] = true; row["ms"] = millis(since: start); row["bytes"] = size
                if let pages { row["pages"] = pages }
                if !json {
                    print(String(format: "  ok   %-5@ %6.0f ms  %@", format.id, Date().timeIntervalSince(start) * 1000,
                                 ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                          + (pages.map { "  \($0) pages" } ?? ""))
                }
            } catch {
                if !recordFailure(error, label: format.id, into: &row, start: start, json: json) { failures += 1 }
            }
            printRow(row, json: json)
        }
        let unavailableTools = await registry.unavailableTools(for: [file])
        for tool in withTools ? registry.tools(for: [file]).filter({ unavailableTools[$0.id] == nil }) : [] {
            let start = Date()
            let label = "tool:\(tool.id)"
            var row: [String: Any] = ["format": label]
            do {
                let outcome = try await registry.runIsolated(tool, on: file, into: out, helper: helper, timeout: timeout,
                                                             forceIsolation: true)
                row["ok"] = true; row["ms"] = millis(since: start)
                switch outcome {
                case .file(let result), .noted(let result, _):
                    let size = totalSize(of: result)
                    row["bytes"] = size
                    if let note = outcome.note { row["note"] = note }
                    if !json {
                        print(String(format: "  ok   %-18@ %6.0f ms  %@", label, Date().timeIntervalSince(start) * 1000,
                                     ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                              + (outcome.note.map { "  \($0)" } ?? ""))
                    }
                case .text(let text):
                    // The text itself may be private (a ticket URL); the matrix only records its length.
                    row["bytes"] = text.utf8.count
                    if !json {
                        print(String(format: "  ok   %-18@ %6.0f ms  %ld characters of text", label,
                                     Date().timeIntervalSince(start) * 1000, text.count))
                    }
                }
            } catch {
                if !recordFailure(error, label: label, into: &row, start: start, json: json) { failures += 1 }
            }
            printRow(row, json: json)
        }
        if !json { print("output: \(out.path)") }
        if failures > 0 { exit(1) }
    }

    /// The files are "promised" by type, then copied into a private temp folder at the drop, as Photos or
    /// Mail would write them, converted into --out, and the temp copies are deleted. Same code as the app.
    static func promised(_ args: [String]) async throws {
        var rest = args
        let target = try take("--to", from: &rest).map { id in
            guard let format = Format.with(id: id) else {
                throw CLIError("unknown format \(id) (one of: \(Format.all.map(\.id).joined(separator: ", ")))")
            }
            return format
        }
        let tool = try take("--tool", from: &rest).map { id in
            guard let tool = registry.tool(id: id) else {
                throw CLIError("unknown tool \(id) (one of: \(registry.tools.map(\.id).joined(separator: ", ")))")
            }
            return tool
        }
        let out = take("--out", from: &rest).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? PromisedDrop.downloadsFolder
        let files = try existingFiles(rest)
        let types = FilePromise.contentTypes(forPromised: files.map { ConversionEngine.contentType(of: $0)?.identifier ?? "" })
        let formats = engine.formats(forTypes: types)
        let tools = registry.tools(forTypes: types)
        print("wheel: " + (formats.isEmpty ? "(no conversions)" : formats.map(\.id).joined(separator: " ")))
        print("tools: " + (tools.isEmpty ? "(no tools)" : tools.map(\.id).joined(separator: " ")))
        guard target != nil || tool != nil else { return }
        let drop = try PromisedDrop(source: CopiedFiles(files: files))
        let result = if let tool {
            await drop.run(tool, registry: registry, into: out)
        } else {
            await drop.run(to: target!, into: out, engine: engine)
        }
        result.outputs.forEach { print($0.path) }
        result.texts.forEach { print($0) }
        result.skipped.forEach { print("skipped: \($0)") }
        print("temp folder removed: \(!FileManager.default.fileExists(atPath: drop.folder.path))")
        if !result.errors.isEmpty { throw CLIError(result.errors.joined(separator: "; ")) }
    }

    /// Plays the source app of a promise drag with files from disk.
    struct CopiedFiles: FilePromiseSource {
        let files: [URL]
        var promisedCount: Int { files.count }

        func receive(into folder: URL, deliver: @escaping @Sendable (Result<URL, any Error>) -> Void) {
            for file in files {
                deliver(Result {
                    let copy = folder.appendingPathComponent(file.lastPathComponent)
                    try FileManager.default.copyItem(at: file, to: copy)
                    return copy
                })
            }
        }
    }

    // MARK: helpers

    /// This binary, for matrix child processes.
    static var selfPath: String { Bundle.main.executableURL?.path ?? CommandLine.arguments[0] }

    /// Fills a failed matrix row. Returns true when it was only a skip ("nothing to gain").
    static func recordFailure(_ error: any Error, label: String, into row: inout [String: Any], start: Date, json: Bool) -> Bool {
        let skipped: Bool
        if case ConversionError.nothingToGain = error { skipped = true } else { skipped = false }
        row["ok"] = false; row["ms"] = millis(since: start); row["error"] = error.localizedDescription
        if skipped { row["skipped"] = true }
        if !json { print("  \(skipped ? "skip" : "FAIL") \(label)  \(error.localizedDescription)") }
        return skipped
    }

    static func printRow(_ row: [String: Any], json: Bool) {
        guard json, let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        print(String(decoding: data, as: UTF8.self))
    }

    /// File size, or the sum of the files inside for folder outputs (PDF pages).
    static func totalSize(of url: URL) -> Int { Int(FileSize.total(of: url)) }

    /// `watch`: one folder rule, run in this process until `--seconds` pass.
    static func watch(_ args: [String]) async throws {
        var rest = args
        let action: HistoryEntry.Action
        let renameTemplate = take("--rename", from: &rest)
        if renameTemplate != nil {
            action = RuleActions.rename
        } else if let id = take("--to", from: &rest) {
            guard let format = Format.with(id: id) else { throw CLIError("unknown format \(id)") }
            action = .format(format)
        } else if let id = take("--tool", from: &rest) {
            guard let tool = registry.tool(id: id) else { throw CLIError("unknown tool \(id)") }
            action = .tool(tool)
        } else {
            throw CLIError("watch needs --to <format>, --tool <id> or --rename '<template>'")
        }
        let extensions = take("--ext", from: &rest).map(RuleFilter.extensions(from:)) ?? []
        let name = take("--name", from: &rest) ?? ""
        let output = take("--subfolder", from: &rest).map(RuleOutput.subfolder) ?? .nextToOriginal
        let trashInto = take("--trash-into", from: &rest).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let seconds = take("--seconds", from: &rest).flatMap(Double.init) ?? 30
        let quiet = take("--quiet", from: &rest).flatMap(Double.init) ?? SettleDetector.defaultQuietPeriod
        let verbose = takeFlag("--verbose", from: &rest)
        guard rest.count == 1 else { throw CLIError("watch takes one folder") }
        let folder = RulePaths.canonical(URL(fileURLWithPath: rest[0], isDirectory: true))
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CLIError("no folder at \(folder.path)")
        }
        let home = RulePaths.canonical(FileManager.default.homeDirectoryForCurrentUser)
        for personal in ["Downloads", "Desktop", "Documents"] {
            let path = home.appendingPathComponent(personal).path
            if folder.path == path || folder.path.hasPrefix(path + "/") {
                throw CLIError("watch is for test folders; use the app's Settings → Rules for ~/\(personal)")
            }
        }
        let rule = FolderRule(folder: folder, filter: RuleFilter(extensions: extensions, namePattern: name), action: action,
                              output: output, original: trashInto == nil ? .keep : .trash, renameTemplate: renameTemplate)
        if let problem = rule.problem() { throw CLIError(problem) }
        let trash = FolderTrashCan(folder: trashInto ?? folder)
        let watcher = RuleWatcher(timing: RuleWatcher.Timing(quietPeriod: quiet),
                                  log: { line in
                                      guard verbose else { return }
                                      print("· \(line)")
                                      fflush(stdout)
                                  }) { rule, files in
            let run = await RuleRunner.run(rule, on: files, trash: trash)
            print(run.toast ?? "\(rule.title): nothing to do for \(files.count) file(s)")
            for output in run.result.outputs { print("  → \(output.lastPathComponent)") }
            fflush(stdout)
            return run.result.outputs
        }
        print("watching \(folder.path) for \(Int(seconds)) s: \(rule.title) · \(rule.detail)")
        fflush(stdout)
        watcher.setRules([rule])
        try await Task.sleep(for: .seconds(seconds))
        watcher.stop()
        print("stopped")
    }

    /// `watch --trash-into`: "the Trash" is a folder of your choosing (one slot per file), never the real one.
    struct FolderTrashCan: TrashCan {
        let folder: URL

        func recycle(_ urls: [URL]) async -> TrashResult {
            var moved: [URL: URL] = [:]
            var failure: String?
            for url in urls {
                do {
                    let slot = folder.appendingPathComponent(".konvert-trash/\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
                    let target = slot.appendingPathComponent(url.lastPathComponent)
                    try FileManager.default.moveItem(at: url, to: target)
                    moved[url] = target
                } catch {
                    failure = error.localizedDescription
                }
            }
            return TrashResult(moved: moved, error: failure)
        }
    }

    struct CLIError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// T17w: `Scripts/package_app.sh` passes what git says; the parsing lives in `ReleaseVersion` (tested).
    static func version(_ args: [String]) throws {
        var rest = args
        let describe = take("--describe", from: &rest).flatMap { $0.isEmpty ? nil : $0 }
        let count = take("--count", from: &rest).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let fallback = try take("--fallback", from: &rest).map { try String(contentsOfFile: $0, encoding: .utf8) }
        let env = takeFlag("--env", from: &rest)
        guard rest.isEmpty else { throw CLIError("unexpected arguments: \(rest.joined(separator: " "))") }
        let version = ReleaseVersion.resolve(describe: describe, commitCount: count, fallbackFile: fallback)
        if env {
            print(version.shellAssignments)
        } else {
            print("\(version.marketing) (\(version.build)) · \(version.describe)\(version.isRelease ? "" : " · not a release build")")
        }
    }

    /// T17w: the notices of a LICENSES folder (default: the packaged app's, else ./LICENSES); `--check <dir>` lists the
    /// executables in a tools folder that no notice covers and fails when there are any.
    static func licenses(_ args: [String]) throws {
        var rest = args
        let check = take("--check", from: &rest)
        let sourceOffer = take("--source-offer", from: &rest)
        let folder = rest.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let notices = folder.map { LicenseNotices.load(from: $0, sourceOfferURL: sourceOffer) }
            ?? (LicenseNotices.bundled().isEmpty
                ? LicenseNotices.load(from: URL(fileURLWithPath: "LICENSES", isDirectory: true), sourceOfferURL: sourceOffer)
                : LicenseNotices.bundled())
        guard !notices.isEmpty else { throw CLIError("no licence notices found") }
        if let check {
            let tools = ((try? FileManager.default.contentsOfDirectory(atPath: check)) ?? [])
                .filter { !$0.hasPrefix(".") && FileManager.default.isExecutableFile(atPath: check + "/" + $0) }
            let missing = LicenseNotices.uncovered(tools: tools, by: notices)
            guard missing.isEmpty else {
                throw CLIError("no LICENSES notice covers: \(missing.joined(separator: ", ")) (add Applies-To)")
            }
            print("\(tools.count) bundled tool(s) covered by \(notices.count) notice(s)")
            return
        }
        print(LicenseNotices.plainText(notices))
    }

    static func take(_ flag: String, from args: inout [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        let value = args[i + 1]
        args.removeSubrange(i...(i + 1))
        return value
    }

    static func existingFiles(_ paths: [String]) throws -> [URL] {
        guard !paths.isEmpty else { throw CLIError("no input files") }
        return try paths.map { path in
            guard FileManager.default.fileExists(atPath: path) else { throw CLIError("no such file: \(path)") }
            return URL(fileURLWithPath: path)
        }
    }

    static func usage() {
        print("""
        usage: konvert-cli formats <file-or-folder>...
               konvert-cli convert <file-or-folder>... --to <format> [--out <dir>] [--quality 0.85] [--json]
                   (--to extract unpacks an archive; zip|7z|tar.gz|tar.xz with several items packs them into one)
               konvert-cli combine <file>... [--out <dir>] [--quality 0.85] [--json]
               konvert-cli tools <file>...
               konvert-cli tool <id> <file>... [--out <dir>] [--quality 0.85] [--json]
               konvert-cli tool fit-whatsapp|fit-mail <file>...   |   tool fit-custom <file>... --target 5MB
               konvert-cli matrix <file> [--out <dir>] [--timeout 60] [--json] [--no-tools]
               konvert-cli promised <file>... [--to <format> | --tool <id>] [--out <dir>]
               konvert-cli watch <folder> (--to <format> | --tool <id> | --rename '<template>') [--ext heic,heif] [--name 'Screenshot*']
                   [--subfolder Converted] [--trash-into <dir>] [--seconds 30] [--quiet 2] [--verbose]
               konvert-cli trim <video-or-audio> --in <seconds> --out <seconds> [--exact] [--into <dir>] [--json]
               konvert-cli slideshow <file>... [--seconds 3] [--size 1080p|720p|square] [--gif] [--crossfade] [--ken-burns]
                   [--order date|name] [--out <dir>] [--json]
               konvert-cli rename <file>... (--template '{date} {n:2}' [--start 1] [--sort name|date|selection]
                   | --find <text> --replace <text> [--regex] [--case-sensitive]
                   | --case lower|upper|title|sentence [--trim] [--underscores])
                   [--ext keep|lower|<new>] [--number-conflicts] [--locale de_DE] [--dry-run] [--json]
               konvert-cli version [--describe '<git describe --tags --long --dirty>'] [--count <n>] [--fallback VERSION] [--env]
               konvert-cli licenses [<LICENSES dir>] [--check <tools dir>] [--source-offer <url>]
        """)
        exit(2)
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(1)
    }
}
