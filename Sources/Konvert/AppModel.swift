import AppKit
import KonvertCore
import Observation

struct RecentConversion: Identifiable {
    let id = UUID()
    let output: URL
}

/// Wires the drag monitor to the wheel and runs conversions.
@MainActor
@Observable
final class AppModel {
    var isEnabled = true {
        didSet { monitor.isEnabled = isEnabled }
    }
    private(set) var recent: [RecentConversion] = []

    @ObservationIgnored private let engine = ConversionEngine.shared
    @ObservationIgnored private let monitor = DragMonitor()
    @ObservationIgnored private let wheel = WheelController()
    @ObservationIgnored private let toast = ToastController()

    private static let maxParallel = 4

    func start() {
        monitor.onFileDrag = { [weak self] urls, point in
            self?.presentWheel(for: urls, at: point)
        }
        monitor.start()
    }

    private func presentWheel(for urls: [URL], at point: NSPoint) {
        let formats = engine.formats(for: urls)
        Log.drag.notice("wheel: \(formats.map(\.id).joined(separator: " "), privacy: .public)")
        guard !formats.isEmpty else { return }
        wheel.show(formats: Array(formats.prefix(WheelView.maxSlices)), fileCount: urls.count, at: point) { [weak self] format, dropped in
            self?.convert(dropped, to: format)
        }
    }

    func convert(_ urls: [URL], to format: Format) {
        let engine = engine
        let pending = urls.filter { !engine.isAlready($0, format) }
        guard !pending.isEmpty else { return }
        let label = format == .combinedPDF ? "Combining \(pending.count) files into one PDF…"
            : pending.count == 1 ? "Converting to \(format.name)…" : "Converting \(pending.count) files to \(format.name)…"
        toast.show(label, style: .working)
        // Only a single conversion (or a combine) reports a meaningful percentage.
        let reportsProgress = pending.count == 1 || format == .combinedPDF
        let toast = toast
        let report: @Sendable (Double) -> Void = { value in
            Task { @MainActor in toast.progress(value) }
        }
        let options = ConversionOptions(quality: Prefs.quality, progress: reportsProgress ? report : nil)

        if format == .combinedPDF {
            Task {
                do {
                    finish(outputs: [try await engine.combineToPDFIsolated(pending, options: options)], errors: [], format: format)
                } catch {
                    Log.convert.error("\(error.localizedDescription, privacy: .public)")
                    finish(outputs: [], errors: [error.localizedDescription], format: format)
                }
            }
            return
        }

        Task {
            var outputs: [URL] = []
            var errors: [String] = []
            await withTaskGroup(of: Result<URL, any Error>.self) { group in
                var queue = pending.makeIterator()
                func enqueue() {
                    guard let url = queue.next() else { return }
                    group.addTask {
                        do { return .success(try await engine.convertIsolated(url, to: format, options: options)) }
                        catch { return .failure(error) }
                    }
                }
                for _ in 0..<Self.maxParallel { enqueue() }
                while let result = await group.next() {
                    switch result {
                    case .success(let url): outputs.append(url)
                    case .failure(let error):
                        Log.convert.error("\(error.localizedDescription, privacy: .public)")
                        errors.append(error.localizedDescription)
                    }
                    enqueue()
                }
            }
            finish(outputs: outputs, errors: errors, format: format)
        }
    }

    private func finish(outputs: [URL], errors: [String], format: Format) {
        recent.insert(contentsOf: outputs.map { RecentConversion(output: $0) }, at: 0)
        recent = Array(recent.prefix(20))

        if let error = errors.first {
            let prefix = outputs.isEmpty ? "" : "\(outputs.count) done, \(errors.count) failed: "
            toast.show(prefix + error, style: .failed)
            NSSound.beep()
            return
        }
        toast.show(outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) files → \(format.name)", style: .done)
        if Prefs.playSound { NSSound(named: "Pop")?.play() }
        if Prefs.revealInFinder { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
    }
}
