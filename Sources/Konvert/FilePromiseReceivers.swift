import AppKit
import KonvertCore

/// Hands the files promised by Photos, Mail or Safari to `PromisedDrop`. Everything else
/// (temp folder, waiting, converting, cleanup) lives in KonvertCore and is unit-tested there.
struct FilePromiseReceivers: FilePromiseSource {
    let receivers: [NSFilePromiseReceiver]

    init(_ receivers: [NSFilePromiseReceiver]) {
        self.receivers = receivers
    }

    /// One file per promised type. Some legacy sources list a type once for several files; the
    /// extra files are then not waited for.
    var promisedCount: Int {
        receivers.reduce(0) { $0 + max(1, $1.fileTypes.count) }
    }

    func receive(into folder: URL, deliver: @escaping @Sendable (Result<URL, any Error>) -> Void) {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                deliver(error.map { .failure($0) } ?? .success(url))
            }
        }
    }
}
