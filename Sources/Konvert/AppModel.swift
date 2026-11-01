import AppKit
import KonvertCore
import Observation
import UniformTypeIdentifiers

/// Wires the ways in (the ⇧-drag gesture, Finder services, drops on the menu-bar icon) to the wheel and runs
/// conversions.
@MainActor
@Observable
final class AppModel {
    var isEnabled = true {
        didSet { monitor.isEnabled = isEnabled }
    }
    /// The history's runs, newest first, for the Recent menu (empty while the history is off).
    private(set) var runs: [HistoryRun] = []
    /// "2 min ago" in the Recent menu counts from this; it ticks every 30 s while there are runs.
    private(set) var clock = Date()
    /// Drops still converting (each may hold several files). Esc, the toast and the menu cancel them.
    private(set) var runningJobs = 0
    /// Folder rules (T17o): Settings → Rules and the menu bar's "Rules: N active · Pause all".
    let rules = RulesController()

    @ObservationIgnored private let engine = ConversionEngine.shared
    @ObservationIgnored private let registry = ToolRegistry.shared
    @ObservationIgnored private let monitor = DragMonitor()
    @ObservationIgnored private let wheel = WheelController()
    @ObservationIgnored private let toast = ToastController()
    /// Trim… (T17p): one window at a time.
    @ObservationIgnored private let trimWindow = TrimWindowController()
    /// Rename… (T17s): one window at a time, for the whole selection.
    @ObservationIgnored private let renameWindow = RenameWindowController()
    @ObservationIgnored private let slideshowWindow = SlideshowWindowController()
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]
    /// Jobs a folder rule started: they don't take Esc from the app in front (nobody asked for them just now).
    @ObservationIgnored private var ruleJobs: Set<UUID> = []
    @ObservationIgnored private let history = HistoryLog(file: AppModel.historyFile)
    /// Entries undone in this session: the toast's own copies of them don't know.
    @ObservationIgnored private var undoneIDs: Set<UUID> = []

    private static let maxParallel = 4

    /// `~/Library/Application Support/Konvert/history.jsonl`; `KONVERT_HISTORY_FILE` points a dev run elsewhere.
    static var historyFile: URL {
        ProcessInfo.processInfo.environment["KONVERT_HISTORY_FILE"].map { URL(fileURLWithPath: $0) } ?? HistoryLog.defaultFile
    }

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
        // Originals kept for in-place tools live until the next start (none of today's tools works in place).
        PreImageStore.shared.clear()
        loadHistory()
        // Folder rules: nothing is watched until a rule exists (there are no default rules).
        rules.start(log: { line in Log.rules.notice("\(line, privacy: .public)") }) { [weak self] rule, files in
            await self?.runRule(rule, on: files) ?? []
        }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                if !self.runs.isEmpty { self.clock = Date() }
            }
        }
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
            return toolWheel(registry.tools(for: urls), types: urls.compactMap(ConversionEngine.contentType(of:)),
                             count: urls.count, probing: urls)
        }
        return formatWheel(engine.formats(for: urls) + engine.packFormats(for: urls),
                           types: urls.compactMap(ConversionEngine.contentType(of:)), count: urls.count, probing: urls)
    }

    /// Photos, Mail, Safari: the files don't exist yet, so the wheel is built from the promised types (no probe).
    private func presentWheel(forPromised types: [UTType], mode: WheelMode, at point: NSPoint) {
        let tools = { [weak self] in
            self?.toolWheel(self?.registry.tools(forTypes: types) ?? [], types: types, count: types.count, probing: nil)
        }
        let content = mode == .tools ? tools()
            : formatWheel(engine.formats(forTypes: types), types: types, count: types.count, probing: nil)
        Log.drag.notice("promise \(mode.rawValue, privacy: .public) wheel: \(content?.labels.joined(separator: " | ") ?? "(none)", privacy: .public)")
        guard let content else { return }
        wheel.show(content, at: point, upgrade: mode == .tools ? nil : tools)
    }

    /// - Parameter urls: files to probe for slices they can't use (a silent video → no MP3); nil for promised files.
    /// Settings → Wheel (T17t) hides, orders and pins the slices after the type filter, per kind of dragged file.
    private func formatWheel(_ formats: [Format], types: [UTType], count: Int, probing urls: [URL]?) -> WheelContent? {
        let arranged = Prefs.wheelFilter.formats(formats, for: types)
        let formats = Array(arranged.items.prefix(WheelLayout.maxSlices))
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
            },
            pinned: min(arranged.pinned, formats.count))
    }

    private func toolWheel(_ tools: [any Tool], types: [UTType], count: Int, probing urls: [URL]?) -> WheelContent? {
        let arranged = Prefs.wheelFilter.tools(tools, for: types)
        let tools = Array(arranged.items.prefix(WheelLayout.maxSlices))
        guard !tools.isEmpty else { return nil }
        let registry = registry
        let ids = tools.map(\.id)
        return WheelContent(
            labels: tools.map { $0.label(for: count) },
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
            },
            pinned: min(arranged.pinned, tools.count))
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
        if jobs.count > ruleJobs.count, Prefs.escapeCancels {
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

    private func showWorking(_ text: String, escapeCancels: Bool = true) {
        toast.show(text, style: .working, onClick: { [weak self] in self?.cancelAll() }, escapeCancels: escapeCancels)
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
            self?.finish(result, action: .format(format), place: "Downloads", promised: true)
        }
    }

    /// The same for a tool: results go to ~/Downloads (Read QR only copies text).
    private func receive(_ receivers: [NSFilePromiseReceiver], tool: any Tool) {
        guard let drop = promisedDrop(receivers, label: tool.id) else { return }
        let options = conversionOptions(quality: Prefs.toolQuality,
                                        reportingProgress: drop.promisedCount == 1 || tool.combinesSelection)
        let registry = registry
        startJob { [weak self] in
            let result = await drop.run(tool, registry: registry, into: PromisedDrop.downloadsFolder, options: options,
                                        maxParallel: Self.maxParallel) { [weak self] received in
                await self?.showWorking(Self.workingLabel(received, tool))
            }
            self?.finish(result, action: .tool(tool), toolID: tool.id, place: "Downloads", promised: true)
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
            self?.finish(result, action: .format(format))
        }
    }

    func run(_ tool: any Tool, on urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Trim… and Rename… ask first: their window, then the export runs like any tool (toast, Undo, history).
        if tool.id == SlideshowTool.toolID { return openSlideshow(urls) }
        if tool.id == FitTool.customID { return askFitSize(urls) }
        if tool.isInteractive { return tool.opensForSelection ? openRename(urls) : openTrim(urls[0], tool: tool) }
        start(tool, on: urls)
    }

    /// A tool as a job: toast progress, cancel, history, Undo.
    private func start(_ tool: any Tool, on urls: [URL]) {
        showWorking(Self.workingLabel(urls.count, tool))
        let options = conversionOptions(quality: Prefs.toolQuality, reportingProgress: urls.count == 1 || tool.combinesSelection)
        let registry = registry
        startJob { [weak self] in
            let result = await registry.runAll(tool, on: urls, options: options, maxParallel: Self.maxParallel)
            self?.finish(result, action: .tool(tool), toolID: tool.id)
        }
    }

    // MARK: Fit to size… (T17y)

    /// Fit to size…: a small prompt for the limit (the last one typed is remembered), then the tool like WhatsApp/Mail.
    private func askFitSize(_ urls: [URL]) {
        let alert = NSAlert()
        alert.messageText = urls.count == 1 ? "Fit “\(urls[0].lastPathComponent)” to what size?" : "Fit \(urls.count) files to what size?"
        alert.informativeText = "Konvert makes a copy no bigger than this, next to the original: videos as MP4, photos as "
            + "JPEG, PDFs as PDF. For example 10 MB, 500 KB or 1.5 GB."
        let field = NSTextField(string: Prefs.fitCustomSize)
        field.placeholderString = "10 MB"
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Fit")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        let answer = alert.runModal()
        if NSApp.windows.allSatisfy({ !$0.isVisible || $0 is NSPanel }) { NSApp.deactivate() }
        guard answer == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard let bytes = FitTool.parseSize(text) else {
            toast.show("“\(text)” isn't a size. Try 10 MB or 500 KB", style: .failed)
            return
        }
        Prefs.fitCustomSize = text
        Log.convert.notice("fit to size: \(urls.count) item(s), \(bytes) bytes")
        start(FitTool(.custom, bytes: bytes), on: urls)
    }

    // MARK: Trim… (T17p)

    private func openTrim(_ url: URL, tool: any Tool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.trimWindow.show(url) { [weak self] spec in self?.exportTrim(url, spec, tool: tool) }
                Log.convert.notice("trim window: \(url.lastPathComponent, privacy: .public)")
            } catch {
                Log.convert.error("trim window: \(error.localizedDescription, privacy: .public)")
                self.toast.show("Couldn't open \(url.lastPathComponent) for trimming", style: .failed)
            }
        }
    }

    /// The trim window's Export: the tool with the chosen range, as a job (Esc / toast click cancel an exact re-encode).
    private func exportTrim(_ url: URL, _ spec: TrimSpec, tool: any Tool) {
        Log.convert.notice("trim \(url.lastPathComponent, privacy: .public): \(spec.start)–\(spec.end) s, \(spec.mode.rawValue, privacy: .public)")
        showWorking(spec.mode == .exact ? "Trimming (re-encode)…" : "Trimming…")
        var options = conversionOptions(quality: Prefs.toolQuality, reportingProgress: true)
        options.trim = spec
        let registry = registry
        startJob { [weak self] in
            let result = await registry.runAll(tool, on: [url], options: options, maxParallel: 1)
            self?.finish(result, action: .tool(tool), toolID: tool.id)
        }
    }

    // MARK: Slideshow… (T17x)

    private func openSlideshow(_ urls: [URL]) {
        slideshowWindow.show(urls, spec: Prefs.slideshowSpec) { [weak self] spec in self?.makeSlideshow(urls, spec: spec) }
        Log.convert.notice("slideshow window: \(urls.count) item(s)")
    }

    /// The window's Make Slideshow: one ffmpeg run as a job (toast progress, click or Esc cancels), one history entry,
    /// Undo moves the show to the Trash.
    private func makeSlideshow(_ urls: [URL], spec: SlideshowSpec) {
        Prefs.slideshowSpec = spec
        let tool = SlideshowTool(spec)
        Log.convert.notice("slideshow: \(urls.count) item(s), \(spec.seconds) s, \(spec.transition.rawValue, privacy: .public), \(spec.size.rawValue, privacy: .public), \(spec.output.rawValue, privacy: .public)")
        showWorking("Slideshow: \(urls.count) files into one \(spec.output.rawValue.uppercased())…")
        let options = conversionOptions(quality: Prefs.toolQuality, reportingProgress: true)
        let registry = registry
        startJob { [weak self] in
            let result = await registry.runAll(tool, on: urls, options: options, maxParallel: 1)
            self?.finish(result, action: .tool(tool), toolID: tool.id)
        }
    }

    // MARK: Rename… (T17s)

    private func openRename(_ urls: [URL]) {
        Task { [weak self] in
            guard let self else { return }
            await self.renameWindow.show(urls, spec: Prefs.renameSpec) { [weak self] moves, spec in
                self?.applyRename(moves, spec: spec)
            }
            Log.convert.notice("rename window: \(urls.count) item(s)")
        }
    }

    /// The window's Rename: all of it or nothing (`RenameBatch` renames back on a failure), one history entry, a toast
    /// with Undo (⌘Z too) that renames everything back.
    private func applyRename(_ moves: [RenameMove], spec: RenameSpec) {
        Prefs.renameSpec = spec
        Log.convert.notice("rename: \(moves.count) item(s), \(spec.summary, privacy: .public)")
        let history = history
        Task { [weak self] in
            let (outcome, entry) = await Task.detached(priority: .userInitiated) {
                let outcome = RenameBatch.apply(moves)
                return (outcome, RenameBatch.entry(moves, outcome: outcome))
            }.value
            guard let self else { return }
            if let error = outcome.error {
                Log.convert.error("rename: \(error, privacy: .public)")
                self.toast.show(error, style: .failed)
                NSSound.beep()
            } else {
                let renamed = outcome.done.map(\.move.to)
                self.toast.show(outcome.toast, style: .done,
                                onClick: { NSWorkspace.shared.activateFileViewerSelecting(renamed) },
                                onUndo: { [weak self] in Task { await self?.undo([entry]) } })
                if Prefs.playSound { NSSound(named: "Pop")?.play() }
            }
            guard Prefs.historyEnabled else { return }
            do {
                self.updateRuns(try await history.append([entry]))
            } catch {
                Log.convert.error("history: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private nonisolated static func workingLabel(_ count: Int, _ format: Format) -> String {
        if format == .combinedPDF { return "Combining \(count) files into one PDF…" }
        if format == .extract { return count == 1 ? "Extracting…" : "Extracting \(count) archives…" }
        return count == 1 ? "Converting to \(format.name)…" : "Converting \(count) files to \(format.name)…"
    }

    private nonisolated static func workingLabel(_ count: Int, _ tool: any Tool) -> String {
        if tool.combinesSelection { return count == 1 ? "\(tool.label(for: 1))…" : "\(tool.name): \(count) files into one…" }
        return count == 1 ? "\(tool.name)…" : "\(tool.name): \(count) files…"
    }

    /// Only a single conversion (or a combine) reports a meaningful percentage.
    private func conversionOptions(quality: Double, reportingProgress: Bool) -> ConversionOptions {
        let toast = toast
        let report: @Sendable (Double) -> Void = { value in
            Task { @MainActor in toast.progress(value) }
        }
        return ConversionOptions(quality: quality, progress: reportingProgress ? report : nil, scanCleanup: Prefs.scanCleanup)
    }

    // MARK: results

    /// - Parameters:
    ///   - action: the format or tool ("3 files → JPG"), as the history logs it.
    ///   - toolID: the tool, when its text results go to the clipboard (Read QR, Copy text).
    ///   - place: where the outputs went when it isn't next to the originals ("Downloads").
    ///   - promised: the inputs were temporary copies of files promised by Photos, Mail or Safari.
    private func finish(_ result: BatchResult, action: HistoryEntry.Action, toolID: String = "", place: String? = nil,
                        promised: Bool = false) {
        let (outputs, errors, label) = (result.outputs, result.errors, action.name)
        for error in errors { Log.convert.error("\(error, privacy: .public)") }
        for skip in result.skipped { Log.convert.notice("skipped: \(skip, privacy: .public)") }
        if result.cancelled > 0 { Log.convert.notice("cancelled: \(result.cancelled) file(s), \(outputs.count) done") }
        let recorded = record(result, action: action, place: place, promised: promised)
        let reveal: (() -> Void)? = outputs.isEmpty ? nil : { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
        // Undo moves this run's outputs (a whole batch) to the Trash.
        let undo: (() -> Void)? = outputs.isEmpty ? nil : { [weak self] in self?.undo(recorded) }

        // Read QR, Copy text: the text goes to the clipboard.
        if !result.texts.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(CopiedText.clipboard(result.texts, toolID: toolID), forType: .string)
        }
        let succeeded = outputs.count + result.texts.count
        if result.cancelled > 0 {
            toast.show(succeeded == 0 ? "Cancelled" : "Cancelled · \(succeeded) done", style: .info, onClick: reveal,
                       onUndo: undo)
            return
        }
        if let error = errors.first {
            let prefix = succeeded == 0 ? "" : "\(succeeded) done, \(errors.count) failed: "
            toast.show(prefix + error, style: .failed, onClick: reveal, onUndo: undo)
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
        // Where they went is the second line ("in Downloads" for promised files too).
        var done = outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) files → \(label)"
        // Remove blank pages: "Scan (no blanks).pdf · removed 2 of 10 pages · 1.2 MB" (one file; not for batches).
        if result.notes.count == 1 { done += " · " + result.notes[0] }
        // Fit for… (T17y): the note already is the size, "14.8 MB ✓ fits".
        let fit = toolID.hasPrefix("fit-")
        if !(fit && result.notes.count == 1) { done += " · " + FileSize.formatted(FileSize.total(of: outputs)) }
        if !result.skipped.isEmpty { done += " (\(result.skipped.count) skipped: nothing to gain)" }
        // "✗ still over …": the smallest result is kept, but it's not what was asked for.
        let missed = fit && result.notes.contains { $0.contains("✗") }
        toast.show(done, style: missed ? .info : .done, onClick: reveal, onUndo: undo,
                   detail: OutputLocation.describe(outputs))
        if Prefs.playSound { NSSound(named: "Pop")?.play() }
        if Prefs.revealInFinder { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
    }

    // MARK: history, undo, retry

    /// "Use my most-used" (Settings → Wheel, T17t): how often each slice was picked, from the history (none while
    /// it's off).
    func wheelUsage() async -> WheelUsage {
        guard Prefs.historyEnabled else { return WheelUsage() }
        let history = history
        return WheelUsage(await history.load())
    }

    private func loadHistory() {
        guard Prefs.historyEnabled else { return }
        let history = history
        Task { [weak self] in
            let entries = await history.load()
            self?.updateRuns(entries)
            // Everything Konvert made is off limits for the folder rules.
            self?.rules.remember(entries)
        }
    }

    private func updateRuns(_ entries: [HistoryEntry]) {
        runs = HistoryRun.runs(entries)
        clock = Date()
    }

    /// Reads the outputs' identities off the main thread (folders are walked) and logs the run, unless the history
    /// is off. The entries also serve the toast's Undo, history or not.
    private func record(_ result: BatchResult, action: HistoryEntry.Action, place: String?,
                        promised: Bool) -> Task<[HistoryEntry], Never> {
        let recorded = Task.detached(priority: .utility) {
            HistoryEntry.make(result, action: action, place: place, promised: promised)
        }
        let history = history
        Task { [weak self] in
            let entries = await recorded.value
            // A conversion into a watched folder is no new file for its rules, history or not.
            self?.rules.remember(entries)
            guard Prefs.historyEnabled, !entries.isEmpty else { return }
            do {
                let all = try await history.append(entries)
                self?.updateRuns(all)
            } catch {
                Log.convert.error("history: \(error.localizedDescription, privacy: .public)")
            }
        }
        return recorded
    }

    // MARK: folder rules

    /// One batch of a folder rule: the same engine, child isolation and progress as a drop (a click on the toast or the
    /// menu's Cancel stops it; Esc only while a drop of Jonas's own runs too), then a toast with Undo and the history. Returns the files it made for the watcher's loop guard.
    func runRule(_ rule: FolderRule, on files: [URL]) async -> [URL] {
        Log.rules.notice("\(rule.title, privacy: .public): running on \(files.count) file(s) in \(rule.folder, privacy: .public)")
        showWorking(Self.ruleWorkingLabel(rule, files), escapeCancels: false)
        let quality = Format.with(id: rule.action.id).map(Prefs.quality(for:)) ?? Prefs.toolQuality
        // Scans → searchable PDF makes one file of the batch: its progress means something.
        let options = conversionOptions(quality: quality,
                                        reportingProgress: files.count == 1 || rule.action.id == ScanPDFTool.toolID)
        let (engine, registry, parallel) = (engine, registry, Self.maxParallel)
        let work = Task.detached(priority: .utility) {
            await RuleRunner.run(rule, on: files, engine: engine, registry: registry, trash: WorkspaceTrash(),
                                 options: options, maxParallel: parallel)
        }
        let id = UUID()
        ruleJobs.insert(id)
        jobs[id] = Task {
            await withTaskCancellationHandler { _ = await work.value } onCancel: { work.cancel() }
        }
        jobsChanged()
        let run = await work.value
        jobs[id] = nil
        ruleJobs.remove(id)
        jobsChanged()
        finishRule(run)
        return run.result.outputs
    }

    /// "Downloads rule: converting 3 files to JPG…", "Desktop rule: Compress, 2 files…".
    private nonisolated static func ruleWorkingLabel(_ rule: FolderRule, _ files: [URL]) -> String {
        let subject = files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
        let folder = rule.folderURL.lastPathComponent
        return rule.action.kind == .format ? "\(folder) rule: converting \(subject) to \(rule.action.name)…"
            : "\(folder) rule: \(rule.action.name), \(subject)…"
    }

    /// Rules work quietly: no sound, no Finder window. The toast offers Undo (outputs to the Trash, trashed originals
    /// back) as a button only, and the run goes into the history like any other (Recent → Undo works too).
    private func finishRule(_ run: RuleRun) {
        for error in run.result.errors { Log.rules.error("\(error, privacy: .public)") }
        if let error = run.trashError { Log.rules.error("originals to the Trash: \(error, privacy: .public)") }
        let entries = run.entries
        rules.remember(entries)
        if Prefs.historyEnabled, !entries.isEmpty {
            let history = history
            Task { [weak self] in
                do {
                    let all = try await history.append(entries)
                    self?.updateRuns(all)
                } catch {
                    Log.convert.error("history: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        guard let text = run.toast else {
            if runningJobs == 0 { toast.hide() }
            return
        }
        let outputs = run.result.outputs
        let reveal: (() -> Void)? = outputs.isEmpty ? nil : { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
        let undo: (() -> Void)? = entries.contains(where: \.isUndoable) ? { [weak self] in
            Task { await self?.undo(entries) }
        } : nil
        // No ⌘Z: the toast came unasked, ⌘Z belongs to whatever Jonas is typing in.
        toast.show(text, style: run.result.errors.isEmpty ? .done : .failed, onClick: reveal, onUndo: undo,
                   undoShortcut: false, detail: OutputLocation.describe(outputs))
    }

    func perform(_ action: RecentMenu.Action, on run: HistoryRun) {
        switch action {
        case .reveal: reveal(run)
        case .undo: Task { await undo(run.entries) }
        case .retry: retry(run)
        }
    }

    private func undo(_ recorded: Task<[HistoryEntry], Never>) {
        Task { [weak self] in
            let entries = await recorded.value
            await self?.undo(entries)
        }
    }

    /// Moves the run's outputs to the Trash (originals of in-place tools are put back); files changed or moved since
    /// are left alone and named in the toast.
    private func undo(_ entries: [HistoryEntry]) async {
        let undoneIDs = undoneIDs
        let entries = entries.map { entry in
            var entry = entry
            if undoneIDs.contains(entry.id) { entry.undone = entry.undone ?? Date() }
            return entry
        }
        let report = await HistoryUndo.undo(entries, trash: WorkspaceTrash())
        self.undoneIDs.formUnion(report.undone)
        Log.convert.notice("undo: \(report.trashed.count) to the Trash, \(report.restored.count) restored, \(report.skipped.count) left alone")
        for skip in report.skipped { Log.convert.notice("undo left \(skip.name, privacy: .public) alone: \(skip.reason, privacy: .public)") }
        for failure in report.failed { Log.convert.error("undo: \(failure, privacy: .public)") }
        toast.show(report.toast, style: !report.failed.isEmpty ? .failed : report.isClean ? .done : .info)
        guard !report.undone.isEmpty, Prefs.historyEnabled else { return }
        do {
            updateRuns(try await history.markUndone(report.undone))
        } catch {
            Log.convert.error("history: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func reveal(_ run: HistoryRun) {
        let candidates = run.revealCandidates
        let existing = candidates.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            toast.show(candidates.count == 1 ? "\(candidates[0].lastPathComponent) was moved or deleted since"
                       : "These files were moved or deleted since", style: .info)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    /// Runs the same format or tool again on the inputs that failed or were cancelled.
    private func retry(_ item: HistoryRun) {
        let candidates = item.retryCandidates
        let inputs = candidates.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !inputs.isEmpty else {
            toast.show(candidates.count == 1 ? "\(candidates[0].lastPathComponent) was moved or deleted since"
                       : "These files were moved or deleted since", style: .info)
            return
        }
        switch item.action.kind {
        case .format:
            guard let format = Format.with(id: item.action.id) else { return }
            convert(inputs, to: format)
        case .tool:
            guard let tool = registry.tool(id: item.action.id) else { return }
            run(tool, on: inputs)
        }
    }

    /// "Clear history" in Recent, and turning the history off in Settings.
    func clearHistory() {
        runs = []
        let history = history
        Task {
            do { try await history.clear() } catch {
                Log.convert.error("history: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
