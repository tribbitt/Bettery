import Foundation
import IOKit
import Darwin

final class SystemMonitor {
    private static let perfStatsKey = "PerformanceStatistics" as CFString

    // Each mach_host_self() call adds a reference that nobody releases.
    private let host = mach_host_self()
    private var prevCPUTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    // Cache IOAccelerator service handles so sampleGPU() avoids re-matching every tick.
    private var gpuServices: [io_service_t] = []
    private var discoveredGPU = false

    deinit {
        for service in gpuServices { IOObjectRelease(service) }
    }

    func resetCPU() {
        prevCPUTicks = nil
    }

    // Mean load since the previous call; nil for the first call, and after resetCPU().
    func sampleCPU() -> Double? {
        var cpuLoadInfo = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result: kern_return_t = withUnsafeMutablePointer(to: &cpuLoadInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPtr in
                host_statistics(host, HOST_CPU_LOAD_INFO, reboundPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let user = cpuLoadInfo.cpu_ticks.0
        let system = cpuLoadInfo.cpu_ticks.1
        let idle = cpuLoadInfo.cpu_ticks.2
        let nice = cpuLoadInfo.cpu_ticks.3

        defer { prevCPUTicks = (user, system, idle, nice) }

        guard let prev = prevCPUTicks else { return nil }
        let dUser = Double(user &- prev.user)
        let dSystem = Double(system &- prev.system)
        let dIdle = Double(idle &- prev.idle)
        let dNice = Double(nice &- prev.nice)
        let total = dUser + dSystem + dIdle + dNice
        guard total > 0 else { return nil }
        return ((dUser + dSystem + dNice) / total) * 100.0
    }

    // Only tested on Apple Silicon. Reads only PerformanceStatistics rather than
    // copying the entire IOAccelerator property dictionary every tick.
    func sampleGPU() -> Double {
        if !discoveredGPU {
            discoveredGPU = true
            var iterator: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var service = IOIteratorNext(iterator)
                while service != 0 {
                    gpuServices.append(service)
                    service = IOIteratorNext(iterator)
                }
            }
        }

        var utilization: Double = 0
        for service in gpuServices {
            guard let prop = IORegistryEntryCreateCFProperty(service, Self.perfStatsKey, kCFAllocatorDefault, 0),
                  let stats = prop.takeRetainedValue() as? [String: Any] else { continue }
            if let busy = stats["Device Utilization %"] as? Double {
                utilization = max(utilization, busy)
            } else if let busy = stats["Device Utilization %"] as? Int {
                utilization = max(utilization, Double(busy))
            } else if let busy = stats["GPU Activity(%)"] as? Int {
                utilization = max(utilization, Double(busy))
            }
        }
        return utilization
    }
}
