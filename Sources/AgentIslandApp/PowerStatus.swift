import Foundation
import IOKit.ps

/// Whether the Mac is currently in a state where AgentIsland should poll less
/// often — either macOS's own Low Power Mode is on, or (independent of that
/// toggle) the Mac is running on battery below a given charge threshold.
enum PowerStatus {
    static func shouldConservePower(batteryThresholdPercent: Int = 70) -> Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return true }
        guard let (percent, isOnBattery) = currentBattery(), isOnBattery else { return false }
        return percent < batteryThresholdPercent
    }

    /// (charge percent 0...100, is running on battery not AC), or nil if there's
    /// no battery (e.g. a Mac desktop) or the info isn't available.
    private static func currentBattery() -> (percent: Int, isOnBattery: Bool)? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  let capacity = info[kIOPSCurrentCapacityKey as String] as? Int else {
                continue
            }
            let state = info[kIOPSPowerSourceStateKey as String] as? String
            return (capacity, state == kIOPSBatteryPowerValue)
        }
        return nil
    }
}
