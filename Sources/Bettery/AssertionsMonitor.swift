import Foundation
import IOKit.pwr_mgt
import AppKit

struct EnergyApp {
    let pid: pid_t
    let name: String
    let icon: NSImage?
}

// PowerLog (Apple's "Apps Using Significant Energy" source) is private — we
// approximate it via IOPMCopyAssertionsByProcess, which lists processes
// holding sleep-prevention assertions.
enum AssertionsMonitor {

    // Skips UserIsActive (any HID input) and BackgroundTask (transient).
    private static let energyImpactingTypes: Set<String> = [
        kIOPMAssertionTypePreventUserIdleSystemSleep as String,
        kIOPMAssertionTypePreventUserIdleDisplaySleep as String,
        kIOPMAssertionTypePreventSystemSleep as String,
        kIOPMAssertionTypeNoIdleSleep as String
    ]

    static func appsUsingSignificantEnergy() -> [EnergyApp] {
        var ref: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess,
              let dict = ref?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            return []
        }

        var result: [EnergyApp] = []
        var seen = Set<pid_t>()
        for (pidNum, assertions) in dict {
            let pid = pidNum.int32Value
            if seen.contains(pid) { continue }

            let active = assertions.contains { a in
                guard let type = a["AssertType"] as? String else { return false }
                // Level 0 = released-but-lingering; only > 0 still holds.
                let level = (a["AssertLevel"] as? Int) ?? 255
                return level > 0 && energyImpactingTypes.contains(type)
            }
            guard active else { continue }

            // Skip daemons/agents (no UI).
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else { continue }

            let name = app.localizedName ?? app.bundleIdentifier ?? "Process \(pid)"
            result.append(EnergyApp(pid: pid, name: name, icon: app.icon))
            seen.insert(pid)
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
