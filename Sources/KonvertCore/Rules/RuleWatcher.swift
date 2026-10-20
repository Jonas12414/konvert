import CoreServices
import Foundation

/// Watches the folders of the enabled rules with FSEvents and hands settled new files to `runner`, one batch at a time.
///
/// - A file event (created, renamed into the folder, written) in a watched folder's own files starts the settle wait
///   (`SettleDetector`: unchanged for 2 s, not empty, not a partial download, Finder done copying).
/// - Settled files of a folder wait while other files of that folder are still arriving (up to `batchWait`), so a drop of
///   40 photos is one run and one toast.
/// - Batches run one after another. Each run's outputs go into the loop guard before the next batch is looked at, so a
///   file Konvert made is never taken for a new one; the history (`remember`) adds every output Konvert ever made.
/// - A file is run by a rule once per version (device + inode + size + mtime), so the events of one arrival (create,
///   write, rename, xattrs) don't run it twice.
/// - `hold` (low battery, Low Power Mode) lets files wait and runs them when it's lifted. Stopping the rules (Pause all,
///   no rules) stops the stream: nothing is seen.
///
/// State lives on one serial queue (the FSEvents callbacks run there too), so the class is `@unchecked Sendable`.
public final class RuleWatcher: @unchecked Sendable {
    public struct Timing: Sendable {
        public var quietPeriod: TimeInterval
        public var pollInterval: TimeInterval
        /// FSEvents coalescing.
        public var latency: TimeInterval
        public var batchWait: TimeInterval

        public init(quietPeriod: TimeInterval = SettleDetector.defaultQuietPeriod, pollInterval: TimeInterval = 0.5,
                    latency: TimeInterval = 0.3, batchWait: TimeInterval = 5) {
            self.quietPeriod = quietPeriod
            self.pollInterval = pollInterval
            self.latency = latency
            self.batchWait = batchWait
        }
    }

    /// Runs one rule on files that arrived together and returns the files it made.
    public typealias Runner = @Sendable (FolderRule, [URL]) async -> [URL]

    private struct Version: Hashable {
        var rule: UUID
        var file: FileIdentity
    }

    private struct Request {
        var rule: FolderRule
        var files: [URL]
    }

    private let queue = DispatchQueue(label: "online.jonasjancke.konvert.rules")
    private let matcher: RuleMatcher
    private let timing: Timing
    private let runner: Runner
    private let now: @Sendable () -> Date
    /// What it saw and decided, for `log stream` and `konvert-cli watch --verbose`.
    private let log: @Sendable (String) -> Void

    // Only touched on `queue`.
    private var rules: [FolderRule] = []
    private var folders: [String] = []
    private var stream: FSEventStreamRef?
    private var settle: SettleDetector
    private var ready: [(url: URL, since: Date)] = []
    private var requests: [Request] = []
    private var loopGuard = LoopGuard()
    private var done: Set<Version> = []
    private var running = false
    private var holdReason: String?
    private var timer: DispatchSourceTimer?
    private var started = Date()

    public init(matcher: RuleMatcher = RuleMatcher(), timing: Timing = Timing(), now: @escaping @Sendable () -> Date = { Date() },
                log: @escaping @Sendable (String) -> Void = { _ in }, runner: @escaping Runner) {
        self.matcher = matcher
        self.timing = timing
        self.runner = runner
        self.now = now
        self.log = log
        settle = SettleDetector(quietPeriod: timing.quietPeriod)
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        timer?.cancel()
    }

    // MARK: control

    /// The rules to act on. The folders of the enabled ones are watched; an empty list (no rules, Pause all) watches
    /// nothing.
    public func setRules(_ rules: [FolderRule]) {
        queue.sync {
            self.rules = rules.filter(\.isEnabled)
            let folders = Array(Set(self.rules.map(\.folder))).sorted()
            guard folders != self.folders else { return }
            self.folders = folders
            restartStream()
        }
    }

    /// Low battery or Low Power Mode: files keep being noticed but wait; nil runs them.
    public func hold(_ reason: String?) {
        queue.async {
            if reason != self.holdReason { self.log(reason.map { "holding new files: \($0)" } ?? "running again") }
            self.holdReason = reason
            if reason == nil { self.tick() }
        }
    }

    /// Teaches the loop guard the outputs of these runs (the history, at launch and after manual conversions).
    public func remember(_ entries: [HistoryEntry]) {
        queue.async { self.loopGuard.remember(entries) }
    }

    /// "Run on existing files now": runs `rule` on `files` (from `RuleMatcher.existingFiles`) through the same queue.
    public func runNow(_ rule: FolderRule, files: [URL]) {
        guard !files.isEmpty else { return }
        queue.async {
            self.requests.append(Request(rule: rule, files: files))
            self.tick()
        }
    }

    /// Stops watching. A run in progress finishes.
    public func stop() {
        setRules([])
        queue.sync {
            timer?.cancel()
            timer = nil
            settle = SettleDetector(quietPeriod: timing.quietPeriod)
            ready = []
            requests = []
        }
    }

