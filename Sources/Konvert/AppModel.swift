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
    @ObservationIgnored private let registry = ToolRegistry.shared
    @ObservationIgnored private let monitor = DragMonitor()
    @ObservationIgnored private let wheel = WheelController()
    @ObservationIgnored private let toast = ToastController()

    private static let maxParallel = 4

    func start() {
        monitor.onFileDrag = { [weak self] urls, mode, point in
            self?.presentWheel(for: urls, mode: mode, at: point)
        }
        monitor.onPromiseDrag = { [weak self] types, mode, point in
            self?.presentWheel(forPromised: types, mode: mode, at: point)
        }
        monitor.start()
    }

    /// ⇧ shows the formats, ⇧⌥ the tools. Pressing ⌥ while the format wheel is up switches to the tools.
    private func presentWheel(for urls: [URL], mode: WheelMode, at point: NSPoint) {
        let tools = { [weak self] in self?.toolWheel(self?.registry.tools(for: urls) ?? [], count: urls.count) }
        let content = mode == .tools ? tools() : formatWheel(engine.formats(for: urls), count: urls.count)
        Log.drag.notice("\(mode.rawValue, privacy: .public) wheel: \(content?.labels.joined(separator: " | ") ?? "(none)", privacy: .public)")
        guard let content else { return }
        wheel.show(content, at: point, upgrade: mode == .tools ? nil : tools)
    }

    /// Photos, Mail, Safari: the files don't exist yet, so the wheel is built from the promised types.
    private func presentWheel(forPromised types: [UTType], mode: WheelMode, at point: NSPoint) {
        let tools = { [weak self] in self?.toolWheel(self?.registry.tools(forTypes: types) ?? [], count: types.count) }
        let content = mode == .tools ? tools() : formatWheel(engine.formats(forTypes: types), count: types.count)
        Log.drag.notice("promise \(mode.rawValue, privacy: .public) wheel: \(content?.labels.joined(separator: " | ") ?? "(none)", privacy: .public)")
        guard let content else { return }
        wheel.show(content, at: point, upgrade: mode == .tools ? nil : tools)
    }

    private func formatWheel(_ formats: [Format], count: Int) -> WheelContent? {
        let formats = Array(formats.prefix(WheelView.maxSlices))
        guard !formats.isEmpty else { return nil }
        return WheelContent(
            labels: formats.map(\.name),
            caption: count == 1 ? "1 file" : "\(count) files",
            onDrop: { [weak self] index, urls in self?.convert(urls, to: formats[index]) },
            onPromiseDrop: { [weak self] index, receivers in self?.receive(receivers, as: formats[index]) })
    }

    private func toolWheel(_ tools: [any Tool], count: Int) -> WheelContent? {
        let tools = Array(tools.prefix(WheelView.maxSlices))
        guard !tools.isEmpty else { return nil }
        return WheelContent(
            labels: tools.map(\.name),
            caption: count == 1 ? "Tools · 1 file" : "Tools · \(count) files",
            onDrop: { [weak self] index, urls in self?.run(tools[index], on: urls) },
            onPromiseDrop: { [weak self] index, receivers in self?.receive(receivers, tool: tools[index]) })
    }

    /// Runs during the drop: the source app only hands its files over while the drop is performed.
    /// They land in a private temp folder, are converted into ~/Downloads, and the temp copies are deleted.
    private func receive(_ receivers: [NSFilePromiseReceiver], as format: Format) {
        guard let drop = promisedDrop(receivers, label: format.id) else { return }
        let options = conversionOptions(reportingProgress: drop.promisedCount == 1 || format == .combinedPDF)
        let engine = engine, toast = toast
        Task {
            let result = await drop.run(to: format, into: PromisedDrop.downloadsFolder, engine: engine, options: options,
                                        maxParallel: Self.maxParallel) { received in
                await toast.show(Self.workingLabel(received, format), style: .working)
            }
            finish(result, label: format.name, place: "Downloads")
        }
    }

    /// The same for a tool: results go to ~/Downloads (Read QR only copies text).
    private func receive(_ receivers: [NSFilePromiseReceiver], tool: any Tool) {
        guard let drop = promisedDrop(receivers, label: tool.id) else { return }
        let options = conversionOptions(reportingProgress: drop.promisedCount == 1)
        let registry = registry, toast = toast
        Task {
            let result = await drop.run(tool, registry: registry, into: PromisedDrop.downloadsFolder, options: options,
                                        maxParallel: Self.maxParallel) { received in
                await toast.show(Self.workingLabel(received, tool), style: .working)
            }
            finish(result, label: tool.name, place: "Downloads")
        }
    }

    private func promisedDrop(_ receivers: [NSFilePromiseReceiver], label: String) -> PromisedDrop? {
        let drop: PromisedDrop
        do {
            drop = try PromisedDrop(source: FilePromiseReceivers(receivers))
        } catch {
            Log.convert.error("promise drop: \(error.localizedDescription, privacy: .public)")
            toast.show(error.localizedDescription, style: .failed)
            return nil
        }
        let count = drop.promisedCount
        Log.convert.notice("receiving \(count) promised file(s) for \(label, privacy: .public)")
        toast.show(count == 1 ? "Getting the file…" : "Getting \(count) files…", style: .working)
        return drop
    }

    func convert(_ urls: [URL], to format: Format) {
        let engine = engine
        let pending = urls.filter { !engine.isAlready($0, format) }
        guard !pending.isEmpty else { return }
        toast.show(Self.workingLabel(pending.count, format), style: .working)
        let options = conversionOptions(reportingProgress: pending.count == 1 || format == .combinedPDF)
        Task {
            finish(await engine.convertAll(pending, to: format, options: options, maxParallel: Self.maxParallel), label: format.name)
        }
    }

    func run(_ tool: any Tool, on urls: [URL]) {
        guard !urls.isEmpty else { return }
        toast.show(Self.workingLabel(urls.count, tool), style: .working)
        let options = conversionOptions(reportingProgress: urls.count == 1)
        let registry = registry
        Task {
            finish(await registry.runAll(tool, on: urls, options: options, maxParallel: Self.maxParallel), label: tool.name)
        }
    }

    private nonisolated static func workingLabel(_ count: Int, _ format: Format) -> String {
        format == .combinedPDF ? "Combining \(count) files into one PDF…"
            : count == 1 ? "Converting to \(format.name)…" : "Converting \(count) files to \(format.name)…"
    }

    private nonisolated static func workingLabel(_ count: Int, _ tool: any Tool) -> String {
        count == 1 ? "\(tool.name)…" : "\(tool.name): \(count) files…"
    }

    /// Only a single conversion (or a combine) reports a meaningful percentage.
    private func conversionOptions(reportingProgress: Bool) -> ConversionOptions {
        let toast = toast
        let report: @Sendable (Double) -> Void = { value in
            Task { @MainActor in toast.progress(value) }
        }
        return ConversionOptions(quality: Prefs.quality, progress: reportingProgress ? report : nil)
    }

    /// - Parameters:
    ///   - label: the format or tool, for "3 files → JPG".
    ///   - place: where the outputs went when it isn't next to the originals ("Downloads").
    private func finish(_ result: BatchResult, label: String, place: String? = nil) {
        let (outputs, errors) = (result.outputs, result.errors)
        for error in errors { Log.convert.error("\(error, privacy: .public)") }
        for skip in result.skipped { Log.convert.notice("skipped: \(skip, privacy: .public)") }
        recent.insert(contentsOf: outputs.map { RecentConversion(output: $0, place: place) }, at: 0)
        recent = Array(recent.prefix(20))

        // Read QR: the text goes to the clipboard.
        if !result.texts.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(result.texts.joined(separator: "\n"), forType: .string)
        }
        let succeeded = outputs.count + result.texts.count
        if let error = errors.first {
            let prefix = succeeded == 0 ? "" : "\(succeeded) done, \(errors.count) failed: "
            toast.show(prefix + error, style: .failed)
            NSSound.beep()
            return
        }
        if succeeded == 0, let skip = result.skipped.first {
            // "Already as small as it gets", "No QR code found": nothing went wrong, nothing to do.
            toast.show(result.skipped.count == 1 ? skip : "\(skip) (and \(result.skipped.count - 1) more)", style: .info)
            return
        }
        if !result.texts.isEmpty {
            let first = result.texts[0].replacingOccurrences(of: "\n", with: " ")
            let preview = first.count > 60 ? first.prefix(57) + "…" : first
            toast.show(result.texts.count == 1 && !result.texts[0].contains("\n") ? "Copied: \(preview)"
                       : "Copied \(result.texts.joined(separator: "\n").split(separator: "\n").count) codes", style: .done)
            if Prefs.playSound { NSSound(named: "Pop")?.play() }
            return
        }
        var done = outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) files → \(label)"
        if let place { done += outputs.count == 1 ? " → \(place)" : " in \(place)" }
        if !result.skipped.isEmpty { done += " (\(result.skipped.count) skipped: nothing to gain)" }
        toast.show(done, style: .done)
        if Prefs.playSound { NSSound(named: "Pop")?.play() }
        if Prefs.revealInFinder { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
    }
}
