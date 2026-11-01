import os

/// `log stream --predicate 'subsystem == "online.jonasjancke.konvert"'` while testing the gesture.
enum Log {
    static let drag = Logger(subsystem: "online.jonasjancke.konvert", category: "drag")
    static let convert = Logger(subsystem: "online.jonasjancke.konvert", category: "convert")
    /// Folder rules (T17o): what the watcher saw, skipped and ran.
    static let rules = Logger(subsystem: "online.jonasjancke.konvert", category: "rules")
    /// Launch and reopen.
    static let app = Logger(subsystem: "online.jonasjancke.konvert", category: "app")
}
