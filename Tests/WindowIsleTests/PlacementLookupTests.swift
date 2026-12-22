import os
import XCTest
@testable import Pull

@MainActor
final class PlacementLookupTests: XCTestCase {
    func testSlowLookupDoesNotBlockAndCancellationSuppressesDelivery() async {
        let started = DispatchSemaphore(value: 0)
        let start = DispatchTime.now()
        let task = PlacementLookup.run(frame: { .zero }) { _ in
            started.signal()
            Thread.sleep(forTimeInterval: 0.1)
            return Thread.isMainThread
        } completion: { _ in XCTFail("Delivered after cancellation") }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        print("lookup submission ns", elapsed)
        XCTAssertEqual(started.wait(timeout: .now() + 1), .success)
        task.cancel()
        await task.value
    }

    func testClaimedPressCancelsLookupBeforeFirstMovement() async {
        let placement = Placement(Settings(defaults: nil))
        let ticket = placement.token
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        var delivered = 0
        let task = PlacementLookup.run(frame: { .zero }) { _ in
            entered.signal()
            _ = release.wait(timeout: .now() + 1)
            return true
        } completion: { _ in delivered += 1 }
        placement.exchangeLookup = task
        XCTAssertEqual(entered.wait(timeout: .now() + 1), .success)
        placement.controlPressed()
        release.signal()
        await task.value
        XCTAssertEqual(delivered, 0)
        XCTAssertNotEqual(placement.token, ticket)
        XCTAssertFalse(placement.correcting)
    }

