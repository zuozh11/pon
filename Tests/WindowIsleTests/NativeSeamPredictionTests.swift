import XCTest
@testable import Pull

final class NativeSeamPredictionTests: XCTestCase {
    @MainActor
    func testOldZeroOnBriefExitDoesNotMoveTheReentryBoundary() throws {
        let source = WindowTarget(pid: 1, number: 1)
        let fixed = CGRect(x: 0, y: 100, width: 400, height: 400)
        let frame = fixed.offsetBy(dx: 400, dy: 0)
        let seam = try XCTUnwrap(SplitSeam(fixed, frame))
        let contact = VisibleSplit(seam: seam, targets: [.init(pid: 2, number: 2), source], region: seam.strip)
        var state = NativeHintTracking()
        let anchor = CGPoint(x: 600, y: 120)
        for x in [600, 590, 580, 570] {
            state.accept(frame, at: CGPoint(x: x, y: 120), source: source, seams: [contact])
        }
        XCTAssertTrue(state.advance(to: CGPoint(x: 602, y: 120)))
        // No new position has been confirmed after the two-point exit.
        for x in [592, 584, 576, 570, 568, 576] {
            let point = CGPoint(x: x, y: 136)
            XCTAssertEqual(state.previewPoint(point), CGPoint(x: anchor.x, y: point.y))
        }
        state.accept(frame.offsetBy(dx: -32, dy: 0), at: CGPoint(x: 568, y: 120), source: source, seams: [])
        XCTAssertEqual(state.previewPoint(CGPoint(x: 566, y: 120)).x, 566)
    }

    @MainActor
    func testReversalNearZeroKeepsHeldEdgeButAllowsPassThrough() throws {
        let source = WindowTarget(pid: 1, number: 1)
        let fixed = WindowTarget(pid: 2, number: 2)
        let left = CGRect(x: 0, y: 100, width: 400, height: 400)
        let original = left.offsetBy(dx: 460, dy: 0)
        let press = CGPoint(x: 660, y: 120)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [(source, original), (fixed, left)]))
        let gaps: [CGFloat] = [30, 0, -10, -20, -30, -18, -10, 2, -6, -14, -22, -30, -32, -24]
        for held in [true, false] {
            var history = NativeGrabHistory()
            var tracking = NativeHintTracking()
            var clock = NativeHintClock()
            var shown = original
            for (i, gap) in gaps.enumerated() {
                let now = Double(i) / 120
                let point = CGPoint(x: 600 + gap, y: 120)
                clock.move(to: point)
                history.move(to: point, now: now)
                _ = clock.advance(canCheck: true, now: now)
                let request = clock
                let skip = tracking.followsGrab(original, press: press, point: point, now: now)
                let preview = tracking.previewPoint(point)
                let predicted = tracking.moving && preview == point && (
                    (tracking.freeMove && history.follows(at: now))
                        || tracking.canDrawGrab(original, press: press, point: point, now: now))
                if skip || predicted { shown = snapshot.preview(from: press, to: point, moving: true)[0].frame }
                let real = left.offsetBy(dx: 400 + (held ? max(0, gap) : gap), dy: 0)
                if !skip {
                    if i == 1 {
                        clock.move(to: CGPoint(x: 595, y: 120))
                        history.move(to: clock.point, now: now + 0.001)
                    }
                    let end = now + 0.002
                    var use = clock.use(request: request, elapsed: 0.002, interval: 1/120)
                    if predicted && use == .present { use = .anchor }
                    tracking.classify(start: original, frame: real)
                    let valid = use != .evidence
                    if history.isEarlier(real, original: original, press: press, now: end) { use = .evidence }
                    let seams = VisibleSplit.liveAll(for: 0, windows: snapshot.updating(real),
                        screen: CGRect(x: 0, y: 0, width: 1200, height: 900), options: Preferences(), includeApproach: true)
                    if valid { history.recordContact(real, source: source, seams: seams) }
                    if use != .evidence {
                        tracking.accept(real, at: point, source: source, seams: seams,
                                        flushAnchor: history.flushAnchor, now: end)
                    }
                    if use == .present { shown = real }
                    if !predicted && use == .evidence && !clock.hasPendingMove {
                        shown = snapshot.preview(from: press, to: preview, moving: true)[0].frame
                    }
                }
                XCTAssertEqual(shown, real, "held=\(held) gap=\(gap)")
                if held && gap == 2 {
                    XCTAssertEqual(tracking.previewPoint(CGPoint(x: 594, y: 138)), CGPoint(x: 600, y: 138))
                    XCTAssertFalse(tracking.followsGrab(original, press: press, point: CGPoint(x: 594, y: 138), now: now + 0.008))
                }
            }
        }
    }
}
