import IOKit.ps
import XCTest
@testable import Bettery

final class MenuTests: XCTestCase {
    private func leftEdge(itemX: CGFloat, visibleFrame: NSRect) -> CGFloat {
        TopAnchoredPanel.leftEdge(below: NSRect(x: itemX, y: 870, width: 60, height: 30), width: 280, visibleFrame: visibleFrame)
    }

    func testMenuPosition() {
        let main = NSRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertEqual(leftEdge(itemX: 900, visibleFrame: main), 900)
        XCTAssertEqual(leftEdge(itemX: 1160, visibleFrame: main), 1160)
        XCTAssertEqual(leftEdge(itemX: 1300, visibleFrame: main), 1080, "right edges line up")
        XCTAssertEqual(leftEdge(itemX: 1400, visibleFrame: main), 1160, "stays on the screen")
        let dockAtTheRight = NSRect(x: 0, y: 0, width: 1370, height: 870)
        XCTAssertEqual(leftEdge(itemX: 1300, visibleFrame: dockAtTheRight), 1080)
        XCTAssertEqual(leftEdge(itemX: 1360, visibleFrame: dockAtTheRight), 1090, "stays beside the Dock")
        let left = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(leftEdge(itemX: -100, visibleFrame: left), -320)
    }

    private func status(_ source: String, charging: Bool = false, charged: Bool = false, minutes: Int = -1) -> String? {
        ChargeStatus.text(for: [kIOPSPowerSourceStateKey: source, kIOPSIsChargingKey: charging,
                                kIOPSIsChargedKey: charged, kIOPSTimeToFullChargeKey: minutes],
                          locale: Locale(identifier: "en_US"))
    }

    func testChargeStatus() {
        XCTAssertNil(status(kIOPSBatteryPowerValue))
        XCTAssertEqual(status(kIOPSACPowerValue, charged: true), "Fully Charged")
        XCTAssertEqual(status(kIOPSACPowerValue), "Battery Is Not Charging")
        XCTAssertNil(status(kIOPSACPowerValue, charging: true), "macOS still calculates the time")
        XCTAssertEqual(status(kIOPSACPowerValue, charging: true, minutes: 65), "1:05 until fully charged")
        XCTAssertEqual(status(kIOPSACPowerValue, charging: true, minutes: 601), "More than 10 hours until fully charged")
    }

    func testTheInternalBatteryCountsAndNotAUPS() {
        let ups: [String: Any] = [kIOPSTypeKey: kIOPSUPSType, kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
                                  kIOPSCurrentCapacityKey: 40, kIOPSMaxCapacityKey: 100]
        let internalBattery: [String: Any] = [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSPowerSourceStateKey: kIOPSACPowerValue,
                                              kIOPSCurrentCapacityKey: 90, kIOPSMaxCapacityKey: 100]
        for sources in [[ups, internalBattery], [internalBattery, ups]] {
            let snapshot = BatteryManager.snapshot(of: sources, providing: kIOPMUPSPowerKey)
            XCTAssertEqual(snapshot.percentage, 90)
            XCTAssertEqual(snapshot.isOnAdapter, true)
            XCTAssertEqual(snapshot.powerSourceName, "UPS")
        }
        let failed = BatteryManager.snapshot(of: [], providing: nil)
        XCTAssertNil(failed.percentage)
        XCTAssertNil(failed.isOnAdapter)
    }

    func testPartyModeNeedsAColorThatChanges() {
        XCTAssertTrue(AppDelegate.partyHasSurface(fill: true, smiley: false, darkIcon: true))
        XCTAssertTrue(AppDelegate.partyHasSurface(fill: false, smiley: true, darkIcon: false))
        XCTAssertFalse(AppDelegate.partyHasSurface(fill: false, smiley: true, darkIcon: true))
        XCTAssertFalse(AppDelegate.partyHasSurface(fill: false, smiley: false, darkIcon: false))
    }

    func testPartyFramesDependOnDarkIcon() {
        func key(darkIcon: Bool) -> PartyCacheKey {
            PartyCacheKey(pct: 50, enableFill: false, enableSmiley: true, darkIcon: darkIcon, darkOutline: true,
                          darkSmiley: true, slot: .standard, smileyAssetName: "a", smileyColor: .white)
        }
        XCTAssertEqual(key(darkIcon: true), key(darkIcon: true))
        XCTAssertNotEqual(key(darkIcon: true), key(darkIcon: false))
    }

    func testTheSessionAtLaunch() {
        XCTAssertTrue(AppDelegate.isOnConsole([kCGSessionOnConsoleKey: 1]))
        XCTAssertFalse(AppDelegate.isOnConsole([kCGSessionOnConsoleKey: 0]))
        XCTAssertTrue(AppDelegate.isOnConsole(nil))
    }
}
