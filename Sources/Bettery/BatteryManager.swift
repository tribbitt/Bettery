import Foundation
import IOKit.ps

enum BatteryState: String, Codable {
    case charging
    case saverOn
    case saverOff
}

struct PowerSourceSnapshot {
    let percentage: Double?
    let isCharging: Bool?       // nil: the read failed
    let powerSourceName: String
    let chargeStatus: String?
}

final class BatteryManager {
    // Single IOPSCopyPowerSourcesInfo IPC call returning percentage, charging, and source name.
    func readPowerSource() -> PowerSourceSnapshot {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return PowerSourceSnapshot(percentage: nil, isCharging: nil, powerSourceName: "Unknown", chargeStatus: nil)
        }

        var percentage: Double?
        var isCharging: Bool?
        var chargeStatus: String?

        for src in sources {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, src)?.takeUnretainedValue() as? [String: Any]
            else { continue }

            if percentage == nil,
               let cap = desc[kIOPSCurrentCapacityKey] as? Int,
               let maxCap = desc[kIOPSMaxCapacityKey] as? Int, maxCap > 0 {
                percentage = Self.percentage(cap, of: maxCap)
            }
            if let state = desc[kIOPSPowerSourceStateKey] as? String {
                isCharging = isCharging == true || state == kIOPSACPowerValue
            }
            if desc[kIOPSTypeKey] as? String == kIOPSInternalBatteryType { chargeStatus = ChargeStatus.text(for: desc) }
        }
        let sourceName: String
        switch IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? {
        case kIOPMACPowerKey:      sourceName = "Power Adapter"
        case kIOPMBatteryPowerKey: sourceName = "Battery"
        case kIOPMUPSPowerKey:     sourceName = "UPS"
        default:                   sourceName = "Unknown"
        }
        return PowerSourceSnapshot(percentage: percentage, isCharging: isCharging, powerSourceName: sourceName, chargeStatus: chargeStatus)
    }

    // Multiplies first: 29 / 100 * 100 is 28.999999999999996, and the graph rounds down.
    static func percentage(_ capacity: Int, of maxCapacity: Int) -> Double {
        Double(capacity) * 100 / Double(maxCapacity)
    }

    func powerSourceName() -> String { readPowerSource().powerSourceName }

    // Direct property read — forking pmset every 5s used to burn ~1.7% CPU.
    func isLowPowerModeEnabled() -> Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    // MARK: - Low Power Mode

    // Waits for the result, so never call it on the main thread. `mayPrompt` is only for a
    // click by the user: an automatic change must not open a password dialog.
    func setLowPowerMode(_ enabled: Bool, mayPrompt: Bool) -> Bool {
        let command = Self.pmsetCommand(enabled)
        if Self.run("/usr/bin/sudo", ["-n"] + command) { return true }
        guard mayPrompt else {
            logger.error("Low Power Mode did not change: sudo needs a password")
            return false
        }
        return Self.runAsAdministrator(command.joined(separator: " "),
                                       prompt: "Bettery wants to turn Low Power Mode \(enabled ? "on" : "off").")
    }

    private static func pmsetCommand(_ enabled: Bool) -> [String] {
        ["/usr/bin/pmset", "-a", "lowpowermode", enabled ? "1" : "0"]
    }

    // MARK: - Sudoers rule

    static let sudoersPath = "/etc/sudoers.d/bettery-low-power"
    // They allow every pmset command.
    static let oldSudoersPaths = ["/etc/sudoers.d/bettery-pmset", "/etc/sudoers.d/betterysaver-pmset"]

    // False while an old rule is there, so that the menu offers to replace it.
    static func sudoersInstalled() -> Bool {
        let exists = FileManager.default.fileExists(atPath:)
        return exists(sudoersPath) && !oldSudoersPaths.contains(where: exists)
    }

    // Asks for the password once. Waits like setLowPowerMode.
    func installSudoersRule() -> Bool {
        guard let script = Self.installScript(username: NSUserName()) else {
            logger.error("Cannot write a sudoers rule for this username")
            return false
        }
        return Self.runAsAdministrator(script, prompt: "Bettery wants to switch Low Power Mode without asking for your password.")
            && Self.sudoersInstalled()
    }

    // SECURITY: root makes, checks and installs the rule. A file made by the user could be
    // changed by any of the user's processes while the password dialog is open. The user cannot
    // replace a file of root in /tmp either, which mktemp without a path does not promise.
    static func installScript(username: String) -> String? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.")
        guard !username.isEmpty, username != "ALL", !username.hasPrefix("-"),
              username.unicodeScalars.allSatisfy(allowed.contains) else { return nil }

        let commands = [false, true].map { pmsetCommand($0).joined(separator: " ") }
        let rule = "\(username) ALL=(root) NOPASSWD: \(commands.joined(separator: ", "))"
        return [
            "rule=$(/usr/bin/mktemp /tmp/bettery-rule.XXXXXX)",
            "trap '/bin/rm -f \"$rule\"' EXIT",
            "echo \(shellLiteral(rule)) > \"$rule\"",
            "/usr/sbin/visudo -cf \"$rule\" > /dev/null",
            "/usr/bin/install -m 0440 -o root -g wheel \"$rule\" \(shellLiteral(sudoersPath))",
            "/bin/rm -f \(oldSudoersPaths.map(shellLiteral).joined(separator: " "))",
        ].joined(separator: " && ")
    }

    // MARK: - Processes

    // Not NSAppleScript: it works only on the main thread, and would block it while the
    // dialog is open. The dialog of osascript shows the prompt, which names Bettery.
    private static func runAsAdministrator(_ script: String, prompt: String) -> Bool {
        run("/usr/bin/osascript", ["-e", administratorScript(script, prompt: prompt)])
    }

    static func administratorScript(_ script: String, prompt: String) -> String {
        "do shell script \(appleScriptLiteral(script)) with prompt \(appleScriptLiteral(prompt)) with administrator privileges"
    }

    private static func run(_ path: String, _ arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            logger.error("Cannot run \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    static func shellLiteral(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptLiteral(_ string: String) -> String {
        let escaped = string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
