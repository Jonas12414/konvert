import Foundation
import UniformTypeIdentifiers

/// Result line printed by `konvert-cli convert|combine --json`. A conversion error is reported as
/// `ok: false` with exit status 0, so the parent can tell it from a crash (signal) or a hang (timeout).
public struct ChildResult: Codable, Sendable, Equatable {
    public var ok: Bool
    public var output: String?
    public var error: String?
    public var ms: Int

    public init(ok: Bool, output: String? = nil, error: String? = nil, ms: Int = 0) {
        self.ok = ok
        self.output = output
        self.error = error
        self.ms = ms
    }
}

public extension ConversionEngine {
    /// Hard limit for one isolated conversion.
    static let isolatedTimeout: TimeInterval = 60

    /// Document and PDF inputs go through AppKit importers / TextKit / PDFKit, which can spin forever
    /// or crash on hostile files. Images (ImageIO) and media (ffmpeg, already a child) stay in-process.
    static func needsIsolation(_ input: URL) -> Bool {
        guard let type = contentType(of: input) else { return false }
        return type.conforms(to: .pdf) || DocumentConverter.source(for: type) != nil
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
        guard forceIsolation || Self.needsIsolation(input), Tools.path(tool) != nil else {
            return try await convert(input, to: format, options: options, into: directory)
        }
        var args = ["convert", input.path, "--to", format.id, "--quality", String(options.quality), "--json"]
        if let directory { args += ["--out", directory.path] }
        return try await runChild(args, tool: tool, timeout: Self.isolationTimeout(for: input, to: format, base: timeout),
                                  label: input.lastPathComponent)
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

    private func runChild(_ args: [String], tool: String, timeout: TimeInterval, label: String) async throws -> URL {
        // The child's temp files live in a folder the parent owns, so a killed child leaves nothing behind.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("Konvert-child-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let stdout: String
        do {
            stdout = try await Tools.capture(tool, args, timeout: timeout, environment: ["TMPDIR": scratch.path + "/"])
        } catch ConversionError.timedOut {
            throw ConversionError.isolatedFailure(file: label, reason: "took too long")
        } catch ConversionError.crashed {
            throw ConversionError.isolatedFailure(file: label, reason: "converter crashed")
        }
        guard let line = stdout.split(separator: "\n").last,
              let result = try? JSONDecoder().decode(ChildResult.self, from: Data(line.utf8))
        else {
            throw ConversionError.isolatedFailure(file: label, reason: "no result from converter")
        }
        guard result.ok, let output = result.output else {
            throw ConversionError.reported(result.error ?? "Couldn't convert \(label)")
        }
        return URL(fileURLWithPath: output)
    }
}
