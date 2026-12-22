import XCTest

@testable import Pull

final class SeamArrivalTests: XCTestCase {
    @MainActor
    private func pair(vertical: Bool, gap: CGFloat = 10) throws -> VisibleSplit {
        let first = CGRect(x: 0, y: 0, width: 420, height: 420)
        let second = first.offsetBy(dx: vertical ? 420 + gap : 0, dy: vertical ? 0 : 420 + gap)
        let seam = try XCTUnwrap(SplitSeam(first, second, previewLimit: PonApproach.range))
        return VisibleSplit(
            seam: seam, targets: [WindowTarget(pid: 11, number: 1), WindowTarget(pid: 22, number: 2)],
            region: seam.strip)
    }

    func testEntryReplacesOnlyOneUninterruptedReadAndRequiresTheExactWindow() throws {
        var clock = NativeHintClock()
        clock.move(to: CGPoint(x: 1, y: 0))
        clock.move(to: CGPoint(x: 5, y: 0))
        XCTAssertFalse(clock.sampleEntry(entering: true))
        clock.move(to: CGPoint(x: 1, y: 0))
        XCTAssertFalse(clock.sampleEntry(entering: true))
        XCTAssertFalse(clock.sampleEntry(entering: false))
        XCTAssertFalse(clock.sampleEntry(entering: true))
        XCTAssertTrue(clock.sampleEntry(entering: true))
        XCTAssertFalse(clock.sampleEntry(entering: true))
        XCTAssertFalse(clock.sampleEntry(entering: false))
        XCTAssertFalse(clock.sampleEntry(entering: true))

        let source = WindowTarget(pid: 123, number: 45)
        let frame = CGRect(x: 420, y: 30, width: 400, height: 500)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [(source, frame.offsetBy(dx: 40, dy: 0))]))
        var row: [String: Any] = ["kCGWindowOwnerPID": NSNumber(value: source.pid), "kCGWindowNumber": NSNumber(value: source.number),
            "kCGWindowLayer": 0, "kCGWindowIsOnscreen": true, "kCGWindowBounds": frame.dictionaryRepresentation]
        XCTAssertEqual(snapshot.entryFrame { ids in
            XCTAssertEqual(CFArrayGetCount(ids), 1)
            XCTAssertEqual(CFArrayGetValueAtIndex(ids, 0), UnsafeRawPointer(bitPattern: 45))
            return [row] as CFArray
        }, frame)
        XCTAssertNil(snapshot.entryFrame { _ in nil })
        XCTAssertNil(snapshot.entryFrame { _ in [row, row] as CFArray })
        row["kCGWindowOwnerPID"] = 124
        XCTAssertNil(snapshot.entryFrame { _ in [row] as CFArray })
    }

    @MainActor
    func testFirstMeasuredSampleAtThresholdFiresBeforeFastPassOrRelease() throws {
        for vertical in [true, false] {
            let first = try pair(vertical: vertical, gap: SplitSeam.maximumGap(10))
            let previous = first.seam.second.offsetBy(dx: vertical ? 6 : 0, dy: vertical ? 0 : 6)
            let source = first.targets[1]
            let snapshot = try XCTUnwrap(NativeHintSnapshot(
                source: source, in: [(first.targets[0], first.seam.first), (source, previous)]))
            XCTAssertTrue(snapshot.entersRange(from: previous, press: previous.center,
                                               point: first.seam.second.center, spacing: 10))
            XCTAssertFalse(snapshot.entersRange(from: previous, press: previous.center,
                                                point: previous.center, spacing: 10))
            var arrival = SeamArrival(original: nil)
            XCTAssertEqual(arrival.update(first, measured: false, now: 0), .hide)
            XCTAssertEqual(arrival.update(first, measured: true, now: 0.001), .celebrate)
            XCTAssertEqual(arrival.update(try pair(vertical: vertical, gap: 0), measured: true, now: 0.009), .show)
            XCTAssertEqual(arrival.update(nil, measured: true, now: 0.017), .hide)
        }
    }

    @MainActor
    func testOldOrReversedReadCannotConsumeFirstContact() throws {
        let split = try pair(vertical: true, gap: 0)
        var arrival = SeamArrival(original: nil)
        XCTAssertEqual(arrival.observe(split, use: .evidence, now: 0), .wait)
        XCTAssertEqual(arrival.observe(split, use: .evidence, now: 0.04), .wait)
        XCTAssertEqual(arrival.update(split, measured: false), .hide)
        XCTAssertEqual(arrival.update(split, measured: true, now: 0.05), .celebrate)
        XCTAssertEqual(arrival.observe(nil, use: .evidence, now: 0.06), .wait)
        XCTAssertEqual(arrival.update(split, measured: true, now: 0.16), .show)
        XCTAssertEqual(arrival.observe(nil, use: .anchor, now: 0.17), .hide)
        XCTAssertEqual(arrival.update(split, measured: true, now: 0.25), .celebrate)
    }

    @MainActor
    func testNewStableSeamPlaysOnceAcrossMotionAndRelease() throws {
        for vertical in [false, true] {
            let split = try pair(vertical: vertical)
            var arrival = SeamArrival(original: nil)
            XCTAssertEqual(arrival.update(split, measured: false), .hide)
            XCTAssertEqual(arrival.update(split, measured: true), .celebrate)
            XCTAssertEqual(arrival.update(split, measured: true), .show)
            XCTAssertEqual(arrival.update(try pair(vertical: vertical, gap: 13), measured: true), .show)
            XCTAssertEqual(arrival.update(split, measured: true), .show)
            var existing = SeamArrival(original: split)
            XCTAssertEqual(existing.update(split, measured: true), .show)
            XCTAssertEqual(existing.update(split, measured: true), .show)
        }
        let peak = PonMotion(elapsed: 0.08)
        XCTAssertEqual(peak.smoke.count, 20)
        XCTAssertGreaterThan(peak.dotOpacity, 0.75)
        let grip = PonMotion(elapsed: PonMotion.duration)
        XCTAssertTrue(grip.smoke.isEmpty)
        XCTAssertEqual(grip.accent, 0)
        XCTAssertEqual(grip.dotOpacity, 0)
        XCTAssertEqual(grip.bar, CGRect(x: -2.5, y: -25, width: 5, height: 50))
    }

    @MainActor
    func testFirstSampleAlreadyApartAndSamePairCanRejoinMoreThanOnce() throws {
        for vertical in [true, false] {
            let split = try pair(vertical: vertical)
            var arrival = SeamArrival(original: split)
            XCTAssertEqual(arrival.update(nil, measured: true, now: 0), .hide)
            XCTAssertEqual(arrival.update(split, measured: true, now: 0.12), .celebrate)
            XCTAssertEqual(arrival.update(split, measured: true, now: 0.23), .show)

            // The first projected separation requests one async measurement.
            XCTAssertEqual(arrival.update(nil, measured: false, now: 0.30), .verify)
            XCTAssertEqual(arrival.update(nil, measured: true, now: 0.31), .hide)
            XCTAssertEqual(arrival.update(nil, measured: false, now: 0.34), .hide)
            XCTAssertEqual(arrival.update(split, measured: false, now: 0.40), .hide)
            XCTAssertEqual(arrival.update(split, measured: true, now: 0.42), .celebrate)
            XCTAssertEqual(arrival.update(nil, measured: true, now: 0.58), .hide)
            XCTAssertEqual(arrival.update(split, measured: true, now: 0.72), .celebrate)
        }
    }

    @MainActor
    func testBriefJitterAndSingleEstimateDoNotRearmAPlayedContact() throws {
        let split = try pair(vertical: true)
        var arrival = SeamArrival(original: nil)
        XCTAssertEqual(arrival.update(split, measured: true, now: 0), .celebrate)
        XCTAssertEqual(arrival.update(nil, measured: true, now: 0.20), .hide)
        XCTAssertEqual(arrival.update(split, measured: true, now: 0.23), .show)
        XCTAssertEqual(arrival.update(nil, measured: false, now: 0.30), .verify)
        XCTAssertEqual(arrival.update(split, measured: true, now: 0.50), .show)
    }

    @MainActor
    func testFlushEdgesRemainGrabbableWithoutOpeningAGapOrIncludingOverlaps() throws {
        let screen = CGRect(x: 0, y: 0, width: 1300, height: 1300)
        for vertical in [true, false] {
            let flush = try pair(vertical: vertical, gap: 0)
            var windows: [WindowSwap.Surface] = Array(zip(flush.targets, flush.seam.frames))
            func visible() -> VisibleSplit? {
                VisibleSplit.live(for: 1, windows: windows, screen: screen, options: Preferences())
            }
            let hit = try XCTUnwrap(visible())
            XCTAssertEqual(hit.seam.gap, 0)
            XCTAssertEqual(hit.seam.position, 420)
            XCTAssertEqual(hit.seam.length(hit.panelFrame), 5)
            XCTAssertNotNil(hit.hoverHandle(at: hit.hintCenter))
            XCTAssertEqual(hit.seam.moved(by: 60).gap, 0)
            let outside = CGPoint(x: hit.hintCenter.x + (vertical ? 1 : 0), y: hit.hintCenter.y + (vertical ? 0 : 1))
            XCTAssertNil(VisibleSplit.at(outside, windows: windows, screen: screen, options: Preferences()))
            windows[1].frame = windows[1].frame.offsetBy(dx: vertical ? -1 : 0, dy: vertical ? 0 : -1)
            XCTAssertNil(visible())
        }
    }

    @MainActor
    func testMeasuredContactSurvivesPointerDriftAndRebasesTheNextMove() throws {
        let split = try pair(vertical: true, gap: 0)
        let start = split.seam.second.offsetBy(dx: 100, dy: 0)
        let windows: [WindowSwap.Surface] = [(split.targets[0], split.seam.first), (split.targets[1], start)]
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: split.targets[1], in: windows))
        let press = CGPoint(x: 800, y: 25)
        let aligned = CGPoint(x: 680, y: 25)
        let last = CGPoint(x: 655, y: 25)
        let source = split.targets[1]
        XCTAssertTrue(split.holdsFlushEdge(of: source, since: aligned, from: last, to: CGPoint(x: 647, y: 25)))
        for point in [CGPoint(x: 660, y: 25), CGPoint(x: 650, y: 36), CGPoint(x: 620, y: 25)] {
            XCTAssertFalse(split.holdsFlushEdge(of: source, since: aligned, from: last, to: point))
        }
        let lifted = snapshot.preview(
            from: press, to: CGPoint(x: 720, y: 25), measured: (aligned, split.seam.second))
        XCTAssertEqual(lifted[1].frame, split.seam.second.offsetBy(dx: 40, dy: 0))
        var arrival = SeamArrival(original: nil)
        XCTAssertEqual(arrival.update(split, measured: true), .celebrate)
        XCTAssertEqual(arrival.update(try pair(vertical: true, gap: 2), measured: false), .wait)
        XCTAssertEqual(arrival.update(try pair(vertical: true, gap: 1), measured: true), .show)
        XCTAssertEqual(arrival.update(split, measured: true), .show)
    }

    @MainActor
    func testHeldFlushEdgeDoesNotFlashOrReplayOnRepeatedEstimatedOverlaps() throws {
        for vertical in [true, false] {
            var arrival = SeamArrival(original: nil)
            let near = try pair(vertical: vertical, gap: 20)
            let flush = try pair(vertical: vertical, gap: 0)
            XCTAssertEqual(arrival.update(near, measured: true, now: 0), .celebrate)
            XCTAssertEqual(arrival.update(flush, measured: true, now: 0.2), .show)
            for cycle in 1...3 {
                let t = Double(cycle) * 0.5
                XCTAssertEqual(arrival.update(nil, measured: false, now: t), .verify)
                for frame in 1...8 {
                    XCTAssertEqual(arrival.update(nil, measured: false, now: t + Double(frame) / 30), .wait)
                }
                XCTAssertEqual(arrival.update(flush, measured: true, now: t + 0.30), .show)
                XCTAssertEqual(arrival.update(flush, measured: false, now: t + 0.32), .wait)
            }
            XCTAssertEqual(arrival.update(nil, measured: true, now: 2), .hide)
            XCTAssertEqual(arrival.update(flush, measured: true, now: 2.2), .celebrate)
        }
    }

    @MainActor
    func testApproachIsOnlyVisualUntilTheRealSeamIsInRange() throws {
        let screen = CGRect(x: 0, y: 0, width: 1300, height: 1300)
        for vertical in [true, false] {
            let anchor = CGRect(x: 0, y: 0, width: 420, height: 420)
            let windows: [WindowSwap.Surface] = [
                (WindowTarget(pid: 17, number: 21), anchor),
                (WindowTarget(pid: 18, number: 22), anchor.offsetBy(dx: vertical ? 480 : 0, dy: vertical ? 0 : 480)),
            ]
            let snapshot = try XCTUnwrap(NativeHintSnapshot(source: windows[1].target, in: windows))
            let near = try XCTUnwrap(VisibleSplit.live(
                for: 1, windows: windows, screen: screen, options: Preferences(), includeApproach: true))
            XCTAssertEqual(near.seam.gap, 60)
            XCTAssertEqual(near.seam.vertical, vertical)
            XCTAssertNil(VisibleSplit.at(near.hintCenter, windows: windows, screen: screen, options: Preferences()))
            XCTAssertNil(VisibleSplit.live(for: 1, windows: windows, screen: screen, options: Preferences()))
            let outside = snapshot.updating(windows[1].frame.offsetBy(dx: vertical ? 41 : 0, dy: vertical ? 0 : 41))
            XCTAssertNil(VisibleSplit.live(
                for: 1, windows: outside, screen: screen, options: Preferences(), includeApproach: true))
            let cover = CGRect(x: near.hintCenter.x - 20, y: near.hintCenter.y - 20, width: 40, height: 40)
            let hidden = [(WindowTarget(pid: 19, number: 23), cover)] + windows
            XCTAssertNil(VisibleSplit.live(
                for: 2, windows: hidden, screen: screen, options: Preferences(), includeApproach: true))
        }
    }

    @MainActor
    func testShortContactDoesNotRepeatAtRelease() throws {
        let first = try pair(vertical: true)
        let moved = try pair(vertical: true, gap: 15)
        var arrival = SeamArrival(original: nil)
        XCTAssertEqual(arrival.update(first, measured: true, now: 0), .celebrate)
        XCTAssertEqual(arrival.update(moved, measured: true, now: 0.008), .show)
        XCTAssertEqual(arrival.update(nil, measured: true, now: 0.016), .hide)
        XCTAssertEqual(arrival.update(first, measured: true, now: 0.021), .show)
    }

    @MainActor
    func testTwoAxesCelebrateOnceAndLeaveIndependently() throws {
        let a = try pair(vertical: true), b = try pair(vertical: false)
        XCTAssertNotEqual(SeamArrival.Pair(a), SeamArrival.Pair(b))
        var left = SeamArrival(original: nil), top = SeamArrival(original: nil)
        XCTAssertEqual(left.update(a, measured: true, now: 0), .celebrate)
        XCTAssertEqual(top.update(b, measured: true, now: 0), .celebrate)
        XCTAssertEqual(left.update(nil, measured: true, now: 0.1), .hide)
        XCTAssertFalse(left.canShowGrip(a, connected: a))
        XCTAssertEqual(top.update(b, measured: true, now: 0.1), .show)
        XCTAssertEqual(left.update(a, measured: true, now: 0.2), .celebrate)
        XCTAssertTrue(left.canShowGrip(a, connected: a))
        XCTAssertEqual(left.update(nil, measured: true, now: 0.225), .hide)
        XCTAssertEqual(top.update(b, measured: true, now: 0.225), .show)
    }

    @MainActor
    func testTChainMembershipDoesNotForkAnExistingEdge() throws {
        let split = try pair(vertical: true)
        let more = VisibleSplit(
            seam: split.seam,
            targets: split.targets + [WindowTarget(pid: 42, number: 81)],
            region: split.region)
        var state = SeamArrival(original: split)
        XCTAssertEqual(SeamArrival.Edge(split, source: split.targets[1]), .left)
        XCTAssertEqual(SeamArrival.Edge(more, source: split.targets[1]), .left)
        XCTAssertEqual(state.update(more, measured: false), .wait)
        XCTAssertEqual(state.update(more, measured: true), .show)
        XCTAssertEqual(state.update(split, measured: true), .show)
        let top = try pair(vertical: false)
        XCTAssertEqual(SeamArrival.Edge(top, source: split.targets[1]), .top)
        XCTAssertFalse(SeamArrival.continuous(.init(top), .init(more)))
    }

    @MainActor
    func testLateDepartureRearmsWithoutReturningToOldCoordinates() throws {
        let split = try pair(vertical: false)
        var state = SeamArrival(original: split)
        XCTAssertEqual(state.update(nil, measured: false), .verify)
        state.confirmDeparture()
        XCTAssertEqual(state.update(split, measured: false), .hide)
        XCTAssertEqual(state.update(split, measured: true, now: CACurrentMediaTime() + 0.1), .celebrate)
    }
}
