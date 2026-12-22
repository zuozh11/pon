import XCTest
@testable import Pull

final class NativeHintTrackingTests: XCTestCase {
    @MainActor
    func testRepeatedAXFrameDoesNotPullBackTheGrabOrSurviveAPause() {
        // The displayed end stayed at 69 through a fast reversal.
        let start = CGRect(x: 1776, y: 926, width: 1515, height: 327)
        let press = CGPoint(x: 2200, y: 946)
        let old = start.offsetBy(dx: -39, dy: -39)
        var history = NativeGrabHistory()
        let gaps: [CGFloat] = [69, 52, 35, 17, 6, 26, 41, 61, 80]
        for (i, gap) in gaps.enumerated() {
            let t = Double(i) * 0.015
            let point = CGPoint(x: press.x + gap - 108, y: press.y + gap - 108)
            history.move(to: point, now: t)
            XCTAssertEqual(history.isEarlier(old, original: start, press: press, now: t + 0.002), i != 0)
            XCTAssertTrue(history.follows(at: t + 0.002))
        }
        XCTAssertFalse(history.follows(at: 0.19))
        XCTAssertFalse(history.isEarlier(old, original: start, press: press, now: 0.27))
        history.move(to: CGPoint(x: 2180, y: 926), now: 0.28)
        XCTAssertFalse(history.isEarlier(old, original: start, press: press, now: 0.29))
        XCTAssertFalse(history.follows(at: 0.29))
        XCTAssertFalse(history.isEarlier(start.insetBy(dx: 2, dy: 2), original: start, press: press, now: 0.29))
    }

