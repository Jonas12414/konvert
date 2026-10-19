import Foundation

/// Outputs and user-facing error messages of a batch of conversions.
public struct BatchResult: Sendable, Equatable {
    public var outputs: [URL]
    public var errors: [String]

    public init(outputs: [URL] = [], errors: [String] = []) {
        self.outputs = outputs
        self.errors = errors
    }

    mutating func append(_ other: BatchResult) {
        outputs += other.outputs
        errors += other.errors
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
