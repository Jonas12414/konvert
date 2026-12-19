import Foundation

/// T17w: what opens at launch. A first install gets the welcome (T17u). After an update, the What's new window opens
/// once with the `CHANGELOG.md` section of the new version; if that update also starts a new version family, the
/// welcome is not opened on top of it (the What's new window offers it instead) and is marked seen. A downgrade, the
/// same version again, the unpackaged debug binary or a version without a changelog section show no What's new.
/// The version is recorded under `lastLaunchedVersion` at this decision, before anything opens, so a crash or a Quit
/// doesn't bring the window back. The app passes `.standard`; tests pass a throwaway suite in their temp folder.
public enum LaunchGuide {
    public static let lastVersionKey = "lastLaunchedVersion"

    public enum Action: Equatable, Sendable {
        case nothing
        case welcome
        /// `offerWelcome`: this update starts a new version family, so the window links to the welcome.
        case whatsNew(ChangelogSection, offerWelcome: Bool)
    }

    /// Decides and records. `changelog` is the bundled `CHANGELOG.md` (nil when the bundle has none).
    public static func atLaunch(in defaults: UserDefaults, version: String?, changelog: String?) -> Action {
        let welcomeDue = WelcomeGate.shouldShow(in: defaults, version: version)
        guard let version = version?.trimmingCharacters(in: .whitespaces), !version.isEmpty else {
            return welcomeDue ? .welcome : .nothing
        }
        let previous = defaults.string(forKey: lastVersionKey)
        // Installs from before T17w recorded no version, but they did record the welcome.
        let updated = previous != nil || defaults.string(forKey: WelcomeGate.seenKey) != nil
        defaults.set(version, forKey: lastVersionKey)
        guard updated else { return .welcome }
        let isNewer = previous.map { ReleaseVersion.compare(version, $0) == .orderedDescending } ?? true
        if isNewer, let changelog, let section = Changelog.section(for: version, in: changelog), !section.isEmpty {
            if welcomeDue { WelcomeGate.markSeen(in: defaults, version: version) }
            return .whatsNew(section, offerWelcome: welcomeDue)
        }
        return welcomeDue ? .welcome : .nothing
    }
}
