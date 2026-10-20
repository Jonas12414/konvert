import AppKit
import KonvertCore
import Observation

/// T17o folder rules in the app: the rules file, the watcher, pausing (by hand and on a low battery), and the counts
/// for "Run on existing files now". Runs go through `AppModel` (toast with Undo, history). No rule exists until one is
/// added in Settings → Rules.
@MainActor
@Observable
final class RulesController {
    private(set) var rules: [FolderRule] = []
    /// "Pause all" in the menu bar; kept across launches.
    private(set) var pausedByUser = UserDefaults.standard.bool(forKey: Prefs.rulesPausedKey)
    /// Why rules wait now ("on battery at 15 %", "Low Power Mode"), nil when they run.
    private(set) var powerPause: String?
    /// The rules file couldn't be read; it's set aside on the next save.
    private(set) var loadError: String?
    /// "Run on existing files now": files each rule would take, and how many already have their output.
    private(set) var existing: [UUID: (files: [URL], alreadyConverted: Int)] = [:]

    @ObservationIgnored private let store: RuleStore?
    /// The UI snapshot's: never looks at any folder.
    @ObservationIgnored private var isPreview = false
    @ObservationIgnored private var watcher: RuleWatcher?
    @ObservationIgnored private var powerTimer: Timer?
    @ObservationIgnored private var powerObserver: NSObjectProtocol?

    /// `~/Library/Application Support/Konvert/rules.json`; `KONVERT_RULES_FILE` points a dev run elsewhere.
    static var rulesFile: URL {
        ProcessInfo.processInfo.environment["KONVERT_RULES_FILE"].map { URL(fileURLWithPath: $0) } ?? RuleStore.defaultFile
    }

    init(store: RuleStore? = RuleStore(file: RulesController.rulesFile)) {
        self.store = store
    }

    /// For the UI snapshot: these rules and counts, no file, no watcher.
    static func preview(_ rules: [FolderRule], existing: [UUID: Int] = [:], powerPause: String? = nil) -> RulesController {
        let controller = RulesController(store: nil)
        controller.isPreview = true
        controller.rules = rules
        controller.powerPause = powerPause
        controller.existing = existing.mapValues { count in
            (Array(repeating: URL(fileURLWithPath: "/"), count: count), 0)
        }
        return controller
    }

    var activeCount: Int { rules.filter(\.isEnabled).count }

    /// The menu-bar line: "Rules: 2 active · Pause all", "Rules paused · Resume", "Rules: 2 active · waiting (Low Power Mode)".
    var menuTitle: String {
        RulesMenu.title(active: activeCount, pausedByUser: pausedByUser, powerPause: powerPause)
    }

    // MARK: lifecycle

    func start(log: @escaping @Sendable (String) -> Void, runner: @escaping RuleWatcher.Runner) {
        do {
            rules = try store?.load() ?? []
        } catch {
            loadError = "Couldn't read \(Self.rulesFile.lastPathComponent): \(error.localizedDescription)"
            log("rules: \(loadError ?? "")")
        }
        watcher = RuleWatcher(log: log, runner: runner)
        updatePower()
        powerTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updatePower() }
        }
        powerObserver = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                                               queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updatePower() }
        }
        applyRules()
    }

    /// Teaches the loop guard what Konvert made (the history at launch, every manual run after it).
    func remember(_ entries: [HistoryEntry]) {
        watcher?.remember(entries)
    }

    private func applyRules() {
        watcher?.setRules(pausedByUser ? [] : rules)
    }

    /// The power settings changed or the power did: hold or release the watcher.
    func updatePower() {
        let policy = PowerPolicy(batteryBelow: Prefs.rulesPauseOnBattery ? PowerPolicy.defaultBatteryThreshold : nil,
                                 inLowPowerMode: Prefs.rulesPauseInLowPowerMode)
        let reason = policy.pauseReason(PowerState.current())
        if reason != powerPause { powerPause = reason }
        watcher?.hold(reason)
    }

    // MARK: editing

    func save(_ rule: FolderRule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        persist()
    }

    func remove(_ rule: FolderRule) {
        rules.removeAll { $0.id == rule.id }
        existing[rule.id] = nil
        persist()
    }

    func setEnabled(_ enabled: Bool, for rule: FolderRule) {
        guard var changed = rules.first(where: { $0.id == rule.id }), changed.isEnabled != enabled else { return }
        changed.isEnabled = enabled
        save(changed)
    }

    func togglePause() {
        pausedByUser.toggle()
        UserDefaults.standard.set(pausedByUser, forKey: Prefs.rulesPausedKey)
        applyRules()
    }

    private func persist() {
        applyRules()
        guard let store else { return }
        do {
            if loadError != nil {
                try store.setAside()
                loadError = nil
            }
            try store.save(rules)
        } catch {
            loadError = "Couldn't save the rules: \(error.localizedDescription)"
        }
    }

    // MARK: run on existing files

    /// Counts what "Run on existing files now" would take, off the main thread.
    func refreshExisting(_ rule: FolderRule) {
        guard !isPreview else { return }
        let loopGuard = watcher?.currentLoopGuard ?? LoopGuard()
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                RuleMatcher().existingFiles(for: rule, loopGuard: loopGuard)
            }.value
            self?.existing[rule.id] = found
        }
    }

    func runNow(_ rule: FolderRule) {
        guard let files = existing[rule.id]?.files, !files.isEmpty else { return }
        watcher?.runNow(rule, files: files)
        existing[rule.id] = ([], existing[rule.id]?.alreadyConverted ?? 0)
    }
}

/// The menu bar's rules line, shared with the UI snapshot.
enum RulesMenu {
    static func title(active: Int, pausedByUser: Bool, powerPause: String?) -> String {
        if pausedByUser { return "Rules paused · Resume" }
        let rules = "Rules: \(active) active"
        if let powerPause { return "\(rules) · waiting (\(powerPause)) · Pause all" }
        return "\(rules) · Pause all"
    }
}
