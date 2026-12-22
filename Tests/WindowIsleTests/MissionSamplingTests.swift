import AppKit
import XCTest
@testable import Pull

final class MissionSamplingTests: XCTestCase {
    @MainActor
    func testExitReadsOnlyFadingIDsOnMainAndRejectsReusedNumber() async {
        let a = WindowTarget(pid: 12, number: 5)
        let b = WindowTarget(pid: 13, number: 6)
        let frame = CGRect(x: -900, y: 0, width: 400, height: 500)
        var calls = 0
        let result = OverviewHUD.exitGeometry([a, b], local: nil) { ids in
            XCTAssertTrue(Thread.isMainThread)
            calls += 1
            let numbers = (0..<CFArrayGetCount(ids)).map { UInt(bitPattern: CFArrayGetValueAtIndex(ids, $0)) }
            XCTAssertEqual(numbers.sorted(), [5, 6])
            Thread.sleep(forTimeInterval: 0.012)
            return [5, 6, 7].map { number -> NSDictionary in
                ["kCGWindowOwnerPID": 12, "kCGWindowNumber": number, "kCGWindowIsOnscreen": true,
                 "kCGWindowLayer": 0, "kCGWindowAlpha": 1, "kCGWindowBounds": frame.dictionaryRepresentation]
            } as CFArray
        }
        XCTAssertEqual(result, [a: frame])
        XCTAssertTrue(OverviewHUD.exitGeometry([], local: nil) { _ in XCTFail(); return nil }.isEmpty)
        XCTAssertEqual(calls, 1)
    }

    @MainActor
    func testWeakRetryAndVanishedShellPassDesktopShortcuts() async {
        for enabled in [true, false] {
            for signal in [MissionController.EntrySignal.childCount, .expose, .display] {
                for retrying in [true, false] {
                    let taken = OverviewActions.routeShortcut(
                        closing: false, actionable: enabled, knownVisible: signal.protectsShortcut(retrying: retrying),
                        present: false, snapshot: nil
                    ) { _ in XCTFail() }
                    XCTAssertEqual(taken, signal == .expose && retrying)
                }
            }
        }
    }

    func testTargetDescriptionRequiresVisibleMatchingOwnerAndNumber() {
        let target = WindowTarget(pid: 12, number: 5)
        let frame = CGRect(x: -900, y: 0, width: 400, height: 500)
        let row: [String: Any] = ["kCGWindowOwnerPID": NSNumber(value: 12), "kCGWindowNumber": NSNumber(value: 5),
            "kCGWindowIsOnscreen": true, "kCGWindowLayer": 0, "kCGWindowAlpha": 1,
            "kCGWindowBounds": frame.dictionaryRepresentation]
        XCTAssertEqual(target.switchFrame(in: row), frame)
        for (key, value) in ["kCGWindowOwnerPID": 13, "kCGWindowNumber": 6, "kCGWindowIsOnscreen": false,
                             "kCGWindowLayer": 2, "kCGWindowAlpha": 0] as [String: Any] {
            var changed = row
            changed[key] = value
            XCTAssertNil(target.switchFrame(in: changed))
        }
    }

    @MainActor
    func testShortcutTransitionsAndBlankSpaceWithoutPostingEvents() async {
        var probes = 0
        var reads = 0
        func present(_ value: Bool) -> Bool { probes += 1; return value }
        func read() -> OverviewSnapshot? { reads += 1; return nil }
        func route(_ closing: Bool, _ enabled: Bool, _ known: Bool, _ visible: Bool) -> Bool {
            OverviewActions.routeShortcut(closing: closing, actionable: enabled, knownVisible: known,
                present: present(visible), snapshot: read()) { _ in XCTFail() }
        }
        XCTAssertTrue(route(true, true, false, false))
        XCTAssertTrue(route(false, false, true, false))
        XCTAssertEqual(probes, 0)
        XCTAssertTrue(route(false, false, false, true))
        XCTAssertFalse(route(false, false, false, false))
        XCTAssertEqual(probes, 2)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(route(false, true, true, false))
        XCTAssertFalse(route(false, true, false, false))
        XCTAssertEqual(reads, 2)
        let empty = OverviewSnapshot(process: 1, root: AXUIElementCreateApplication(getpid()), items: [])
        XCTAssertTrue(OverviewActions.routeShortcut(
            closing: false, actionable: true, knownVisible: false,
            present: present(false), snapshot: empty
        ) { _ in XCTFail("empty display must consume without targeting a window") })
        XCTAssertEqual(probes, 2)
    }
}