    @MainActor
    func testCornerReversalKeepsBothLocalBands() throws {
        let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        let source = WindowTarget(pid: 11, number: 1)
        let start = CGRect(x: 1776, y: 926, width: 1515, height: 327)
        let stack: [WindowSwap.Surface] = [
            (source, start),
            (WindowTarget(pid: 12, number: 2), CGRect(x: 32, y: 62, width: 1636, height: 1303)),
            (WindowTarget(pid: 13, number: 3), CGRect(x: 1678, y: 62, width: 1515, height: 756))
        ]
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: stack))
        let press = CGPoint(x: 2200, y: 946)
        var state = NativeHintTracking()
        var last = CGFloat(47)
        for gap: CGFloat in [30, 14, 7, 24, 40, 59, 77, 96, 89] {
            let accepted = start.offsetBy(dx: last - 108, dy: last - 108)
            let point = CGPoint(x: press.x + last - 108, y: press.y + last - 108)
            state.classify(start: start, frame: accepted)
            state.accept(accepted, at: point, source: source, seams: [], now: 0)
            let next = CGPoint(x: press.x + gap - 108, y: press.y + gap - 108)
            XCTAssertTrue(state.followsGrab(start, press: press, point: next, now: 0.015))
            XCTAssertFalse(state.followsGrab(start, press: press, point: next, now: 0.030))
            XCTAssertFalse(state.followsGrab(start, press: press, point: CGPoint(x: point.x + 30, y: point.y), now: 0.01))
            XCTAssertFalse(state.followsGrab(start.offsetBy(dx: 4, dy: 0), press: press, point: next, now: 0.01))
            _ = state.advance(to: next)
            let frames = snapshot.preview(from: press, to: next, measured: state.sample, moving: true)
            let splits = VisibleSplit.liveAll(for: 0, windows: frames, screen: screen,
                options: Preferences(), workArea: CGRect(x: 0, y: 30, width: 3337, height: 1367), includeApproach: true)
            XCTAssertEqual(splits.count, 2, "gap \(gap)")
            for split in splits {
                XCTAssertEqual(split.approachPair(for: source).seam.gap, gap)
            }
            last = gap
        }
    }

    @MainActor
    func testUnevenTUsesMovingArmForHoldAndLanding() throws {
        for dx: CGFloat in [0, -3337] {
            for rotated in [false, true] {
                for lower in [false, true] {
                    func orient(_ frame: CGRect) -> CGRect {
                        rotated ? CGRect(x: frame.minY, y: frame.minX, width: frame.height, height: frame.width) : frame
                    }
                    let screen = orient(CGRect(x: dx, y: 0, width: 3337, height: 1397))
                    let edge = dx + 1618
                    let long = CGRect(x: dx + 10, y: 40, width: 1608, height: 1347)
                    let upper = CGRect(x: edge, y: 40, width: 1500, height: 654)
                    let bottom = CGRect(x: edge, y: 700, width: 1500, height: 687)
                    let source = WindowTarget(pid: 11, number: 1)
                    let moving = lower ? bottom : upper
                    func stack(_ gap: CGFloat) -> [WindowSwap.Surface] {
                        [(source, orient(moving.offsetBy(dx: gap, dy: 0))),
                         (WindowTarget(pid: 11, number: 2), orient(long)),
                         (WindowTarget(pid: 11, number: 3), orient(lower ? upper : bottom))]
                    }
                    func contacts(_ gap: CGFloat) -> [VisibleSplit] {
                        VisibleSplit.liveAll(for: 0, windows: stack(gap), screen: screen,
                                            options: Preferences(), includeApproach: true)
                    }
                    func point(_ gap: CGFloat) -> CGPoint {
                        orient(moving.offsetBy(dx: gap, dy: 0)).center
                    }
                    let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: stack(24)))
                    var state = NativeHintTracking()
                    var arrival = SeamArrival(original: nil)
                    for gap: CGFloat in [24, 6, 0] {
                        let seams = contacts(gap)
                        XCTAssertEqual(seams.count, 2)
                        let main = try XCTUnwrap(seams.first { $0.seam.vertical != rotated })
                        XCTAssertEqual(main.targets.count, 3)
                        let local = main.approachPair(for: source)
                        XCTAssertEqual(local.seam.gap, gap)
                        XCTAssertEqual(local.seam.coordinate(local.hintCenter) + gap / 2, edge + gap)
                        let inward = point(gap - 8)
                        XCTAssertEqual(main.holdsFlushEdge(of: source, since: point(gap), from: point(gap),
                                                           to: inward), gap == 0)
                        XCTAssertEqual(arrival.update(main, measured: true), gap == 24 ? .celebrate : .show)
                        state.accept(stack(gap)[0].frame, at: point(gap), source: source, seams: seams)
                        for next: CGFloat in [0, 34] {
                            var prediction = state
                            _ = prediction.advance(to: point(next))
                            let frame = snapshot.preview(from: point(24), to: point(next),
                                measured: prediction.sample, moving: true)[0].frame
                            XCTAssertEqual(frame, stack(next)[0].frame)
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testCrossingHoldAnchorConsumesOnlyExcessTravel() throws {
        let rect = CGRect(x: 420, y: 420, width: 420, height: 420)
        let source = WindowTarget(pid: 1, number: 1)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [(source, rect)]))
        for vertical in [true, false] {
            let peer = rect.offsetBy(dx: vertical ? -420 : 0, dy: vertical ? 0 : -420)
            let seam = try XCTUnwrap(SplitSeam(peer, rect))
            let split = VisibleSplit(seam: seam, targets: [WindowTarget(pid: 2, number: 2), source], region: seam.strip)
            let press = CGPoint(x: 640, y: 440)
            var state = NativeHintTracking()
            state.accept(rect, at: press, source: source, seams: [split])
            state.accept(rect, at: CGPoint(x: vertical ? 610 : 640, y: vertical ? 440 : 410),
                         source: source, seams: [split])
            let end = CGPoint(x: 642, y: 442)
            var fine = state
            _ = fine.advance(to: press)
            _ = fine.advance(to: end)
            _ = state.advance(to: end)
            let expected = snapshot.preview(from: press, to: end, measured: fine.sample, moving: true)[0].frame
            let actual = snapshot.preview(from: press, to: end, measured: state.sample, moving: true)[0].frame
            XCTAssertEqual(expected, rect.offsetBy(dx: 2, dy: 2))
            XCTAssertEqual(actual, expected)
        }
    }

    @MainActor
    func testContinuousInputSeparatesAndRearmsEvenWhenEveryReadTrails() throws {
        let rect = CGRect(x: 0, y: 0, width: 420, height: 420)
        let seam = try XCTUnwrap(SplitSeam(rect, rect.offsetBy(dx: 430, dy: 0)))
        let pair = VisibleSplit(seam: seam, targets: [.init(pid: 1, number: 1), .init(pid: 2, number: 2)],
                                region: seam.strip)
        var arrival = SeamArrival(original: pair)
        var clock = NativeHintClock()
        clock.move(to: CGPoint(x: 650, y: 430))
        for i in 0..<12 {
            let now = Double(i) / 120
            _ = clock.advance(canCheck: true, now: now)
            let request = clock
            clock.move(to: CGPoint(x: 651 + i, y: 431 + i))
            XCTAssertEqual(clock.use(request: request, elapsed: 0.002, interval: 1/120), .present)
            XCTAssertEqual(clock.use(request: request, elapsed: 0.010, interval: 1/120), .anchor)
            let action = arrival.observe(i < 11 ? nil : pair, use: .anchor, now: now)
            XCTAssertEqual(action, i < 11 ? .hide : .wait)
        }
        let beforeTurn = clock
        clock.move(to: CGPoint(x: 657, y: 440))
        XCTAssertEqual(clock.use(request: beforeTurn, elapsed: 0.001, interval: 1/120), .evidence)
        XCTAssertEqual(clock.use(request: clock, elapsed: 0.030, interval: 1/120), .evidence)
        XCTAssertEqual(arrival.update(pair, measured: true, now: 0.18), .celebrate)
    }

    @MainActor
    func testNewInputDuringEachReadDoesNotDiscardCurrentContact() throws {
        let fixed = CGRect(x: 0, y: 0, width: 400, height: 400)
        var clock = NativeHintClock()
        var arrival = SeamArrival(original: nil)
        clock.move(to: CGPoint(x: 424, y: 0))
        for i in 1...8 {
            let request = clock
            clock.move(to: CGPoint(x: 424, y: i * 3))
            let frame = fixed.offsetBy(dx: clock.point.x, dy: clock.point.y)
            let seam = try XCTUnwrap(SplitSeam(fixed, frame))
            let split = VisibleSplit(seam: seam, targets: [.init(pid: 1, number: 1), .init(pid: 2, number: 2)], region: seam.strip)
            let use = clock.contactUse(request: request, elapsed: 0.001, interval: 1/120, matchesLatest: true)
            XCTAssertEqual(use, .present)
            XCTAssertEqual(arrival.update(split, measured: use == .present), i == 1 ? .celebrate : .show)
            XCTAssertEqual(clock.contactUse(request: request, elapsed: 0.001, interval: 1/120,
                                            matchesLatest: false), .anchor)
        }
        let request = clock
        clock.move(to: CGPoint(x: 424, y: 15))
        XCTAssertEqual(clock.contactUse(request: request, elapsed: 0.001, interval: 1/120, matchesLatest: true), .evidence)
    }

    @MainActor
    func testResizeReadDuringNewInputRequiresTheSameExposedSeam() throws {
        let start = CGRect(x: 100, y: 100, width: 600, height: 400)
        let peer = CGRect(x: 760, y: 100, width: 500, height: 400)
        let source = WindowTarget(pid: 1, number: 1)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [
            (source, start), (.init(pid: 2, number: 2), peer)
        ]))
        let press = CGPoint(x: 700, y: 300)
        func seams(_ windows: [WindowSwap.Surface]) -> [VisibleSplit] {
            VisibleSplit.liveAll(for: 0, windows: windows,
                screen: CGRect(x: 0, y: 0, width: 1400, height: 800), options: Preferences())
        }
        var arrival = SeamArrival(original: nil)
        func read(_ edge: Int, latest: Int, step: Int = 6, covered: Bool = false) -> SeamArrival.Action {
            var clock = NativeHintClock()
            clock.move(to: CGPoint(x: latest - step, y: 300))
            let request = clock
            clock.move(to: CGPoint(x: latest, y: 300))
            let frame = CGRect(x: 100, y: 100, width: edge - 100, height: 400)
            let actual = seams(snapshot.updating(frame))
            let use = clock.contactUse(request: request, elapsed: 0.001, interval: 1/120,
                matchesLatest: snapshot.confirmsContact(frame: frame, from: press, request: request.point,
                    latest: clock.point, moving: false, observed: actual, matches: { covered ? [] : seams($0) }))
            guard use == .present else { return .hide }
            return arrival.update(actual.first, measured: true)
        }
        for lag in [1, 2] {
            arrival = SeamArrival(original: nil)
            let actions = [736, 742, 748, 754, 760, 766].map { read($0 - lag, latest: $0) }
            XCTAssertEqual(actions, [.hide, .celebrate, .show, .show, .show, .hide])
        }
        XCTAssertEqual(read(736, latest: 735, step: -6), .hide)
        XCTAssertEqual(read(759, latest: 761), .hide)
        XCTAssertEqual(read(740, latest: 742, step: 2), .hide)
        XCTAssertEqual(read(739, latest: 742), .hide)
        XCTAssertEqual(read(741, latest: 742, covered: true), .hide)
    }

    @MainActor
    func testLateMovingWindowConfirmsOnlyAnUninterruptedEntry() throws {
        let left = CGRect(x: 10, y: 40, width: 1423, height: 1347)
        let start = CGRect(x: 1553, y: 40, width: 1774, height: 1347)
        let source = WindowTarget(pid: 1, number: 2)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [
            (source, start), (.init(pid: 1, number: 1), left)
        ]))
        func seams(_ windows: [WindowSwap.Surface]) -> [VisibleSplit] {
            VisibleSplit.liveAll(for: 0, windows: windows,
                screen: CGRect(x: 0, y: 0, width: 3337, height: 1397), options: Preferences())
        }
        let press = CGPoint(x: 1668, y: 55)
        func point(_ gap: CGFloat) -> CGPoint { CGPoint(x: press.x + gap - 120, y: press.y) }
        var grab = NativeGrabHistory()
        grab.move(to: point(66), now: 0)
        grab.recordContact(start.offsetBy(dx: -54, dy: 0), source: source, seams: [])
        grab.move(to: point(22), now: 0.08)
        grab.move(to: point(17), now: 0.09)
        let frame = start.offsetBy(dx: -103, dy: 0)
        let observed = seams(snapshot.updating(frame))
        func entry(_ history: NativeGrabHistory, covered: Bool = false) -> VisibleSplit? {
            history.arrivingContacts(frame, snapshot: snapshot, press: press, now: 0.101,
                observed: observed, limit: 24, matches: { covered ? [] : seams($0) }).first
        }
        grab.move(to: point(10), now: 0.1)
        XCTAssertTrue(grab.isEarlier(frame, original: start, press: press, now: 0.101, freeMove: true))
        var arrival = SeamArrival(original: nil)
        XCTAssertEqual(arrival.update(entry(grab), measured: true), .celebrate)
        XCTAssertEqual(arrival.update(observed.first, measured: true), .show)
        XCTAssertNil(entry(grab, covered: true))
        var crossed = grab
        crossed.move(to: point(-1), now: 0.1005)
        XCTAssertNil(entry(crossed))
        var reversed = grab
        reversed.move(to: point(13), now: 0.1005)
        reversed.invalidatePreview(at: 0.1005)
        XCTAssertNil(entry(reversed))
        grab.recordContact(frame, source: source, seams: observed)
        XCTAssertNil(entry(grab))
    }

    func testStoppedPointerRechecksLateWindowAfterFirstRead() {
        var preview = NativeHintClock()
        let point = CGPoint(x: 720, y: 560)
        preview.move(to: point)
        XCTAssertTrue(preview.hasPendingMove)
        XCTAssertEqual(preview.advance(canCheck: true, now: 0), .follow)
        XCTAssertFalse(preview.hasPendingMove)
        XCTAssertEqual(preview.advance(canCheck: true, now: 0.016), .check)
        XCTAssertEqual(preview.advance(canCheck: false, now: 0.06), .idle)
        XCTAssertEqual(preview.advance(canCheck: true, now: 0.07), .check)
        XCTAssertEqual(preview.use(request: preview, elapsed: 0.04, interval: 1/120), .present)
        XCTAssertEqual(preview.advance(canCheck: true, now: 0.15), .check)
        XCTAssertEqual(preview.advance(canCheck: true, now: 0.2), .idle)
        let request = preview.generation
        preview.move(to: CGPoint(x: 660, y: 480))
        preview.move(to: point)
        XCTAssertNotEqual(request, preview.generation)
        XCTAssertEqual(preview.advance(canCheck: false, now: 0.22), .follow)
        XCTAssertEqual(preview.advance(canCheck: true, now: 0.24), .check)
    }

    @MainActor
    func testRecordedReversalWithSlowAndMissingReads() throws {
        // 23.467–23.800 s. Mirror the recorded x travel on y for a corner.
        let gaps: [CGFloat] = [47, 51, 54, 54, 44, 33, 30, 30, 36, 43, 44]
        let source = WindowTarget(pid: 1, number: 1)
        let base = CGRect(x: 400, y: 400, width: 400, height: 400)
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: source, in: [(source, base)]))
        var state = NativeHintTracking()
        var clock = NativeHintClock()
        let press = CGPoint(x: 600, y: 420)
        for (i, gap) in gaps.enumerated() {
            let point = CGPoint(x: press.x + gap, y: press.y + gap)
            let now = Double(i) / 30
            clock.move(to: point)
            let expected = base.offsetBy(dx: gap, dy: gap)
            if [4, 8].contains(i) {
                // Reversing bypasses slow/empty backoff, so recheck before extrapolating.
                XCTAssertTrue(clock.canRead(at: now))
                XCTAssertTrue(clock.slow)
            }
            if clock.canRead(at: now) {
                if i != 6 { state.accept(expected, at: point, source: source, seams: []) }
                clock.completed(at: now, elapsed: i == 3 ? 0.024 : 0.001, interval: 1/120, empty: i == 6)
            }
            if i == 7 { XCTAssertFalse(clock.canRead(at: now)) }
            _ = state.advance(to: point)
            let actual = snapshot.preview(from: press, to: point, measured: state.sample, moving: true)[0].frame
            XCTAssertEqual(actual, expected)
            for vertical in [true, false] {
                let neighbor = base.offsetBy(dx: vertical ? -400 : 0, dy: vertical ? 0 : -400)
                let seam = try XCTUnwrap(SplitSeam(neighbor, actual, previewLimit: 100))
                let center = vertical ? seam.strip.midX : seam.strip.midY
                XCTAssertEqual(center - seam.gap / 2, 400)
                XCTAssertEqual(center + seam.gap / 2, 400 + gap)
            }
        }
    }

    @MainActor
    func testTopTitleBarAndCornerHoldIndependentAxes() throws {
        let window = WindowTarget(pid: 1, number: 1)
        let rect = CGRect(x: 420, y: 420, width: 420, height: 420)
        let left = rect.offsetBy(dx: -420, dy: 0)
        let top = rect.offsetBy(dx: 0, dy: -420)
        let frames: [WindowSwap.Surface] = [
            (window, rect), (WindowTarget(pid: 2, number: 2), left), (WindowTarget(pid: 3, number: 3), top)
        ]
        let snapshot = try XCTUnwrap(NativeHintSnapshot(source: window, in: frames))
        let press = CGPoint(x: 640, y: 424)
        let joins = try [1, 2].map { index in
            let seam = try XCTUnwrap(SplitSeam(frames[index].frame, rect))
            return VisibleSplit(seam: seam, targets: [frames[index].target, window], region: seam.strip)
        }
        var state = NativeHintTracking()
        state.classify(start: rect.offsetBy(dx: 30, dy: 10), frame: rect)
        XCTAssertTrue(state.moving)
        state.accept(rect, at: press, source: window, seams: joins, now: 0)
        XCTAssertFalse(state.freeMove)
        XCTAssertFalse(state.followsGrab(rect, press: press, point: CGPoint(x: 632, y: 424), now: 0.01))
        func frame(_ point: CGPoint) -> CGRect {
            _ = state.advance(to: point)
            return snapshot.preview(from: press, to: point, measured: state.sample, moving: state.moving)[0].frame
        }
        XCTAssertEqual(frame(CGPoint(x: 621, y: 400)), rect)
        XCTAssertEqual(frame(CGPoint(x: 675, y: 397)), rect.offsetBy(dx: 54, dy: 0))
        XCTAssertEqual(frame(CGPoint(x: 702, y: 411)), rect.offsetBy(dx: 81, dy: 14))
        let newer = CGPoint(x: 739, y: 411)
        // Both axes are paired with the request pointer, including on a diagonal.
        state.accept(rect.offsetBy(dx: 81, dy: 0), at: CGPoint(x: 702, y: 411),
                     source: window, seams: [joins[1]])
        XCTAssertEqual(frame(newer), rect.offsetBy(dx: 118, dy: 0))
        // Real measurements confirmed 30 pt of travel into the left edge.
        // If the next read is empty, a 12 pt reversal still lies inside it.
        state.accept(rect, at: press, source: window, seams: [joins[0]])
        state.accept(rect, at: CGPoint(x: 610, y: 424), source: window, seams: [joins[0]])
        XCTAssertEqual(frame(CGPoint(x: 622, y: 435)), rect.offsetBy(dx: 0, dy: 11))
        state.classify(start: rect, frame: rect.insetBy(dx: 0, dy: 20))
        XCTAssertFalse(state.moving)
    }
}
