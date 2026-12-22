import XCTest
@testable import Pull

private final class SlowSnapWindow: SnapWindow, @unchecked Sendable {
    func ownsSnap(_ target: WindowTarget) -> Bool { true }
    var stale: CGRect?
    var presentations: [CGRect] = []
    var rollbackFrame: CGRect? { presentations.isEmpty ? bounds : presentations.removeFirst() }
    var delayFirstRead = false
    func withImmediateFrameChanges(_ change: () -> Void) {
        let old = bounds
        change()
        if delayFirstRead { stale = old; delayFirstRead = false }
    }
    var bounds = CGRect(x: 200, y: 200, width: 400, height: 300)
    var frame: CGRect? { defer { stale = nil }; return stale ?? bounds }
    var delay = 0.008
    var writes = 0
    var sizes: [CGSize] = []
    var origins: [CGPoint] = []
    var onSize: (() -> Void)?
    func setSize(_ size: CGSize) {
        writes += 1
        Thread.sleep(forTimeInterval: delay)
        sizes.append(size)
        bounds.size = size
        onSize?()
    }
    func setPosition(_ position: CGPoint) {
        writes += 1
        Thread.sleep(forTimeInterval: delay)
        origins.append(position)
        bounds.origin = position
    }
}

@MainActor
final class SnapWriteTests: XCTestCase {
    let dest = CGRect(x: 0, y: 0, width: 800, height: 600)

    func testDropAndSoloSubmitOnlyFinalGeometry() async {
        let target = WindowTarget(pid: 42, number: 3)
        let window = SlowSnapWindow()
        window.delay = 0
        let start = window.bounds
        for (goal, menu) in [(dest, false), (start, true), (dest, true)] {
            let before = window.bounds
            let writer = SnapWriter(window, target: target, start: before, rollback: menu ? before : nil)
            var results = [CGRect?]()
            writer.enqueue(goal, expires: nil) { results.append($0) }
            await drain()
            XCTAssertEqual(results, [goal])
        }
        XCTAssertEqual(window.sizes, [dest.size, start.size, dest.size])
        XCTAssertEqual(window.origins, [dest.origin, start.origin, dest.origin])
    }

