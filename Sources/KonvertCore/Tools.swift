import Foundation

/// Helper command-line tools (cwebp, ffmpeg, ...). Release builds ship them in
/// Contents/Resources/Tools; dev builds fall back to Homebrew.
public enum Tools {
    public static func path(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        var candidates: [String] = []
        // Sibling helper executables (konvert-cli lives next to the app binary in Contents/MacOS,
        // and next to the test/dev binaries in .build).
        if let directory = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(directory.appendingPathComponent(name).path)
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("Tools/\(name)").path)
        }
        candidates += ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a tool to completion. stderr goes to a temp file, so chatty tools can't fill a
    /// pipe buffer and deadlock. `onStdoutLine` receives stdout line by line (ffmpeg -progress).
    /// With `timeout`, a tool still running after that many seconds is killed (SIGTERM, then SIGKILL
    /// after 2 s) and `ConversionError.timedOut` is thrown. A tool that dies from a signal throws
    /// `ConversionError.crashed`.
    public static func run(_ name: String, _ arguments: [String], timeout: TimeInterval? = nil,
                           environment: [String: String]? = nil,
                           onStdoutLine: (@Sendable (Substring) -> Void)? = nil) async throws {
        _ = try await execute(name, arguments, captureStdout: false, timeout: timeout, environment: environment,
                              onStdoutLine: onStdoutLine)
    }

    /// Runs a tool and returns its stdout. Same timeout behaviour as `run`.
    public static func capture(_ name: String, _ arguments: [String], timeout: TimeInterval? = nil,
                               environment: [String: String]? = nil) async throws -> String {
        try await execute(name, arguments, captureStdout: true, timeout: timeout, environment: environment, onStdoutLine: nil)
    }

    private final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var fired: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func fire() { lock.lock(); value = true; lock.unlock() }
    }

    private static func execute(_ name: String, _ arguments: [String], captureStdout: Bool,
                                timeout: TimeInterval?, environment: [String: String]?,
                                onStdoutLine: (@Sendable (Substring) -> Void)?) async throws -> String {
        guard let executable = path(name) else { throw ConversionError.toolMissing(name) }
        let fm = FileManager.default
        let stderrLog = fm.temporaryDirectory.appendingPathComponent("konvert-\(UUID().uuidString).err")
        let stdoutLog = fm.temporaryDirectory.appendingPathComponent("konvert-\(UUID().uuidString).out")
        fm.createFile(atPath: stderrLog.path, contents: nil)
        fm.createFile(atPath: stdoutLog.path, contents: nil)
        defer {
            try? fm.removeItem(at: stderrLog)
            try? fm.removeItem(at: stdoutLog)
        }
        let stderrHandle = try FileHandle(forWritingTo: stderrLog)
        let stdoutHandle = try FileHandle(forWritingTo: stdoutLog)
        let lines = onStdoutLine.map(LineSplitter.init)
        let pipe = lines == nil ? nil : Pipe()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            if let environment { process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
            let timedOut = TimeoutFlag()
            process.standardError = stderrHandle
            if let pipe, let lines {
                process.standardOutput = pipe
                pipe.fileHandleForReading.readabilityHandler = { handle in lines.feed(handle.availableData) }
            } else {
                process.standardOutput = captureStdout ? stdoutHandle : FileHandle.nullDevice
            }
            process.terminationHandler = { finished in
                pipe?.fileHandleForReading.readabilityHandler = nil
                try? stderrHandle.close()
                try? stdoutHandle.close()
                if timedOut.fired {
                    continuation.resume(throwing: ConversionError.timedOut(tool: name, seconds: timeout ?? 0))
                } else if finished.terminationReason == .uncaughtSignal {
                    continuation.resume(throwing: ConversionError.crashed(tool: name, signal: finished.terminationStatus))
                } else if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    let output = (try? String(contentsOf: stderrLog, encoding: .utf8)) ?? ""
                    let tail = output.split(separator: "\n").suffix(3).joined(separator: " ")
                    continuation.resume(throwing: ConversionError.toolFailed(tool: name, message: tail))
                }
            }
            do {
                try process.run()
                if let timeout {
                    let pid = process.processIdentifier
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        guard process.isRunning else { return }
                        timedOut.fire()
                        process.terminate()
                        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                            if process.isRunning { kill(pid, SIGKILL) }
                        }
                    }
                }
            } catch {
                try? stderrHandle.close()
                try? stdoutHandle.close()
                continuation.resume(throwing: error)
            }
        }
        return captureStdout ? ((try? String(contentsOf: stdoutLog, encoding: .utf8)) ?? "") : ""
    }
}

/// Reassembles pipe chunks into lines. Called from the pipe's reader thread only.
private final class LineSplitter: @unchecked Sendable {
    private let onLine: @Sendable (Substring) -> Void
    private let lock = NSLock()
    private var pending = ""

    init(_ onLine: @escaping @Sendable (Substring) -> Void) {
        self.onLine = onLine
    }

    func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        pending += String(decoding: data, as: UTF8.self)
        var lines: [Substring] = []
        while let newline = pending.firstIndex(of: "\n") {
            lines.append(pending[..<newline])
            pending = String(pending[pending.index(after: newline)...])
        }
        lock.unlock()
        lines.forEach(onLine)
    }
}
