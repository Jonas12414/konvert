import Foundation

/// What happened to one input of a batch (or, for "1 PDF" and packing, to the inputs that became one file). The
/// history logs these, and Undo and Retry work from them.
public struct BatchItem: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case ok
        /// A tool had nothing to gain ("already as small as it gets"): nothing was made, nothing went wrong.
        case skipped(String)
        case failed(String)
        case cancelled
    }

    public var inputs: [URL]
    /// Files made for these inputs (none for text results such as Read QR).
    public var outputs: [URL]
    public var status: Status
    /// Originals an in-place tool replaced, each with the copy taken before (`PreImageStore`). Undo puts them back.
    /// No current tool works in place; Rotate and Strip metadata write "(rotated)" / "(no metadata)" copies.
    public var replaced: [Replacement]
    /// A tool's note on what it made ("removed 2 of 10 pages"); the history keeps it as the entry's message.
    public var note: String?

    public init(inputs: [URL], outputs: [URL] = [], status: Status, replaced: [Replacement] = [], note: String? = nil) {
        self.inputs = inputs
        self.outputs = outputs
        self.status = status
        self.replaced = replaced
        self.note = note
    }
}

/// A file an in-place tool changed, and where its original was copied first.
public struct Replacement: Sendable, Equatable {
    public var original: URL
    public var preImage: URL

    public init(original: URL, preImage: URL) {
        self.original = original
        self.preImage = preImage
    }
}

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
    /// The same outcome per input, in input order (for the history, Undo and Retry).
    public var items: [BatchItem]
    /// Tools' notes on the files they made ("removed 2 of 10 pages"), in input order.
    public var notes: [String]

    public init(outputs: [URL] = [], errors: [String] = [], texts: [String] = [], skipped: [String] = [], cancelled: Int = 0,
                items: [BatchItem] = [], notes: [String] = []) {
        self.outputs = outputs
        self.errors = errors
        self.texts = texts
        self.skipped = skipped
        self.cancelled = cancelled
        self.items = items
        self.notes = notes
    }

    /// Compares the summary. `items` is the per-input breakdown of the same outcome, so it's left out: a test can
    /// still say `result == BatchResult(cancelled: 3)`.
    public static func == (lhs: BatchResult, rhs: BatchResult) -> Bool {
        lhs.outputs == rhs.outputs && lhs.errors == rhs.errors && lhs.texts == rhs.texts && lhs.skipped == rhs.skipped
            && lhs.cancelled == rhs.cancelled && lhs.notes == rhs.notes
    }

    mutating func append(_ other: BatchResult) {
        outputs += other.outputs
        errors += other.errors
        texts += other.texts
        skipped += other.skipped
        cancelled += other.cancelled
        items += other.items
        notes += other.notes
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
            return await Self.together(inputs) { try await self.combineToPDFIsolated(inputs, options: options, into: directory) }
        }
        if packsTogether(inputs, as: format) {
            // Several files and folders → one archive (tar/ditto are child processes already).
            return await Self.together(inputs) { try await self.pack(inputs, as: format, options: options, into: directory) }
        }

        var result = BatchResult()
        var items = [BatchItem?](repeating: nil, count: inputs.count)
        await withTaskGroup(of: (Int, Result<URL, any Error>).self) { group in
            var queue = inputs.enumerated().makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let (index, url) = queue.next() else { return }
                group.addTask {
                    do { return (index, .success(try await self.convertIsolated(url, to: format, options: options, into: directory))) }
                    catch { return (index, .failure(error)) }
                }
            }
            for _ in 0..<max(1, maxParallel) { enqueue() }
            while let (index, next) = await group.next() {
                switch next {
                case .success(let url):
                    result.outputs.append(url)
                    items[index] = BatchItem(inputs: [inputs[index]], outputs: [url], status: .ok)
                case .failure(let error) where BatchResult.isCancellation(error):
                    result.cancelled += 1
                    items[index] = BatchItem(inputs: [inputs[index]], status: .cancelled)
                case .failure(let error):
                    result.errors.append(error.localizedDescription)
                    items[index] = BatchItem(inputs: [inputs[index]], status: .failed(error.localizedDescription))
                }
                enqueue()
            }
        }
        // Inputs never started because the batch was cancelled.
        result.cancelled += inputs.count - result.outputs.count - result.errors.count - result.cancelled
        result.items = items.enumerated().map { index, item in item ?? BatchItem(inputs: [inputs[index]], status: .cancelled) }
        return result
    }

    /// "1 PDF" and packing: all inputs become one file, so they share one item.
    private static func together(_ inputs: [URL], _ make: () async throws -> URL) async -> BatchResult {
        do {
            let output = try await make()
            return BatchResult(outputs: [output], items: [BatchItem(inputs: inputs, outputs: [output], status: .ok)])
        } catch let error where BatchResult.isCancellation(error) {
            return BatchResult(cancelled: inputs.count, items: [BatchItem(inputs: inputs, status: .cancelled)])
        } catch {
            return BatchResult(errors: [error.localizedDescription],
                               items: [BatchItem(inputs: inputs, status: .failed(error.localizedDescription))])
        }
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
        // Scans → searchable PDF: the whole selection is one run, one file, one item (like "1 PDF").
        if tool.combinesSelection, !inputs.isEmpty {
            let ordered = tool.ordered(inputs)
            let outcome: Result<ToolOutcome, any Error>
            do { outcome = .success(try await runIsolated(tool, on: ordered, options: options, into: directory, helper: helper)) }
            catch { outcome = .failure(error) }
            return Self.batch([ordered], [outcome])
        }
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
        return Self.batch(inputs.map { [$0] }, outcomes)
    }

    /// One item per group of inputs (one input each, or the whole selection of a combining tool).
    private static func batch(_ groups: [[URL]], _ outcomes: [Result<ToolOutcome, any Error>?]) -> BatchResult {
        var result = BatchResult()
        for (group, outcome) in zip(groups, outcomes) {
            let status: BatchItem.Status
            var outputs: [URL] = []
            var note: String?
            switch outcome {
            case nil: // never started: the batch was cancelled
                result.cancelled += 1
                status = .cancelled
            case .success(.file(let url)):
                result.outputs.append(url)
                outputs = [url]
                status = .ok
            case .success(.noted(let url, let text)):
                result.outputs.append(url)
                result.notes.append(text)
                outputs = [url]
                note = text
                status = .ok
            case .success(.text(let text)):
                result.texts.append(text)
                status = .ok
            case .failure(let error) where BatchResult.isCancellation(error):
                result.cancelled += 1
                status = .cancelled
            case .failure(ConversionError.nothingToGain(let message)):
                result.skipped.append(message)
                status = .skipped(message)
            case .failure(let error):
                result.errors.append(error.localizedDescription)
                status = .failed(error.localizedDescription)
            }
            // A combined run counts every input it took, like "1 PDF".
            if case .cancelled = status { result.cancelled += group.count - 1 }
            result.items.append(BatchItem(inputs: group, outputs: outputs, status: status, note: note))
        }
        return result
    }
}