    func testCommandDoesNotRestoreOverExternalMove() async {
        let window = SlowSnapWindow()
        window.delay = 0
        let start = window.bounds
        let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: start, rollback: start)
        window.bounds.origin.x += 1
        var rejected = false
        writer.enqueue(dest, expires: nil) { rejected = $0 == nil }
        await drain()
        XCTAssertTrue(rejected)
        XCTAssertEqual(window.writes, 0)
        XCTAssertEqual(window.bounds, start.offsetBy(dx: 1, dy: 0))
    }

    func testDropCanReconcileEitherStaleSourceButNotAThirdPosition() async {
        for mode in ["AX", "CG", "moved"] {
            let window = SlowSnapWindow()
            window.delay = 0
            let start = window.bounds
            let old = start.offsetBy(dx: 35, dy: 0)
            if mode == "AX" { window.stale = old }
            if mode == "CG" { window.presentations = [old, start] }
            let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3),
                                    start: mode == "AX" ? start : old, drop: true)
            var results = [CGRect?]()
            writer.enqueue(dest, expires: nil) { results.append($0) }
            await drain()
            XCTAssertEqual(results, [mode == "moved" ? nil : dest])
            XCTAssertEqual(window.bounds, mode == "moved" ? start : dest)
        }
    }

    func testSlowSnap() async {
        let window = SlowSnapWindow()
        let start = window.bounds
        let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: start)
        let began = DispatchTime.now()
        var costs = [Double]()
        for (i, t) in SnapMotion.steps.enumerated() {
            let deadline = began + Double(i) * SnapMotion.interval
            let now = DispatchTime.now()
            if now < deadline { try? await Task.sleep(nanoseconds: deadline.uptimeNanoseconds - now.uptimeNanoseconds) }
            if t < 1 && DispatchTime.now() >= deadline + SnapMotion.interval { continue }
            let rect = CGRect(x: start.minX * (1-t), y: start.minY * (1-t),
                              width: 400 + 400*t, height: 300 + 300*t)
            let entry = DispatchTime.now()
            writer.enqueue(rect, expires: t == 1 ? nil : deadline + SnapMotion.interval) { _ in }
            costs.append(Double(DispatchTime.now().uptimeNanoseconds - entry.uptimeNanoseconds) / 1e6)
        }
        await withCheckedContinuation { continuation in
            AXFrameApplier.afterUpdates { continuation.resume() }
        }
        print("main ms", costs, "writes", window.writes, "elapsed ms", Double(DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1e6)
        XCTAssertEqual(window.bounds, dest)
        XCTAssertLessThan(costs.max()!, 8.33)
    }

    private func drain() async {
        await withCheckedContinuation { continuation in
            AXFrameApplier.afterUpdates { continuation.resume() }
        }
    }

    func testCancellationBetweenWritesAlsoDiscardsQueuedFinal() async {
        let window = SlowSnapWindow()
        let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: window.bounds)
        window.onSize = { [weak writer] in writer?.stop() }
        writer.enqueue(dest, expires: .distantFuture) { _ in XCTFail("cancelled step") }
        writer.enqueue(dest, expires: nil) { _ in XCTFail("cancelled final") }
        await drain()
        XCTAssertEqual(window.writes, 1)
        XCTAssertEqual(window.bounds.origin, CGPoint(x: 200, y: 200))
    }

    func testRegrabKeepsAcceptedFrameAndStopsLaterWrites() async {
        let window = SlowSnapWindow()
        window.delay = 0
        let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: window.bounds)
        let accepted = dest.offsetBy(dx: 80, dy: 60)
        writer.enqueue(accepted, expires: .distantFuture) { _ in XCTFail("intermediate") }
        await drain()
        writer.stop()
        XCTAssertEqual(writer.last, accepted)
        writer.enqueue(dest, expires: nil) { _ in XCTFail("old release") }
        await drain()
        XCTAssertEqual(window.bounds, accepted)
        XCTAssertEqual(window.writes, 2)
    }

    func testExternalMoveBetweenStepsInvalidatesSettlement() async {
        let window = SlowSnapWindow()
        window.delay = 0
        let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: window.bounds)
        writer.enqueue(dest, expires: .now()) { _ in XCTFail("expired") }
        writer.enqueue(dest, expires: .distantFuture) { _ in XCTFail("intermediate") }
        await drain()
        let moved = dest.offsetBy(dx: 20, dy: 0)
        window.bounds = moved
        var failed = false
        writer.enqueue(dest, expires: nil) { failed = $0 == nil }
        await drain()
        XCTAssertTrue(failed)
        XCTAssertNil(writer.last)
        XCTAssertEqual(window.bounds, moved)
        XCTAssertEqual(window.writes, 2)
    }

    func testRegrabDuringSlowFirstSetterCancelsPositionAndQueuedFinal() async {
        let window = SlowSnapWindow()
        let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: window.bounds)
        let entered = DispatchSemaphore(value: 0)
        window.onSize = {
            entered.signal()
            Thread.sleep(forTimeInterval: 0.06)
        }
        writer.enqueue(dest, expires: .distantFuture) { _ in XCTFail("interrupted step") }
        writer.enqueue(dest, expires: nil) { _ in XCTFail("old release") }
        XCTAssertEqual(entered.wait(timeout: .now() + 1), .success)
        let began = DispatchTime.now()
        writer.stop()
        let stopMS = Double(DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1e6
        print("stop ms", stopMS)
        XCTAssertLessThan(stopMS, 8.33)
        await drain()
        XCTAssertEqual(writer.last, window.bounds)
        XCTAssertEqual(window.writes, 1)
        XCTAssertEqual(window.bounds.origin, CGPoint(x: 200, y: 200))
    }

    func testOneOldReadOnlyAllowsExactDelayedStep() async {
        for offset in [0.0, 1.0] {
            let window = SlowSnapWindow()
            window.delay = 0
            window.delayFirstRead = true
            let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: window.bounds)
            let first = CGRect(x: 176, y: 176, width: 448, height: 336)
            writer.enqueue(first, expires: .distantFuture) { _ in XCTFail("intermediate") }
            await drain()
            window.bounds.origin.x += offset
            writer.enqueue(dest, expires: nil) { result in
                XCTAssertEqual(result, offset == 0 ? self.dest : nil)
            }
            await drain()
            XCTAssertEqual(window.bounds, offset == 0 ? dest : first.offsetBy(dx: offset, dy: 0))
        }
    }

    func testCtrlTimeoutCannotResumeOldAnimation() async {
        let window = SlowSnapWindow()
        let writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: window.bounds)
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        window.onSize = {
            entered.signal()
            _ = resume.wait(timeout: .now() + 1)
        }
        writer.enqueue(dest, expires: .distantFuture) { _ in XCTFail("intermediate") }
        XCTAssertEqual(entered.wait(timeout: .now() + 1), .success)
        writer.stop()
        var timeout = false
        _ = AXFrameApplier.begin(at: .zero, displays: [], locate: { _, _ in nil }, onTimeout: { timeout = true })
        resume.signal()
        writer.enqueue(dest, expires: nil) { _ in XCTFail("cancelled final") }
        await drain()
        XCTAssertTrue(timeout)
        XCTAssertEqual(window.writes, 1)
    }

    func testClickCompletesOnlyStillOwnedFrame() async {
        let target = WindowTarget(pid: 42, number: 3)
        for offset in [0.0, 1.0] {
            let window = SlowSnapWindow()
            window.delay = 0
            let start = window.bounds
            let writer = SnapWriter(window, target: target, start: start)
            let first = CGRect(x: 176, y: 176, width: 448, height: 336)
            writer.enqueue(first, expires: .distantFuture) { _ in XCTFail("intermediate") }
            await drain()
            writer.stop()
            window.bounds.origin.x += offset
            let click = SnapWriter(continuing: writer)
            click.enqueue(dest, expires: nil) { _ in }
            await drain()
            XCTAssertEqual(window.bounds, offset == 0 ? dest : first.offsetBy(dx: offset, dy: 0))
        }
    }

    func testMissAwayFromSourceFinishesButPossibleRegrabDoesNot() async {
        let target = WindowTarget(pid: 42, number: 3)
        for firstWrite in [false, true] {
            for outside in [false, true] {
                let window = SlowSnapWindow()
                window.delay = 0
                let start = window.bounds
                let writer = SnapWriter(window, target: target, start: start)
                let first = CGRect(x: 176, y: 176, width: 448, height: 336)
                if firstWrite {
                    writer.enqueue(first, expires: .distantFuture) { _ in XCTFail("intermediate") }
                    await drain()
                }
                writer.stop()
                let next = SnapWriter(continuing: writer)
                let point = outside ? CGPoint(x: 1000, y: 300) : start.center
                next.enqueue(dest, expires: nil, missAt: point) { _ in }
                await drain()
                XCTAssertEqual(window.bounds, outside ? dest : (firstWrite ? first : start))
            }
        }
    }

    func testRepeatedClicksWhileContinuationIsQueued() async {
        for offset in [0.0, 1.0] {
            let window = SlowSnapWindow()
            window.delay = 0
            var writer = SnapWriter(window, target: WindowTarget(pid: 42, number: 3), start: window.bounds)
            let first = CGRect(x: 176, y: 176, width: 448, height: 336)
            writer.enqueue(first, expires: .distantFuture) { _ in XCTFail("intermediate") }
            await drain()
            let gate = DispatchSemaphore(value: 0)
            AXFrameApplier.queue.async { _ = gate.wait(timeout: .now() + 1) }
            var results: [CGRect?] = []
            for _ in 0..<10 {
                writer.stop()
                writer = SnapWriter(continuing: writer)
                XCTAssertEqual(writer.last, first)
                writer.enqueue(dest, expires: nil) { results.append($0) }
            }
            window.bounds.origin.x += offset
            gate.signal()
            await drain()
            XCTAssertEqual(results, [offset == 0 ? dest : nil])
            XCTAssertEqual(window.bounds, offset == 0 ? dest : first.offsetBy(dx: offset, dy: 0))
            XCTAssertEqual(window.writes, offset == 0 ? 4 : 2)
        }
    }
}
