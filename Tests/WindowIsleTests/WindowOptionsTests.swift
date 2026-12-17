import XCTest

@testable import Pull

final class WindowOptionsTests: XCTestCase {
    func testStoredCombinationsRoundTrip() throws {
        for bits in 0..<512 {
            var saved = Preferences()
            saved.controlDrag = bits & 1 != 0
            saved.controlSnap = bits & 2 != 0
            saved.quickIsland = bits & 4 != 0
            saved.companions = bits & 8 != 0
            saved.autoFill = bits & 16 != 0
            saved.divider = bits & 32 != 0
            saved.linkedControlResize = bits & 64 != 0
            saved.commandTab = bits & 128 != 0
            saved.smartQuickSwitch = bits & 256 != 0
            var actual = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(saved))
            let mode = actual.switchMode
            let drag = actual.dragMode
            let island = actual.islandMode
            actual.switchMode = .system
            XCTAssertEqual(actual.smartQuickSwitch, saved.smartQuickSwitch)
            actual.dragMode = .off
            actual.islandMode = .off
            XCTAssertEqual(actual.controlSnap, saved.controlSnap)
            XCTAssertEqual(actual.companions, saved.companions)
            XCTAssertEqual(actual.autoFill, saved.autoFill)
            actual.switchMode = mode
            actual.dragMode = drag
            actual.islandMode = island
            XCTAssertEqual(actual, saved)
        }
    }

    func testExplicitModesKeepIndependentChoices() {
        var options = Preferences()
        options.holdDelay = 0
        options.switchMode = .recent
        XCTAssertTrue(options.commandTab && !options.smartQuickSwitch)
        options.switchMode = .covered
        XCTAssertTrue(options.commandTab && options.smartQuickSwitch)
        XCTAssertEqual(options.holdDelay, 0)
        options.edge = false
        options.divider = false
        options.linkedControlResize = true
        options.dragMode = .move
        XCTAssertTrue(options.controlDrag && !options.controlSnap)
        options.dragMode = .tile
        XCTAssertTrue(options.controlSnap && !options.canSnapFromCenter)
        XCTAssertTrue(options.linkedControlResize && !options.divider)
        options.islandMode = .single
        XCTAssertTrue(options.quickIsland && !options.companions && options.autoFill)
        options.islandMode = .choose
        XCTAssertTrue(options.companions && !options.autoFill)
        options.islandMode = .automatic
        XCTAssertTrue(options.companions && options.autoFill)
    }
}