    func testRetryRunsOffMainAndCommitsOnce() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        var results: [Int] = []
        let task = PlacementLookup.run(attempts: 3, frame: { .zero }) { _ -> Int? in
            XCTAssertFalse(Thread.isMainThread)
            let count = attempts.withLock { $0 += 1; return $0 }
            return count == 1 ? nil : count
        } completion: { results.append($0 ?? -1) }
        await task.value
        XCTAssertEqual(results, [2])
    }

    func testRetryAbandonsMovedCandidate() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        var failed = false
        let task = PlacementLookup.run(attempts: 3, frame: {
            attempts.withLock { CGRect(x: $0, y: 0, width: 300, height: 200) }
        }) { _ -> Int? in
            attempts.withLock { $0 += 1 }
            return nil
        } completion: { failed = $0 == nil }
        await task.value
        XCTAssertTrue(failed)
        XCTAssertEqual(attempts.withLock { $0 }, 1)
    }

    func testSwapProbeRetriesOnlyUnansweredIDsAndKeepsReadySiblings() async {
        let available = WindowTarget(pid: 42, number: 1)
        let delayed = WindowTarget(pid: 42, number: 2)
        let fixed = WindowTarget(pid: 42, number: 3)
        let calls = OSAllocatedUnfairLock(initialState: [Set<WindowTarget>]())
        var batches = [[WindowTarget: Bool]]()
        let task = SwapProbe.run([available, delayed, fixed]) { targets in
            let count = calls.withLock { list in list.append(targets); return list.count }
            return count == 1 ? [available: true, fixed: false] : [delayed: true]
        } deliver: { batches.append($0) }
        await task.value
        XCTAssertEqual(calls.withLock { $0 }, [[available, delayed, fixed], [delayed]])
        XCTAssertEqual(batches, [[available: true, fixed: false], [delayed: true]])
    }

    func testSwapProbeCancellationDoesNotShowLateInvitations() async {
        let target = WindowTarget(pid: 42, number: 1)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let task = SwapProbe.run([target]) { _ in
            started.signal()
            _ = release.wait(timeout: .now() + 1)
            return [target: true]
        } deliver: { _ in XCTFail("Late swap hint") }
        XCTAssertEqual(started.wait(timeout: .now() + 1), .success)
        task.cancel()
        release.signal()
        await task.value
    }

    func testTrailingFrameMustMatchRecentMotionOnTheSamePress() {
        let initial = CGRect(x: 650, y: 1444, width: 1673, height: 1043)
        let down = CGPoint(x: 1400, y: 1460)
        let earlier = CGPoint(x: 1450, y: 1410)
        let latest = CGPoint(x: 1525, y: 1350)
        let live = initial.offsetBy(dx: 50, dy: -50)
        var trail = DragTrail()
        XCTAssertFalse(live.followsDrag(from: initial, down: down, to: latest, visibleTop: nil))
        trail.note(earlier, at: 1)
        trail.note(latest, at: 1.02)
        func follows(_ frame: CGRect, at time: Double = 1.028) -> Bool {
            trail.matches(frame, from: initial, down: down, latest: latest, visibleTop: nil, at: time)
        }
        XCTAssertTrue(follows(live))
        XCTAssertFalse(follows(initial))
        XCTAssertFalse(follows(live.offsetBy(dx: 4, dy: 0)))
        XCTAssertFalse(follows(live.insetBy(dx: 1, dy: 0)))
        XCTAssertFalse(follows(live, at: 1.11))
    }

    @MainActor func testSwapKeepsSelectedWindowsWhenCovered() {
        let source = WindowTarget(pid: 1, number: 1)
        let release = CGRect(x: 200, y: 0, width: 300, height: 200)
        let hit: WindowSwap.Surface = (WindowTarget(pid: 2, number: 2), release)
        let cover: WindowSwap.Surface = (WindowTarget(pid: 2, number: 3), release)
        let moved = release.offsetBy(dx: 20, dy: 0)
        let swap = WindowSwap(source: (source, release), down: .zero, area: release, windows: [hit])
        func valid(_ surfaces: [WindowSwap.Surface]) -> Bool {
            swap.releasedSource(for: hit, in: surfaces) == release
        }
        XCTAssertTrue(valid([(source, release), hit]))
        XCTAssertFalse(valid([(source, moved), hit]))
        XCTAssertFalse(valid([(source, release), (hit.target, moved)]))
        XCTAssertTrue(valid([(source, release), cover, hit]))
        XCTAssertFalse(valid([(source, release), cover]))
        XCTAssertFalse(valid([hit]))
    }

    func testCorrectionOnlyOwnsActivationRestoreOrLastPartialWrite() {
        let original = CGRect(x: 100, y: 100, width: 500, height: 400)
        let dest = CGRect(x: 0, y: 0, width: 700, height: 600)
        let partial = CGRect(origin: dest.origin, size: original.size)
        func allowed(_ frame: CGRect) -> Bool {
            Placement.canCorrect(frame, original: original, partial: partial, dest: dest)
        }
        XCTAssertTrue(allowed(original))
        XCTAssertTrue(allowed(partial))
        XCTAssertTrue(allowed(dest))
        XCTAssertFalse(allowed(partial.offsetBy(dx: 18, dy: 0)))
    }

    func testDelayedPositionOrSizeOnlyAfterStaleRead() {
        let original = CGRect(x: 100, y: 100, width: 500, height: 400)
        let dest = CGRect(x: 710, y: 10, width: 680, height: 800)
        let positionOnly = CGRect(origin: dest.origin, size: original.size)
        let sizeOnly = CGRect(origin: original.origin, size: dest.size)
        for stale in [original, nil] {
            XCTAssertTrue(Placement.canCorrect(positionOnly, original: original, partial: stale, dest: dest))
            XCTAssertTrue(Placement.canCorrect(sizeOnly, original: original, partial: stale, dest: dest))
            XCTAssertFalse(Placement.canCorrect(
                positionOnly.offsetBy(dx: 18, dy: 0), original: original, partial: stale, dest: dest))
        }
    }

    func testRejectedSecondWindowRollsBackBothInReverseOrder() {
        let left = CGRect(x: 650, y: 1444, width: 1673, height: 1043)
        let right = CGRect(x: 1673, y: 40, width: 1654, height: 1347)
        // The dragged source moved before the group write. A minimum height
        // on the other app must restore both original display positions.
        var frames = [left.offsetBy(dx: 1000, dy: -780), right]
        var writes: [Int] = []
        let result = Placement.applyGroup([(0, left, right), (1, right, left)], read: { frames[$0] }) {
            index, requested in
            writes.append(index)
            frames[index] = requested
            if writes.count == 2 { frames[index].size.height = 1100 }
        }
        XCTAssertEqual(result, .rejected)
        XCTAssertEqual(writes, [0, 1, 1, 0])
        XCTAssertEqual(frames, [left, right])
    }
}
