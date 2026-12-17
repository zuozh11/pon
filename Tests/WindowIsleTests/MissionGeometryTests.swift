import XCTest

@testable import Pull

final class MissionGeometryTests: XCTestCase {
    private func tile(
        _ id: CGWindowID, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 100, _ height: CGFloat = 100
    ) -> MissionTile {
        MissionTile(id: id, frame: CGRect(x: x, y: y, width: width, height: height))
    }

    private func order(_ tiles: [MissionTile]) -> [CGWindowID] {
        MissionGeometry.ordered(tiles).map(\.id)
    }

    func testOverviewAllowsOnlyTheCurrentSettingsWindowAndNeverQuitsPull() {
        let options = Preferences()
        let settings = WindowTarget(pid: getpid(), number: 7)
        let overlay = WindowTarget(pid: getpid(), number: 8)
        XCTAssertTrue(options.excludes(settings.pid))
        XCTAssertTrue(settings.allowsOverview(options, settings: settings))
        XCTAssertFalse(settings.allowsOverview(options, settings: settings, quit: true))
        XCTAssertFalse(overlay.allowsOverview(options, settings: settings))
        XCTAssertFalse(settings.allowsOverview(options, settings: nil))
        XCTAssertFalse(settings.allowsOverview(options, settings: WindowTarget(pid: getpid() + 1, number: 7)))
    }

    func testGridIsReadDownEachColumnFromTheLeft() {
        let grid = [
            tile(6, 200, 100, 60, 60), tile(3, 200, 0, 60, 60), tile(4, 0, 100, 60, 60),
            tile(2, 100, 0, 60, 60), tile(1, 0, 0, 60, 60), tile(5, 100, 100, 60, 60),
        ]
        XCTAssertEqual(order(grid), [1, 4, 2, 5, 3, 6])
        XCTAssertEqual(order([grid[0]]), [6])
        XCTAssertEqual(order([]), [])
    }

    func testStaggeredColumnsAndOverlappingStacks() {
        XCTAssertEqual(
            order([
                tile(4, 130, 100, 60, 80), tile(2, 0, 100, 60, 80),
                tile(3, 120, 0, 80, 80), tile(1, 10, 0, 80, 80),
            ]), [1, 2, 3, 4])
        XCTAssertEqual(order([tile(2, 0, 100, 100, 60), tile(1, 2, 0, 100, 60)]), [1, 2])
        XCTAssertEqual(
            order([
                tile(3, 0, 80, 60, 60), tile(1, 0, 0, 60, 60), tile(2, 0, 40, 60, 60),
            ]), [1, 2, 3])
        XCTAssertEqual(order([tile(20, 0, 0), tile(10, 0, 0)]), [10, 20])
    }

    func testColumnSpanResistsOutliersAndChainedOffsets() {
        XCTAssertEqual(
            order([
                tile(1, 0, 100, 60, 60), tile(2, 100, 0, 60, 60), tile(3, 1000, 0, 60, 60),
            ]), [1, 2, 3])
        XCTAssertEqual(
            order([
                tile(3, 120, 0, 100, 60), tile(2, 60, 100, 100, 60), tile(1, 0, 0, 100, 60),
            ]), [1, 2, 3])
        XCTAssertEqual(
            order([
                tile(1, 0, 100), tile(2, 60, 200), tile(3, 120, 0), tile(4, 400, 0),
            ]), [1, 2, 3, 4])
    }

    func testOnlySupportedMiddleWindowsJoinAnExistingColumn() {
        let column = [tile(1, 0, 0), tile(2, 0, 300)]
        XCTAssertEqual(order(column + [tile(3, 60, 150)]), [1, 3, 2])
        XCTAssertEqual(order(column + [tile(3, 70, 150)]), [1, 2, 3])
        XCTAssertEqual(order(column + [tile(3, 60, 20)]), [1, 2, 3])
        XCTAssertEqual(order(column + [tile(3, 60, 450)]), [1, 2, 3])
        XCTAssertEqual(
            order([
                tile(1, 0, 0, 100, 80), tile(2, 0, 300, 100, 80),
                tile(3, 60, 110, 100, 80), tile(4, 120, 220, 100, 80),
            ]), [1, 3, 2, 4])
    }

    func testMissionTabScreenshotLayoutsAcrossScalesAndDisplayOrigins() {
        let layouts: [([MissionTile], [CGWindowID])] = [
            (
                [
                    tile(4, 1215, 543, 818, 466), tile(2, 758, 64, 830, 466),
                    tile(3, 413, 603, 792, 466), tile(1, 11, 122, 740, 472),
                ], [1, 3, 2, 4]
            ),
            (
                [
                    tile(2, 1204, 111, 833, 477), tile(3, 765, 598, 840, 471),
                    tile(4, 396, 64, 801, 471), tile(1, 14, 549, 740, 472),
                ], [1, 4, 3, 2]
            ),
            (
                [
                    tile(1, 13, 61, 583, 373), tile(2, 14, 562, 577, 366),
                    tile(3, 776, 96, 400, 250), tile(4, 603, 442, 575, 366),
                    tile(5, 669, 861, 437, 269), tile(6, 1189, 63, 654, 389),
                    tile(7, 1615, 464, 419, 296), tile(8, 1189, 771, 624, 367),
                ], [1, 2, 3, 4, 5, 6, 7, 8]
            ),
            (
                [
                    tile(1, 14, 65, 548, 349), tile(2, 142, 648, 381, 239),
                    tile(3, 570, 62, 553, 355), tile(4, 555, 427, 548, 349),
                    tile(5, 552, 808, 416, 256), tile(6, 1130, 62, 622, 371),
                    tile(7, 1443, 444, 592, 348), tile(8, 1035, 790, 397, 279),
                ], [1, 2, 3, 4, 5, 6, 7, 8]
            ),
        ]
        for (tiles, expected) in layouts {
            XCTAssertEqual(order(tiles), expected)
            for scale: CGFloat in [0.5, 1, 2.5] {
                for jitter: CGFloat in [-8, 0, 8] {
                    let shifted = tiles.enumerated().reversed().map { index, original in
                        let f = original.frame
                        let dx = index.isMultiple(of: 2) ? -jitter : jitter
                        return tile(
                            original.id, -2400 + (f.minX + dx) * scale, 300 + f.minY * scale,
                            f.width * scale, f.height * scale)
                    }
                    XCTAssertEqual(order(shifted), expected, "scale=\(scale), jitter=\(jitter)")
                }
            }
        }
    }

