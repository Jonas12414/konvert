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

/// Wires the ways in (the ⇧-drag gesture, Finder services, drops on the menu-bar icon) to the wheel and runs
/// conversions.
@MainActor
@Observable
final class AppModel {
    var isEnabled = true {
        didSet { monitor.isEnabled = isEnabled }
    }
    private(set) var recent: [RecentConversion] = []
    /// Drops still converting (each may hold several files). Esc, the toast and the menu cancel them.
    private(set) var runningJobs = 0

    @ObservationIgnored private let engine = ConversionEngine.shared
    @ObservationIgnored private let registry = ToolRegistry.shared
    @ObservationIgnored private let monitor = DragMonitor()
    @ObservationIgnored private let wheel = WheelController()
    @ObservationIgnored private let toast = ToastController()
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]

    private static let maxParallel = 4

    func start() {
        monitor.onFileDrag = { [weak self] urls, mode, point in
            self?.presentWheel(for: urls, mode: mode, at: point)
        }
        monitor.onPromiseDrag = { [weak self] types, mode, point in
            self?.presentWheel(forPromised: types, mode: mode, at: point)
        }
        wheel.onIgnoredDrop = { [weak self] in
            self?.toast.show("Too quick: rest on a slice for a moment, then let go", style: .info)
        }
        EscapeKey.shared.onPress = { [weak self] in
            guard let self else { return }
            if self.wheel.isPicking {
                Log.drag.notice("Esc: click wheel closed")
                self.wheel.hide()
                return
            }
            Log.convert.notice("Esc pressed")
            self.cancelAll()
        }
        monitor.start()
    }

    // MARK: wheels

    /// The gesture shows the formats, plus ⌥ the tools. Pressing ⌥ while the format wheel is up switches to the tools.
    private func presentWheel(for urls: [URL], mode: WheelMode, at point: NSPoint) {
        let content = wheelContent(for: urls, mode: mode)
        Log.drag.notice("\(mode.rawValue, privacy: .public) wheel: \(content?.labels.joined(separator: " | ") ?? "(none)", privacy: .public)")
        guard let content else { return }
        wheel.show(content, at: point, upgrade: mode == .tools ? nil : { [weak self] in
            self?.wheelContent(for: urls, mode: .tools)
        })
    }

    /// The format or tools wheel for files on disk: the same slices whichever way the files came in.
    private func wheelContent(for urls: [URL], mode: WheelMode) -> WheelContent? {
        if mode == .tools {
            return toolWheel(registry.tools(for: urls), count: urls.count, probing: urls)
        }
        return formatWheel(engine.formats(for: urls) + engine.packFormats(for: urls),
                           types: urls.compactMap(ConversionEngine.contentType(of:)), count: urls.count, probing: urls)
    }

    /// Photos, Mail, Safari: the files don't exist yet, so the wheel is built from the promised types (no probe).
    private func presentWheel(forPromised types: [UTType], mode: WheelMode, at point: NSPoint) {
        let tools = { [weak self] in
            self?.toolWheel(self?.registry.tools(forTypes: types) ?? [], count: types.count, probing: nil)
        }
        let content = mode == .tools ? tools()
            : formatWheel(engine.formats(forTypes: types), types: types, count: types.count, probing: nil)
        Log.drag.notice("promise \(mode.rawValue, privacy: .public) wheel: \(content?.labels.joined(separator: " | ") ?? "(none)", privacy: .public)")
        guard let content else { return }
        wheel.show(content, at: point, upgrade: mode == .tools ? nil : tools)
    }

    /// - Parameter urls: files to probe for slices they can't use (a silent video → no MP3); nil for promised files.
    private func formatWheel(_ formats: [Format], types: [UTType], count: Int, probing urls: [URL]?) -> WheelContent? {
        let formats = Array(Prefs.wheelFilter.visible(formats, for: types).prefix(WheelLayout.maxSlices))
        guard !formats.isEmpty else { return nil }
        let engine = engine
        return WheelContent(
            labels: formats.map(\.name),
            caption: count == 1 ? "1 file" : "\(count) files",
            onDrop: { [weak self] index, urls in self?.convert(urls, to: formats[index]) },
            onPromiseDrop: { [weak self] index, receivers in self?.receive(receivers, as: formats[index]) },
            probe: urls.map { urls in
                { @Sendable in
                    let unavailable = await engine.unavailableFormats(for: urls)
                    return Dictionary(uniqueKeysWithValues: formats.indices.compactMap { index in
                        unavailable[formats[index]].map { (index, $0) }
                    })
                }
            })
    }

    private func toolWheel(_ tools: [any Tool], count: Int, probing urls: [URL]?) -> WheelContent? {
        let tools = Array(tools.prefix(WheelLayout.maxSlices))
        guard !tools.isEmpty else { return nil }
        let registry = registry
        let ids = tools.map(\.id)
        return WheelContent(
            labels: tools.map(\.name),
            caption: count == 1 ? "Tools · 1 file" : "Tools · \(count) files",
            onDrop: { [weak self] index, urls in self?.run(tools[index], on: urls) },
            onPromiseDrop: { [weak self] index, receivers in self?.receive(receivers, tool: tools[index]) },
            probe: urls.map { urls in
                { @Sendable in
                    let unavailable = await registry.unavailableTools(for: urls)
                    return Dictionary(uniqueKeysWithValues: ids.indices.compactMap { index in
                        unavailable[ids[index]].map { (index, $0) }
                    })
                }
            })
    }

    // MARK: ways in without the gesture (Finder services, drops on the menu-bar icon)

    /// A Finder service ("Convert with Konvert…", "Konvert Tools…", "Konvert: Copy Text (OCR)") with its files.
    func runService(_ service: KonvertService, on urls: [URL]) {
        guard Prefs.servicesEnabled else {
            toast.show("Finder services are off in Konvert's Settings", style: .info)
            return
        }
        guard !urls.isEmpty else {
            toast.show("No files reached Konvert", style: .info)
            return
        }
        switch service {
        case .convert: pickWheel(for: urls, mode: .formats, at: NSEvent.mouseLocation)
        case .tools: pickWheel(for: urls, mode: .tools, at: NSEvent.mouseLocation)
        case .copyText: copyText(from: urls)
        }
    }

    /// Files dropped on the menu-bar icon: the wheel hangs just below the icon.
    func droppedOnMenuBarIcon(_ urls: [URL], mode: WheelMode, iconFrame: NSRect) {
        pickWheel(for: urls, mode: mode, at: NSPoint(x: iconFrame.midX, y: iconFrame.minY))
    }

    /// The click wheel: the same slices as the gesture's, picked by click or keyboard; the output goes next to the
    /// originals through the same jobs and toast.
    private func pickWheel(for urls: [URL], mode: WheelMode, at point: NSPoint) {
        let content = wheelContent(for: urls, mode: mode)
        Log.drag.notice("click \(mode.rawValue, privacy: .public) wheel: \(content?.labels.joined(separator: " | ") ?? "(none)", privacy: .public)")
        guard let content else {
            toast.show(mode == .tools ? "No tools for \(Self.describe(urls))" : "Konvert can't convert \(Self.describe(urls))",
                       style: .info)
            return
        }
        wheel.showForPicking(content, files: urls, at: point)
    }

    /// "Konvert: Copy Text (OCR)": no wheel. The images and PDFs of the selection are read, the text goes to the
    /// clipboard, the toast shows its start.
    private func copyText(from urls: [URL]) {
        guard let tool = registry.tool(id: CopyTextTool.toolID) else { return }
        let inputs = urls.filter { tool.applies(to: $0) }
        guard !inputs.isEmpty else {
            toast.show("Copy text reads images and PDFs", style: .info)
            return
        }
        run(tool, on: inputs)
    }

    /// "“Brief.pdf”" or "these 3 files", for toasts.
    private nonisolated static func describe(_ urls: [URL]) -> String {
        urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "these \(urls.count) files"
    }

    // MARK: jobs

    /// Runs one drop's work as a job that Esc, a click on the toast or the menu can cancel. Cancelling kills the
    /// running ffmpeg / konvert-cli / LibreOffice and deletes their work folders; finished files stay.
    private func startJob(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        jobs[id] = Task { [weak self] in
            await work()
            self?.jobs[id] = nil
            self?.jobsChanged()
        }
        jobsChanged()
    }

    private func jobsChanged() {
        runningJobs = jobs.count
        if !jobs.isEmpty, Prefs.escapeCancels {
            EscapeKey.shared.register(for: .jobs)
        } else {
            EscapeKey.shared.unregister(for: .jobs)
        }
    }

    func cancelAll() {
        guard !jobs.isEmpty else { return }
        Log.convert.notice("cancelling \(self.jobs.count) running job(s)")
        for job in jobs.values { job.cancel() }
        toast.show("Cancelling…", style: .working)
    }

    private func showWorking(_ text: String) {
        toast.show(text, style: .working) { [weak self] in self?.cancelAll() }
    }

    // MARK: drops

    /// Runs during the drop: the source app only hands its files over while the drop is performed.
    /// They land in a private temp folder, are converted into ~/Downloads, and the temp copies are deleted.
    private func receive(_ receivers: [NSFilePromiseReceiver], as format: Format) {
        guard let drop = promisedDrop(receivers, label: format.id) else { return }
        let options = conversionOptions(quality: Prefs.quality(for: format),
                                        reportingProgress: drop.promisedCount == 1 || format == .combinedPDF)
        let engine = engine
        startJob { [weak self] in
            let result = await drop.run(to: format, into: PromisedDrop.downloadsFolder, engine: engine, options: options,
                                        maxParallel: Self.maxParallel) { [weak self] received in
                await self?.showWorking(Self.workingLabel(received, format))
            }
            self?.finish(result, label: format.name, place: "Downloads")
        }
    }

    /// The same for a tool: results go to ~/Downloads (Read QR only copies text).
    private func receive(_ receivers: [NSFilePromiseReceiver], tool: any Tool) {
        guard let drop = promisedDrop(receivers, label: tool.id) else { return }
        let options = conversionOptions(quality: Prefs.toolQuality, reportingProgress: drop.promisedCount == 1)
        let registry = registry
        startJob { [weak self] in
            let result = await drop.run(tool, registry: registry, into: PromisedDrop.downloadsFolder, options: options,
                                        maxParallel: Self.maxParallel) { [weak self] received in
                await self?.showWorking(Self.workingLabel(received, tool))
            }
            self?.finish(result, label: tool.name, toolID: tool.id, place: "Downloads")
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
        showWorking(count == 1 ? "Getting the file…" : "Getting \(count) files…")
        return drop
    }

    func convert(_ urls: [URL], to format: Format) {
        let engine = engine
        let pending = engine.inputs(urls, toConvertTo: format)
        guard !pending.isEmpty else { return }
        let packing = engine.packsTogether(pending, as: format)
        showWorking(packing ? "Packing \(pending.count) items into one \(format.name)…" : Self.workingLabel(pending.count, format))
        let options = conversionOptions(quality: Prefs.quality(for: format),
                                        reportingProgress: pending.count == 1 || format == .combinedPDF || packing)
        startJob { [weak self] in
            let result = await engine.convertAll(pending, to: format, options: options, maxParallel: Self.maxParallel)
            self?.finish(result, label: format.name)
        }
    }

    func run(_ tool: any Tool, on urls: [URL]) {
        guard !urls.isEmpty else { return }
        showWorking(Self.workingLabel(urls.count, tool))
        let options = conversionOptions(quality: Prefs.toolQuality, reportingProgress: urls.count == 1)
        let registry = registry
        startJob { [weak self] in
            let result = await registry.runAll(tool, on: urls, options: options, maxParallel: Self.maxParallel)
            self?.finish(result, label: tool.name, toolID: tool.id)
        }
    }

    private nonisolated static func workingLabel(_ count: Int, _ format: Format) -> String {
        if format == .combinedPDF { return "Combining \(count) files into one PDF…" }
        if format == .extract { return count == 1 ? "Extracting…" : "Extracting \(count) archives…" }
        return count == 1 ? "Converting to \(format.name)…" : "Converting \(count) files to \(format.name)…"
    }

    private nonisolated static func workingLabel(_ count: Int, _ tool: any Tool) -> String {
        count == 1 ? "\(tool.name)…" : "\(tool.name): \(count) files…"
    }

    /// Only a single conversion (or a combine) reports a meaningful percentage.
    private func conversionOptions(quality: Double, reportingProgress: Bool) -> ConversionOptions {
        let toast = toast
        let report: @Sendable (Double) -> Void = { value in
            Task { @MainActor in toast.progress(value) }
        }
        return ConversionOptions(quality: quality, progress: reportingProgress ? report : nil)
    }

    // MARK: results

    /// - Parameters:
    ///   - label: the format or tool, for "3 files → JPG".
    ///   - toolID: the tool, when its text results go to the clipboard (Read QR, Copy text).
    ///   - place: where the outputs went when it isn't next to the originals ("Downloads").
    private func finish(_ result: BatchResult, label: String, toolID: String = "", place: String? = nil) {
        let (outputs, errors) = (result.outputs, result.errors)
        for error in errors { Log.convert.error("\(error, privacy: .public)") }
        for skip in result.skipped { Log.convert.notice("skipped: \(skip, privacy: .public)") }
        if result.cancelled > 0 { Log.convert.notice("cancelled: \(result.cancelled) file(s), \(outputs.count) done") }
        recent.insert(contentsOf: outputs.map { RecentConversion(output: $0, place: place) }, at: 0)
        recent = Array(recent.prefix(20))
        let reveal: (() -> Void)? = outputs.isEmpty ? nil : { NSWorkspace.shared.activateFileViewerSelecting(outputs) }

        // Read QR, Copy text: the text goes to the clipboard.
        if !result.texts.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(CopiedText.clipboard(result.texts, toolID: toolID), forType: .string)
        }
        let succeeded = outputs.count + result.texts.count
        if result.cancelled > 0 {
            toast.show(succeeded == 0 ? "Cancelled" : "Cancelled · \(succeeded) done", style: .info, onClick: reveal)
            return
        }
        if let error = errors.first {
            let prefix = succeeded == 0 ? "" : "\(succeeded) done, \(errors.count) failed: "
            toast.show(prefix + error, style: .failed, onClick: reveal)
            NSSound.beep()
            return
        }
        if succeeded == 0, let skip = result.skipped.first {
            // "Already as small as it gets", "No QR code found": nothing went wrong, nothing to do.
            toast.show(result.skipped.count == 1 ? skip : "\(skip) (and \(result.skipped.count - 1) more)", style: .info)
            return
        }
        if !result.texts.isEmpty {
            toast.show(CopiedText.toast(result.texts, toolID: toolID), style: .done)
            if Prefs.playSound { NSSound(named: "Pop")?.play() }
            return
        }
        var done = outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) files → \(label)"
        if let place { done += outputs.count == 1 ? " → \(place)" : " in \(place)" }
        done += " · " + FileSize.formatted(FileSize.total(of: outputs))
        if !result.skipped.isEmpty { done += " (\(result.skipped.count) skipped: nothing to gain)" }
        toast.show(done, style: .done, onClick: reveal)
        if Prefs.playSound { NSSound(named: "Pop")?.play() }
        if Prefs.revealInFinder { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
    }
}
