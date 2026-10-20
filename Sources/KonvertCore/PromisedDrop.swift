import Foundation
import os

/// Where promised files come from: `NSFilePromiseReceiver`s in the app, fakes in tests,
/// copies of real files in `konvert-cli promised`.
public protocol FilePromiseSource {
    /// Files the drag promised. Failed or cancelled files still count: they are delivered as errors.
    var promisedCount: Int { get }
    /// Asks the source to write its files into `folder`. Called once, while the drop is performed.
    /// `deliver` is called once per file, on any thread, with the written file or the error.
    func receive(into folder: URL, deliver: @escaping @Sendable (Result<URL, any Error>) -> Void)
}

/// One drop of promised files (Photos, Mail, Safari). The files are received into a private temp folder,
/// converted into a destination folder (~/Downloads: there is no "next to the original"), and the temp
/// copies are deleted afterwards, whatever happened.
public final class PromisedDrop: Sendable {
    /// Photos may first download an original from iCloud, so be patient.
    public static let defaultTimeout: Duration = .seconds(180)

    /// When `run` stops waiting for promised files that haven't arrived: `.after(defaultTimeout)` in the app and the CLI.
    /// Tests end the wait on an event instead, because a wall-clock timeout races the source's delivery, and on a busy
    /// machine a delivery can be seconds late (`partialDeliveryConvertsWhatArrived` lost that race at 2 s).
    public struct Deadline: Sendable {
        let expire: @Sendable () async -> Void

        /// The wait ends when `expire` returns, or earlier once every file arrived or the drop was cancelled
        /// (then the task running `expire` is cancelled).
        public init(_ expire: @escaping @Sendable () async -> Void) {
            self.expire = expire
        }

        public static func after(_ timeout: Duration) -> Deadline {
            Deadline { try? await Task.sleep(for: timeout) }
        }

        public static var `default`: Deadline { .after(PromisedDrop.defaultTimeout) }
    }

    public static var downloadsFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// Private folder the source writes into. Gone after `run` (or `discard`).
    public let folder: URL
    public let promisedCount: Int
    private let state: OSAllocatedUnfairLock<Deliveries>

    private struct Deliveries: Sendable {
        let expected: Int
        var files: [URL] = []
        var errors: [String] = []
        var timedOut = false
        /// The drop was cancelled (Esc, a click on the toast) while waiting for the files.
        var cancelled = false
        var closed = false
        var waiter: CheckedContinuation<Void, Never>?

        var isComplete: Bool { files.count + errors.count >= expected }

        mutating func takeWaiter() -> CheckedContinuation<Void, Never>? {
            defer { waiter = nil }
            return waiter
        }
    }

