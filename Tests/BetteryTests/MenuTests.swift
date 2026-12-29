import IOKit.ps
import XCTest
@testable import Bettery

final class MenuTests: XCTestCase {
    private func leftEdge(itemX: CGFloat, screen: NSRect) -> CGFloat {
        TopAnchoredPanel.leftEdge(below: NSRect(x: itemX, y: 870, width: 60, height: 30), width: 280, screen: screen)
    }

    func testMenuPosition() {
        let main = NSRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertEqual(leftEdge(itemX: 900, screen: main), 900)
        XCTAssertEqual(leftEdge(itemX: 1160, screen: main), 1160)
        XCTAssertEqual(leftEdge(itemX: 1300, screen: main), 1080, "right edges line up")
        XCTAssertEqual(leftEdge(itemX: 1400, screen: main), 1160, "stays on the screen")
        let left = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(leftEdge(itemX: -100, screen: left), -320)
    }

    private func status(_ source: String, charging: Bool = false, charged: Bool = false, minutes: Int = -1) -> String? {
        ChargeStatus.text(for: [kIOPSPowerSourceStateKey: source, kIOPSIsChargingKey: charging,
                                kIOPSIsChargedKey: charged, kIOPSTimeToFullChargeKey: minutes])
    }

    func testChargeStatus() {
        XCTAssertNil(status(kIOPSBatteryPowerValue))
        XCTAssertEqual(status(kIOPSACPowerValue, charged: true), "Fully Charged")
        XCTAssertEqual(status(kIOPSACPowerValue), "Battery Is Not Charging")
        XCTAssertNil(status(kIOPSACPowerValue, charging: true), "macOS still calculates the time")
        XCTAssertEqual(status(kIOPSACPowerValue, charging: true, minutes: 65), "1:05 until fully charged")
        XCTAssertEqual(status(kIOPSACPowerValue, charging: true, minutes: 601), "More than 10 hours until fully charged")
    }
}
