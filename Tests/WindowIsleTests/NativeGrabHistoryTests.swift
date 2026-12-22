import XCTest
@testable import Pull

final class NativeGrabHistoryTests: XCTestCase {
    @MainActor
    func testLateRestingFrameAfterLargeFirstStepIsEvidenceOnly() {
        let start = CGRect(x: 460, y: 100, width: 400, height: 400)
        let resting = start.offsetBy(dx: -50, dy: 0)
        let press = CGPoint(x: 660, y: 120)
        for dx: CGFloat in [12, 24, 25, 40] {
            var history = NativeGrabHistory()
            history.move(to: CGPoint(x: 610, y: 120), now: 0)
            XCTAssertFalse(history.isEarlier(resting, original: start, press: press, now: 0.15))
            history.move(to: CGPoint(x: 610 + dx, y: 136), now: 1)
            XCTAssertEqual(history.follows(at: 1), dx <= 24)
            XCTAssertTrue(history.isEarlier(resting, original: start, press: press, now: 1.002))
            XCTAssertEqual(history.follows(at: 1.002), dx <= 24)
            XCTAssertFalse(history.isEarlier(resting.offsetBy(dx: dx, dy: 16), original: start, press: press, now: 1.01))
            XCTAssertTrue(history.follows(at: 1.01))
        }
    }

