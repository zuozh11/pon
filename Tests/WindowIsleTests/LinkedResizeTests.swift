import XCTest
@testable import Pull

private final class Peer: LinkedWindow {
    var bounds: CGRect
    var stale: CGRect?
    var delay = 1
    var remaining = 0
    var externalShift: CGFloat = 0
    var afterPositionShift: CGFloat = 0
    var canConfirm = true
    var confirmations = 0
    var presentedOnce: CGRect?
    var moveBeforeRecheck = false
    var refusePosition = false
    var positionDelay = 0
    var bottomLimit: CGFloat?
    var minimumHeight: CGFloat = 0
    var sizeHook: (() -> Void)?
    var positionHook: (() -> Void)?
    var edges: [CGFloat] = []
    var rollbackFrame: CGRect? {
        confirmations += 1
        if let presentedOnce {
            self.presentedOnce = nil
            if moveBeforeRecheck { bounds.origin.y += 20 }
            return presentedOnce
        }
        return canConfirm ? bounds : nil
    }
    var minimum: CGFloat = 0
    var writes = 0
    var reads = 0
    init(_ rect: CGRect) { bounds = rect }
    var frame: CGRect? {
        reads += 1
        guard remaining > 0 else { return bounds }
        remaining -= 1
        return stale
    }
    func setSize(_ size: CGSize) {
        writes += 1
        stale = bounds
        remaining = delay
        bounds.origin.y += externalShift
        externalShift = 0
        bounds.size = size
        bounds.size.width = max(minimum, size.width)
        bounds.size.height = max(minimumHeight, size.height)
        edges.append(bounds.maxX)
        sizeHook?()
    }
    func setPosition(_ point: CGPoint) {
        writes += 1
        guard !refusePosition else { return }
        if let bottomLimit, point.y + bounds.height > bottomLimit { return }
        if positionDelay > 0 {
            remaining = positionDelay
            stale = bounds
        }
        bounds.origin = point
        bounds.origin.y += afterPositionShift
        afterPositionShift = 0
        edges.append(bounds.maxX)
        positionHook?()
    }
}

final class LinkedResizeTests: XCTestCase {
    func testLandingNeedsConsecutiveSamplesAndIgnoresOneMissingPeer() {
        XCTAssertFalse(LinkedPresentation.missing.confirmed(after: nil))
        XCTAssertFalse(LinkedPresentation.aligned.confirmed(after: .missing))
        XCTAssertFalse(LinkedPresentation.missing.confirmed(after: .aligned))
        XCTAssertFalse(LinkedPresentation.moving.confirmed(after: .moving))
        XCTAssertFalse(LinkedPresentation.aligned.confirmed(after: .moving))
        XCTAssertTrue(LinkedPresentation.aligned.confirmed(after: .aligned))
        XCTAssertTrue(LinkedPresentation.missing.confirmed(after: .missing))
    }

    func testPendingCaptureKeepsOnlyTheCurrentGesturesLatestDrag() throws {
        let seam = try XCTUnwrap(SplitSeam(
            CGRect(x: 10, y: 36, width: 1707, height: 1351),
            CGRect(x: 1736, y: 40, width: 1591, height: 1347)))
        let press = CGPoint(x: 1728, y: 712)
        var handle = LinkedHandleDrag(start: seam, press: press)
        XCTAssertNil(handle.move(to: CGPoint(x: 1729, y: 711)))
        XCTAssertNil(handle.latest)
        for x in [1790, 1890, 1544] { _ = handle.move(to: CGPoint(x: x, y: 710)) }
        let latest = try XCTUnwrap(handle.latest)
        XCTAssertEqual(handle.move(to: latest), seam.moved(by: -184))
        XCTAssertEqual(handle.move(to: press), seam)
        XCTAssertEqual(handle.latest, press)
        handle = LinkedHandleDrag(start: seam, press: press)
        XCTAssertNil(handle.latest)
    }

    func testDirectHandlePreservesActualGapAndOffsetFromTheInitialPress() throws {
        let seam = try XCTUnwrap(SplitSeam(
            CGRect(x: 10, y: 36, width: 1707, height: 1351),
            CGRect(x: 1736, y: 40, width: 1591, height: 1347), spacing: 10))
        let press = CGPoint(x: 1728, y: 712)
        var handle = LinkedHandleDrag(start: seam, press: press)
        XCTAssertNil(handle.move(to: CGPoint(x: 1730, y: 800)))
        XCTAssertFalse(handle.moved)
        for delta: CGFloat in [9, 325, -100, 1700, -2100, 0] {
            let preview = try XCTUnwrap(handle.move(to: CGPoint(x: press.x + delta, y: 300)))
            XCTAssertEqual(preview, seam.moved(by: delta))
            XCTAssertEqual(preview.second.minX - preview.first.maxX, 19)
            XCTAssertEqual(preview.first.minY, 36)
            XCTAssertEqual(preview.second.minY, 40)
            XCTAssertEqual(preview.second.maxX, 3327)
            XCTAssertGreaterThanOrEqual(min(preview.first.width, preview.second.width), 64)
        }
    }

