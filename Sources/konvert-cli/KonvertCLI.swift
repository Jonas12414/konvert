import Foundation
import KonvertCore
import PDFKit

/// Headless access to the engine, for testing every conversion without the wheel.
///   konvert-cli formats <file>...
///   konvert-cli convert <file>... --to <format> [--out <dir>] [--quality 0.85]
///   konvert-cli convert ... --json              one JSON result line (what the app's child process uses)
///   konvert-cli combine <file>... [--out <dir>] [--quality 0.85] [--json]
///   konvert-cli matrix <file> [--out <dir>] [--timeout 60] [--json]
///                                               convert to every offered format, each in a child process
///   konvert-cli promised <file>... [--to <format>] [--out <dir>]
///                                               simulate a file-promise drag (Photos, Mail): the wheel for the
///                                               files' types; with --to, the drop into --out (default ~/Downloads)
@main
struct KonvertCLI {
    static let engine = ConversionEngine.shared

    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else { return usage() }
        let command = args.removeFirst()
        do {
            switch command {
            case "formats": try formats(args)
            case "convert": try await convert(args)
            case "combine": try await combine(args)
            case "matrix": try await matrix(args)
            case "promised": try await promised(args)
            default: usage()
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    static func formats(_ args: [String]) throws {
        let files = try existingFiles(args)
        let formats = engine.formats(for: files)
        print(formats.isEmpty ? "(no conversions)" : formats.map(\.id).joined(separator: " "))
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
        for file in try existingFiles(rest) {
            let start = Date()
            do {
                let result = try await engine.convert(file, to: target, options: .init(quality: quality), into: out)
                if json { printJSON(.init(ok: true, output: result.path, ms: millis(since: start))) } else { print(result.path) }
            } catch {
                guard json else { throw error }
                printJSON(.init(ok: false, error: error.localizedDescription, ms: millis(since: start)))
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
            printJSON(.init(ok: false, error: error.localizedDescription, ms: millis(since: start)))
        }
    }

    static func millis(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }

    static func printJSON(_ result: ChildResult) {
        let data = (try? JSONEncoder().encode(result)) ?? Data()
        print(String(decoding: data, as: UTF8.self))
    }

    static func takeFlag(_ flag: String, from args: inout [String]) -> Bool {
        guard let i = args.firstIndex(of: flag) else { return false }
        args.remove(at: i)
        return true
    }

    /// Every offered format, each conversion in its own child process (this same binary) so a hang
    /// or crash on one file costs one row, not the run.
    static func matrix(_ args: [String]) async throws {
        var rest = args
        let outArg = take("--out", from: &rest)
        let timeout = take("--timeout", from: &rest).flatMap(Double.init) ?? ConversionEngine.isolatedTimeout
        let json = takeFlag("--json", from: &rest)
        guard let file = try existingFiles(rest).first else { throw CLIError("matrix needs a file") }
        let out = URL(fileURLWithPath: outArg ?? NSTemporaryDirectory() + "konvert-matrix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let tool = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
        var failures = 0
        for format in engine.formats(for: [file]) {
            let start = Date()
            var row: [String: Any] = ["format": format.id]
            do {
                let result = try await engine.convertIsolated(file, to: format, into: out, tool: tool, timeout: timeout,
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
                failures += 1
                row["ok"] = false; row["ms"] = millis(since: start); row["error"] = error.localizedDescription
                if !json { print("  FAIL \(format.id)  \(error.localizedDescription)") }
            }
            if json, let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) {
                print(String(decoding: data, as: UTF8.self))
            }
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
        let out = take("--out", from: &rest).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? PromisedDrop.downloadsFolder
        let files = try existingFiles(rest)
        let types = FilePromise.contentTypes(forPromised: files.map { ConversionEngine.contentType(of: $0)?.identifier ?? "" })
        let formats = engine.formats(forTypes: types)
        print("wheel: " + (formats.isEmpty ? "(no conversions)" : formats.map(\.id).joined(separator: " ")))
        guard let target else { return }
        let drop = try PromisedDrop(source: CopiedFiles(files: files))
        let result = await drop.run(to: target, into: out, engine: engine)
        result.outputs.forEach { print($0.path) }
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

    /// File size, or the sum of the files inside for folder outputs (PDF pages).
    static func totalSize(of url: URL) -> Int {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        guard (try? url.resourceValues(forKeys: keys))?.isDirectory == true else {
            return (try? url.resourceValues(forKeys: keys).fileSize) ?? 0
        }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))?.allObjects as? [URL] ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: keys).fileSize) ?? 0) }
    }

    struct CLIError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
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
        usage: konvert-cli formats <file>...
               konvert-cli convert <file>... --to <format> [--out <dir>] [--quality 0.85] [--json]
               konvert-cli combine <file>... [--out <dir>] [--quality 0.85] [--json]
               konvert-cli matrix <file> [--out <dir>] [--timeout 60] [--json]
               konvert-cli promised <file>... [--to <format>] [--out <dir>]
        """)
        exit(2)
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(1)
    }
}