    /// Creates the private folder and asks `source` to fill it. Call this while the drop is performed:
    /// the source app only hands its files over during the drop.
    public init(source: some FilePromiseSource, scratchRoot: URL = FileManager.default.temporaryDirectory) throws {
        let folder = scratchRoot.appendingPathComponent("Konvert-promised-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let expected = max(1, source.promisedCount)
        let state = OSAllocatedUnfairLock(initialState: Deliveries(expected: expected))
        self.folder = folder
        self.promisedCount = expected
        self.state = state
        source.receive(into: folder) { result in
            state.withLock { deliveries -> CheckedContinuation<Void, Never>? in
                guard !deliveries.closed else { return nil }
                switch result {
                case .success(let url): deliveries.files.append(url)
                case .failure(let error): deliveries.errors.append(error.localizedDescription)
                }
                return deliveries.isComplete ? deliveries.takeWaiter() : nil
            }?.resume()
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Waits for the promised files, converts them into `destination`, then deletes the temp folder.
    /// A file that already is `format` (Photos often hands over a JPG) is moved, not re-encoded.
    /// Never overwrites: taken names get Finder-style " 2" suffixes.
    /// - Parameter onReceived: called with the number of files once they arrived, before converting.
    public func run(
        to format: Format,
        into destination: URL,
        engine: ConversionEngine = .shared,
        options: ConversionOptions = .init(),
        maxParallel: Int = 4,
        deadline: Deadline = .default,
        onReceived: (@Sendable (Int) async -> Void)? = nil
    ) async -> BatchResult {
        await run(into: destination, deadline: deadline, onReceived: onReceived) { files in
            var result = BatchResult()
            var pending: [URL] = []
            for file in files {
                guard format != .combinedPDF, engine.isAlready(file, format) else {
                    pending.append(file)
                    continue
                }
                do {
                    let placed = try OutputNaming.place(file, in: destination,
                                                        baseName: file.deletingPathExtension().lastPathComponent,
                                                        fileExtension: file.pathExtension)
                    result.outputs.append(placed)
                    result.items.append(BatchItem(inputs: [file], outputs: [placed], status: .ok))
                } catch {
                    result.errors.append(error.localizedDescription)
                    result.items.append(BatchItem(inputs: [file], status: .failed(error.localizedDescription)))
                }
            }
            result.append(await engine.convertAll(pending, to: format, options: options, into: destination,
                                                  maxParallel: maxParallel))
            return result
        }
    }

    /// The same for a ⇧⌥ tool: results land in `destination` as `<name><suffix>.<ext>` (Read QR only
    /// returns text), then the temp folder is deleted.
    public func run(
        _ tool: any Tool,
        registry: ToolRegistry = .shared,
        into destination: URL,
        options: ConversionOptions = .init(),
        maxParallel: Int = 4,
        deadline: Deadline = .default,
        onReceived: (@Sendable (Int) async -> Void)? = nil
    ) async -> BatchResult {
        await run(into: destination, deadline: deadline, onReceived: onReceived) { files in
            await registry.runAll(tool, on: files, options: options, into: destination, maxParallel: maxParallel)
        }
    }

    private func run(
        into destination: URL,
        deadline: Deadline,
        onReceived: (@Sendable (Int) async -> Void)?,
        process: ([URL]) async -> BatchResult
    ) async -> BatchResult {
        defer { discard() }
        let received = await collect(until: deadline)
        guard !Task.isCancelled else {
            return BatchResult(cancelled: promisedCount, items: [BatchItem(inputs: [], status: .cancelled)])
        }
        // Files that never arrived have no input to name.
        var result = BatchResult(errors: received.errors,
                                 items: received.errors.map { BatchItem(inputs: [], status: .failed($0)) })
        guard !received.files.isEmpty else { return result }
        await onReceived?(received.files.count)

        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            result.errors.append(error.localizedDescription)
            result.items.append(BatchItem(inputs: received.files, status: .failed(error.localizedDescription)))
            return result
        }
        result.append(await process(received.files))
        return result
    }

    /// Stops listening for deliveries and deletes the temp folder with everything in it.
    public func discard() {
        state.withLock { $0.closed = true }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Waits until every promised file arrived or `deadline` passed, then stops listening.
    func collect(until deadline: Deadline) async -> (files: [URL], errors: [String]) {
        let state = state
        let timer = Task {
            await deadline.expire()
            guard !Task.isCancelled else { return }
            state.withLock { deliveries -> CheckedContinuation<Void, Never>? in
                deliveries.timedOut = true
                return deliveries.takeWaiter()
            }?.resume()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let ready = state.withLock { deliveries -> Bool in
                    if deliveries.isComplete || deliveries.timedOut || deliveries.cancelled { return true }
                    deliveries.waiter = continuation
                    return false
                }
                if ready { continuation.resume() }
            }
        } onCancel: {
            state.withLock { deliveries -> CheckedContinuation<Void, Never>? in
                deliveries.cancelled = true
                return deliveries.takeWaiter()
            }?.resume()
        }
        timer.cancel()
        return state.withLock { deliveries in
            deliveries.closed = true
            var errors = deliveries.errors
            let missing = deliveries.expected - deliveries.files.count - deliveries.errors.count
            if missing > 0, !deliveries.cancelled {
                errors.append(deliveries.expected == 1 ? "The dragged file didn't arrive in time"
                    : "\(missing) of \(deliveries.expected) dragged files didn't arrive in time")
            }
            return (deliveries.files, errors)
        }
    }
}
