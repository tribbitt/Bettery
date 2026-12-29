import XCTest
@testable import Bettery

final class SaverPolicyTests: XCTestCase {
    private var policy = SaverPolicy()
    private var thresholds = SaverPolicy.Thresholds(saverOnAtCPU: 75, saverOffAtCPU: 85,
                                                    saverOnAtGPU: 75, saverOffAtGPU: 85,
                                                    saverOnAtBatt: 25, saverOnWhileCharging: false)
    private var saverOn = false
    private var changesWork = true

    // Gives the readings to the policy and returns the switches it asks for.
    @discardableResult
    private func run(_ count: Int = 1, cpu: Double? = 10, gpu: Double = 0,
                     battery: Double = 80, onAdapter: Bool = false) -> [Bool] {
        (0..<count).compactMap { _ in
            let reading = SaverPolicy.Reading(cpu: cpu, gpu: gpu, battery: battery,
                                              onAdapter: onAdapter, saverOn: saverOn)
            let answer = policy.decide(reading, thresholds)
            if let answer, changesWork { saverOn = answer }
            return answer
        }
    }

    func testAdapterTurnsItOffAfterTwoReadings() {
        saverOn = true
        XCTAssertEqual(run(onAdapter: true), [])
        XCTAssertEqual(run(onAdapter: true), [false])
        XCTAssertEqual(run(50, cpu: 100, battery: 5, onAdapter: true), [])
    }

    func testUnplugTurnsItOnAfterTwoReadings() {
        run(5, onAdapter: true)
        XCTAssertEqual(run(), [])
        XCTAssertEqual(run(), [true])
    }

    func testLoosePlugDoesNothing() {
        run(5, onAdapter: true)
        XCTAssertEqual(run() + run(5, onAdapter: true), [])
        XCTAssertEqual(run(cpu: 100) + run(5, onAdapter: true), [])
        run(5)
        XCTAssertTrue(saverOn)
        XCTAssertEqual(run(onAdapter: true) + run(20), [])
    }

    func testHighLoadTurnsItOffAtOnceAndLowLoadOnAfterOneMinute() {
        run(5)
        XCTAssertEqual(run(cpu: 86), [false])
        XCTAssertEqual(run(11), [])
        XCTAssertEqual(run(), [true])
        XCTAssertEqual(run(gpu: 86), [false])
    }

    func testShortPausesKeepItOff() {
        run(5)
        run(cpu: 100)
        for _ in 0..<20 { XCTAssertEqual(run(11) + run(cpu: 100), []) }
        XCTAssertEqual(run(11) + run(cpu: 80) + run(11), [])
        XCTAssertEqual(run(), [true])
    }

    func testBetweenTheThresholdsNothingChanges() {
        run(5)
        XCTAssertEqual(run(50, cpu: 80), [])
        run(cpu: 100)
        XCTAssertEqual(run(50, cpu: 80), [])
        XCTAssertFalse(saverOn)
    }

    func testLowBatteryTurnsItOnAlsoUnderHighLoad() {
        run(cpu: 100, battery: 26)
        XCTAssertEqual(run(cpu: 100, battery: 25), [])
        XCTAssertEqual(run(cpu: 100, battery: 25), [true])
        XCTAssertEqual(run(50, cpu: 100, battery: 20), [])
    }

    func testUnplugAtALowLevelWhileBusy() {
        run(5, cpu: 100, battery: 15, onAdapter: true)
        XCTAssertEqual(run(3, cpu: 100, battery: 15), [true])
    }

    func testUnplugAtAGoodLevelWhileBusy() {
        run(5, cpu: 100, onAdapter: true)
        XCTAssertEqual(run(20, cpu: 100), [])
        XCTAssertEqual(run(12), [true])
    }

    func testLowLevelWhileChargingKeepsItOff() {
        XCTAssertEqual(run(50, battery: 5, onAdapter: true), [])
    }

    func testOnWhenChargingUsesTheLoadOnTheAdapterToo() {
        thresholds.saverOnWhileCharging = true
        XCTAssertEqual(run(2, onAdapter: true), [true])
        XCTAssertEqual(run(cpu: 100, onAdapter: true), [false])
        XCTAssertEqual(run(12, onAdapter: true), [true])
        XCTAssertEqual(run(20) + run(20, onAdapter: true), [])
    }

    func testAChangeByTheUserStaysUntilTheWantedStateChanges() {
        run(5)
        saverOn = false
        XCTAssertEqual(run(100) + run(5, cpu: 80) + run(100), [])
        XCTAssertEqual(run(5, battery: 20), [])
        run(cpu: 100)
        saverOn = true
        XCTAssertEqual(run(20, cpu: 100), [])
        XCTAssertEqual(run(3, onAdapter: true), [])
        saverOn = false
        XCTAssertEqual(run(2), [true])
    }

    func testAChangedThresholdStartsTheDecisionAgain() {
        run(5)
        saverOn = false
        thresholds.saverOnAtBatt = 30
        XCTAssertEqual(run(2), [true])
        thresholds.saverOffAtCPU = 90
        XCTAssertEqual(run(cpu: 95), [false])
    }

    func testAnUnknownCPULoadIsNotALowLoad() {
        XCTAssertEqual(run(50, cpu: nil), [])
        XCTAssertEqual(run(cpu: nil) + run(), [])
        XCTAssertEqual(run(), [true])
        XCTAssertEqual(run(cpu: nil, gpu: 100), [false])
    }

    func testAFailedChangeIsNotTriedAgain() {
        changesWork = false
        XCTAssertEqual(run(100), [true])
        XCTAssertEqual(run(cpu: 100), [])      // it is still off, as wanted
        XCTAssertEqual(run(100), [true])
    }

    func testBurstyLoadSwitchesOnce() {
        run(5)
        // 5 seconds of load, then 15 seconds of rest, for one hour.
        let switches = (0..<180).flatMap { _ in run(cpu: 100) + run(3) }
        XCTAssertEqual(switches, [false])
    }
}
