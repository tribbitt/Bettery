import XCTest
@testable import Bettery

final class BatteryHistoryTests: XCTestCase {
    private let now = Date()
    // The start of a slot, one hour ago or more, so that no test reaches the future.
    private lazy var slotStart = Date(timeIntervalSince1970: Double(PmsetLogParser.slot(now) - 6) * 600)
    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("BetteryTests-\(UUID().uuidString).json")

    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
    }

    private func live(_ date: Date, _ percentage: Double = 50, _ state: BatteryState = .saverOff) -> BatterySample {
        BatterySample(timestamp: date, percentage: percentage, state: state, source: .live)
    }

    private func event(_ date: Date, _ percentage: Double = 50) -> BatterySample {
        BatterySample(timestamp: date, percentage: percentage, state: .saverOff, source: .event)
    }

    private func history(_ samples: [BatterySample] = []) throws -> BatteryHistory {
        try JSONEncoder().encode(samples).write(to: file)
        return BatteryHistory(storeURL: file)
    }

    func testSkipsUnchangedSamplesForAMinute() throws {
        let history = try history()
        for i in 0..<25 { history.append(percentage: 50, state: .saverOff, now: now + Double(i) * 5) }
        XCTAssertEqual(history.samples.map(\.timestamp), [now, now + 60, now + 120])
        history.append(percentage: 49, state: .saverOff, now: now + 125)
        history.append(percentage: 49, state: .saverOn, now: now + 126)
        XCTAssertEqual(history.samples.count, 5)
    }

    func testDropsExpiredSamples() throws {
        let history = try history([live(now - 86_000), live(now - 10)])
        history.append(percentage: 40, state: .saverOff, now: now + 600)
        XCTAssertEqual(history.samples.map(\.percentage), [50, 40])
    }

    func testClockSetBack() throws {
        let history = try history([live(now - 7200), live(now - 60), live(now + 3600)])
        XCTAssertEqual(history.samples.count, 2)
        history.append(percentage: 50, state: .charging, now: now - 3600)
        XCTAssertEqual(history.samples.map(\.timestamp), [now - 7200, now - 3600])
    }

    func testDropsValuesOfADamagedFile() throws {
        let history = try history([live(Date(timeIntervalSinceReferenceDate: 1e300)),
                                   live(Date(timeIntervalSinceReferenceDate: -1e300)),
                                   live(now - 10, -1), live(now - 9, 101), live(now - 8, 1e300),
                                   live(now - 7, 0), live(now - 6, 100)])
        XCTAssertEqual(history.samples.map(\.percentage), [0, 100])
        history.append(percentage: 101, state: .charging, now: now)
        XCTAssertEqual(history.samples.count, 2)
    }

    func testAFileThatIsNotJSONGivesAnEmptyHistory() throws {
        try Data("[{".utf8).write(to: file)
        XCTAssertEqual(BatteryHistory(storeURL: file).samples, [])
    }

    func testCleansAFileWithCopiesAndFiveSecondSamples() throws {
        let events = [event(slotStart, 60), event(slotStart, 60), event(slotStart, 60)]
        let detail = (1...24).map { live(slotStart + 600.5 + Double($0) * 5) }
        XCTAssertEqual(try history(detail + events).samples.count, 3)
    }

    func testReadingTheLogTwiceAddsNothing() throws {
        let history = try history([live(slotStart + 30)])
        let sleep = SleepInterval(start: slotStart + 1200, end: slotStart + 1800)
        let log = PmsetLogParser.Log(samples: [event(slotStart), event(slotStart + 600, 48), event(slotStart + 1200, 47)],
                                     sleepIntervals: [sleep],
                                     adapterChanges: [AdapterChange(date: slotStart, isConnected: true)])
        history.merge(log)
        // The first event has a live sample in its 10 minutes.
        XCTAssertEqual(history.samples.map(\.percentage), [50, 48, 47])
        let first = history.samples
        history.merge(log)
        XCTAssertEqual(history.samples, first)
        XCTAssertEqual(history.sleepIntervals, [sleep])
        XCTAssertEqual(history.adapterChanges, log.adapterChanges)
    }

    func testSavesAndLoads() throws {
        let history = try history([live(now - 100), event(slotStart)])
        history.append(percentage: 70, state: .charging)
        history.saveNow()
        XCTAssertEqual(BatteryHistory(storeURL: file).samples, history.samples)
        XCTAssertEqual(history.samples.map(\.source), [.event, .live, .live])
    }

    func testPercentageIsAWholeNumber() {
        for i in 0...100 { XCTAssertEqual(BatteryManager.percentage(i, of: 100), Double(i)) }
        XCTAssertEqual(BatteryManager.percentage(2500, of: 5000), 50)
    }

    func testTellsTheMenuOnlyWhileItIsOpen() {
        let history = BatteryHistory(storeURL: nil)
        var changes = 0
        let observer = history.objectWillChange.sink { changes += 1 }
        history.append(percentage: 50, state: .saverOff)
        XCTAssertEqual(changes, 0)
        history.isMenuOpen = true
        XCTAssertEqual(changes, 1, "brings in what changed while it was closed")
        history.append(percentage: 49, state: .saverOff)
        XCTAssertGreaterThan(changes, 1)
        history.isMenuOpen = false
        let before = changes
        history.append(percentage: 48, state: .saverOff)
        XCTAssertEqual(changes, before)
        observer.cancel()
    }
}