    func testFinderOuterEdgeDoesNotWaitForOtherRow() throws {
        // Recording at 127.433 and 127.733, in the original pixel coordinates.
        for (x, delta, known) in [(CGFloat(1820), 334, true), (2507, -410, true), (2507, -410, false)] {
            let frames = [
                CGRect(x: 12, y: 46, width: x - 23, height: 1550),
                CGRect(x: x, y: 46, width: 3829 - x, height: 769),
                CGRect(x: x, y: 826, width: 3829 - x, height: 770),
            ]
            let start = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: x - 5, y: 500), in: frames,
                on: CGRect(x: 0, y: 0, width: 3840, height: 1608), spacing: 11)).seam
            let next = start.moved(by: CGFloat(delta))
            let peers = frames.map(Peer.init)
            peers.forEach { $0.delay = 0 }
            let completed = DispatchSemaphore(value: 0)
            var waited = false
            let slow = { waited = completed.wait(timeout: .now() + .milliseconds(150)) == .timedOut }
            if delta > 0 {
                peers[1].sizeHook = slow
                peers[2].positionHook = { completed.signal() }
            } else {
                peers[1].positionHook = slow
                peers[2].sizeHook = { completed.signal() }
            }
            let range = known ? CGFloat(0)...3840 : start.position...start.position
            let result = LinkedResize.applyResize(peers, start: start, from: start, verified: range) { next }
            XCTAssertEqual(result, next)
            XCTAssertEqual(peers[2].edges, [3829 - CGFloat(abs(delta)), 3829])
            XCTAssertFalse(waited, "Other row blocked the second write at delta \(delta), known \(known)")
            XCTAssertEqual(peers.map(\.bounds), next.frames)
        }
    }

    func testPartialReadsAndHeightClampWithRejectedMove() throws {
        let seam = try XCTUnwrap(SplitSeam(
            CGRect(x: 10, y: 10, width: 480, height: 480),
            CGRect(x: 10, y: 500, width: 480, height: 480)))
        for minimum: CGFloat in [0, 450, 480] {
            let peers = seam.frames.map(Peer.init)
            peers[1].bottomLimit = 980
            peers[1].minimumHeight = minimum
            peers[1].positionDelay = 3
            let result = LinkedResize.applyResize(peers, start: seam, from: seam, verified: 400...600) {
                seam.moved(by: 60)
            }
            let expected = seam.moved(by: min(60, 480 - minimum))
            XCTAssertEqual(result, expected)
            XCTAssertEqual(peers.map(\.bounds), expected.frames)
        }
    }

    func testColumnClampRespectsExternalMovesAndRefusals() throws {
        let frames = [CGRect(x: 10, y: 10, width: 480, height: 970),
                      CGRect(x: 500, y: 10, width: 480, height: 480),
                      CGRect(x: 500, y: 500, width: 480, height: 480)]
        let seam = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 495, y: 250), in: frames,
            on: CGRect(x: 0, y: 0, width: 990, height: 990))).seam
        let next = seam.moved(by: 60)
        for external in [true, false] {
            let peers = frames.map(Peer.init)
            peers.forEach { $0.delay = 0 }
            peers[2].minimum = 450
            let row = peers[1]
            if external {
                row.sizeHook = { [weak row] in row?.bounds.origin.x = 560; row?.sizeHook = nil }
            } else {
                row.positionHook = { [weak row] in row?.refusePosition = true }
            }
            let result = LinkedResize.applyResize(peers, start: seam, from: seam,
                verified: seam.position...seam.position) { next }
            if external {
                XCTAssertNil(result)
                XCTAssertEqual(row.writes, 1)
                XCTAssertEqual(row.bounds, next.frames[1])
                XCTAssertEqual(peers[2].bounds, frames[2])
            } else {
                XCTAssertEqual(result, seam.moved(by: 30))
                XCTAssertEqual(peers.map(\.bounds), seam.moved(by: 30).frames)
                XCTAssertTrue(row.edges.allSatisfy { $0 <= 980 })
            }
        }

        // A minimum may change even on a return trip. If the other row
        // refuses to move back, neither correction nor rollback may widen it.
        let stuck = frames.map(Peer.init)
        stuck.forEach { $0.delay = 0 }
        stuck[2].minimum = 450
        stuck[1].positionHook = { [weak row = stuck[1]] in row?.refusePosition = true }
        XCTAssertNil(LinkedResize.applyResize(stuck, start: seam, from: seam,
            verified: seam.position...(seam.position + 90)) { next })
        XCTAssertEqual(stuck[1].edges, [920, 980])

        for delay in 3...5 {
            let peers = frames.map(Peer.init)
            peers.forEach { $0.delay = 0 }
            var current = seam
            for delta: CGFloat in [90, 0] {
                current = try XCTUnwrap(LinkedResize.applyResize(peers, start: seam, from: current,
                    verified: seam.position...current.position) { seam.moved(by: delta) })
            }
            let row = peers[1], writes = row.writes
            row.minimum = 450
            row.afterPositionShift = 20
            row.positionDelay = delay
            row.presentedOnce = CGRect(x: 500, y: 10, width: 450, height: 480)
            XCTAssertNil(LinkedResize.applyResize(peers, start: seam, from: current,
                verified: seam.position...(seam.position + 90)) { next })
            XCTAssertEqual(row.bounds.origin, CGPoint(x: 560, y: 30))
            XCTAssertEqual(row.writes - writes, 2)
        }
    }

    func testColumn() throws {
        let frames = [CGRect(x: 10, y: 10, width: 480, height: 970),
                      CGRect(x: 500, y: 10, width: 480, height: 480),
                      CGRect(x: 500, y: 500, width: 480, height: 480)]
        let seam = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 495, y: 250), in: frames,
            on: CGRect(x: 0, y: 0, width: 990, height: 990))).seam
        XCTAssertEqual(seam.frames, frames)
        let peers = frames.map(Peer.init)
        peers[2].minimum = 420
        let actual = LinkedResize.applyResize(
            peers, start: seam, from: seam, verified: seam.position...seam.position
        ) { seam.moved(by: 120) }
        XCTAssertEqual(actual, seam.moved(by: 60))
        let clamped = try XCTUnwrap(actual)
        XCTAssertEqual(peers.map(\.bounds), clamped.frames)
        let reversed = LinkedResize.applyResize(
            peers, start: seam, from: clamped, verified: seam.position...clamped.position
        ) { seam.moved(by: -90) }
        XCTAssertEqual(reversed, seam.moved(by: -90))
        XCTAssertEqual(peers.map(\.bounds), seam.moved(by: -90).frames)
    }

    func testSameAppReturnTripAndChangedMinimum() throws {
        let frames = [CGRect(x: 10, y: 10, width: 480, height: 970),
                      CGRect(x: 500, y: 10, width: 480, height: 480),
                      CGRect(x: 500, y: 500, width: 380, height: 480)]
        let start = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 495, y: 250), in: frames,
            on: CGRect(x: 0, y: 0, width: 990, height: 990))).seam
        XCTAssertEqual(start.frames, frames)
        let peers = frames.map(Peer.init)
        peers.forEach { $0.delay = 0 }
        let range = (start.position - 90)...(start.position + 90)
        var seam = start
        for delta: CGFloat in [60, -60, 0] {
            peers.forEach { $0.reads = 0 }
            let next = start.moved(by: delta)
            seam = try XCTUnwrap(LinkedResize.applyResize(peers, start: start, from: seam, verified: range) { next })
            XCTAssertEqual(peers.map(\.bounds), next.frames)
            XCTAssertEqual(peers.map(\.reads), [2, 2, 2])
            XCTAssertEqual(peers.map(\.confirmations), [0, 0, 0])
        }
        peers[2].minimum = 350
        let result = LinkedResize.applyResize(peers, start: start, from: seam, verified: range) { start.moved(by: 60) }
        XCTAssertEqual(result, start.moved(by: 30))
        XCTAssertEqual(peers.map(\.bounds), start.moved(by: 30).frames)
    }

    func testReturnTripWithDelayedRowAndNewMinimum() throws {
        let frames = [CGRect(x: 10, y: 10, width: 480, height: 970),
                      CGRect(x: 500, y: 10, width: 480, height: 480),
                      CGRect(x: 500, y: 500, width: 380, height: 480)]
        let start = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 495, y: 250), in: frames,
            on: CGRect(x: 0, y: 0, width: 990, height: 990))).seam
        for (delay, minimum, shift, canConfirm) in [
            (3, 0, 0, true), (2, 350, 0, true), (3, 350, 0, true), (12, 0, 0, true),
            (3, 0, 20, true), (12, 0, 20, true), (12, 0, 0, false),
        ] {
            let peers = frames.map(Peer.init)
            peers.forEach { $0.delay = 0 }
            var seam = start
            var range = start.position...start.position
            for delta: CGFloat in [90, 0] {
                seam = try XCTUnwrap(LinkedResize.applyResize(peers, start: start, from: seam, verified: range) {
                    start.moved(by: delta)
                })
                range = start.position...max(range.upperBound, seam.position)
            }
            let writes = peers[2].writes
            peers[2].delay = delay
            peers[2].minimum = CGFloat(minimum)
            peers[2].afterPositionShift = CGFloat(shift)
            peers[2].canConfirm = canConfirm
            let result = LinkedResize.applyResize(peers, start: start, from: seam, verified: range) {
                start.moved(by: 60)
            }
            if delay == 12 && shift == 0 && canConfirm {
                XCTAssertNil(result)
                XCTAssertEqual(peers.map(\.bounds), frames)
            } else if shift == 0 && canConfirm {
                let expected = start.moved(by: minimum == 0 ? 60 : 30)
                XCTAssertEqual(result, expected)
                XCTAssertEqual(peers.map(\.bounds), expected.frames)
            } else {
                XCTAssertNil(result)
                XCTAssertEqual(peers.prefix(2).map(\.bounds), Array(frames.prefix(2)))
                XCTAssertEqual(peers[2].bounds, start.moved(by: 60).frames[2].offsetBy(dx: 0, dy: CGFloat(shift)))
                XCTAssertEqual(peers[2].writes, writes + 2)
            }
        }
    }

    func testRollbackConfirmsReturnBeforeRegrowingRow() throws {
        let frames = [CGRect(x: 10, y: 10, width: 480, height: 970),
                      CGRect(x: 500, y: 10, width: 480, height: 480),
                      CGRect(x: 500, y: 500, width: 480, height: 480)]
        let seam = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 495, y: 250), in: frames,
            on: CGRect(x: 0, y: 0, width: 990, height: 990))).seam
        let next = seam.moved(by: 60)
        enum Return { case stale, refusedOnce, external, staleThenExternal, refused }
        for mode in [Return.stale, .refusedOnce, .external, .staleThenExternal, .refused] {
            let peers = frames.map(Peer.init)
            peers.forEach { $0.delay = 0 }
            peers[2].refusePosition = true
            let row = peers[1]
            row.positionHook = { [weak row] in
                guard let row, row.bounds.minX == 500 else { return }
                row.positionHook = nil
                if mode == .stale || mode == .staleThenExternal { row.presentedOnce = next.frames[1] }
                if mode == .external || mode == .staleThenExternal { row.bounds.origin.y += 20 }
                if mode == .refusedOnce || mode == .refused { row.bounds.origin.x = 560 }
                if mode == .refused { row.refusePosition = true }
            }
            XCTAssertNil(LinkedResize.applyResize(peers, start: seam, from: seam,
                verified: seam.position...seam.position) { next })
            XCTAssertTrue(row.edges.allSatisfy { $0 <= 980 })
            switch mode {
            case .stale, .refusedOnce:
                XCTAssertEqual(peers.map(\.bounds), frames)
                XCTAssertEqual(row.writes, mode == .stale ? 4 : 5)
            case .external, .staleThenExternal:
                XCTAssertEqual(row.bounds, CGRect(x: 500, y: 30, width: 420, height: 480))
                XCTAssertEqual(row.writes, 3)
            case .refused:
                XCTAssertEqual(row.bounds, next.frames[1])
                XCTAssertEqual(row.writes, 4)
            }
        }
    }

    func testRollbackRechecksStalePresentedFrameWhenPeerRefusesPosition() throws {
        let seam = try XCTUnwrap(SplitSeam(
            CGRect(x: 10, y: 10, width: 480, height: 480),
            CGRect(x: 500, y: 10, width: 480, height: 480)))
        for external in [false, true] {
            let peers = seam.frames.map(Peer.init)
            peers.forEach { $0.delay = 0 }
            peers[0].presentedOnce = seam.frames[0]
            peers[0].moveBeforeRecheck = external
            peers[1].refusePosition = true
            let next = seam.moved(by: 60)
            let result = LinkedResize.applyResize(
                peers, start: seam, from: seam, verified: seam.position...seam.position
            ) { next }
            XCTAssertNil(result)
            XCTAssertEqual(peers[1].bounds, seam.frames[1])
            XCTAssertEqual(peers[0].bounds, external ? next.frames[0].offsetBy(dx: 0, dy: 20) : seam.frames[0])
            XCTAssertEqual(peers[0].writes, external ? 1 : 2)
        }
    }

    func testPairSkipsCancelledOrExternallyMovedFrames() throws {
        let seam = try XCTUnwrap(SplitSeam(
            CGRect(x: 0, y: 0, width: 480, height: 480),
            CGRect(x: 0, y: 490, width: 480, height: 480)))
        let peers = seam.frames.map(Peer.init)
        XCTAssertNil(LinkedResize.applyResize(peers, start: seam, from: seam) { nil })
        peers[1].bounds.origin.y += 1
        XCTAssertNil(LinkedResize.applyResize(peers, start: seam, from: seam) { seam.moved(by: -60) })
        XCTAssertEqual(peers.map(\.writes), [0, 0])
    }

    func testDelayedShrinkPreservesOuterEdgeAndExternalMove() throws {
        let seam = try XCTUnwrap(SplitSeam(
            CGRect(x: 10, y: 10, width: 480, height: 480),
            CGRect(x: 500, y: 10, width: 480, height: 480)))
        for delay in [2, 3, 5] {
            let peers = seam.frames.map(Peer.init)
            peers[1].delay = delay
            let result = LinkedResize.applyResize(peers, start: seam, from: seam) { seam.moved(by: 60) }
            if delay == 2 { XCTAssertEqual(result, seam.moved(by: 60)) }
            XCTAssertEqual(peers.map(\.bounds), (result ?? seam).frames)
            XCTAssertEqual(peers[1].bounds.maxX, 980)
        }
        let peers = seam.frames.map(Peer.init)
        peers[1].delay = 3
        peers[1].externalShift = 20
        XCTAssertNil(LinkedResize.applyResize(peers, start: seam, from: seam) { seam.moved(by: 60) })
        XCTAssertEqual(peers[0].bounds, seam.frames[0])
        XCTAssertEqual(peers[1].bounds, CGRect(x: 500, y: 30, width: 420, height: 480))
        XCTAssertEqual(peers[1].writes, 1)
    }

    @MainActor func testUnlistedMeetingOverlayAndControl() throws {
        let front = WindowTarget(pid: 40886, number: 2211)
        let control = WindowTarget(pid: 40886, number: 2222)
        let left = WindowTarget(pid: 40886, number: 2210)
        let right = WindowTarget(pid: 1584, number: 149)
        let other = WindowTarget(pid: 5000, number: 8888)
        let frame = CGRect(x: 11, y: 32, width: 1153, height: 1111)
        let bar = CGRect(x: 17, y: 1004, width: 380, height: 57)
        let peer = CGRect(x: 1179, y: 71, width: 1068, height: 1043)
        let stack: [WindowSwap.Surface] = [(right, peer), (front, frame), (control, bar), (left, frame)]
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let point = CGPoint(x: 1172, y: 591)
        let split = try XCTUnwrap(VisibleSplit.at(point, windows: stack, screen: screen, options: Preferences(),
            workArea: CGRect(x: 0, y: 30, width: 2560, height: 1410)))
        XCTAssertEqual(split.targets, [front, right])
        let handle = try XCTUnwrap(split.hoverHandle(at: point))
        let pressed = split.neighbors(in: stack)
        let pair = try XCTUnwrap(pressed[front])
        XCTAssertEqual(pair.back, left)
        let listed: Set<WindowTarget> = [control, left]
        let proof = pair.permits(listed: listed, fixed: { $0 == control }, hit: { _ in left })
        XCTAssertTrue(proof)
        XCTAssertFalse(pair.permits(listed: nil, fixed: { _ in true }, hit: { _ in left }))
        XCTAssertFalse(pair.permits(listed: listed, fixed: { _ in false }, hit: { _ in left }))
        XCTAssertFalse(pair.permits(listed: listed, fixed: { _ in true }, hit: { _ in nil }))
        XCTAssertFalse(pair.permits(listed: listed, fixed: { _ in true }, hit: { $0 == frame.center ? left : other }))
        XCTAssertFalse(pair.permits(listed: listed.union([front]), fixed: { $0 == control }, hit: { _ in left }))
        let clean = FixedHelpers(stack) { $0 == pair && proof }.windows
        XCTAssertEqual(clean.map(\.target), [right, left])
        XCTAssertEqual(WindowRecents.prioritized([left, other], stack: clean + [(other, peer)],
                                                screen: screen, smartQuickSwitch: true), [other, left])
        var focus = FocusStack(windows: stack.map { .init(target: $0.target, frame: $0.frame) })
        XCTAssertEqual(focus.resolveEntry(from: .zero, to: frame.center, options: Preferences(), settings: nil) {
            $0 == front && $1 == left && $2 == frame.center
        }, left)
        XCTAssertEqual(focus.hit(bar.center), control)
        XCTAssertEqual(WindowSwap.neighbor(of: front, in: stack), left)
        var swap = WindowSwap(source: (right, peer), down: peer.center, area: screen, windows: stack)
        let box = try XCTUnwrap(swap.invitations.first { $0.item.target == front })
        XCTAssertEqual(swap.accepted(box, replies: [front: false, left: true])?.item.target, left)
        for delta: CGFloat in [-205, 205] {
            let moved = split.seam.moved(by: delta)
            let plan = try XCTUnwrap(split.landing(at: moved, handle: handle, in: stack, pressed: pressed))
            let group = try XCTUnwrap(plan.resolve(split.targets, frames: split.seam.frames,
                lookup: { id, f in id == front ? nil : Peer(f) }, overlay: { _, _ in proof }))
            XCTAssertEqual(group.targets, [left, right])
            XCTAssertTrue(plan.recheck(stack, covers: [], resolved: group.targets))
            var shifted = stack
            shifted[0].frame.origin.x += 1
            XCTAssertFalse(plan.recheck(shifted, covers: [], resolved: group.targets))
            XCTAssertFalse(plan.recheck(stack.filter { $0.target != front }, covers: [], resolved: group.targets))
            XCTAssertFalse(plan.recheck(stack.filter { $0.target != control }, covers: [], resolved: group.targets))
            XCTAssertFalse(plan.recheck([stack[0], stack[3], stack[1], stack[2]], covers: [], resolved: group.targets))
            XCTAssertFalse(plan.recheck([(other, screen)] + stack, covers: [], resolved: group.targets))
            XCTAssertFalse(plan.recheck(stack, covers: [screen], resolved: group.targets))
            let accepted = try XCTUnwrap(LinkedResize.applyResize(group.windows, start: split.seam,
                                                                  from: split.seam, latest: { moved }))
            XCTAssertEqual(accepted.frames, moved.frames)
            let placement = Placement(Settings(defaults: nil))
            placement.linkedRecorder()(group.targets, split.seam.frames, accepted.frames)
            XCTAssertEqual(placement.history.last?.changes.map(\.target), [left, right])
        }
        for bad in [(other, bar), (control, frame.insetBy(dx: 100, dy: 100)), (control, bar.offsetBy(dx: -20, dy: 0))] {
            XCTAssertNil(FixedHelpers.Pair.candidate(front, in: [stack[1], bad, stack[3]]))
        }
    }

    @MainActor func testFloatingLayerHitThroughPairedHelperRequiresRealOwner() throws {
        let helper = WindowTarget(pid: 1570, number: 129)
        let left = WindowTarget(pid: 1570, number: 115)
        let right = WindowTarget(pid: 2346, number: 3102)
        let browser = WindowTarget(pid: 333, number: 117)
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let a = CGRect(x: 10, y: 40, width: 1038, height: 1390)
        let b = CGRect(x: 1063, y: 40, width: 1487, height: 1390)
        let rows: [WindowSwap.Surface] = [(right, b), (helper, a), (left, a), (browser, screen)]
        let layer = WindowTarget.Floating(target: WindowTarget(pid: 50, number: 25), frame: screen, level: 20)
        let point = CGPoint(x: 1055.5, y: 713)
        let split = try XCTUnwrap(VisibleSplit.at(point, windows: rows, screen: screen, options: Preferences(),
            workArea: CGRect(x: 0, y: 30, width: 2560, height: 1410)))
        let handle = try XCTUnwrap(split.hoverHandle(at: point))
        let pressed = split.neighbors(in: rows)
        XCTAssertNotNil(GripHit.verified([layer], at: [point], in: rows, pairs: pressed.pairs) { _ in .ordinary(browser) })
        let next = split.seam.moved(by: -65)
        var plan = try XCTUnwrap(split.landing(at: next, handle: handle, in: rows, pressed: pressed))
        let proof = try XCTUnwrap(GripHit.verified([layer], at: [plan.origin, plan.center], in: rows,
                                                  pairs: plan.pairs) { $0 == plan.origin ? .ordinary(browser) : .ordinary(left) })
        XCTAssertEqual(proof.required, [left])
        plan.passThrough = proof.layers
        plan.required.formUnion(proof.required)
        let lookup: (WindowTarget, CGRect) -> Peer? = { id, frame in id == helper ? nil : Peer(frame) }
        XCTAssertNil(plan.resolve(split.targets, frames: [a, b], lookup: lookup, overlay: { _, _ in false }))
        XCTAssertNil(plan.resolve(split.targets, frames: [a, b], lookup: { _, rect in Peer(rect) }, overlay: { _, _ in true }))
        let group = try XCTUnwrap(plan.resolve(split.targets, frames: [a, b], lookup: lookup,
                                               overlay: { $0 == helper && $1.frame == a }))
        XCTAssertTrue(plan.recheck(rows, covers: plan.unverified([layer]), resolved: group.targets))
        XCTAssertFalse(plan.recheck(rows.filter { $0.target != helper }, covers: [], resolved: group.targets))
        var blocked = rows
        blocked.insert((browser, a), at: 2)
        XCTAssertNil(GripHit.verified([layer], at: [plan.center], in: blocked, pairs: plan.pairs) { _ in .ordinary(left) })
        XCTAssertNil(GripHit.verified([layer], at: [plan.center], in: rows) { _ in .ordinary(left) })
        XCTAssertNil(GripHit.verified([layer], at: [plan.center], in: rows, pairs: plan.pairs) { _ in .ordinary(browser) })
        XCTAssertEqual(LinkedResize.applyResize(group.windows, start: split.seam, from: split.seam, latest: { next }), next)
    }

    @MainActor func testDividerCanCrossStationaryWindowOverFarPane() throws {
        let helper = WindowTarget(pid: 11, number: 101)
        let left = WindowTarget(pid: 11, number: 102)
        let right = WindowTarget(pid: 22, number: 103)
        let other = WindowTarget(pid: 33, number: 104)
        let a = CGRect(x: 10, y: 47, width: 650, height: 1043)
        let b = CGRect(x: 670, y: 47, width: 1013, height: 1043)
        let cover = CGRect(x: 812, y: 337, width: 920, height: 492)
        let rows: [WindowSwap.Surface] = [(helper, a), (left, a), (other, cover), (right, b)]
        let point = CGPoint(x: 665, y: 580)
        let split = try XCTUnwrap(VisibleSplit.at(point, windows: rows,
            screen: CGRect(x: 0, y: 0, width: 1693, height: 1100), options: Preferences()))
        let handle = try XCTUnwrap(split.hoverHandle(at: point))
        let next = split.seam.moved(by: 300)
        let pressed = split.neighbors(in: rows)
        let plan = try XCTUnwrap(split.landing(at: next, handle: handle, in: rows, pressed: pressed))
        let group = try XCTUnwrap(plan.resolve(split.targets, frames: split.seam.frames,
            lookup: { id, frame in id == helper ? nil : Peer(frame) }, overlay: { _, _ in true }))
        XCTAssertEqual(group.targets, [left, right])
        XCTAssertTrue(plan.recheck(rows, covers: [], resolved: group.targets))
        XCTAssertEqual(LinkedResize.applyResize(group.windows, start: split.seam, from: split.seam,
            latest: { next }), next)
        var moved = rows
        moved[2].frame.origin.x += 10
        var raised = rows
        raised.insert(raised.remove(at: 2), at: 0)
        let active = try XCTUnwrap(split.landing(at: next, handle: handle, in: raised,
            pressed: split.neighbors(in: raised)))
        XCTAssertTrue(active.recheck(raised, covers: [], resolved: group.targets))
        XCTAssertFalse(active.recheck(rows, covers: [], resolved: group.targets))
        for changed in [moved, raised] {
            XCTAssertNil(split.landing(at: next, handle: handle, in: changed, pressed: pressed))
            XCTAssertFalse(plan.recheck(changed, covers: [], resolved: group.targets))
        }
        XCTAssertNil(split.landing(at: next, handle: handle, in: rows,
            pressed: split.neighbors(in: rows.filter { $0.target != other })))
    }

    @MainActor func testCoveredBackgroundBetweenLinkedWindows() throws {
        let front = WindowTarget(pid: 1570, number: 129)
        let left = WindowTarget(pid: 1570, number: 115)
        let right = WindowTarget(pid: 2346, number: 3102)
        let behind = WindowTarget(pid: 333, number: 117)
        let a = CGRect(x: 10, y: 40, width: 848, height: 1390)
        let b = CGRect(x: 868, y: 40, width: 1682, height: 1390)
        let stack: [WindowSwap.Surface] = [(right, b), (behind, b), (front, a), (left, a)]
        let point = CGPoint(x: 863, y: 713)
        for stack in [stack, stack.filter { $0.target != front }] {
            let split = try XCTUnwrap(VisibleSplit.at(point, windows: stack,
                screen: CGRect(x: 0, y: 0, width: 2560, height: 1440), options: Preferences(),
                workArea: CGRect(x: 0, y: 30, width: 2560, height: 1410)))
            let handle = try XCTUnwrap(split.hoverHandle(at: point))
            let pressed = split.neighbors(in: stack)
            for delta: CGFloat in [-310, 160] {
                let moved = split.seam.moved(by: delta)
                let plan = try XCTUnwrap(split.landing(at: moved, handle: handle, in: stack, pressed: pressed))
                let group = try XCTUnwrap(plan.resolve(split.targets, frames: split.seam.frames,
                    lookup: { id, frame in id == front ? nil : Peer(frame) }, overlay: { _, _ in true }))
                XCTAssertEqual(group.targets, [left, right])
                XCTAssertTrue(plan.recheck(stack, covers: [], resolved: group.targets))
                XCTAssertEqual(LinkedResize.applyResize(group.windows, start: split.seam, from: split.seam,
                    verified: split.seam.position...split.seam.position, latest: { moved }), moved)
                guard delta > 0 else { continue }
                var raised = stack
                raised.swapAt(0, 1)
                var partial = stack
                partial[1].frame.origin.x -= 4
                var replaced = stack
                replaced[1].target = WindowTarget(pid: behind.pid, number: 118)
                for changed in [raised, partial, replaced] {
                    XCTAssertNil(split.landing(at: moved, handle: handle, in: changed, pressed: pressed))
                    XCTAssertFalse(plan.recheck(changed, covers: [], resolved: group.targets))
                }
            }
        }
    }

    @MainActor func testFixedOverlayResolvesToStandardWindowInBothDirections() throws {
        let helper = WindowTarget(pid: 1570, number: 129)
        let left = WindowTarget(pid: 1570, number: 115)
        let right = WindowTarget(pid: 2346, number: 253)
        let frame = CGRect(x: 10, y: 40, width: 1117, height: 1390)
        let peer = CGRect(x: 1140, y: 40, width: 1410, height: 1390)
        let stack: [WindowSwap.Surface] = [(helper, frame), (left, frame), (right, peer)]
        let point = CGPoint(x: 1133, y: 735)
        let split = try XCTUnwrap(VisibleSplit.at(point, windows: stack,
            screen: CGRect(x: 0, y: 0, width: 2560, height: 1440), options: Preferences(),
            workArea: CGRect(x: 0, y: 30, width: 2560, height: 1410)))
        XCTAssertEqual(split.targets, [helper, right])
        let handle = try XCTUnwrap(split.hoverHandle(at: point))
        let pressed = split.neighbors(in: stack)
        let lookup: (WindowTarget, CGRect) -> Peer? = { id, frame in id == helper ? nil : Peer(frame) }
        for delta: CGFloat in [-100, 100] {
            let moved = split.seam.moved(by: delta)
            let plan = try XCTUnwrap(split.landing(at: moved, handle: handle, in: stack, pressed: pressed))
            let group = try XCTUnwrap(plan.resolve(split.targets, frames: split.seam.frames,
                lookup: lookup, overlay: { $0 == helper && $1.frame == frame }))
            let accepted = try XCTUnwrap(LinkedResize.applyResize(group.windows, start: split.seam,
                from: split.seam, latest: { moved }))
            XCTAssertEqual(accepted.frames, moved.frames)
            let placement = Placement(Settings(defaults: nil))
            placement.linkedRecorder()(group.targets, split.seam.frames, accepted.frames)
            let step = try XCTUnwrap(placement.history.last)
            XCTAssertEqual(step.changes.reversed().map(\.target), [right, left])
            XCTAssertTrue(step.matches([(left, moved.frames[0]), (right, moved.frames[1])]))
            XCTAssertNil(plan.resolve(split.targets, frames: split.seam.frames, lookup: lookup,
                                      overlay: { _, _ in false }))
            let direct = plan.resolve(split.targets, frames: split.seam.frames,
                                      lookup: { id, _ in id }, overlay: { _, _ in XCTFail(); return true })
            if delta < 0 { XCTAssertNil(direct) }
            else { XCTAssertEqual(direct?.targets, [helper, right]) }
        }
        let moved = split.seam.moved(by: -100)
        XCTAssertNil(split.landing(at: moved, handle: handle, in: stack, pressed: .init()))
        let replacement = WindowTarget(pid: 1570, number: 999)
        for extra in [(WindowTarget(pid: 333, number: 23), frame),
                      (replacement, frame.offsetBy(dx: 1, dy: 0)), (replacement, frame)] {
            let changed: [WindowSwap.Surface] = [(helper, frame), extra, (left, frame), (right, peer)]
            XCTAssertNil(split.landing(at: moved, handle: handle, in: changed, pressed: pressed))
        }
    }

    @MainActor
    func testRegrabBeforePreviousHistoryCallback() throws {
        let placement = Placement(Settings(defaults: nil))
        let targets = [WindowTarget(pid: 1, number: 11), WindowTarget(pid: 1, number: 12)]
        let seam = try XCTUnwrap(SplitSeam(
            CGRect(x: 10, y: 10, width: 480, height: 480),
            CGRect(x: 500, y: 10, width: 480, height: 480)))
        placement.advance()
        let first = placement.linkedRecorder()
        placement.advance()
        let second = placement.linkedRecorder()
        let middle = seam.moved(by: 60).frames
        first(targets, seam.frames, middle)
        second(targets, middle, seam.moved(by: 120).frames)
        XCTAssertEqual(placement.history.steps.count, 2)
        XCTAssertEqual(placement.history.last?.changes.map(\.before), middle)
        first(targets, seam.frames, middle)
        XCTAssertEqual(placement.history.steps.count, 2)
    }
}
