import Foundation

/// Outputs and user-facing error messages of a batch of conversions or tool runs.
public struct BatchResult: Sendable, Equatable {
    public var outputs: [URL]
    public var errors: [String]
    /// Text results of tools that make no file (Read QR), in input order.
    public var texts: [String]
    /// A tool's "nothing to gain" messages (already small enough, no QR code): not failures.
    public var skipped: [String]

    public init(outputs: [URL] = [], errors: [String] = [], texts: [String] = [], skipped: [String] = []) {
        self.outputs = outputs
        self.errors = errors
        self.texts = texts
        self.skipped = skipped
    }

    mutating func append(_ other: BatchResult) {
        outputs += other.outputs
        errors += other.errors
        texts += other.texts
        skipped += other.skipped
    }
}

public extension ConversionEngine {
    /// Converts `inputs` to `format`, up to `maxParallel` at a time (documents and PDFs in an isolated
    /// child process), into `directory` or next to each input. "1 PDF" merges them into one file.
    /// Never throws: each failure becomes a message.
    func convertAll(
        _ inputs: [URL],
        to format: Format,
        options: ConversionOptions = .init(),
        into directory: URL? = nil,
        maxParallel: Int = 4
    ) async -> BatchResult {
        guard !inputs.isEmpty else { return BatchResult() }
        if format == .combinedPDF {
            do { return BatchResult(outputs: [try await combineToPDFIsolated(inputs, options: options, into: directory)]) }
            catch { return BatchResult(errors: [error.localizedDescription]) }
        }

        var result = BatchResult()
        await withTaskGroup(of: Result<URL, any Error>.self) { group in
            var queue = inputs.makeIterator()
            func enqueue() {
                guard let url = queue.next() else { return }
                group.addTask {
                    do { return .success(try await self.convertIsolated(url, to: format, options: options, into: directory)) }
                    catch { return .failure(error) }
                }
            }
            for _ in 0..<max(1, maxParallel) { enqueue() }
            while let next = await group.next() {
                switch next {
                case .success(let url): result.outputs.append(url)
                case .failure(let error): result.errors.append(error.localizedDescription)
                }
                enqueue()
            }
        }
        return result
    }
}

public extension ToolRegistry {
    /// Runs `tool` on each input, up to `maxParallel` at a time (PDFs in an isolated child process), into
    /// `directory` or next to each input. Never throws: "nothing to gain" becomes a skip, any other failure a
    /// message. Results keep the input order.
    func runAll(
        _ tool: any Tool,
        on inputs: [URL],
        options: ConversionOptions = .init(),
        into directory: URL? = nil,
        maxParallel: Int = 4,
        helper: String = "konvert-cli"
    ) async -> BatchResult {
        var outcomes = [Result<ToolOutcome, any Error>?](repeating: nil, count: inputs.count)
        await withTaskGroup(of: (Int, Result<ToolOutcome, any Error>).self) { group in
            var queue = inputs.enumerated().makeIterator()
            func enqueue() {
                guard let (index, url) = queue.next() else { return }
                group.addTask {
                    do { return (index, .success(try await self.runIsolated(tool, on: url, options: options, into: directory,
                                                                            helper: helper))) }
                    catch { return (index, .failure(error)) }
                }
            }
            for _ in 0..<max(1, maxParallel) { enqueue() }
            while let (index, outcome) = await group.next() {
                outcomes[index] = outcome
                enqueue()
            }
        }
        var result = BatchResult()
        for outcome in outcomes.compactMap({ $0 }) {
            switch outcome {
            case .success(.file(let url)): result.outputs.append(url)
            case .success(.text(let text)): result.texts.append(text)
            case .failure(ConversionError.nothingToGain(let message)): result.skipped.append(message)
            case .failure(let error): result.errors.append(error.localizedDescription)
            }
        }
        return result
    }
}
