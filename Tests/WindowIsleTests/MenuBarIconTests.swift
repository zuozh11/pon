import XCTest
@testable import Pull

final class MenuBarIconTests: XCTestCase {
    @MainActor
    func testOldPreferencesDefaultToVisibleAndHidingSurvivesRelaunchWithoutPausing() throws {
        let suite = "local.zuozhi.Pull.menu-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(Preferences.load(defaults).showMenuBarIcon)
        defaults.set(["grid": false], forKey: Settings.key)
        let settings = Settings(defaults: defaults)
        XCTAssertFalse(settings.options.grid)
        XCTAssertTrue(settings.options.showMenuBarIcon)
        settings.trusted = true
        settings.options.showMenuBarIcon = false
        XCTAssertTrue(settings.running)
        let relaunched = Settings(defaults: defaults)
        XCTAssertFalse(relaunched.options.showMenuBarIcon)
        relaunched.options.showMenuBarIcon = true
        XCTAssertTrue(Preferences.load(defaults).showMenuBarIcon)
        XCTAssertFalse(Preferences.load(defaults).grid)
    }

    func testHiddenMenuRoutesOnlyForegroundLaunchesToSettings() {
        func open(background: Bool = false, ready: Bool = true, visible: Bool = false) -> SetupLaunch {
            SetupLaunch.destination(background: background, explicitSetup: false, explicitSettings: false,
                                    welcomed: true, snapshot: SetupSnapshot(trusted: ready, capture: true),
                                    showMenuBarIcon: visible)
        }
        XCTAssertEqual(open(), .settings)
        XCTAssertEqual(open(background: true), .none)
        XCTAssertEqual(open(ready: false), .assistant)
        XCTAssertEqual(open(visible: true), .none)
    }
}
