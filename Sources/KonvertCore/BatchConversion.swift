import Foundation

/// Outputs and user-facing error messages of a batch of conversions or tool runs.
public struct BatchResult: Sendable, Equatable {
    public var outputs: [URL]
    public var errors: [String]
    /// Text results of tools that make no file (Read QR), in input order.
    public var texts: [String]
    /// A tool's "nothing to gain" messages (already small enough, no QR code): not failures.
    public var skipped: [String]
    /// Inputs that weren't finished because the batch was cancelled (Esc, a click on the toast). Their partial
    /// results died with their work folders; finished ones stay in `outputs`.
    public var cancelled: Int

    public init(outputs: [URL] = [], errors: [String] = [], texts: [String] = [], skipped: [String] = [], cancelled: Int = 0) {
        self.outputs = outputs
        self.errors = errors
        self.texts = texts
        self.skipped = skipped
        self.cancelled = cancelled
    }

    mutating func append(_ other: BatchResult) {
        outputs += other.outputs
        errors += other.errors
        texts += other.texts
        skipped += other.skipped
        cancelled += other.cancelled
    }

    /// A failure caused by cancelling (the killed tool, a check before placing the result) isn't an error.
    static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || Task.isCancelled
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
            catch let error where BatchResult.isCancellation(error) { return BatchResult(cancelled: inputs.count) }
            catch { return BatchResult(errors: [error.localizedDescription]) }
        }
        if packsTogether(inputs, as: format) {
            // Several files and folders → one archive (tar/ditto are child processes already).
            do { return BatchResult(outputs: [try await pack(inputs, as: format, options: options, into: directory)]) }
            catch let error where BatchResult.isCancellation(error) { return BatchResult(cancelled: inputs.count) }
            catch { return BatchResult(errors: [error.localizedDescription]) }
        }

        var result = BatchResult()
        await withTaskGroup(of: Result<URL, any Error>.self) { group in
            var queue = inputs.makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let url = queue.next() else { return }
                group.addTask {
                    do { return .success(try await self.convertIsolated(url, to: format, options: options, into: directory)) }
                    catch { return .failure(error) }
                }
            }
            for _ in 0..<max(1, maxParallel) { enqueue() }
            while let next = await group.next() {
                switch next {
                case .success(let url): result.outputs.append(url)
                case .failure(let error) where BatchResult.isCancellation(error): result.cancelled += 1
                case .failure(let error): result.errors.append(error.localizedDescription)
                }
                enqueue()
            }
        }
        // Inputs never started because the batch was cancelled.
        result.cancelled += inputs.count - result.outputs.count - result.errors.count - result.cancelled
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
                guard !Task.isCancelled, let (index, url) = queue.next() else { return }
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
        for outcome in outcomes {
            switch outcome {
            case nil: result.cancelled += 1 // never started: the batch was cancelled
            case .success(.file(let url)): result.outputs.append(url)
            case .success(.text(let text)): result.texts.append(text)
            case .failure(let error) where BatchResult.isCancellation(error): result.cancelled += 1
            case .failure(ConversionError.nothingToGain(let message)): result.skipped.append(message)
            case .failure(let error): result.errors.append(error.localizedDescription)
            }
        }
        return result
    }
}
