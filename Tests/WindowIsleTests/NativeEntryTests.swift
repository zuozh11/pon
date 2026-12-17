import ApplicationServices
import XCTest

@testable import Pull

final class NativeEntryTests: XCTestCase {
    @MainActor
    func testLateDisplayAndRapidReentry() async {
        for readyAt in [3, 1] {
            var probes = 0
            let timer = MissionController.nativeRetries {
                probes += 1
                return probes < readyAt
            }
            XCTAssertEqual(timer.timeInterval, 0.03, accuracy: 0.001)
            for _ in 1...12 { timer.fire() }
            XCTAssertEqual(probes, readyAt)
            XCTAssertFalse(timer.isValid)
        }
    }

    @MainActor
    func testClosedOrCancelledStopsProbing() async {
        var probes = 0
        let timer = MissionController.nativeRetries { probes += 1; return true }
        for _ in 1...12 { timer.fire() }
        XCTAssertEqual(probes, 10)
        let cancelled = MissionController.nativeRetries { XCTFail(); return true }
        cancelled.invalidate()
        cancelled.fire()
    }

    @MainActor
    func testEmptyDisplayCannotMaskPopulatedOwner() async {
        let root = AXUIElementCreateApplication(getpid())
        let empty = OverviewSnapshot(process: 1, root: root, items: [])
        let item = OverviewItem(element: root, target: WindowTarget(pid: 3, number: 4),
                                frame: .zero, live: .zero, display: 1)
        let dock = OverviewSnapshot(process: 2, root: root, items: [item])
        for _ in 0..<25 {
            XCTAssertEqual(OverviewSnapshot.nativeFrame(empty) { dock }?.process, 2)
        }
        XCTAssertEqual(OverviewSnapshot.nativeFrame(empty) { nil }?.process, 1)
        XCTAssertNil(OverviewSnapshot.nativeFrame(nil) { nil })
        XCTAssertEqual(OverviewSnapshot.nativeFrame(dock) { XCTFail(); return nil }?.process, 2)
    }
}
