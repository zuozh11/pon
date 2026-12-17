import XCTest

@testable import Pull

final class SetupAnchorTests: XCTestCase {
    private let panel = CGSize(width: 282, height: 304)
    private let screen = CGRect(x: 0, y: 46, width: 1600, height: 930)

    func testFollowsSettingsAndPrefersLeftWhenBothSidesFit() {
        let target = CGRect(x: 420, y: 160, width: 720, height: 620)
        let first = SetupAnchor.placement(for: panel, beside: target, within: screen)
        XCTAssertEqual(first.size, panel)
        XCTAssertEqual(first.midY, target.midY)
        XCTAssertEqual(target.minX - first.maxX, 12)
        let moved = target.offsetBy(dx: 95, dy: 70)
        XCTAssertEqual(
            SetupAnchor.placement(for: panel, beside: moved, within: screen),
            first.offsetBy(dx: 95, dy: 70))

        let atLeft = target.offsetBy(dx: -420, dy: 0)
        let right = SetupAnchor.placement(for: panel, beside: atLeft, within: screen)
        XCTAssertTrue(screen.contains(right))
        XCTAssertEqual(right.minX - atLeft.maxX, 12)
    }

    func testSecondaryDisplayWithNegativeOriginsAndPartlyOffscreenTarget() {
        let visible = CGRect(x: -1440, y: -1100, width: 1440, height: 860)
        let target = CGRect(x: -810, y: -510, width: 760, height: 600)
        let result = SetupAnchor.placement(for: panel, beside: target, within: visible)
        XCTAssertTrue(visible.contains(result))
        XCTAssertEqual(result.maxY, visible.maxY)
        XCTAssertLessThan(result.maxX, target.minX)
    }

    func testTightGapStillFitsOnTheLeft() {
        let target = CGRect(x: 285, y: 100, width: 800, height: 620)
        let result = SetupAnchor.placement(for: panel, beside: target, within: screen)
        XCTAssertEqual(result.minX, screen.minX)
        XCTAssertLessThan(result.maxX, target.minX)
    }

    func testVerticalPlacementUsesAppKitCoordinates() {
        let visible = CGRect(x: 80, y: 900, width: 920, height: 1040)
        let low = CGRect(x: 130, y: 925, width: 800, height: 600)
        let high = low.offsetBy(dx: 0, dy: 390)
        let above = SetupAnchor.placement(for: panel, beside: low, within: visible)
        let below = SetupAnchor.placement(for: panel, beside: high, within: visible)
        XCTAssertTrue(visible.contains(above) && visible.contains(below))
        XCTAssertGreaterThan(above.minY, low.maxY)
        XCTAssertLessThan(below.maxY, high.minY)
    }

    func testNarrowScreenKeepsSwitchesClearEvenWhenRightHasMoreSpace() {
        let visible = CGRect(x: -950, y: 0, width: 950, height: 700)
        let target = CGRect(x: -930, y: 35, width: 720, height: 550)
        let result = SetupAnchor.placement(for: panel, beside: target, within: visible)
        XCTAssertTrue(visible.contains(result))
        XCTAssertEqual(result.minX, visible.minX)
        XCTAssertEqual(result.maxY, visible.maxY)
        XCTAssertLessThan(result.maxX, target.midX)
        XCTAssertEqual(result.intersection(target).height, panel.height - (visible.maxY - target.maxY))
    }

    func testMissingTargetStaysLeftAndTinyVisibleAreaBoundsThePanel() {
        let fallback = SetupAnchor.placement(for: panel, beside: nil, within: screen)
        XCTAssertTrue(screen.contains(fallback))
        XCTAssertLessThan(fallback.maxX, screen.midX)
        let tiny = CGRect(x: -220, y: -260, width: 220, height: 260)
        XCTAssertEqual(SetupAnchor.placement(for: panel, beside: tiny, within: tiny), tiny)
    }
}
