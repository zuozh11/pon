import XCTest

@testable import Pull

final class SmartFillTests: XCTestCase {
    func testUnequalNeighborsOnSecondaryDisplay() {
        let area = CGRect(x: -1600, y: -120, width: 1600, height: 1000)
        let left = CGRect(x: -1590, y: -110, width: 990, height: 980)
        let upper = CGRect(x: -590, y: -110, width: 580, height: 380)
        let lower = CGRect(x: -590, y: 280, width: 580, height: 590)
        XCTAssertEqual(Tile.right.smartFill(in: area, gap: 10, neighbors: [left]), upper.union(lower))
        XCTAssertEqual(Tile.tr.smartFill(in: area, gap: 10, neighbors: [left]),
            CGRect(x: -590, y: -110, width: 580, height: 485))
        XCTAssertEqual(Tile.br.smartFill(in: area, gap: 10, neighbors: [upper, left]), lower)
        XCTAssertEqual(Tile.tr.smartFill(in: area, gap: 10, neighbors: [left, lower]), upper)
        XCTAssertEqual(Tile.br.smartFill(in: area, gap: 10, neighbors: [upper]),
            CGRect(x: -795, y: 280, width: 785, height: 590))
        let row = CGRect(x: -1584, y: -104, width: 1568, height: 400)
        XCTAssertEqual(Tile.bottom.smartFill(in: area, gap: 16, neighbors: [row]),
            CGRect(x: -1584, y: 312, width: 1568, height: 552))
    }

    func testAmbiguousOrExplicitLayoutsKeepPreset() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let left = CGRect(x: 10, y: 10, width: 610, height: 780)
        for tile in [Tile.full, .first, .middle, .last, .leading, .trailing] {
            XCTAssertNil(tile.smartFill(in: area, gap: 10, neighbors: [left]))
        }
        for frame in [left.offsetBy(dx: 80, dy: 0), left.insetBy(dx: 0, dy: 50), area] {
            XCTAssertNil(Tile.right.smartFill(in: area, gap: 10, neighbors: [frame]))
        }
    }
}
