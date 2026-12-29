import Darwin
import Foundation

struct SleepInterval: Codable, Equatable {
    let start: Date
    let end: Date
}

enum PmsetLogParser {
    struct Log {
        let samples: [BatterySample]            // one for each 10-minute slot with events
        let sleepIntervals: [SleepInterval]     // DarkWake does not end one
    }

    static let slotLength: TimeInterval = 10 * 60

    static func slot(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / slotLength) }

    // nil if the command fails or takes longer than `timeLimit` seconds.
    static func readLog(since start: Date,
                        command: [String] = ["/usr/bin/pmset", "-g", "log"],
                        timeLimit: TimeInterval = 30) -> Log? {
        autoreleasepool {
            // The clock can have been set back since an event.
            let window = start.timeIntervalSince1970...max(start, Date()).timeIntervalSince1970
            guard let events = streamEvents(in: window, command: command, timeLimit: timeLimit) else { return nil }
            return Log(samples: samples(from: events), sleepIntervals: sleepIntervals(from: events))
        }
    }

    // MARK: - Private

    private struct RawEvent {
        let date: Date
        let type: String         // "Sleep", "Wake", "DarkWake", "Assertions", …
        let percentage: Double
        let charging: Bool
    }

    // Streams `pmset -g log` in 64 KB chunks so the full multi-MB log is never
    // buffered in memory, and parses matching lines without regex or DateFormatter.
    private static func streamEvents(in window: ClosedRange<TimeInterval>, command: [String],
                                     timeLimit: TimeInterval) -> [RawEvent]? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: command[0])
        task.arguments = Array(command.dropFirst())
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            logger.error("Cannot run \(command[0], privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        try? pipe.fileHandleForWriting.close()
        // Ending the process also ends the read loop below.
        let limit = DispatchWorkItem { task.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeLimit, execute: limit)

        let fd = pipe.fileHandleForReading.fileDescriptor
        var chunk = [UInt8](repeating: 0, count: 65_536)
        var lineBuf: [UInt8] = []
        lineBuf.reserveCapacity(512)
        var results: [RawEvent] = []

        while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }

            var start = 0
            for i in 0..<n where chunk[i] == 0x0A { // '\n'
                if lineBuf.isEmpty {
                    if let ev = parseLine(chunk[start..<i], window: window) {
                        results.append(ev)
                    }
                } else {
                    lineBuf.append(contentsOf: chunk[start..<i])
                    if let ev = parseLine(lineBuf[...], window: window) {
                        results.append(ev)
                    }
                    lineBuf.removeAll(keepingCapacity: true)
                }
                start = i + 1
            }
            if start < n {
                lineBuf.append(contentsOf: chunk[start..<n])
            }
        }
        if !lineBuf.isEmpty, let ev = parseLine(lineBuf[...], window: window) {
            results.append(ev)
        }
        task.waitUntilExit()
        limit.cancel()
        guard task.terminationReason == .exit, task.terminationStatus == 0 else {
            logger.error("\(command[0], privacy: .public) failed or took too long")
            return nil
        }
        return results
    }

    // Parses lines of the form:
    //   2026-12-28 22:04:08 -0800 Assertions ... Using AC(Charge: 100)
    //   2026-12-28 22:04:08 -0800 Sleep      ... Using Batt (Charge:95)
    private static func parseLine(_ bytes: ArraySlice<UInt8>, window: ClosedRange<TimeInterval>) -> RawEvent? {
        // Must have at least the 25-byte timestamp + space + event + "Using ".
        guard bytes.count >= 40 else { return nil }
        // Fast pre-check before touching timestamp or String: look for "Using ".
        guard let usingIdx = findASCII("Using ", in: bytes) else { return nil }

        let base = bytes.startIndex
        guard let epoch = parseTimestamp(bytes, at: base), window.contains(epoch) else { return nil }

        // Event type is the first whitespace-delimited token after the 25-byte timestamp.
        var p = base + 25
        let end = bytes.endIndex
        while p < end, bytes[p] == 0x20 || bytes[p] == 0x09 { p += 1 }
        let typeStart = p
        while p < end, bytes[p] != 0x20 && bytes[p] != 0x09 { p += 1 }
        guard p > typeStart else { return nil }

        // Power source immediately follows "Using ": "AC", "Batt", or "BATT".
        let srcStart = usingIdx + 6
        guard srcStart + 2 <= end else { return nil }
        let isAC: Bool
        var afterSrc: Int
        if bytes[srcStart] == 0x41, bytes[srcStart + 1] == 0x43 { // "AC"
            isAC = true
            afterSrc = srcStart + 2
        } else if srcStart + 4 <= end,
                  bytes[srcStart] == 0x42, // 'B'
                  (bytes[srcStart + 1] == 0x61 || bytes[srcStart + 1] == 0x41), // 'a'/'A'
                  (bytes[srcStart + 2] == 0x74 || bytes[srcStart + 2] == 0x54), // 't'/'T'
                  (bytes[srcStart + 3] == 0x74 || bytes[srcStart + 3] == 0x54) { // 't'/'T'
            isAC = false
            afterSrc = srcStart + 4
        } else {
            return nil
        }

        // Skip optional spaces / '(' before "Charge:".
        while afterSrc < end, bytes[afterSrc] == 0x20 || bytes[afterSrc] == 0x28 { afterSrc += 1 }
        guard let chargeIdx = findASCII("Charge:", in: bytes[afterSrc..<end]),
              chargeIdx == afterSrc else { return nil }
        var d = chargeIdx + 7
        while d < end, bytes[d] == 0x20 { d += 1 }
        var pct = 0
        var digits = 0
        // Stops above 100, so a damaged line cannot overflow the number.
        while d < end, bytes[d] >= 0x30 && bytes[d] <= 0x39, pct <= 100 {
            pct = pct * 10 + Int(bytes[d] - 0x30)
            digits += 1
            d += 1
        }
        guard digits > 0, pct <= 100 else { return nil }

        let type = String(decoding: bytes[typeStart..<p], as: UTF8.self)
        return RawEvent(date: Date(timeIntervalSince1970: epoch), type: type,
                        percentage: Double(pct), charging: isAC)
    }

    // Parses "YYYY-MM-DD HH:MM:SS ±HHMM" into Unix epoch seconds via timegm.
    private static func parseTimestamp(_ b: ArraySlice<UInt8>, at i: Int) -> TimeInterval? {
        guard b[i + 4] == 0x2D, b[i + 7] == 0x2D, b[i + 10] == 0x20,
              b[i + 13] == 0x3A, b[i + 16] == 0x3A, b[i + 19] == 0x20 else { return nil }
        let signByte = b[i + 20]
        guard signByte == 0x2B || signByte == 0x2D else { return nil } // '+' or '-'
        guard let year  = parseDigits(b, i, 4),
              let mon   = parseDigits(b, i + 5, 2),
              let day   = parseDigits(b, i + 8, 2),
              let hour  = parseDigits(b, i + 11, 2),
              let min   = parseDigits(b, i + 14, 2),
              let sec   = parseDigits(b, i + 17, 2),
              let tzH   = parseDigits(b, i + 21, 2),
              let tzM   = parseDigits(b, i + 23, 2) else { return nil }

        var t = tm()
        t.tm_year = Int32(year - 1900)
        t.tm_mon  = Int32(mon - 1)
        t.tm_mday = Int32(day)
        t.tm_hour = Int32(hour)
        t.tm_min  = Int32(min)
        t.tm_sec  = Int32(sec)
        let utc = timegm(&t)
        let tzSeconds = (tzH * 3600 + tzM * 60) * (signByte == 0x2B ? 1 : -1)
        return TimeInterval(utc - tzSeconds)
    }

    private static func parseDigits(_ b: ArraySlice<UInt8>, _ offset: Int, _ count: Int) -> Int? {
        var v = 0
        for k in 0..<count {
            let c = b[offset + k]
            guard c >= 0x30 && c <= 0x39 else { return nil }
            v = v * 10 + Int(c - 0x30)
        }
        return v
    }

    private static func findASCII(_ needle: StaticString, in haystack: ArraySlice<UInt8>) -> Int? {
        let nLen = needle.utf8CodeUnitCount
        guard haystack.count >= nLen else { return nil }
        let first = needle.utf8Start[0]
        let limit = haystack.endIndex - nLen
        var i = haystack.startIndex
        while i <= limit {
            if haystack[i] == first {
                var match = true
                for k in 1..<nLen {
                    if haystack[i + k] != needle.utf8Start[k] { match = false; break }
                }
                if match { return i }
            }
            i += 1
        }
        return nil
    }

    // One averaged sample per 10-min slot.
    private static func samples(from raw: [RawEvent]) -> [BatterySample] {
        var buckets: [Int: (total: Double, count: Int, charging: Int)] = [:]
        for e in raw {
            let slot = slot(e.date)
            var b = buckets[slot] ?? (0, 0, 0)
            b.total += e.percentage
            b.count += 1
            b.charging += e.charging ? 1 : 0
            buckets[slot] = b
        }
        return buckets
            .sorted { $0.key < $1.key }
            .map { slot, b in
                let date = Date(timeIntervalSince1970: Double(slot) * slotLength)
                let avg = b.total / Double(b.count)
                let state: BatteryState = b.charging * 2 > b.count ? .charging : .saverOff
                return BatterySample(timestamp: date, percentage: avg, state: state, source: .event)
            }
    }

    // GOTCHA: DarkWake fires every ~15-30 min during sleep (keepalive/BT/push) and
    // does NOT end a sleep period — only an explicit "Wake" does. Treating
    // DarkWake as Wake collapses 90%+ of overnight sleep coverage.
    private static func sleepIntervals(from raw: [RawEvent]) -> [SleepInterval] {
        let sorted = raw.sorted { $0.date < $1.date }
        var intervals: [SleepInterval] = []
        var sleepStart: Date? = nil
        for e in sorted {
            switch e.type {
            case "Sleep", "MaintenanceSleep":
                if sleepStart == nil { sleepStart = e.date }
            case "Wake":
                if let start = sleepStart, e.date > start {
                    intervals.append(SleepInterval(start: start, end: e.date))
                }
                sleepStart = nil
            default:
                break    // DarkWake, Assertions, Notification, etc.
            }
        }
        // Unclosed tail = we just woke; close at now so the latest sleep renders.
        if let start = sleepStart {
            intervals.append(SleepInterval(start: start, end: Date()))
        }
        return intervals
    }
}
