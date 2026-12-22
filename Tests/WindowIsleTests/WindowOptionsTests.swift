import XCTest

@testable import Pull

final class WindowOptionsTests: XCTestCase {
    func testInstallationDefaultsApplyOnceAndSkipUpgrades() throws {
        let suite = "local.zuozhi.Pull.initial." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(Upgrade.migrate([:], into: defaults))
        XCTAssertTrue(defaults.bool(forKey: "SUAutomaticallyUpdate"))
        let fresh = Preferences.load(defaults)
        XCTAssertFalse(fresh.grid)
        XCTAssertTrue(fresh.controlDrag)

        defaults.set(false, forKey: "SUAutomaticallyUpdate")
        XCTAssertFalse(Upgrade.migrate([:], into: defaults))
        XCTAssertFalse(defaults.bool(forKey: "SUAutomaticallyUpdate"))

        defaults.removePersistentDomain(forName: suite)
        XCTAssertFalse(Upgrade.migrate(["WindowIsle.preferences.v1": ["grid": true]], into: defaults))
        XCTAssertNil(defaults.object(forKey: "SUAutomaticallyUpdate"))
        XCTAssertTrue(Preferences.load(defaults).grid)
    }

    func testStoredCombinationsRoundTrip() throws {
        for bits in 0..<256 {
            var saved = Preferences()
            saved.closeControls = bits & 1 != 0
            saved.closeShortcut = bits & 2 != 0
            saved.quickIsland = bits & 4 != 0
            saved.companions = bits & 8 != 0
            saved.autoFill = bits & 16 != 0
            saved.divider = bits & 32 != 0
            saved.commandTab = bits & 64 != 0
            saved.smartQuickSwitch = bits & 128 != 0
            var actual = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(saved))
            let island = actual.islandMode
            actual.commandTab = false
            XCTAssertEqual(actual.smartQuickSwitch, saved.smartQuickSwitch)
            actual.islandMode = .off
            XCTAssertEqual(actual.companions, saved.companions)
            XCTAssertEqual(actual.autoFill, saved.autoFill)
            actual.commandTab = saved.commandTab
            actual.islandMode = island
            XCTAssertEqual(actual, saved)
        }
    }

    func testRetiredModifierLinkDoesNotResetPreferences() throws {
        var saved = Preferences()
        saved.grid = false
        saved.divider = true
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        json["linkedControlResize"] = true
        let data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: data), saved)
    }

    func testExplicitModesKeepIndependentChoices() {
        var options = Preferences()
        options.edge = false
        options.divider = false
        XCTAssertFalse(options.canSnapFromCenter)
        options.islandMode = .single
        XCTAssertTrue(options.quickIsland && !options.companions && options.autoFill)
        options.islandMode = .choose
        XCTAssertTrue(options.companions && !options.autoFill)
        options.islandMode = .automatic
        XCTAssertTrue(options.companions && options.autoFill)
    }
}
