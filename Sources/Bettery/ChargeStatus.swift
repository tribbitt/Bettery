import Foundation
import IOKit.ps

// The line below "Power Source" in Apple's Battery menu, in Apple's words. Charging that
// is on hold has no public key, so it reads "Battery Is Not Charging".
enum ChargeStatus {
    // nil on battery power, and while macOS still calculates the time.
    static func text(for battery: [String: Any], locale: Locale = .autoupdatingCurrent) -> String? {
        guard battery[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue else { return nil }
        if battery[kIOPSIsChargedKey] as? Bool == true { return "Fully Charged" }
        guard battery[kIOPSIsChargingKey] as? Bool == true else { return "Battery Is Not Charging" }
        guard let minutes = battery[kIOPSTimeToFullChargeKey] as? Int, minutes > 0 else { return nil }
        guard minutes <= 600 else { return "More than 10 hours until fully charged" }
        let time = Duration.seconds(minutes * 60).formatted(.time(pattern: .hourMinute).locale(locale))
        return "\(time) until fully charged"
    }
}
