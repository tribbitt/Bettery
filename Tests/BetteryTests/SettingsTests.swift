import SwiftUI
import XCTest
@testable import Bettery

final class SettingsTests: XCTestCase {
    // Keeps its values in memory, because a real one leaves a file in ~/Library/Preferences.
    private final class MemoryDefaults: UserDefaults {
        private var values: [String: Any] = [:]
        override func data(forKey key: String) -> Data? { values[key] as? Data }
        override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
        override func set(_ value: Bool, forKey key: String) { values[key] = value }
        override func removeObject(forKey key: String) { values[key] = nil }
    }

    private let defaults = MemoryDefaults()

    func testRemovesFormerGraphColorsOnlyOnce() {
        let white = Settings.encode(Color(red: 1, green: 1, blue: 1)), blue = Settings.encode(.blue)
        defaults.set(white, forKey: "graphStandardColorData")
        defaults.set(white, forKey: "graphSaverColorData")
        defaults.set(blue, forKey: "graphSleepColorData")
        Settings.replaceFormerGraphColors(in: defaults)
        XCTAssertNil(defaults.data(forKey: "graphStandardColorData"))
        XCTAssertEqual(defaults.data(forKey: "graphSaverColorData"), white, "white was never its default")
        XCTAssertEqual(defaults.data(forKey: "graphSleepColorData"), blue)

        // Now the user chooses white.
        defaults.set(white, forKey: "graphStandardColorData")
        Settings.replaceFormerGraphColors(in: defaults)
        XCTAssertEqual(defaults.data(forKey: "graphStandardColorData"), white)
    }
}
