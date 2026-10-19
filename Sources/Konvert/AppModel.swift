import AppKit
import KonvertCore
import Observation
import UniformTypeIdentifiers

struct RecentConversion: Identifiable {
    let id = UUID()
    let output: URL
    /// Set when the output didn't go next to its original (promised files go to Downloads).
    var place: String?

    var title: String { place.map { "\(output.lastPathComponent) — \($0)" } ?? output.lastPathComponent }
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
        monitor.onPromiseDrag = { [weak self] types, point in
            self?.presentWheel(forPromised: types, at: point)
        }
        wheel.onPromiseDrop = { [weak self] format, receivers in
            self?.receive(receivers, as: format)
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

    /// Photos, Mail, Safari: the files don't exist yet, so the wheel is built from the promised types.
    private func presentWheel(forPromised types: [UTType], at point: NSPoint) {
        let formats = engine.formats(forTypes: types)
        Log.drag.notice("promise wheel: \(formats.map(\.id).joined(separator: " "), privacy: .public)")
        guard !formats.isEmpty else { return }
        wheel.show(formats: Array(formats.prefix(WheelView.maxSlices)), fileCount: types.count, at: point) { [weak self] format, dropped in
            self?.convert(dropped, to: format) // the drop carried file URLs after all
        }
    }

    /// Runs during the drop: the source app only hands its files over while the drop is performed.
    /// They land in a private temp folder, are converted into ~/Downloads, and the temp copies are deleted.
    private func receive(_ receivers: [NSFilePromiseReceiver], as format: Format) {
        let drop: PromisedDrop
        do {
            drop = try PromisedDrop(source: FilePromiseReceivers(receivers))
        } catch {
            Log.convert.error("promise drop: \(error.localizedDescription, privacy: .public)")
            toast.show(error.localizedDescription, style: .failed)
            return
        }
        let count = drop.promisedCount
        Log.convert.notice("receiving \(count) promised file(s) as \(format.id, privacy: .public)")
        toast.show(count == 1 ? "Getting the file…" : "Getting \(count) files…", style: .working)
        let options = conversionOptions(reportingProgress: count == 1 || format == .combinedPDF)
        let engine = engine, toast = toast
        Task {
            let result = await drop.run(to: format, into: PromisedDrop.downloadsFolder, engine: engine, options: options,
                                        maxParallel: Self.maxParallel) { received in
                await toast.show(Self.workingLabel(received, format), style: .working)
            }
            finish(result, format: format, place: "Downloads")
        }
    }

    func convert(_ urls: [URL], to format: Format) {
        let engine = engine
        let pending = urls.filter { !engine.isAlready($0, format) }
        guard !pending.isEmpty else { return }
        toast.show(Self.workingLabel(pending.count, format), style: .working)
        let options = conversionOptions(reportingProgress: pending.count == 1 || format == .combinedPDF)
        Task {
            finish(await engine.convertAll(pending, to: format, options: options, maxParallel: Self.maxParallel), format: format)
        }
    }

    private nonisolated static func workingLabel(_ count: Int, _ format: Format) -> String {
        format == .combinedPDF ? "Combining \(count) files into one PDF…"
            : count == 1 ? "Converting to \(format.name)…" : "Converting \(count) files to \(format.name)…"
    }

    /// Only a single conversion (or a combine) reports a meaningful percentage.
    private func conversionOptions(reportingProgress: Bool) -> ConversionOptions {
        let toast = toast
        let report: @Sendable (Double) -> Void = { value in
            Task { @MainActor in toast.progress(value) }
        }
        return ConversionOptions(quality: Prefs.quality, progress: reportingProgress ? report : nil)
    }

    /// - Parameter place: where the outputs went when it isn't next to the originals ("Downloads").
    private func finish(_ result: BatchResult, format: Format, place: String? = nil) {
        let (outputs, errors) = (result.outputs, result.errors)
        for error in errors { Log.convert.error("\(error, privacy: .public)") }
        recent.insert(contentsOf: outputs.map { RecentConversion(output: $0, place: place) }, at: 0)
        recent = Array(recent.prefix(20))

        if let error = errors.first {
            let prefix = outputs.isEmpty ? "" : "\(outputs.count) done, \(errors.count) failed: "
            toast.show(prefix + error, style: .failed)
            NSSound.beep()
            return
        }
        var done = outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) files → \(format.name)"
        if let place { done += outputs.count == 1 ? " → \(place)" : " in \(place)" }
        toast.show(done, style: .done)
        if Prefs.playSound { NSSound(named: "Pop")?.play() }
        if Prefs.revealInFinder { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
    }
}
