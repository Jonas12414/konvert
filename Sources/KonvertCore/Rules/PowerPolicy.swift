import Foundation
import IOKit.ps

/// What the Mac runs on, for pausing rules on a low battery.
public struct PowerState: Sendable, Equatable {
    public var onBattery: Bool
    /// Percent of the internal battery, nil without one (a Mac mini).
    public var batteryPercent: Int?
    public var lowPowerMode: Bool

    public init(onBattery: Bool, batteryPercent: Int?, lowPowerMode: Bool) {
        self.onBattery = onBattery
        self.batteryPercent = batteryPercent
        self.lowPowerMode = lowPowerMode
    }

    /// Reads IOKit's power sources and Low Power Mode now.
    public static func current() -> PowerState {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerState(onBattery: false, batteryPercent: nil, lowPowerMode: lowPower)
        }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        var percent: Int?
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            percent = current * 100 / max
        }
        return PowerState(onBattery: providing == kIOPMBatteryPowerKey, batteryPercent: percent, lowPowerMode: lowPower)
    }
}

/// When rules wait: on battery below `batteryBelow` percent, or in Low Power Mode. Both on by default, both can be
/// switched off in Settings → Rules. Files that arrive meanwhile wait and are converted once the Mac is back on power.
public struct PowerPolicy: Sendable, Equatable {
    public static let defaultBatteryThreshold = 20

    /// nil: never pause for the battery.
    public var batteryBelow: Int?
    public var inLowPowerMode: Bool

    public init(batteryBelow: Int? = PowerPolicy.defaultBatteryThreshold, inLowPowerMode: Bool = true) {
        self.batteryBelow = batteryBelow
        self.inLowPowerMode = inLowPowerMode
    }

    /// "on battery at 15 %", "Low Power Mode", or nil: go ahead.
    public func pauseReason(_ state: PowerState) -> String? {
        if inLowPowerMode, state.lowPowerMode { return "Low Power Mode" }
        if let threshold = batteryBelow, state.onBattery, let percent = state.batteryPercent, percent < threshold {
            return "on battery at \(percent) %"
        }
        return nil
    }
}
