import XCTest

@testable import Pull

final class WindowShakeTests: XCTestCase {
    private func shakes(_ xs: [CGFloat], step: Double = 0.1, slope: CGFloat = 0) -> Bool {
        var shake = WindowShake()
        return xs.enumerated().contains { i, x in
            shake.observe(CGPoint(x: x, y: x * slope), at: Double(i) * step)
        }
    }

    func testLightShakeDuringMove() {
        XCTAssertTrue(shakes([0, 16, -10, 4], step: 0.15, slope: 0.5))
        XCTAssertTrue(shakes([0, 500, 480, 516, 500]))
        XCTAssertTrue(shakes([0, -10, -18, -16, -20, -5, 10, 8, 12, 5, -3], step: 0.02))
        // Approximate title-bar and center-drag reversals at 60 fps.
        XCTAssertTrue(shakes([0, -160, -59, -233], step: 0.11))
        XCTAssertTrue(shakes([0, 90, 17, 186], step: 0.10))
        XCTAssertTrue(shakes([0, -270, 170, -210], step: 0.10))
        let point = CGPoint(x: 510, y: 300)
        let island = Island.near(point, in: CGRect(x: 0, y: 0, width: 1200, height: 800))
        XCTAssertEqual(island.frame.maxY, point.y - 36)
        XCTAssertEqual(island.frame.midX, point.x)
        var hover = Hover()
        hover.update(point, island)
        XCTAssertTrue(hover.expanded)
        XCTAssertNil(hover.tile)
        for dx in [-490, 505, -200] {
            hover.update(CGPoint(x: point.x + CGFloat(dx), y: point.y - 62), island)
            XCTAssertTrue(hover.expanded)
            XCTAssertNil(hover.tile)
        }
        XCTAssertFalse(island.retains(CGPoint(x: 510, y: 500)))
        let cell = island.cells[0]
        hover.update(CGPoint(x: island.frame.minX + cell.rect.midX * island.scale,
                             y: island.frame.minY + cell.rect.midY * island.scale), island)
        XCTAssertEqual(hover.tile, cell.tile)
    }

    func testIslandSelectionKeepsDragGridUntilEdgePreview() {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let island = Island.near(area.center, in: area, favorites: 1)
        var hover = Hover()
        hover.update(area.center, island)
        XCTAssertTrue(hover.expanded)
        XCTAssertFalse(hover.previewsEdge)
        for box in [island.shelf[0], island.cells[0].rect] {
            hover.update(CGPoint(x: island.frame.minX + box.midX, y: island.frame.minY + box.midY), island)
            XCTAssertTrue(hover.expanded)
            XCTAssertFalse(hover.previewsEdge)
        }
        XCTAssertEqual(hover.tile, .left)
        let screen = Island(screen: area)
        hover.update(CGPoint(x: 1, y: area.midY), screen)
        XCTAssertEqual(hover.tile, .left)
        XCTAssertTrue(hover.previewsEdge)
        hover.update(area.center, screen)
        XCTAssertFalse(hover.previewsEdge)
    }

    func testShelfFitsAboveOrFallsBackBelow() {
        let area = CGRect(x: -1440, y: 80, width: 1440, height: 840)
        let point = CGPoint(x: -720, y: 300)
        XCTAssertLessThan(Island.near(point, in: area).frame.maxY, point.y)
        let below = Island.near(point, in: area, favorites: 3)
        XCTAssertEqual(below.frame.minY, point.y + 36)
        let above = Island.near(area.center, in: area, favorites: 3)
        XCTAssertEqual(above.frame.maxY, area.midY - 36)
        for island in [above, below] {
            XCTAssertTrue(area.contains(island.frame))
            let saved = island.shelf[1]
            let target = CGPoint(x: island.frame.midX, y: island.frame.minY + saved.midY)
            XCTAssertEqual(island.favorite(at: target), 1)
            XCTAssertNil(island.index(at: target))
        }
    }

    func testWideReversalsOnExternalDisplay() {
        // Relative pointer samples from the 60 Hz recording, in display points.
        for path in [
            [(0, 0, 0), (7, 765, 35), (13, 138, 30), (17, 458, 65)],
            [(0, 0, 0), (12, -360, 5), (26, 10, 18), (33, -120, 13)],
            // Uneven synthetic strokes: a slow start and a quick return.
            [(0, 0, 0), (18, 320, 40), (26, -156, 12), (31, -32, 21)]
        ] {
            var shake = WindowShake()
            for (frame, x, y) in path {
                let opened = shake.observe(CGPoint(x: x, y: y), at: Double(frame) / 60)
                XCTAssertEqual(opened, frame == path.last?.0)
            }
        }
        XCTAssertTrue(shakes([0, 700, 0, 700]))
        let island = Island.near(CGPoint(x: 960, y: 350), in: CGRect(x: 0, y: 30, width: 2560, height: 1380))
        XCTAssertTrue(island.retains(CGPoint(x: 593, y: 275)))
        XCTAssertFalse(island.retains(CGPoint(x: 960, y: 500)))
    }

    func testRejectsUnrelatedMotion() {
        XCTAssertFalse(shakes([0, 26, 0, 4]))
        XCTAssertFalse(shakes([0, 4, -5, 6, -6, 4, -3]))
        XCTAssertFalse(shakes([0, 20, -20, 0], step: 0.19))
        XCTAssertFalse(shakes([0, 20, -20, 0], slope: 1))
        XCTAssertFalse(shakes([0, 380, 0, 32]))
        XCTAssertFalse(shakes([0, 250, 10, 200], step: 0.18))
        XCTAssertFalse(shakes([0, 800, 740, 790]))
        XCTAssertFalse(shakes([0, 700, 0, 70]))
        XCTAssertFalse(shakes([0, 700, 0, 700], step: 0.32))
        XCTAssertFalse(shakes([0, 1750, 0, 1750]))
        XCTAssertFalse(shakes([0, 110, 0, 20]))
        var shake = WindowShake()
        for x in [0, 20, -20] { _ = shake.observe(CGPoint(x: x, y: 0), at: 0) }
        shake.reset()
        XCTAssertFalse(shake.observe(.zero, at: 0.1))
    }
}
