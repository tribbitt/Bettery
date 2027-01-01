import XCTest
@testable import Bettery

final class BatteryChartTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let minute: TimeInterval = 60

    private func sample(_ time: TimeInterval, _ percentage: Double, _ state: BatteryState = .charging) -> BatterySample {
        BatterySample(timestamp: start + time, percentage: percentage, state: state, source: .live)
    }

    private func chart(_ samples: [BatterySample], sleep: [SleepInterval] = []) -> BatteryChart {
        BatteryChart(samples: samples, sleep: sleep, end: start + BatteryChart.duration)
    }

    // One sample a minute.
    private func charging(_ minutes: Range<Int>, from level: Double, minutesPerPercent: Int) -> [BatterySample] {
        minutes.map { sample(Double($0) * minute, level + Double(($0 - minutes.lowerBound) / minutesPerPercent)) }
    }

    func testTheStripLastsAsLongAsThePowerAdapterIsConnected() {
        let strip = [DateInterval(start: start, end: start + 300 * minute)]
        let unplugged = [sample(300 * minute, 80, .saverOff), sample(301 * minute, 80, .saverOff)]
        XCTAssertEqual(chart(charging(0..<300, from: 40, minutesPerPercent: 20) + unplugged).charging, strip)
        // Full, or held at a charge limit.
        XCTAssertEqual(chart(charging(0..<300, from: 100, minutesPerPercent: 1000) + unplugged).charging, strip)
    }

    func testAMacAsleepOnThePowerAdapterGetsOneStrip() {
        let chart = chart([sample(0, 80), sample(170 * minute, 80), sample(340 * minute, 80)])
        XCTAssertEqual(chart.charging, [DateInterval(start: start, end: start + 340 * minute)])
        XCTAssertEqual(Set(chart.bars.map(\.kind)), [.charging])
    }

    func testTheLogGivesTheTimesWhenTheAppWasNotRunning() {
        let live = charging(0..<10, from: 40, minutesPerPercent: 1) + [sample(600 * minute, 80), sample(601 * minute, 80)]
        XCTAssertEqual(chart(live).charging, [DateInterval(start: start, end: start + 601 * minute)],
                       "nothing says that the adapter was disconnected")
        let changes = [AdapterChange(date: start - 60, isConnected: true),
                       AdapterChange(date: start + 20 * minute, isConnected: false),
                       AdapterChange(date: start + 300 * minute, isConnected: true)]
        let chart = BatteryChart(samples: live, sleep: [], adapterChanges: changes, end: start + BatteryChart.duration)
        XCTAssertEqual(chart.charging, [DateInterval(start: start, end: start + 20 * minute),
                                        DateInterval(start: start + 300 * minute, end: start + 601 * minute)])
    }

    func testTheExactTimesReplaceTheMeansOfTheLog() {
        let means = [0.0, 10, 20].map {
            BatterySample(timestamp: start + $0 * minute, percentage: 50, state: $0 == 10 ? .charging : .saverOff, source: .event)
        }
        let changes = [AdapterChange(date: start + 14 * minute, isConnected: true),
                       AdapterChange(date: start + 19 * minute, isConnected: false)]
        XCTAssertEqual(BatteryChart(samples: means, sleep: [], adapterChanges: changes, end: start + BatteryChart.duration).charging,
                       [DateInterval(start: start + 14 * minute, end: start + 19 * minute)])
    }

    func testNoStripAfterTheEndOfTheChart() {
        let end = Int(BatteryChart.duration / minute)
        let intervals = chart(charging(end - 10..<end + 60, from: 20, minutesPerPercent: 1)).charging
        XCTAssertEqual(intervals.map(\.end), [start + BatteryChart.duration])
    }

    func testSleepNeedsMoreThanHalfOfTheBar() {
        func kind(_ sleep: [ClosedRange<Double>]) -> BatteryChart.BarKind {
            chart([sample(0, 50, .saverOff)], sleep: sleep.map {
                SleepInterval(start: start + $0.lowerBound * minute, end: start + $0.upperBound * minute)
            }).bars[0].kind
        }
        XCTAssertEqual(kind([10...20]), .normal, "only the middle")
        XCTAssertEqual(kind([0...15]), .normal)
        XCTAssertEqual(kind([-60...16]), .sleep)
        XCTAssertEqual(kind([0...8, 20...60]), .sleep)
    }

    func testBarsAboveTheStripAreCharging() {
        // From 5%, so the first bar is low. The strip ends after 80 minutes, in the third bar.
        let samples = charging(0..<80, from: 5, minutesPerPercent: 1)
            + (80..<150).map { sample(Double($0) * minute, 84, .saverOff) }
        let asleep = SleepInterval(start: start + 30 * minute, end: start + 60 * minute)
        let bars = chart(samples, sleep: [asleep]).bars
        XCTAssertEqual(bars.map(\.kind), [.low, .charging, .charging, .normal, .normal])
    }

    func testTheNewestBarIsChargingAtOnce() {
        XCTAssertEqual(chart(charging(0..<2, from: 50, minutesPerPercent: 1)).bars.map(\.kind), [.charging])
    }

    func testFilledBars() {
        let slot = BatteryChart.slotLength
        let sleep = SleepInterval(start: start + 2 * slot, end: start + 3 * slot)
        let bars = chart([sample(0, 14, .saverOff), sample(5 * slot, 4, .saverOff)], sleep: [sleep]).bars
        XCTAssertEqual(bars.map(\.level), [14, 12, 10, 8, 6, 4])
        XCTAssertEqual(bars.map(\.kind), [.normal, .normal, .low, .low, .low, .low])
        let high = chart([sample(0, 60, .saverOff), sample(4 * slot, 56, .saverOff)], sleep: [sleep]).bars
        XCTAssertEqual(high.map(\.kind), [.normal, .normal, .sleep, .normal, .normal])
    }

    func testHourLabels() {
        func labels(_ locale: String) -> Set<String> {
            Set(BatteryChart.hourMarks(start: start, locale: Locale(identifier: locale)).map(\.label))
        }
        for locale in ["de_DE", "fr_FR", "ja_JP", "en_GB"] { XCTAssertEqual(labels(locale), ["00", "06", "12", "18"], locale) }
        // The space can be a narrow one.
        XCTAssertEqual(Set(labels("en_US").map { $0.filter { !$0.isWhitespace } }), ["12A", "6", "12P"])
    }

    func testOnlyAShortGapIsHidden() {
        func intervals(gap: Int) -> Int {
            let unplugged = [sample(10 * minute, 59, .saverOff)]
            return chart(charging(0..<10, from: 50, minutesPerPercent: 1) + unplugged
                         + charging(10 + gap..<20 + gap, from: 50, minutesPerPercent: 1)).charging.count
        }
        XCTAssertEqual(intervals(gap: 14), 1)
        XCTAssertEqual(intervals(gap: 15), 2)
    }

    func testBarKinds() {
        let slot = BatteryChart.slotLength
        let sleep = SleepInterval(start: start + 2 * slot, end: start + 3 * slot)
        // The first bar has more samples without Low Power Mode, but more time with it.
        let bars = chart([sample(0, 11, .saverOff), sample(1, 11, .saverOff), sample(2, 11, .saverOff), sample(3, 11, .saverOn),
                          sample(slot, 10, .saverOn), sample(slot + 70, 90, .saverOn),
                          sample(2 * slot, 60, .saverOn),
                          sample(3 * slot, 60, .saverOff)], sleep: [sleep]).bars
        XCTAssertEqual(bars.map(\.kind), [.saver, .low, .sleep, .normal])
        XCTAssertEqual(bars.map(\.level), [11, 50, 60, 60])
    }

    func testFillsThreeHoursButNotMore() {
        let slot = BatteryChart.slotLength
        XCTAssertEqual(chart([sample(0, 50), sample(7 * slot, 43)]).bars.count, 8)
        XCTAssertEqual(chart([sample(0, 50), sample(8 * slot, 43)]).bars.count, 2)
    }

    // The history skips unchanged samples. The chart must look as it does with all of them.
    func testSparseSamplesGiveTheSameChart() {
        // Fixed seed: 24 hours on battery and on the adapter, with bursts of load.
        var seed: UInt64 = 7
        func random(_ limit: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % limit
        }
        var all: [BatterySample] = []
        var state = BatteryState.saverOn
        var left = 0
        for tick in 0..<17_280 {
            let time = Double(tick) * 5
            let onAdapter = (tick / 1500) % 2 == 1
            if left == 0 {
                state = state == .saverOn ? .saverOff : .saverOn
                left = state == .saverOn ? 1 + random(200) : 13 + random(100)
            }
            left -= 1
            let part = Double(tick % 1500) / 1500
            let level = (onAdapter ? min(100, 10 + part * 200) : 100 - part * 90).rounded(.down)
            all.append(sample(time, level, onAdapter ? .charging : state))
        }
        let sparse = BatteryHistory.cleaned(all, now: start + BatteryChart.duration)
        XCTAssertLessThan(sparse.count, all.count / 6)

        let full = chart(all), thin = chart(sparse)
        XCTAssertEqual(thin.bars.count, full.bars.count)
        var differences = 0
        for (a, b) in zip(full.bars, thin.bars) {
            XCTAssertEqual(a.level, b.level, accuracy: 1)
            if a.kind != b.kind { differences += 1 }
        }
        // Only a bar with Low-Power Mode for about half of it can differ.
        XCTAssertLessThanOrEqual(differences, 1)
        XCTAssertEqual(thin.charging.count, full.charging.count)
        for (a, b) in zip(full.charging, thin.charging) {
            XCTAssertEqual(a.start.timeIntervalSince(b.start), 0, accuracy: 60)
            XCTAssertEqual(a.end.timeIntervalSince(b.end), 0, accuracy: 60)
        }
    }
}
