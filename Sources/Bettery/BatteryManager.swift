import Foundation
import IOKit.ps

enum BatteryState: String, Codable {
    case charging
    case saverOn
    case saverOff
}

struct PowerSourceSnapshot {
    let percentage: Double?
    let isCharging: Bool
    let powerSourceName: String
}

final class BatteryManager {
    // Single IOPSCopyPowerSourcesInfo IPC call returning percentage, charging, and source name.
    func readPowerSource() -> PowerSourceSnapshot {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return PowerSourceSnapshot(percentage: nil, isCharging: false, powerSourceName: "Unknown")
        }

        var percentage: Double?
        var isCharging = false
        var sourceName: String?

        for src in sources {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, src)?.takeUnretainedValue() as? [String: Any]
            else { continue }

            if percentage == nil,
               let cap = desc[kIOPSCurrentCapacityKey] as? Int,
               let maxCap = desc[kIOPSMaxCapacityKey] as? Int, maxCap > 0 {
                percentage = Double(cap) / Double(maxCap) * 100.0
            }
            if let state = desc[kIOPSPowerSourceStateKey] as? String {
                if state == kIOPSACPowerValue { isCharging = true }
                if sourceName == nil {
                    switch state {
                    case kIOPSACPowerValue:      sourceName = "AC Power"
                    case kIOPSBatteryPowerValue: sourceName = "Battery"
                    case kIOPSOffLineValue:      sourceName = "Offline"
                    default:                     sourceName = state
                    }
                }
            }
        }
        return PowerSourceSnapshot(percentage: percentage, isCharging: isCharging, powerSourceName: sourceName ?? "Unknown")
    }

    func batteryPercentage() -> Double? { readPowerSource().percentage }
    func isCharging() -> Bool { readPowerSource().isCharging }
    func powerSourceName() -> String { readPowerSource().powerSourceName }

    // Direct property read — forking pmset every 5s used to burn ~1.7% CPU.
    func isLowPowerModeEnabled() -> Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    static let sudoersFilePath = "/etc/sudoers.d/bettery-pmset"

    static func sudoersInstalled() -> Bool {
        FileManager.default.fileExists(atPath: sudoersFilePath)
    }

    // One-time admin prompt installs a NOPASSWD rule; subsequent toggles are silent.
    @discardableResult
    func installSudoersRule() -> Bool {
        let username = NSUserName()
        // Shell-safe identifier only.
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        guard !username.isEmpty,
              username.unicodeScalars.allSatisfy({ safe.contains($0) }) else { return false }

        let line = "\(username) ALL=(ALL) NOPASSWD: /usr/bin/pmset\n"

        // GOTCHA: stage in a temp file so the AppleScript shell string stays
        // quote-free — embedding `"..."` inside `do shell script "..."` breaks
        // AppleScript string interpolation and silently produces a no-op.
        let tmpPath = "/tmp/bettery-sudoers-rule"
        do {
            try line.write(toFile: tmpPath, atomically: true, encoding: .utf8)
        } catch {
            NSLog("Bettery: writing temp sudoers file failed: \(error)")
            return false
        }
        defer { try? FileManager.default.removeItem(atPath: tmpPath) }

        // visudo -cf validates before install — a malformed rule never reaches sudoers.d.
        let shell = "/usr/sbin/visudo -cf \(tmpPath) >/dev/null && /usr/bin/install -m 0440 -o root -g wheel \(tmpPath) \(Self.sudoersFilePath)"
        let script = "do shell script \"\(shell)\" with administrator privileges"
        var err: NSDictionary?
        guard let s = NSAppleScript(source: script) else { return false }
        s.executeAndReturnError(&err)
        if let err = err {
            NSLog("Bettery: installSudoersRule failed: \(err)")
            return false
        }
        return Self.sudoersInstalled()
    }

    // sudo -n first (silent if sudoers installed); osascript fallback prompts.
    @discardableResult
    func setLowPowerMode(_ enabled: Bool) -> Bool {
        let value = enabled ? "1" : "0"
        if trySudoPmset(value: value) { return true }
        return tryOsascriptPmset(value: value)
    }

    private func trySudoPmset(value: String) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        task.arguments  = ["-n", "/usr/bin/pmset", "-a", "lowpowermode", value]
        task.standardOutput = FileHandle.nullDevice
        task.standardError  = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    private func tryOsascriptPmset(value: String) -> Bool {
        let script = "do shell script \"/usr/bin/pmset -a lowpowermode \(value)\" with administrator privileges"
        var error: NSDictionary?
        if let scriptObj = NSAppleScript(source: script) {
            scriptObj.executeAndReturnError(&error)
            if let error = error {
                NSLog("Bettery: pmset failed: \(error)")
                return false
            }
            return true
        }
        return false
    }
}
