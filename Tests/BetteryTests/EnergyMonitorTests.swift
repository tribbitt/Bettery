import XCTest
@testable import Bettery

final class EnergyMonitorTests: XCTestCase {
    private typealias Energy = EnergyMonitor.ProcessEnergy
    private let second: UInt64 = 1_000_000_000      // also the nanojoules in one joule

    // From second 100 to second 200.
    private func watts(_ old: [pid_t: Energy], _ new: [pid_t: Energy], owners: [pid_t: String] = [1: "/A.app"]) -> [String: Double] {
        EnergyMonitor.wattsByApp(from: .init(time: 100 * second, processes: old),
                                 to: .init(time: 200 * second, processes: new)) { owners[$0] }
    }

    private func energy(start: UInt64, joules: UInt64) -> Energy {
        Energy(start: start * second, nanojoules: joules * second)
    }

    func testAveragePower() {
        XCTAssertEqual(watts([1: energy(start: 5, joules: 1000)], [1: energy(start: 5, joules: 1200)]), ["/A.app": 2])
    }

    func testHelpersCountWithTheAppAroundThem() {
        let old = [1: energy(start: 1, joules: 0), 2: energy(start: 1, joules: 0), 3: energy(start: 1, joules: 0)] as [pid_t: Energy]
        let new = [1: energy(start: 1, joules: 100), 2: energy(start: 1, joules: 50), 3: energy(start: 1, joules: 900)] as [pid_t: Energy]
        XCTAssertEqual(watts(old, new, owners: [1: "/Web.app", 2: "/Web.app"]), ["/Web.app": 1.5])
    }

    func testTheOwnerIsTheClosestOpenApp() {
        let xcode = "/Applications/Xcode.app", simulator = xcode + "/Contents/Developer/Applications/Simulator.app"
        let apps = [xcode, simulator, "/Applications/Web.app"]
        func owner(_ path: String) -> String? { EnergyMonitor.owner(of: path, among: apps) }
        XCTAssertEqual(owner(simulator + "/Contents/MacOS/Simulator"), simulator)
        XCTAssertEqual(owner(xcode + "/Contents/MacOS/Xcode"), xcode)
        XCTAssertEqual(owner(xcode + "/Contents/Developer/usr/bin/lldb"), xcode)
        XCTAssertEqual(owner("/Applications/Web.app/Contents/Helper.app/Contents/MacOS/Helper"), "/Applications/Web.app")
        XCTAssertNil(owner("/Applications/Web.app 2/Contents/MacOS/Web"))
        XCTAssertNil(owner("/usr/bin/swift"))
        XCTAssertEqual(EnergyMonitor.bundle(ofExecutable: simulator + "/Contents/MacOS/Simulator"), simulator)
        XCTAssertNil(EnergyMonitor.bundle(ofExecutable: "/usr/bin/swift"))
    }

    func testANewProcessCountsFromZeroAlsoWithAUsedID() {
        XCTAssertEqual(watts([:], [1: energy(start: 150, joules: 100)]), ["/A.app": 1])
        XCTAssertEqual(watts([1: energy(start: 5, joules: 90)], [1: energy(start: 150, joules: 100)]), ["/A.app": 1])
    }

    func testIgnoresWhatItCannotKnow() {
        XCTAssertEqual(watts([1: energy(start: 5, joules: 90)], [:]), [:])                                    // ended
        XCTAssertEqual(watts([1: energy(start: 5, joules: 90)], [1: energy(start: 5, joules: 80)]), [:])     // went backwards
        XCTAssertEqual(watts([:], [1: energy(start: 5, joules: 5000)]), [:])                                  // older than the window
    }

    func testNoTimeBetweenTheSnapshots() {
        let snapshot = EnergyMonitor.Snapshot(time: 5, processes: [1: energy(start: 1, joules: 1)])
        XCTAssertEqual(EnergyMonitor.wattsByApp(from: snapshot, to: snapshot) { _ in "/A.app" }, [:])
    }

    func testFiveAppsAtMostHighestFirst() {
        XCTAssertEqual(EnergyMonitor.significant(["a": 0.5, "b": 0.49, "c": 3, "d": 3, "e": 1, "f": 9, "g": 0.6]),
                       ["f", "c", "d", "e", "g"])
    }

    func testReadsThisProcess() throws {
        let own = try XCTUnwrap(EnergyMonitor.takeSnapshot().processes[getpid()])
        XCTAssertGreaterThan(own.start, 0)
        XCTAssertLessThan(own.start, clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }
}
