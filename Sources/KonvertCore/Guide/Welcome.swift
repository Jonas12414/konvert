import Foundation

/// T17u: whether the welcome window opens at launch. It opens once per app version family (`family(of:)`), which is
/// stored in UserDefaults under `welcomeSeenFamily` when it opens, so a crash or a Quit halfway through doesn't bring
/// it back. Menu bar → "Show Welcome Again…" opens it any time. The app passes `.standard`; tests pass a throwaway
/// suite in their temp folder.
public enum WelcomeGate {
    public static let seenKey = "welcomeSeenFamily"

    /// "0.2.0" → "0.2" (below 1.0 the minor version is the big step), "1.4.2" → "1", nil or empty → "dev" (the
    /// unpackaged debug binary). Anything else is its own family.
    public static func family(of version: String?) -> String {
        guard let version = version?.trimmingCharacters(in: .whitespaces), !version.isEmpty else { return "dev" }
        let parts = version.split(separator: ".").map(String.init)
        guard let major = parts.first.flatMap({ Int($0) }) else { return version }
        if major == 0, parts.count > 1, let minor = Int(parts[1]) { return "0.\(minor)" }
        return String(major)
    }

    /// True until the welcome opened once for this version family.
    public static func shouldShow(in defaults: UserDefaults, version: String?) -> Bool {
        defaults.string(forKey: seenKey) != family(of: version)
    }

    public static func markSeen(in defaults: UserDefaults, version: String?) {
        defaults.set(family(of: version), forKey: seenKey)
    }

    /// The next launch opens it again.
    public static func reset(in defaults: UserDefaults) {
        defaults.removeObject(forKey: seenKey)
    }
}
