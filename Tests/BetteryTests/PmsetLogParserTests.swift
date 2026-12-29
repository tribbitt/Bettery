import XCTest
@testable import Bettery

final class PmsetLogParserTests: XCTestCase {
    // The start of a slot, one hour ago or more.
    private let slotStart = Date(timeIntervalSince1970: Double(PmsetLogParser.slot(Date()) - 6) * 600)

    private func line(_ seconds: TimeInterval, _ event: String, _ power: String) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return "\(format.string(from: slotStart + seconds)) \(event)\tSummary- [System: PrevIdle] Using \(power)   "
    }

    // `cat` stands in for pmset.
    private func log(_ lines: [String], days: Double = 1) throws -> PmsetLogParser.Log {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("BetteryTests-\(UUID().uuidString).log")
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try XCTUnwrap(PmsetLogParser.readLog(since: Date() - days * 86_400, command: ["/bin/cat", file.path]))
    }

    func testOneSampleForEachSlot() throws {
        let log = try log([line(10, "Assertions", "AC(Charge: 100)"), line(20, "Assertions", "AC(Charge: 98)"),
                           "no event", line(600, "Assertions", "Batt (Charge:95)"), line(700, "Assertions", "BATT(Charge: 95)")])
        XCTAssertEqual(log.samples, [
            BatterySample(timestamp: slotStart, percentage: 99, state: .charging, source: .event),
            BatterySample(timestamp: slotStart + 600, percentage: 95, state: .saverOff, source: .event),
        ])
    }

    func testRefusesImpossibleLevels() throws {
        let log = try log(["99999999999999999999", "101", "1000", "", "-5"].map { line(10, "Assertions", "AC(Charge: \($0))") })
        XCTAssertEqual(log.samples, [])
    }

    func testRefusesEventsFromTheFutureAndBeforeTheWindow() throws {
        let log = try log([line(-90_000, "Assertions", "AC(Charge: 50)"), line(90_000, "Assertions", "AC(Charge: 50)")])
        XCTAssertEqual(log.samples, [])
    }

    func testDarkWakeDoesNotEndASleep() throws {
        let log = try log([line(0, "Sleep", "Batt(Charge: 50)"), line(900, "DarkWake", "Batt(Charge: 50)"),
                           line(910, "Sleep", "Batt(Charge: 50)"), line(1800, "Wake", "Batt(Charge: 49)")])
        XCTAssertEqual(log.sleepIntervals, [SleepInterval(start: slotStart, end: slotStart + 1800)])
    }

    func testAFailedOrSlowCommandGivesNoLog() {
        let start = Date()
        XCTAssertNil(PmsetLogParser.readLog(since: start, command: ["/usr/bin/false"]))
        XCTAssertNil(PmsetLogParser.readLog(since: start, command: ["/no/such/command"]))
        XCTAssertNil(PmsetLogParser.readLog(since: start, command: ["/bin/sleep", "20"], timeLimit: 0.2))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }
}
