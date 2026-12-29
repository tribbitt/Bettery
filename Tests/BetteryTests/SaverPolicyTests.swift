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
                     battery: Double = 80, onAdapter: Bool = false, isSessionActive: Bool = true) -> [Bool] {
        (0..<count).compactMap { _ in
            let reading = SaverPolicy.Reading(cpu: cpu, gpu: gpu, battery: battery,
                                              onAdapter: onAdapter, saverOn: saverOn,
                                              isSessionActive: isSessionActive)
            let answer = policy.decide(reading, thresholds)
            if let answer, changesWork { saverOn = answer }
            return answer
        }
    }

    func testAdapterTurnsItOffAfterTwoReadings() {
        saverOn = true
        XCTAssertEqual(run(onAdapter: true), [])
        XCTAssertEqual(run(onAdapter: true), [false])
        XCTAssertFalse(saverOn)
        XCTAssertEqual(run(50, cpu: 100, battery: 5, onAdapter: true), [])
    }

    func testUnplugTurnsItOnAfterTwoReadings() {
        run(5, onAdapter: true)
        XCTAssertEqual(run(), [])
        XCTAssertEqual(run(), [true])
    }

    func testLoosePlugDoesNothing() {
        run(5, onAdapter: true)
        // Without the wait, one reading on battery would turn it on.
        for _ in 0..<5 { XCTAssertEqual(run() + run(onAdapter: true), []) }
        XCTAssertEqual(run(2), [true])
        // And one on the adapter would turn it off.
        for _ in 0..<5 { XCTAssertEqual(run(onAdapter: true) + run(), []) }
        XCTAssertEqual(run(2, onAdapter: true), [false])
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
        XCTAssertEqual(run(cpu: 100), [false])
        for _ in 0..<20 { XCTAssertEqual(run(11) + run(cpu: 100), []) }
        // A load between the thresholds starts the minute again too.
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
        run(5, battery: 26)
        XCTAssertEqual(run(cpu: 100, battery: 26), [false])
        XCTAssertEqual(run(cpu: 100, battery: 25), [])
        XCTAssertEqual(run(cpu: 100, battery: 25), [true])
        XCTAssertEqual(run(50, cpu: 100, battery: 20), [])
    }

    func testLowBatteryTurnsItOnAgainAfterTheUserTurnedItOff() {
        XCTAssertEqual(run(2, battery: 26), [true])
        saverOn = false
        XCTAssertEqual(run(50, battery: 26), [])
        XCTAssertEqual(run(battery: 25), [])
        XCTAssertEqual(run(battery: 25), [true])
        // Now the user turns it off again, and that counts.
        saverOn = false
        XCTAssertEqual(run(50, battery: 24) + run(50, cpu: 100, battery: 24), [])
    }

    func testLowBatteryEndsTwoPercentAboveTheLimit() {
        run(2, battery: 25)
        saverOn = false
        for _ in 0..<5 { XCTAssertEqual(run(5, battery: 26.9) + run(5, battery: 25), []) }
        run(2, battery: 27)
        XCTAssertEqual(run(2, battery: 25), [true])
    }

    func testUnplugAtALowLevelWhileBusy() {
        XCTAssertEqual(run(5, cpu: 100, battery: 15, onAdapter: true), [])
        XCTAssertEqual(run(cpu: 100, battery: 15), [])
        XCTAssertEqual(run(cpu: 100, battery: 15), [true])
    }

    func testUnplugAtAGoodLevelWhileBusy() {
        run(5, cpu: 100, onAdapter: true)
        XCTAssertEqual(run(20, cpu: 100), [])
        XCTAssertEqual(run(11), [])
        XCTAssertEqual(run(), [true])
    }

    func testLowLevelWhileChargingTurnsItOff() {
        saverOn = true
        XCTAssertEqual(run(50, battery: 5, onAdapter: true), [false])
    }

    func testOnWhenChargingUsesTheLoadOnTheAdapterToo() {
        XCTAssertEqual(run(20, onAdapter: true), [])
        thresholds.saverOnWhileCharging = true
        XCTAssertEqual(run(onAdapter: true), [])
        XCTAssertEqual(run(onAdapter: true), [true])
        XCTAssertEqual(run(cpu: 100, onAdapter: true), [false])
        XCTAssertEqual(run(11, onAdapter: true), [])
        XCTAssertEqual(run(onAdapter: true), [true])
    }

    func testAChangeByTheUserStaysUntilTheWantedStateChanges() {
        XCTAssertEqual(run(2), [true])
        saverOn = false
        XCTAssertEqual(run(100) + run(5, cpu: 80) + run(100), [])
        XCTAssertEqual(run(cpu: 100), [], "it is off already")
        saverOn = true
        XCTAssertEqual(run(20, cpu: 100), [])
        XCTAssertEqual(run(3, onAdapter: true), [])
        saverOn = false
        XCTAssertEqual(run(), [])
        XCTAssertEqual(run(), [true])
    }

    func testAChangedThresholdStartsTheDecisionAgain() {
        XCTAssertEqual(run(2), [true])
        saverOn = false
        XCTAssertEqual(run(20), [], "without a change, the user's choice stays")
        thresholds.saverOnAtGPU = 70
        XCTAssertEqual(run(), [])
        XCTAssertEqual(run(), [true])
        XCTAssertEqual(run(cpu: 86), [false])
        saverOn = true
        XCTAssertEqual(run(20, cpu: 86), [])
        thresholds.saverOffAtGPU = 90
        XCTAssertEqual(run(cpu: 86), [false])
    }

    // Another user of the Mac has the screen, and their Bettery decides.
    func testDecidesNothingWhileAnotherUserHasTheScreen() {
        XCTAssertEqual(run(2), [true])
        saverOn = false
        XCTAssertEqual(run(50, isSessionActive: false) + run(50, cpu: 100, battery: 5, isSessionActive: false), [])
        // Back at the screen it decides again, from the first reading.
        XCTAssertEqual(run(), [])
        XCTAssertEqual(run(), [true])
        XCTAssertEqual(run(cpu: 100) + run(11) + run(isSessionActive: false) + run(), [false])
        XCTAssertEqual(run(), [true])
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
