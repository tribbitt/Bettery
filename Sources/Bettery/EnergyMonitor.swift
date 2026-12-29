import AppKit
import Darwin

struct EnergyApp {
    let runningApp: NSRunningApplication
    let name: String
    let icon: NSImage?
    var hasQuit = false
}

// Apple's own list of these apps is private. This one uses the energy counter that macOS
// keeps for each process. The counter has the CPU energy only, and Intel Macs have none.
final class EnergyMonitor {
    struct ProcessEnergy {
        let start: UInt64       // same clock as Snapshot.time
        let nanojoules: UInt64
    }

    struct Snapshot {
        let time: UInt64        // nanoseconds awake since the Mac started
        let processes: [pid_t: ProcessEnergy]
    }

    // A guess: Apple does not publish its limit.
    static let significantWatts = 0.5
    static let maxApps = 5
    private static let snapshotInterval: UInt64 = 60_000_000_000
    // The oldest one is then 2 to 3 minutes old.
    private static let maxSnapshots = 3

    private var snapshots: [Snapshot] = []

    // Called every 5 seconds.
    func tick() {
        if let last = snapshots.last, Self.now() - last.time < Self.snapshotInterval { return }
        snapshots.append(Self.takeSnapshot())
        if snapshots.count > Self.maxSnapshots { snapshots.removeFirst() }
    }

    // Highest power first.
    func appsUsingSignificantEnergy() -> [EnergyApp] {
        guard let old = snapshots.first else { return [] }
        let apps = Self.closableApps()
        let watts = Self.wattsByApp(from: old, to: Self.takeSnapshot()) { pid in
            Self.executablePath(pid).flatMap { Self.owner(of: $0, among: apps.keys) }
        }
        return Self.significant(watts).compactMap { path in
            guard let app = apps[path] else { return nil }
            return EnergyApp(runningApp: app,
                             name: app.localizedName ?? app.bundleIdentifier ?? path,
                             icon: app.icon)
        }
    }

    // MARK: - Arithmetic

    static func wattsByApp(from old: Snapshot, to new: Snapshot, owner: (pid_t) -> String?) -> [String: Double] {
        guard new.time > old.time else { return [:] }
        let nanoseconds = Double(new.time - old.time)
        var watts: [String: Double] = [:]
        for (pid, process) in new.processes {
            let before: UInt64
            // The start time tells a process from an earlier one with the same ID.
            if let known = old.processes[pid], known.start == process.start {
                before = known.nanojoules
            } else if process.start > old.time {
                before = 0
            } else {
                continue        // it was already running, but its energy then is not known
            }
            // The counter can go backwards.
            guard process.nanojoules > before, let app = owner(pid) else { continue }
            watts[app, default: 0] += Double(process.nanojoules - before) / nanoseconds
        }
        return watts
    }

    static func significant(_ watts: [String: Double]) -> [String] {
        watts.filter { $0.value >= significantWatts }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(maxApps)
            .map(\.key)
    }

    // The closest app around the process. A browser helper is an app inside the browser, but
    // not one of `apps`, so it counts as the browser. Simulator, inside Xcode, is one of them.
    static func owner(of executable: String, among apps: some Sequence<String>) -> String? {
        apps.filter { executable.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    static func bundle(ofExecutable path: String) -> String? {
        path.range(of: ".app/", options: .backwards).map { String(path[..<$0.lowerBound]) + ".app" }
    }

    // MARK: - System

    // The path of the bundle comes from the process: bundleURL can be another path to the same app.
    private static func closableApps() -> [String: NSRunningApplication] {
        var apps: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app != .current && app.bundleIdentifier != "com.apple.finder" {
            guard let path = executablePath(app.processIdentifier), let bundle = bundle(ofExecutable: path) else { continue }
            // Of two copies of an app that are open, the first one stands for both.
            if apps[bundle] == nil { apps[bundle] = app }
        }
        return apps
    }

    private static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    static func takeSnapshot() -> Snapshot {
        let time = now()
        var processes: [pid_t: ProcessEnergy] = [:]
        for pid in userProcesses() {
            var usage = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            guard status == 0 else { continue }     // it ended after it was listed
            processes[pid] = ProcessEnergy(start: nanoseconds(fromTicks: usage.ri_proc_start_abstime),
                                           nanojoules: usage.ri_energy_nj)
        }
        return Snapshot(time: time, processes: processes)
    }

    private static func userProcesses() -> [pid_t] {
        let size = MemoryLayout<pid_t>.stride
        let needed = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard needed > 0 else { return [] }
        // Room for processes that start between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(needed) / size + 32)
        let filled = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * size))
        return pids.prefix(max(0, Int(filled)) / size).filter { $0 > 0 }
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private static func nanoseconds(fromTicks ticks: UInt64) -> UInt64 {
        ticks * UInt64(timebase.numer) / UInt64(timebase.denom)
    }
}
