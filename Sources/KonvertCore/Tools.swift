import Foundation

/// Helper command-line tools (cwebp, ffmpeg, ...). Release builds ship them in
/// Contents/Resources/Tools; dev builds fall back to Homebrew.
public enum Tools {
    public static func path(_ name: String) -> String? {
        var candidates: [String] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("Tools/\(name)").path)
        }
        candidates += ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a tool to completion. stderr goes to a temp file, so chatty tools can't
    /// fill a pipe buffer and deadlock.
    public static func run(_ name: String, _ arguments: [String]) async throws {
        guard let executable = path(name) else { throw ConversionError.toolMissing(name) }
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("konvert-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: log)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = logHandle
            process.terminationHandler = { finished in
                try? logHandle.close()
                let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                try? FileManager.default.removeItem(at: log)
                if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    let tail = output.split(separator: "\n").suffix(3).joined(separator: " ")
                    continuation.resume(throwing: ConversionError.toolFailed(tool: name, message: tail))
                }
            }
            do {
                try process.run()
            } catch {
                try? logHandle.close()
                continuation.resume(throwing: error)
            }
        }
    }
}