    /// The folders being watched now (canonical paths), for the menu and tests.
    public var watchedFolders: [String] { queue.sync { folders } }

    /// The loop guard as it is now (for "Run on existing files now" counts).
    public var currentLoopGuard: LoopGuard { queue.sync { loopGuard } }

    // MARK: FSEvents

    private func restartStream() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        let existing = folders.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existing.isEmpty else { return }
        started = now()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil,
                                           release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<RuleWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.handle(Array(zip(list, UnsafeBufferPointer(start: flags, count: count))))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, existing as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), timing.latency, flags)
        else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            log("couldn't start watching \(existing.joined(separator: ", "))")
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        log("watching \(existing.joined(separator: ", "))")
        self.stream = stream
    }

    /// On `queue` (the stream's dispatch queue).
    private func handle(_ events: [(String, FSEventStreamEventFlags)]) {
        let watched = Set(folders)
        let at = now()
        for (path, flags) in events {
            let flags = Int(flags)
            log("event \(String(flags, radix: 16)) \(path)")
            if flags & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 {
                rescan(path, watched: watched, at: at)
                continue
            }
            guard flags & kFSEventStreamEventFlagItemIsFile != 0,
                  flags & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed
                      | kFSEventStreamEventFlagItemModified) != 0
            else { continue }
            let url = URL(fileURLWithPath: path)
            guard watched.contains(url.deletingLastPathComponent().path) else { continue } // subfolders: never
            settle.add(url, at: at)
        }
        startTimer()
    }

    /// Events were dropped: look at the folder's files that arrived since the stream started.
    private func rescan(_ path: String, watched: Set<String>, at: Date) {
        for folder in watched where folder.hasPrefix(path) || path.hasPrefix(folder) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            for name in names {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
                let added = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
                if let added, added >= started.addingTimeInterval(-1) { settle.add(url, at: at) }
            }
        }
    }

    // MARK: settling and batches

    private func startTimer() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + timing.pollInterval, repeating: timing.pollInterval)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    /// On `queue`: settles files, then starts the next batches unless some are running or the rules are held. Polls
    /// only while files are settling, or ready files wait for others still arriving.
    private func tick() {
        let at = now()
        for url in settle.poll(at: at, probe: SettleDetector.Snapshot.of) {
            log("settled \(url.lastPathComponent)")
            ready.append((url, at))
        }
        if !running, holdReason == nil { startBatches(at: at) }
        if !settle.isEmpty || (!ready.isEmpty && !running && holdReason == nil) {
            startTimer()
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    private func startBatches(at: Date) {
        // "Run on existing files now" re-checks too: a file may have changed or been converted since it was counted.
        var batches: [Request] = requests.compactMap { request in
            let files = request.files.filter { url in
                guard matcher.skipReason(url, for: request.rule, loopGuard: loopGuard, includingOld: true) == nil,
                      let file = FileIdentity.of(url) else { return false }
                return done.insert(Version(rule: request.rule.id, file: file)).inserted
            }
            return files.isEmpty ? nil : Request(rule: request.rule, files: files)
        }
        requests = []
        batches += readyBatches(at: at)
        guard !batches.isEmpty else { return }
        for batch in batches { log("\(batch.rule.title): run on \(batch.files.map(\.lastPathComponent).joined(separator: ", "))") }
        running = true
        let runner = runner
        Task.detached(priority: .utility) { [weak self] in
            for batch in batches {
                let outputs = await runner(batch.rule, batch.files)
                // Before anything else is looked at: the next tick can't take an output for a new file.
                self?.finished(outputs: outputs)
            }
            self?.batchesDone()
        }
    }

    private func finished(outputs: [URL]) {
        queue.sync { loopGuard.remember(outputs: outputs) }
    }

    private func batchesDone() {
        queue.async {
            self.running = false
            self.tick()
        }
    }

    /// The ready files of every folder that is done arriving (or waited `batchWait`), as one batch per matching rule.
    private func readyBatches(at: Date) -> [Request] {
        let arriving = Set(settle.waiting.map { $0.deletingLastPathComponent().path })
        var byFolder: [String: [(url: URL, since: Date)]] = [:]
        for item in ready { byFolder[item.url.deletingLastPathComponent().path, default: []].append(item) }
        var batches: [Request] = []
        var keep: [(url: URL, since: Date)] = []
        for (folder, items) in byFolder.sorted(by: { $0.key < $1.key }) {
            let oldest = items.map(\.since).min() ?? at
            if arriving.contains(folder), at.timeIntervalSince(oldest) < timing.batchWait {
                keep += items
                continue
            }
            for rule in rules where rule.folder == folder {
                let files = items.map(\.url).filter { url in
                    if let skip = matcher.skipReason(url, for: rule, loopGuard: loopGuard) {
                        log("\(rule.title): skip \(url.lastPathComponent) (\(skip))")
                        return false
                    }
                    guard let file = FileIdentity.of(url) else { return false }
                    return done.insert(Version(rule: rule.id, file: file)).inserted
                }
                if !files.isEmpty { batches.append(Request(rule: rule, files: files)) }
            }
        }
        ready = keep
        return batches
    }
}
