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

    func testASlowChargerGetsOneBandUntilTheLastRise() {
        let intervals = chart(charging(0..<200, from: 40, minutesPerPercent: 20)).charging
        XCTAssertEqual(intervals, [DateInterval(start: start, end: start + 180 * minute)])
    }

    func testABatteryHeldAtALimitGetsNoBand() {
        XCTAssertEqual(chart(charging(0..<300, from: 80, minutesPerPercent: 1000)).charging, [])
    }

    func testTheBandEndsAtTheLastRiseBeforeALimit() {
        let samples = charging(0..<10, from: 70, minutesPerPercent: 1) + charging(10..<100, from: 79, minutesPerPercent: 1000)
        XCTAssertEqual(chart(samples).charging, [DateInterval(start: start, end: start + 9 * minute)])
        XCTAssertEqual(chart(Array(samples.prefix(30))).charging, chart(samples).charging)
    }

    func testOnlyAShortGapIsHidden() {
        func intervals(gap: Int) -> Int {
            let unplugged = [sample(10 * minute, 59, .saverOff)]
            return chart(charging(0..<10, from: 50, minutesPerPercent: 1) + unplugged
                         + charging(9 + gap..<19 + gap, from: 50, minutesPerPercent: 1)).charging.count
        }
        XCTAssertEqual(intervals(gap: 14), 1)
        XCTAssertEqual(intervals(gap: 15), 2)
    }

    func testBarKinds() {
        let slot = BatteryChart.slotLength
        let sleep = SleepInterval(start: start + 2 * slot, end: start + 3 * slot)
        // The first bar has more samples without Low-Power Mode, but more time with it.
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
            XCTAssertEqual(a.end, b.end)
        }
    }
}
