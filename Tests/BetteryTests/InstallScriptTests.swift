import XCTest
@testable import Bettery

// Nothing here runs the script. It is only read, and checked by `sh -n`.
final class InstallScriptTests: XCTestCase {
    func testAllowsOnlyTheTwoCommandsAsRoot() throws {
        let script = try XCTUnwrap(BatteryManager.installScript(username: "ada.l-1_x", uid: 502))
        XCTAssertTrue(script.contains("""
            echo '"ada.l-1_x" ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0, /usr/bin/pmset -a lowpowermode 1' > "$rule"
            """))
    }

    func testNoRuleHasItsRealNameBeforeItIsComplete() throws {
        let script = try XCTUnwrap(BatteryManager.installScript(username: "ada", uid: 502))
        XCTAssertEqual(script.components(separatedBy: " && ").enumerated().filter { $0.offset != 2 }.map(\.element), [
            "rule=$(/usr/bin/mktemp /etc/sudoers.d/.bettery-low-power.XXXXXX)",
            #"trap '/bin/rm -f "$rule"' EXIT"#,
            #"/bin/chmod 0440 "$rule""#,
            #"/usr/sbin/chown root:wheel "$rule""#,
            #"/usr/sbin/visudo -cf "$rule" > /dev/null"#,
            #"/bin/mv -f "$rule" '/etc/sudoers.d/bettery-low-power-502'"#,
            "/bin/rm -f '/etc/sudoers.d/bettery-pmset' '/etc/sudoers.d/betterysaver-pmset'",
        ])
    }

    func testEachUserHasAFileThatSudoReads() {
        XCTAssertEqual(BatteryManager.sudoersPath(uid: 501), "/etc/sudoers.d/bettery-low-power-501")
        XCTAssertNotEqual(BatteryManager.sudoersPath(uid: 501), BatteryManager.sudoersPath(uid: 502))
    }

    // The script runs as root, so it must not ask who the user is.
    func testUsesTheUserOfTheAppAndNotTheAdministrator() throws {
        let script = try XCTUnwrap(BatteryManager.installScript(username: "ada", uid: 502))
        for word in ["whoami", "$USER", "$SUDO_USER", "/usr/bin/id", "$UID", "$(id"] { XCTAssertFalse(script.contains(word), word) }
    }

    // visudo reads the file only. An all-capitals name without quotes is the name of a list.
    func testVisudoAcceptsTheRule() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("BetteryTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        for name in ["ada", "ADA", "ada.l-1_x"] {
            let script = try XCTUnwrap(BatteryManager.installScript(username: name, uid: 502))
            let rule = try XCTUnwrap(script.components(separatedBy: "'").first { $0.contains("NOPASSWD") })
            try Data((rule + "\n").utf8).write(to: file)
            XCTAssertEqual(try status("/usr/sbin/visudo", "-csf", file.path), 0, name)
        }
    }

    private func status(_ command: String, _ arguments: String...) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testIsValidShell() throws {
        let script = try XCTUnwrap(BatteryManager.installScript(username: "ada", uid: 502))
        XCTAssertEqual(try status("/bin/sh", "-n", "-c", script), 0)
    }

    func testRefusesUnsafeUsernames() {
        for name in ["", "ALL", "-u", "a b", "a,b", "a'b", "%admin", "#0", "a\nb", "é", "٣", "a=b", "a\\b"] {
            XCTAssertNil(BatteryManager.installScript(username: name, uid: 502), name)
        }
    }

    func testAppleScriptQuotes() {
        XCTAssertEqual(BatteryManager.administratorScript(#"echo "a\b""#, prompt: "Hi"),
                       #"do shell script "echo \"a\\b\"" with prompt "Hi" with administrator privileges"#)
    }
}
