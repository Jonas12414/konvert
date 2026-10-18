import os

/// `log stream --predicate 'subsystem == "online.jonasjancke.konvert"'` while testing the gesture.
enum Log {
    static let drag = Logger(subsystem: "online.jonasjancke.konvert", category: "drag")
    static let convert = Logger(subsystem: "online.jonasjancke.konvert", category: "convert")
}
