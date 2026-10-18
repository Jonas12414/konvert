import Foundation
import KonvertCore

/// Headless access to the engine, for testing every conversion without the wheel.
///   konvert-cli formats <file>...
///   konvert-cli convert <file>... --to <format> [--out <dir>] [--quality 0.85]
///   konvert-cli matrix <file> [--out <dir>]     convert to every offered format, report pass/fail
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
            case "matrix": try await matrix(args)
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
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        for file in try existingFiles(rest) {
            let result = try await engine.convert(file, to: target, options: .init(quality: quality), into: out)
            print(result.path)
        }
    }

    static func matrix(_ args: [String]) async throws {
        var rest = args
        let outArg = take("--out", from: &rest)
        guard let file = try existingFiles(rest).first else { throw CLIError("matrix needs a file") }
        let out = URL(fileURLWithPath: outArg ?? NSTemporaryDirectory() + "konvert-matrix-\(file.deletingPathExtension().lastPathComponent)",
                      isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var failures = 0
        for format in engine.formats(for: [file]) {
            let start = Date()
            do {
                let result = try await engine.convert(file, to: format, into: out)
                let size = totalSize(of: result)
                print(String(format: "  ok   %-5@ %6.0f ms  %@", format.id, Date().timeIntervalSince(start) * 1000,
                             ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))
            } catch {
                failures += 1
                print("  FAIL \(format.id)  \(error.localizedDescription)")
            }
        }
        print("output: \(out.path)")
        if failures > 0 { exit(1) }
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
               konvert-cli convert <file>... --to <format> [--out <dir>] [--quality 0.85]
               konvert-cli matrix <file> [--out <dir>]
        """)
        exit(2)
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(1)
    }
}
