import AppKit
import XCTest

@testable import Pull

final class DesktopSettingsTests: XCTestCase {
    @MainActor
    func testStageManagerPassesCommandTabThroughAndPreservesTheSavedMode() async throws {
        try XCTSkipUnless(SystemWindow.supportsNumbers)
        let settings = Settings(defaults: nil)
        settings.options.smartQuickSwitch = false
        let saved = settings.options
        var stage = true
        let mission = MissionController(settings, placement: Placement(settings), stageManagerEnabled: { stage })
        defer { mission.stop() }
        var starts = 0
        mission.began = { starts += 1 }
        let now = CACurrentMediaTime()
        for flags: CGEventFlags in [.maskCommand, [.maskCommand, .maskShift]] {
            XCTAssertFalse(mission.key(48, flags: flags, repeated: false, now: now))
            XCTAssertFalse(mission.key(48, flags: flags, repeated: true, now: now + 0.3))
            mission.released([], now: now + 0.4)
            XCTAssertFalse(mission.switching)
        }
        XCTAssertEqual(starts, 0)
        stage = false
        XCTAssertTrue(mission.key(48, flags: .maskCommand, repeated: false, now: now))
        XCTAssertEqual(starts, 1)
        // Change desktops after release but before the queued switch runs.
        mission.released([], now: now + 0.05)
        stage = true
        settings.trusted = true
        await withCheckedContinuation { resume in DispatchQueue.main.async { resume.resume() } }
        XCTAssertFalse(mission.switching)
        XCTAssertEqual(settings.options, saved)
        settings.options.commandTab = false
        stage = false
        XCTAssertFalse(mission.key(48, flags: .maskCommand, repeated: false, now: now))
    }

    func testOnlyEnabledFeaturesRecommendChanges() {
        var options = Preferences()
        let all = Set(DesktopSettings.Conflict.allCases)
        let mixed = DesktopSettings(enabled: [.top: true, .edges: false])
        XCTAssertEqual(mixed.relevant(to: options), [.top])
        let enabled = Dictionary(uniqueKeysWithValues: all.map { ($0, true) })
        let desktop = DesktopSettings(enabled: enabled, stageManagerState: true)
        XCTAssertTrue(DesktopSettings(stageManagerState: true).relevant(to: options).isEmpty)
        XCTAssertEqual(desktop.relevant(to: options), all)
        options.edge = false
        XCTAssertEqual(desktop.relevant(to: options), [.top, .option, .grouping])
        options.quickIsland = false
        XCTAssertEqual(desktop.relevant(to: options), [.grouping])
        options.commandTab = false
        XCTAssertTrue(desktop.relevant(to: options).isEmpty)
    }
}