    func testPointerUsesHalfOpenEdgesAndPrefersTheUniqueHit() throws {
        XCTAssertNil(MissionGeometry.pointer(.zero, in: []))
        let left = tile(1, -10, 0, 10, 100)
        let right = tile(2, 0, 0)
        let hit = try XCTUnwrap(MissionGeometry.pointer(CGPoint(x: 0, y: 50), in: [left, right]))
        XCTAssertEqual(hit.index, 1)
        XCTAssertTrue(hit.hit)
        XCTAssertEqual(MissionGeometry.pointer(.zero, in: [right])?.hit, true)
        XCTAssertEqual(MissionGeometry.pointer(CGPoint(x: 0, y: 100), in: [right])?.hit, false)
    }

    func testPointerRanksByEdgeThenCentreThenInputOrder() throws {
        let outside = try XCTUnwrap(
            MissionGeometry.pointer(
                .zero,
                in: [
                    tile(1, 10, -5, 10, 10), tile(2, -1002, -50, 1000, 100),
                ]))
        XCTAssertEqual(outside.index, 1)
        XCTAssertFalse(outside.hit)

        let overlap = try XCTUnwrap(
            MissionGeometry.pointer(
                CGPoint(x: 80, y: 50),
                in: [
                    tile(1, 0, 0), tile(2, 40, 0),
                ]))
        XCTAssertEqual(overlap.index, 1)
        XCTAssertFalse(overlap.hit)
        let tie = try XCTUnwrap(MissionGeometry.pointer(.zero, in: [tile(2, 0, 0), tile(1, 0, 0)]))
        XCTAssertEqual(tie.index, 0)
        XCTAssertFalse(tie.hit)
    }

    func testExposedPointUsesLargestRemainingStrip() {
        let target = tile(1, 0, 0)
        XCTAssertEqual(MissionGeometry.exposedPoint(for: target, among: [target]), CGPoint(x: 50, y: 50))
        let group = [target, tile(2, 30, 0)]
        XCTAssertEqual(MissionGeometry.exposedPoint(for: target, among: group), CGPoint(x: 15, y: 50))
        let covered = group + [tile(3, 0, 20, 30, 30)]
        XCTAssertEqual(MissionGeometry.exposedPoint(for: target, among: covered), CGPoint(x: 15, y: 75))
        XCTAssertNil(MissionGeometry.exposedPoint(for: target, among: [target, tile(2, -10, -10, 120, 120)]))
    }

    func testExposedPointRejectsCutPiecesNarrowerThanEightPoints() {
        let target = tile(1, 0, 0)
        XCTAssertNil(MissionGeometry.exposedPoint(for: target, among: [tile(2, 7, 0)]))
        XCTAssertNil(MissionGeometry.exposedPoint(for: target, among: [tile(2, 0, 7)]))
        XCTAssertEqual(MissionGeometry.exposedPoint(for: target, among: [tile(2, 8, 0)]), CGPoint(x: 4, y: 50))
    }

    func testStabilityMatchesByIDAndAllowsTwoPointsPerComponent() {
        let a = tile(1, 100, 10, 50, 50)
        let b = tile(2, 200, 10, 50, 50)
        XCTAssertFalse(MissionGeometry.stable([], []))
        XCTAssertFalse(MissionGeometry.stable([a], [a, b]))
        XCTAssertFalse(MissionGeometry.stable([a], [tile(3, 100, 10, 50, 50)]))
        XCTAssertTrue(MissionGeometry.stable([a, b], [a, b]))
        XCTAssertTrue(MissionGeometry.stable([a, b], [b, tile(1, 102, 8, 52, 48)]))
        XCTAssertFalse(MissionGeometry.stable([a, b], [a, tile(2, 250, 10, 50, 50)]))
        XCTAssertFalse(MissionGeometry.stable([a], [tile(1, 100, 10, 50, 47.9)]))
    }

    func testLandingToleranceUsesOneEighthOfShorterTargetSideCappedAt24() {
        let small = CGRect(x: 200, y: 0, width: 50, height: 50)
        XCTAssertTrue(MissionGeometry.landed(small, live: CGRect(x: 201, y: 0, width: 51, height: 50)))
        XCTAssertFalse(MissionGeometry.landed(small, live: CGRect(x: 800, y: 0, width: 850, height: 600)))
        let wide = CGRect(x: 0, y: 0, width: 300, height: 80)
        XCTAssertTrue(MissionGeometry.landed(wide, live: CGRect(x: 10, y: -10, width: 310, height: 70)))
        XCTAssertFalse(MissionGeometry.landed(wide, live: CGRect(x: 0, y: 0, width: 300, height: 90.1)))
        let large = CGRect(x: 0, y: 0, width: 600, height: 500)
        XCTAssertTrue(MissionGeometry.landed(large, live: large.offsetBy(dx: -24, dy: 24)))
        XCTAssertFalse(MissionGeometry.landed(large, live: large.offsetBy(dx: 0, dy: 24.1)))
    }
}
