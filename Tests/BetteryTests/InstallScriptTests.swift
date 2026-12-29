import XCTest
@testable import Bettery

// Nothing here runs the script. It is only read, and checked by `sh -n`.
final class InstallScriptTests: XCTestCase {
    func testAllowsOnlyTheTwoCommandsAsRoot() throws {
        let script = try XCTUnwrap(BatteryManager.installScript(username: "ada.l-1_x"))
        XCTAssertTrue(script.contains("""
            echo 'ada.l-1_x ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0, /usr/bin/pmset -a lowpowermode 1' > "$rule"
            """))
    }

    func testChecksInstallsAndThenRemovesTheOldRules() throws {
        let script = try XCTUnwrap(BatteryManager.installScript(username: "ada"))
        let steps = script.components(separatedBy: " && ")
        XCTAssertEqual(steps.map { $0.prefix(while: { $0 != " " }) },
                       ["rule=$(/usr/bin/mktemp", "trap", "echo", "/usr/sbin/visudo", "/usr/bin/install", "/bin/rm"])
        XCTAssertEqual(steps[4], "/usr/bin/install -m 0440 -o root -g wheel \"$rule\" '/etc/sudoers.d/bettery-low-power'")
        XCTAssertEqual(steps[5], "/bin/rm -f '/etc/sudoers.d/bettery-pmset' '/etc/sudoers.d/betterysaver-pmset'")
    }

    func testIsValidShell() throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-n", "-c", try XCTUnwrap(BatteryManager.installScript(username: "ada"))]
        try shell.run()
        shell.waitUntilExit()
        XCTAssertEqual(shell.terminationStatus, 0)
    }

    func testRefusesUnsafeUsernames() {
        for name in ["", "ALL", "-u", "a b", "a,b", "a'b", "%admin", "#0", "a\nb", "é", "٣", "a=b", "a\\b"] {
            XCTAssertNil(BatteryManager.installScript(username: name), name)
        }
    }

    func testAppleScriptQuotes() {
        XCTAssertEqual(BatteryManager.administratorScript(#"echo "a\b""#, prompt: "Hi"),
                       #"do shell script "echo \"a\\b\"" with prompt "Hi" with administrator privileges"#)
    }
}
