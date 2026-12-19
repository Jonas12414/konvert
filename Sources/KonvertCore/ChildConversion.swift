import Foundation
import UniformTypeIdentifiers

/// Result line printed by `konvert-cli convert|combine --json`. A conversion error is reported as
/// `ok: false` with exit status 0, so the parent can tell it from a crash (signal) or a hang (timeout).
public struct ChildResult: Codable, Sendable, Equatable {
    public var ok: Bool
    public var output: String?
    public var error: String?
    public var ms: Int
    /// Text result of a tool that produces no file (Read QR).
    public var text: String?
    /// The failure was `ConversionError.nothingToGain` (already small enough, no QR code, ...), not a bug.
    public var skipped: Bool?
    /// A tool's note on its file ("removed 2 of 10 pages"), `ToolOutcome.noted`.
    public var note: String?

    public init(ok: Bool, output: String? = nil, error: String? = nil, ms: Int = 0, text: String? = nil, skipped: Bool? = nil,
                note: String? = nil) {
        self.ok = ok
        self.output = output
        self.error = error
        self.ms = ms
        self.text = text
        self.skipped = skipped
        self.note = note
    }

    /// The JSON line for a failed conversion or tool run.
    public static func failure(_ error: any Error, ms: Int) -> ChildResult {
        var skipped: Bool?
        if case ConversionError.nothingToGain = error { skipped = true }
        return ChildResult(ok: false, error: error.localizedDescription, ms: ms, skipped: skipped)
    }
}

public extension ConversionEngine {
    /// Hard limit for one isolated conversion.
    static let isolatedTimeout: TimeInterval = 60

    /// Document and PDF inputs go through AppKit importers / TextKit / PDFKit, which can spin forever
    /// or crash on hostile files. Images (ImageIO) and media (ffmpeg, already a child) stay in-process.
    static func needsIsolation(_ input: URL) -> Bool {
        guard let type = contentType(of: input) else { return false }
        return type.conforms(to: .pdf) || DocumentConverter.source(for: type) != nil || DataConverter.isTabular(type)
    }

    /// Word/ODT → PDF runs LibreOffice inside the child with its own timeout; the child gets that on top of
    /// `base`, so it can still fall back to the text layout (and clean up soffice) before it's killed.
    static func isolationTimeout(for input: URL, to format: Format, base: TimeInterval) -> TimeInterval {
        guard let type = contentType(of: input), DocumentConverter().usesLibreOffice(for: type, to: format) else { return base }
        return base + OfficeConverter.defaultTimeout
    }

    /// Like `convert`, but runs document/PDF conversions in a `konvert-cli` child process that is killed
    /// after `timeout`. Falls back to in-process only when the helper isn't found (plain `swift run`).
    /// - Parameter tool: helper name or absolute path (tests pass a fake converter).
    func convertIsolated(
        _ input: URL,
        to format: Format,
        options: ConversionOptions = .init(),
        into directory: URL? = nil,
        tool: String = "konvert-cli",
        timeout: TimeInterval = ConversionEngine.isolatedTimeout,
        forceIsolation: Bool = false
    ) async throws -> URL {
        // Packing a document into an archive needs no child: ditto/tar are children already, and a big 7z may take
        // longer than the child's timeout without printing progress.
        let archiving = format.isPack || format == .extract
        guard forceIsolation || (Self.needsIsolation(input) && !archiving), Tools.path(tool) != nil else {
            return try await convert(input, to: format, options: options, into: directory)
        }
        var args = ["convert", input.path, "--to", format.id, "--quality", String(options.quality), "--json"]
        if let directory { args += ["--out", directory.path] }
        return try await runChild(args, tool: tool, timeout: Self.isolationTimeout(for: input, to: format, base: timeout),
                                  label: input.lastPathComponent, progress: options.progress)
    }

    /// `combineToPDF` with the same isolation when any input is a document or PDF.
    func combineToPDFIsolated(
        _ inputs: [URL],
        options: ConversionOptions = .init(),
        into directory: URL? = nil,
        tool: String = "konvert-cli",
        timeout: TimeInterval = ConversionEngine.isolatedTimeout
    ) async throws -> URL {
        guard inputs.contains(where: Self.needsIsolation), Tools.path(tool) != nil else {
            return try await combineToPDF(inputs, options: options, into: directory)
        }
        var args = ["combine"] + inputs.map(\.path) + ["--quality", String(options.quality), "--json"]
        if let directory { args += ["--out", directory.path] }
        // The timeout scales with the number of inputs: each may legitimately take a while.
        let budget = inputs.reduce(0) { $0 + Self.isolationTimeout(for: $1, to: .pdf, base: timeout) }
        return try await runChild(args, tool: tool, timeout: budget,
                                  label: inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) files")
    }

    private func runChild(_ args: [String], tool: String, timeout: TimeInterval, label: String,
                          progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let result = try await runChildProcess(args, tool: tool, timeout: timeout, label: label, progress: progress)
        guard let output = result.output else { throw ConversionError.reported(result.error ?? "Couldn't convert \(label)") }
        return URL(fileURLWithPath: output)
    }

    /// Runs `tool args...` and returns its successful result line. A child that hangs (no output for `timeout`: each
    /// progress line restarts the clock), crashes or prints no result throws `isolatedFailure`; a reported failure
    /// throws `nothingToGain` or `reported`. Progress lines (`ChildProgress`) go to `progress`.
    func runChildProcess(_ args: [String], tool: String, timeout: TimeInterval, label: String,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws -> ChildResult {
        // The child's temp files live in a folder the parent owns, so a killed child leaves nothing behind.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("Konvert-child-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let lines = LockedLines()
        do {
            try await Tools.run(tool, args, timeout: timeout, timeoutRestartsOnOutput: true,
                                environment: ["TMPDIR": scratch.path + "/"]) { line in
                if let value = ChildProgress.value(in: line) { progress?(value) } else { lines.append(String(line)) }
            }
        } catch {
            // A killed child (timeout, crash, cancel) may leave its own helpers running, e.g. LibreOffice, whose
            // private profile lives in the scratch folder.
            Tools.killProcesses(matching: scratch.lastPathComponent)
            switch error {
            case ConversionError.timedOut: throw ConversionError.isolatedFailure(file: label, reason: "took too long")
            case ConversionError.crashed: throw ConversionError.isolatedFailure(file: label, reason: "converter crashed")
            default: throw error
            }
        }
        guard let line = lines.last,
              let result = try? JSONDecoder().decode(ChildResult.self, from: Data(line.utf8))
        else {
            throw ConversionError.isolatedFailure(file: label, reason: "no result from converter")
        }
        guard result.ok else {
            let message = result.error ?? "Couldn't convert \(label)"
            throw result.skipped == true ? ConversionError.nothingToGain(message) : ConversionError.reported(message)
        }
        return result
    }
}

/// `{"progress":0.4}`: a line the child prints (and flushes) after each page while it works, before its result line.
public enum ChildProgress {
    public static func line(_ value: Double) -> String {
        "{\"progress\":\(min(max(value, 0), 1))}"
    }

    public static func value(in line: Substring) -> Double? {
        guard line.hasPrefix("{\"progress\":"), line.hasSuffix("}") else { return nil }
        return Double(line.dropFirst(12).dropLast())
    }
}

/// The child's non-progress stdout lines, appended from the pipe's reader thread.
private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.withLock { lines.append(line) }
    }

    var last: String? {
        lock.withLock { lines.last { !$0.isEmpty } }
    }
}
