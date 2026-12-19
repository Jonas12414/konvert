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
    /// `ConversionError.crashed`. With `timeoutRestartsOnOutput` (and `onStdoutLine`), the timeout counts from the
    /// last stdout output instead: a child that reports progress per page may take as long as it keeps going.
    public static func run(_ name: String, _ arguments: [String], timeout: TimeInterval? = nil,
                           timeoutRestartsOnOutput: Bool = false,
                           environment: [String: String]? = nil,
                           onStdoutLine: (@Sendable (Substring) -> Void)? = nil) async throws {
        _ = try await execute(name, arguments, captureStdout: false, timeout: timeout,
                              timeoutRestartsOnOutput: timeoutRestartsOnOutput, environment: environment,
                              onStdoutLine: onStdoutLine)
    }

    /// Runs a tool and returns its stdout. Same timeout behaviour as `run`.
    public static func capture(_ name: String, _ arguments: [String], timeout: TimeInterval? = nil,
                               environment: [String: String]? = nil) async throws -> String {
        try await execute(name, arguments, captureStdout: true, timeout: timeout, timeoutRestartsOnOutput: false,
                          environment: environment, onStdoutLine: nil)
    }

    /// Kills every process whose arguments contain `pattern` (SIGKILL), e.g. a soffice.bin left behind by a killed
    /// launcher, matched by its private profile folder.
    public static func killProcesses(matching pattern: String) {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-9", "-f", pattern]
        pkill.standardOutput = FileHandle.nullDevice
        pkill.standardError = FileHandle.nullDevice
        try? pkill.run()
        pkill.waitUntilExit()
    }

    /// Shared between the task, its cancellation handler, the timeout timer and the termination handler.
    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private var timedOut = false
        private var lastOutput: Date?

        var isCancelled: Bool { lock.withLock { cancelled } }
        var hasTimedOut: Bool { lock.withLock { timedOut } }
        /// Seconds since stdout last delivered data; nil before the first output.
        var secondsSinceOutput: TimeInterval? { lock.withLock { lastOutput.map { Date().timeIntervalSince($0) } } }

        func sawOutput() {
            lock.withLock { lastOutput = Date() }
        }

        /// Remembers the process before it's launched; false when the task was cancelled already.
        func attach(_ process: Process) -> Bool {
            lock.withLock {
                self.process = process
                return !cancelled
            }
        }

        func cancel() {
            let process = lock.withLock { () -> Process? in
                cancelled = true
                return self.process
            }
            if let process { Self.stop(process) }
        }

        func timeOut() {
            let process = lock.withLock { () -> Process? in
                timedOut = true
                return self.process
            }
            if let process { Self.stop(process) }
        }

        /// SIGTERM (ffmpeg then finishes its file quickly), SIGKILL 2 s later if it's still there.
        static func stop(_ process: Process) {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    private static func execute(_ name: String, _ arguments: [String], captureStdout: Bool,
                                timeout: TimeInterval?, timeoutRestartsOnOutput: Bool, environment: [String: String]?,
                                onStdoutLine: (@Sendable (Substring) -> Void)?) async throws -> String {
        try Task.checkCancellation()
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
        /// Signalled when the reader saw the end of stdout, i.e. it has fed every line.
        let stdoutDone = DispatchSemaphore(value: 0)
        let state = RunState()

        // Cancelling the task (Esc, a click on the toast) kills the tool; its partial output is in a work folder
        // that the caller deletes.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                if let environment { process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
                process.standardError = stderrHandle
                if let pipe, let lines {
                    process.standardOutput = pipe
                    pipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        if data.isEmpty {
                            handle.readabilityHandler = nil
                            lines.finish()
                            stdoutDone.signal()
                        } else {
                            state.sawOutput()
                            lines.feed(data)
                        }
                    }
                } else {
                    process.standardOutput = captureStdout ? stdoutHandle : FileHandle.nullDevice
                }
                process.terminationHandler = { finished in
                    if let pipe {
                        // The last lines (ffmpeg's final progress block) may still be on their way through the pipe:
                        // wait for the reader to reach the end, briefly (a grandchild could hold the pipe open).
                        _ = stdoutDone.wait(timeout: .now() + 1)
                        pipe.fileHandleForReading.readabilityHandler = nil
                    }
                    try? stderrHandle.close()
                    try? stdoutHandle.close()
                    if state.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if state.hasTimedOut {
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
                    guard state.attach(process) else { throw CancellationError() }
                    try process.run()
                    // Cancelled between `attach` and `run`: `cancel()` found nothing running to stop.
                    if state.isCancelled { RunState.stop(process) }
                    if let timeout {
                        // With `timeoutRestartsOnOutput`, output (a child's progress line) restarts the clock.
                        @Sendable func check(after delay: TimeInterval) {
                            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                                guard process.isRunning else { return }
                                let quiet = state.secondsSinceOutput
                                if timeoutRestartsOnOutput, let quiet, quiet < timeout {
                                    check(after: timeout - quiet)
                                } else {
                                    state.timeOut()
                                }
                            }
                        }
                        check(after: timeout)
                    }
                } catch {
                    pipe?.fileHandleForReading.readabilityHandler = nil
                    try? stderrHandle.close()
                    try? stdoutHandle.close()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            state.cancel()
        }
        return captureStdout ? ((try? String(contentsOf: stdoutLog, encoding: .utf8)) ?? "") : ""
    }
}

/// Reassembles pipe chunks into lines. Called from the pipe's reader thread only. Buffers bytes, not text, so a
/// UTF-8 character split across two chunks (an umlaut in a long OCR result line) stays whole.
private final class LineSplitter: @unchecked Sendable {
    private let onLine: @Sendable (Substring) -> Void
    private let lock = NSLock()
    private var pending = Data()

    init(_ onLine: @escaping @Sendable (Substring) -> Void) {
        self.onLine = onLine
    }

    func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        let lines = lock.withLock { () -> [Substring] in
            pending.append(data)
            var lines: [Substring] = []
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                lines.append(Substring(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)))
                pending.removeSubrange(pending.startIndex...newline)
            }
            return lines
        }
        lines.forEach(onLine)
    }

    /// End of stdout: a last line without a newline still counts.
    func finish() {
        let rest = lock.withLock { () -> Data in
            defer { pending = Data() }
            return pending
        }
        if !rest.isEmpty { onLine(Substring(String(decoding: rest, as: UTF8.self))) }
    }
}
