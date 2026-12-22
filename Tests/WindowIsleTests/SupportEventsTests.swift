import XCTest
@testable import Pull

final class SupportEventsTests: XCTestCase {
    @MainActor
    func testOnlyTwentyRecentFailuresWithRelativeAge() {
        var clock = ContinuousClock.now
        let events = SupportEvents { clock }
        XCTAssertTrue(events.text.isEmpty)
        events.record(.focusFailed)
        for _ in 0..<20 { events.record(.windowLookupTimeout) }
        let lines = events.text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 20)
        XCTAssertEqual(Set(lines), [L10n.text("app.support.entry", 0, L10n.text("app.support.windowLookupTimeout"))])
        clock += .seconds(599)
        events.record(.overviewOpenTimeout)
        XCTAssertEqual(events.text.components(separatedBy: "\n").first,
                       L10n.text("app.support.entry", 599, L10n.text("app.support.windowLookupTimeout")))
        clock += .seconds(1)
        XCTAssertEqual(events.text, L10n.text("app.support.entry", 1, L10n.text("app.mission.openTimeout")))
        clock += .seconds(599)
        XCTAssertTrue(events.text.isEmpty)
    }

    @MainActor
    func testListenerRecordsOnlyOutageTransitionsAndDoesNotPersist() throws {
        let suite = "local.zuozhi.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = Settings(defaults: defaults)
        let events = settings.supportEvents
        events.listenerReady(true)
        settings.recentAction = "sensitive text"
        settings.takeoverError = "raw exception"
        XCTAssertTrue(events.text.isEmpty)
        let before = defaults.dictionaryRepresentation() as NSDictionary
        for _ in 0..<30 { events.listenerReady(false) }
        events.listenerReady(true)
        events.listenerReady(true)
        let lines = events.text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines.first?.hasSuffix(L10n.text("app.support.listenerUnavailable")) == true)
        XCTAssertTrue(lines.last?.hasSuffix(L10n.text("app.support.listenerRestored")) == true)
        XCTAssertFalse(events.text.contains("sensitive") || events.text.contains("exception"))
        XCTAssertEqual(before, defaults.dictionaryRepresentation() as NSDictionary)
        XCTAssertTrue(Settings(defaults: defaults).supportEvents.text.isEmpty)
    }
}
