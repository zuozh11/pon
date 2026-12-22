import XCTest

@testable import Pull

final class PonContactTests: XCTestCase {
    @MainActor
    func testTGapChoosesOneExposedSegment() throws {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let windows: [WindowSwap.Surface] = [
            (WindowTarget(pid: 11, number: 1), CGRect(x: 10, y: 10, width: 480, height: 780)),
            (WindowTarget(pid: 22, number: 2), CGRect(x: 500, y: 10, width: 490, height: 385)),
            (WindowTarget(pid: 33, number: 3), CGRect(x: 500, y: 405, width: 490, height: 385))
        ]
        let split = try XCTUnwrap(VisibleSplit.liveAll(
            for: 0, windows: windows, screen: screen, options: Preferences()).first)
        XCTAssertEqual(split.targets.count, 3)
        for row in [1, 2] {
            let joined = try XCTUnwrap(VisibleSplit.liveAll(
                for: row, windows: windows, screen: screen, options: Preferences())
                .first { $0.seam.vertical })
            XCTAssertEqual(joined.hintCenter.y, 400)
            let local = joined.approachPair(for: windows[row].target)
            XCTAssertEqual(local.targets, [windows[0].target, windows[row].target])
            XCTAssertEqual(local.hintCenter.y, windows[row].frame.midY)
            XCTAssertEqual(local.hintCenter.x + local.seam.gap / 2, windows[row].frame.minX)
            XCTAssertTrue(SeamArrival.continuous(.init(local), .init(split)))
        }
    }
}