    @MainActor
    func testDiagonalExitUsesIndependentCoordinateAfterSystemHold() throws {
        let source = WindowTarget(pid: 1, number: 1)
        let left = CGRect(x: 32, y: 62, width: 1636, height: 1303)
        let start = CGRect(x: 1776, y: 926, width: 1515, height: 327)
        let press = CGPoint(x: 2200, y: 946)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [
            (source, start), (WindowTarget(pid: 2, number: 2), left)]))
        func frame(_ x: CGFloat, _ y: CGFloat) -> CGRect { start.offsetBy(dx: x - 108, dy: y - 108) }
        let held = frame(1, 65)
        // The upper peer is 65pt away. The left edge is visible for
        // drawing, but cannot become a linked T or trigger a burst.
        let upper = CGRect(x: 1678, y: 62, width: 1515, height: 756)
        let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        func seams(_ rect: CGRect) -> [VisibleSplit] {
            let windows = snapshot.updating(rect) + [(WindowTarget(pid: 3, number: 3), upper)]
            return VisibleSplit.liveAll(for: 0, windows: windows, screen: screen,
                                        options: Preferences(), includeApproach: true)
        }
        var tracking = NativeHintTracking()
        let late = frame(18, 65)
        tracking.classify(start: start, frame: late)
        tracking.recordBoundary(at: CGPoint(x: press.x - 90, y: press.y - 43), source: source, seams: seams(late))
        let crossing = tracking.previewPoint(CGPoint(x: press.x - 109, y: press.y - 43))
        XCTAssertEqual(crossing.x, press.x - 108)
        XCTAssertNil(tracking.sample)
        let near = seams(held)
        XCTAssertTrue(try XCTUnwrap(near.first { $0.seam.vertical }).previewOnly)
        let measured = CGPoint(x: press.x - 107, y: press.y - 43)
        tracking.recordBoundary(at: measured, source: source, seams: near)
        let contact = CGPoint(x: measured.x - 1, y: measured.y)
        XCTAssertEqual(tracking.previewPoint(contact), contact)
        XCTAssertEqual(tracking.previewPoint(CGPoint(x: contact.x - 3, y: contact.y)), measured)
        let past = CGPoint(x: contact.x - 39, y: contact.y)
        XCTAssertEqual(tracking.previewPoint(past), past)
        XCTAssertTrue(tracking.freeMove)
        tracking.accept(frame(-3, 65), at: CGPoint(x: contact.x - 3, y: contact.y),
                        source: source, seams: seams(frame(-3, 65)))
        XCTAssertEqual(tracking.previewPoint(CGPoint(x: contact.x - 4, y: contact.y)).x, contact.x - 4)
        var history = NativeGrabHistory()
        history.move(to: CGPoint(x: press.x - 108, y: press.y - 43), now: -0.8)
        history.move(to: CGPoint(x: press.x - 109, y: press.y - 43), now: -0.79)
        XCTAssertTrue(history.isEarlier(held, original: start, press: press, now: -0.788))
        history.recordContact(held, source: source, seams: near)
        history.move(to: CGPoint(x: press.x - 111, y: press.y - 43), now: -0.78)
        XCTAssertFalse(history.isEarlier(held, original: start, press: press, now: -0.778))
        XCTAssertNotNil(history.flushAnchor)
        // On release the actual horizontal gap was three points wider than
        // the command. Both AX coordinates repeated for about 100 ms.
        for (i, gap) in ([66, 68, 70, 73, 75, 79, 80, 83, 85, 87, 89, 91, 93, 95, 97, 99, 101, 103] as [CGFloat]).enumerated() {
            let now = Double(i) * 0.015
            let point = CGPoint(x: press.x + gap - 108, y: press.y + gap - 108)
            history.move(to: point, now: now)
            let measured = i < 3 ? frame(gap, gap) : i < 10 ? frame(71, 68) : frame(87, 84)
            let older = history.isEarlier(measured, original: start, press: press, now: now + 0.002)
            if i >= 3 { XCTAssertTrue(older) }
            XCTAssertTrue(history.follows(at: now + 0.002))
            let actual = snapshot.preview(from: history.adjustedPress(press), to: point, moving: true)[0].frame
            XCTAssertEqual(actual.minY, frame(gap, gap).minY)
            XCTAssertEqual(actual.minX, frame(gap + 3, gap).minX, accuracy: i < 10 ? 3 : 1)
            if i < 10 { XCTAssertEqual(history.adjustedPress(press), press) }
        }
    }

    @MainActor
    func testDepartureAfterDwellRejectsRepeatedRestingFrame() throws {
        let source = WindowTarget(pid: 11, number: 1)
        let press = CGPoint(x: 2200, y: 946)
        let start = CGRect(x: 1776, y: 926, width: 1515, height: 327)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [
            (source, start),
            (WindowTarget(pid: 12, number: 2), CGRect(x: 32, y: 62, width: 1636, height: 1303)),
            (WindowTarget(pid: 13, number: 3), CGRect(x: 1678, y: 62, width: 1515, height: 756))
        ]))
        func contacts(_ frames: [WindowSwap.Surface]) -> [VisibleSplit] {
            VisibleSplit.liveAll(for: 0, windows: frames, screen: CGRect(x: 0, y: 0, width: 3337, height: 1397),
                options: Preferences(), includeApproach: true)
        }
        for rest: CGFloat in [8, 10] {
            let resting = start.offsetBy(dx: rest - 108, dy: rest - 108)
            let point = CGPoint(x: press.x + rest - 108, y: press.y + rest - 108)
            var history = NativeGrabHistory()
            history.move(to: point, now: 0)
            XCTAssertFalse(history.isEarlier(resting, original: start, press: press, now: 0.145))
            for (i, gap) in ([17, 25, 31, 38, 45, 52, 60, 67, 74, 82, 88, 99] as [CGFloat]).enumerated() {
                let t = 0.60 + Double(i) * 0.015
                let next = CGPoint(x: point.x + gap - rest, y: point.y + gap - rest)
                history.move(to: next, now: t)
                XCTAssertTrue(history.follows(at: t))
                XCTAssertTrue(history.isEarlier(resting, original: start, press: press, now: t + 0.002))
                guard gap > 24 else { continue }
                let frames = snapshot.preview(from: press, to: next, moving: true)
                let splits = contacts(frames)
                XCTAssertEqual(splits.count, 2)
                for split in splits {
                    let local = split.approachPair(for: source)
                    XCTAssertEqual(local.seam.gap, gap)
                }
            }
        }
    }

    @MainActor
    func testRealFlushAndFastPassThrough() throws {
        let source = WindowTarget(pid: 1, number: 1)
        let fixed = WindowTarget(pid: 2, number: 2)
        let left = CGRect(x: 0, y: 100, width: 400, height: 400)
        let original = left.offsetBy(dx: 460, dy: 0)
        let press = CGPoint(x: 660, y: 120)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [(source, original), (fixed, left)]))
        func point(_ gap: CGFloat) -> CGPoint { CGPoint(x: 600 + gap, y: 120) }
        func frame(_ gap: CGFloat) -> CGRect { left.offsetBy(dx: 400 + gap, dy: 0) }
        func matches(_ rect: CGRect) -> [VisibleSplit] {
            VisibleSplit.liveAll(for: 0, windows: snapshot.updating(rect),
                screen: CGRect(x: 0, y: 0, width: 1200, height: 900), options: Preferences(), includeApproach: true)
        }

        for sticks in [true, false] {
            var history = NativeGrabHistory()
            var tracking = NativeHintTracking()
            var clock = NativeHintClock()
            func move(_ gap: CGFloat, _ now: Double) {
                clock.move(to: point(gap))
                history.move(to: point(gap), now: now)
            }
            for (i, gap) in ([30, 0, -10, -20, -30, -18, -10] as [CGFloat]).enumerated() {
                let t = Double(i) / 120
                move(gap, t)
                XCTAssertEqual(clock.advance(canCheck: true, now: t), .follow)
                let request = clock
                if i == 1 { move(-5, t + 0.001) }
                let real = frame(sticks ? max(0, gap) : gap)
                tracking.classify(start: original, frame: real)
                let old = history.isEarlier(real, original: original, press: press, now: t + 0.002)
                if i == 1 { XCTAssertTrue(old) }
                let seams = matches(real)
                if clock.use(request: request, elapsed: 0.002, interval: 1/120) != .evidence {
                    history.recordContact(real, source: source, seams: seams)
                    if !old {
                        tracking.accept(real, at: point(gap), source: source, seams: seams,
                                        flushAnchor: history.flushAnchor, now: t + 0.002)
                    }
                }
                guard i >= 2 else { continue }
                let fixedGrab = tracking.freeMove && history.follows(at: t + 0.002)
                var projected = tracking
                if !fixedGrab { _ = projected.advance(to: point(gap)) }
                let result = snapshot.preview(from: press, to: point(gap),
                    measured: fixedGrab ? nil : projected.sample, moving: true)[0].frame
                XCTAssertEqual(result, real)
                XCTAssertEqual(matches(result).count, sticks ? 1 : 0)
            }
            if sticks {
                for t in [0.059, 0.11, 0.192] {
                    XCTAssertFalse(history.isEarlier(frame(0), original: original, press: press, now: t))
                }
                _ = tracking.advance(to: point(2))
                XCTAssertEqual(snapshot.preview(from: press, to: point(2), measured: tracking.sample,
                                                moving: true)[0].frame.minX, 402)
            }
        }
    }
}
