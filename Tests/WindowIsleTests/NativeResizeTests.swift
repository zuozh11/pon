import CoreGraphics
import XCTest

@testable import Pull

final class NativeResizeTests: XCTestCase {
    private let display = CGRect(x: 0, y: 30, width: 2560, height: 1410)

    @MainActor
    func testRightEdgeDeliversEveryDragBeforeDrawingLatestPointer() async throws {
        let frame = CGRect(x: 480, y: 360, width: 1288, height: 992)
        let press = CGPoint(x: 1708, y: 842)
        let resize = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: frame), frame: frame, press: press, displays: [display]))
        var drawn: [CGPoint] = []
        var previous: NativeResize.PointerPreview? = .init()
        previous?.enqueue(press) { _ in XCTFail("Ended gesture drew over the next drag") }
        previous = nil
        let preview = NativeResize.PointerPreview()
        for dx in [CGFloat(-8), -32, -261, -225] {
            let point = CGPoint(x: press.x + dx, y: press.y + dx / 4)
            let drag = try XCTUnwrap(CGEvent(
                mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left))
            drag.flags = .maskControl
            let pointer = resize.redirect(drag)
            preview.enqueue(pointer.physical) { drawn.append($0) }
            XCTAssertEqual(drag.location, CGPoint(x: frame.maxX - 1 + dx, y: press.y))
            XCTAssertFalse(drag.flags.contains(.maskControl))
            XCTAssertTrue(drawn.isEmpty)
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        withExtendedLifetime(preview) {
            XCTAssertEqual(drawn, [CGPoint(x: press.x - 225, y: press.y - 225 / 4.0)])
        }
    }

    func testGridTracksResponsiveWindowThroughTurnsButRejectsOldPositions() throws {
        let start = CGRect(x: 500, y: 300, width: 900, height: 750)
        for press in [CGPoint(x: 510, y: 620), CGPoint(x: 1380, y: 620),
                      CGPoint(x: 900, y: 320), CGPoint(x: 900, y: 1020), CGPoint(x: 1380, y: 1020)] {
            let mapping = try XCTUnwrap(NativeResize(
                target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
            var history = NativeResize.History()
            var previous = mapping.anchor
            // Recorded top-edge positions from 19.30–19.50 s, applied on each edge.
            for (i, value) in [203, 200, 214, 301, 346, 346, 306].enumerated() {
                let now = Double(i) / 30
                let delta = CGFloat(value - 214)
                let edge = mapping.translate(CGPoint(x: press.x + delta, y: press.y + delta))
                history.move(from: previous, to: edge, at: now)
                let actual = mapping.previewFrame(start, edge: previous)
                _ = history.resolve(actual, mapping: mapping, start: start, edge: edge, at: now)
                XCTAssertEqual(history.gridFrame(actual, mapping: mapping, start: start, edge: edge, at: now), actual)
                previous = edge
            }
            XCTAssertEqual(history.gridFrame(start, mapping: mapping, start: start, edge: previous, at: 0.31),
                           mapping.previewFrame(start, edge: previous))
        }
    }

    func testTopLeftGridCanCrossAStopWhenOppositeEdgeAlsoShifted() throws {
        let start = CGRect(x: 1785, y: 46, width: 2000, height: 1550)
        let press = CGPoint(x: 2000, y: 220)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 30, width: 3840, height: 1578)]))
        var history = NativeResize.History()
        var previous = mapping.anchor
        for (t, x, y) in [(0.0, 1820, 46), (0.15, 1820, 46), (0.2, 1965, 48),
                          (0.3, 2361, 327), (0.4, 2179, 285), (0.6, 1917, 81)] {
            let edge = mapping.translate(CGPoint(x: press.x + CGFloat(x) - start.minX + 3,
                                                 y: press.y + CGFloat(y) - start.minY - 3))
            history.move(from: previous, to: edge, at: t)
            previous = edge
            let drift = t > 0.15 ? 2 : 0
            let actual = CGRect(x: x, y: y, width: 3785 - x + drift, height: 1596 - y + drift)
            _ = history.resolve(actual, mapping: mapping, start: start, edge: edge, at: t)
            XCTAssertEqual(history.gridFrame(actual, mapping: mapping, start: start, edge: edge, at: t), actual)
        }
    }

    func testCrossedStopDoesNotReturnOnRepeatedOrNewerWindowFrames() throws {
        let start = CGRect(x: 1785, y: 46, width: 2000, height: 1550)
        let press = CGPoint(x: 2000, y: 220)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 30, width: 3840, height: 1578)]))
        func edge(_ x: Int) -> CGPoint {
            mapping.translate(CGPoint(x: press.x + CGFloat(x) - start.minX + 3, y: press.y - 3))
        }
        for newer in [false, true] {
            var history = NativeResize.History()
            var last: CGRect?
            var point = mapping.anchor
            for (i, x) in [1820, 1820, 1860, 1900, 1940, 1980, 2020, 2060].enumerated() {
                let t = i == 0 ? 0 : 0.15 + Double(i - 1) / 60
                let request = edge(x)
                history.move(from: point, to: request, at: t)
                point = request
                let left = i < 2 ? x : newer ? x + 40 : x - (i % 2) * 40
                if i >= 2 && newer {
                    point = edge(left)
                    history.move(from: request, to: point, at: t + 0.0005)
                }
                let frame = CGRect(x: left, y: 46, width: 3785 - left + (i < 2 ? 0 : 2), height: 1550)
                _ = history.resolve(frame, mapping: mapping, start: start, edge: request, at: t)
                last = history.gridFrame(frame, mapping: mapping, start: start, edge: point,
                                         at: t + 0.001, previous: last)
                XCTAssertEqual(last, frame)
                if i >= 2 {
                    let extra = history.intermediateFrame(mapping: mapping, start: start, edge: edge(left + 5),
                                                          previous: last)
                    XCTAssertEqual(extra.minX, frame.minX)
                }
            }
            let stopped = try XCTUnwrap(last)
            XCTAssertEqual(history.gridFrame(stopped, mapping: mapping, start: start, edge: edge(2160),
                                             at: 0.55, previous: last), stopped)
        }
    }

    @MainActor
    func testContactRoundingRequiresBothFramesWithinTheSameGap() {
        let start = CGRect(x: 200, y: 200, width: 500, height: 500)
        let stack: [WindowSwap.Surface] = [
            (WindowTarget(pid: 11, number: 1), start),
            (WindowTarget(pid: 22, number: 2), start.offsetBy(dx: 560, dy: 0)),
        ]
        func contact(_ right: Int, _ measured: Int) -> Bool {
            ControlDrag.sameContact(CGRect(x: 200, y: 200, width: measured - 200, height: 500),
                latest: CGRect(x: 200, y: 200, width: right - 200, height: 500),
                in: stack, source: 0, spacing: 10)
        }
        XCTAssertEqual([736, 742, 748, 754, 760, 766].map { contact($0, $0 - 1) },
                       [false, true, true, true, true, false])
        XCTAssertFalse(contact(761, 760))
        XCTAssertFalse(contact(735, 736))
        XCTAssertFalse(contact(754, 742))
    }

    func testSameLegReadMustReachLatestUnclampedEdgeToConfirmContact() throws {
        let start = CGRect(x: 200, y: 200, width: 500, height: 500)
        let press = CGPoint(x: 620, y: 470)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        let first = mapping.translate(CGPoint(x: 670, y: 470))
        let next = mapping.translate(CGPoint(x: 674, y: 470))
        let measured = mapping.previewFrame(start, edge: next)
        XCTAssertTrue(mapping.caughtUp(measured, start: start, edge: next))
        XCTAssertFalse(mapping.caughtUp(mapping.previewFrame(start, edge: first), start: start, edge: next))
        XCTAssertFalse(mapping.caughtUp(measured.offsetBy(dx: 1, dy: 0), start: start, edge: next))
    }

    func testSameDirectionReadsCannotUndoHighRefreshDrawsBeforeTheWindowSettles() throws {
        let start = CGRect(x: 1553, y: 40, width: 1774, height: 1347)
        let press = CGPoint(x: 1668, y: 55)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 30, width: 3337, height: 1367)]))
        var history = NativeResize.History()
        var edge = mapping.anchor
        var last = start
        for (time, x, read) in [(0.044, 4, 0), (0.080, 8, 4), (0.112, 12, 4), (0.135, 16, 12),
                                (0.170, 20, 16), (0.195, 24, 16), (0.218, 28, 24)] {
            let next = CGPoint(x: mapping.anchor.x + CGFloat(x), y: mapping.anchor.y)
            history.move(from: edge, to: next, at: time)
            edge = next
            last = history.intermediateFrame(mapping: mapping, start: start, edge: edge, previous: last)
            let frame = mapping.previewFrame(start, edge: CGPoint(x: mapping.anchor.x + CGFloat(read), y: edge.y))
            _ = history.resolve(frame, mapping: mapping, start: start, edge: edge, at: time + 0.015)
            last = history.gridFrame(frame, mapping: mapping, start: start, edge: edge,
                                     at: time + 0.019, previous: last)
            XCTAssertEqual(last.minX, start.minX + CGFloat(x))
        }
        let turn = CGPoint(x: edge.x - 8, y: edge.y + 8)
        history.move(from: edge, to: turn, at: 0.25)
        let accepted = mapping.previewFrame(start, edge: CGPoint(x: turn.x + 2, y: turn.y - 4))
        let shown = history.gridFrame(accepted, mapping: mapping, start: start, edge: turn, at: 0.26, previous: last)
        XCTAssertEqual(shown, accepted)
    }

    func testFinderFineDragWaitsForActualTravelAndAcceptsFirstQuietRead() throws {
        let start = CGRect(x: 1553, y: 40, width: 1774, height: 1347)
        let press = CGPoint(x: 1668, y: 55)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 30, width: 3337, height: 1367)]))
        var history = NativeResize.History()
        var edge = mapping.anchor
        var shown = start
        // Finder's first three pointer steps and asynchronous frame returns.
        for (ms, input, actual) in [(60.6, 4, -1), (76, 4, 0), (86.7, 4, 0),
                                    (99.6, 8, -1), (103, 8, 0), (119.9, 8, 4),
                                    (127.5, 12, -1), (136.7, 12, 4), (153.5, 12, 4)] {
            let time = ms / 1000
            if actual < 0 {
                let next = mapping.translate(CGPoint(x: press.x + CGFloat(input), y: press.y))
                history.move(from: edge, to: next, at: time)
                edge = next
                XCTAssertTrue(history.fineStep(mapping))
                continue
            }
            let frame = mapping.previewFrame(start, edge: CGPoint(x: mapping.anchor.x + CGFloat(actual), y: edge.y))
            _ = history.resolve(frame, mapping: mapping, start: start, edge: edge, at: time)
            shown = history.gridFrame(frame, mapping: mapping, start: start, edge: edge, at: time,
                                      previous: shown, checking: [86.7, 119.9, 153.5].contains(ms))
            XCTAssertEqual(shown, frame)
        }
        let fast = CGPoint(x: edge.x + 40, y: edge.y)
        history.move(from: edge, to: fast, at: 0.20)
        XCTAssertFalse(history.fineStep(mapping))
        let slow = CGPoint(x: fast.x, y: fast.y + 4)
        history.move(from: fast, to: slow, at: 0.24)
        XCTAssertTrue(history.fineStep(mapping))
        history.move(from: slow, to: fast, at: 0.248)
        XCTAssertFalse(history.fineStep(mapping))
    }

    func testQuietCheckCorrectsRepeatedTopLeftReadingBeforeReleaseWithoutLockingWidth() throws {
        let start = CGRect(x: 1553, y: 40, width: 1774, height: 1347)
        let press = CGPoint(x: 1668, y: 55)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 30, width: 3337, height: 1367)]))
        var history = NativeResize.History()
        var previous = mapping.anchor
        func move(_ dx: CGFloat, _ time: Double) {
            let edge = mapping.translate(CGPoint(x: press.x + dx, y: press.y))
            history.move(from: previous, to: edge, at: time)
            previous = edge
        }
        func read(_ dx: CGFloat, _ time: Double) -> Bool {
            let frame = mapping.previewFrame(start, edge: CGPoint(x: mapping.anchor.x + dx, y: mapping.anchor.y))
            _ = history.resolve(frame, mapping: mapping, start: start, edge: previous, at: time)
            return history.settledGrid(frame, initial: start, at: time)
        }
        move(4, 0.0606)
        XCTAssertFalse(read(0, 0.076))
        XCTAssertFalse(read(0, 0.0867))
        move(8, 0.0996)
        XCTAssertFalse(read(0, 0.103))
        XCTAssertFalse(read(4, 0.1199))
        move(12, 0.1275)
        XCTAssertFalse(read(4, 0.1367))
        XCTAssertFalse(read(4, 0.1535))
        XCTAssertTrue(read(4, 0.2035))
        XCTAssertTrue(read(4, 0.287))
        move(20, 0.3)
        XCTAssertEqual(mapping.previewFrame(start, edge: previous, measured: history.gridLimits).minX, start.minX + 20)
        move(8, 0.31)
        XCTAssertFalse(read(4, 0.325))
        XCTAssertFalse(read(4, 0.38))
    }

    func testHighRefreshGridDrawsBetweenUnchangedSampleTimes() {
        var cadence = NativeResize.GridCadence(grid: true, refreshRate: 120)
        var clock = NativeHintClock()
        var reads = [Int]()
        var draws = 0
        for tick in 0..<120 {
            let time = 10 + Double(tick) / 120
            let edge = CGPoint(x: 100, y: 500 + tick)
            clock.move(to: edge)
            let frame = CGRect(x: 0, y: 0, width: 100, height: edge.y)
            if cadence.shouldSample(at: time) {
                reads.append(tick)
                XCTAssertEqual(clock.advance(canCheck: true, now: time), .follow)
            } else {
                XCTAssertTrue(clock.hasPendingMove)
            }
            if cadence.changed(frame) { draws += 1 }
            XCTAssertFalse(cadence.changed(frame))
        }
        XCTAssertEqual(cadence.tickInterval, 1.0 / 120)
        XCTAssertEqual(reads, Array(stride(from: 0, to: 120, by: 2)))
        XCTAssertEqual(draws, 120)
        XCTAssertEqual(NativeResize.GridCadence(grid: true, refreshRate: 60).tickInterval, 1.0 / 60)
        XCTAssertEqual(NativeResize.GridCadence(grid: false, refreshRate: 120).tickInterval, 1.0 / 30)
    }

    func testMissedGridTickDoesNotShiftSamplingOrReplayOldFrames() {
        var cadence = NativeResize.GridCadence(grid: true, refreshRate: 120)
        let times = [0, 1, 2, 4, 5, 11, 12, 13, 14]
        XCTAssertEqual(times.filter { cadence.shouldSample(at: Double($0) / 120) }, [0, 2, 4, 11, 13])
        let frame = CGRect(x: 100, y: 50, width: 700, height: 490)
        XCTAssertTrue(cadence.changed(frame))
        XCTAssertFalse(cadence.changed(frame))
        var next = NativeResize.GridCadence(grid: true, refreshRate: 120)
        XCTAssertTrue(next.changed(frame))
        XCTAssertTrue(next.shouldSample(at: 0))
    }

    func testControlPreviewChecksClampedWindowAgainAfterItSettles() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 300)
        let press = CGPoint(x: 575, y: 250)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        let edge = mapping.translate(CGPoint(x: press.x - 40, y: press.y))
        XCTAssertEqual(mapping.previewFrame(start, edge: edge).width, 460)
        let target = WindowTarget(pid: 123, number: 45)
        let accepted = CGRect(x: 100, y: 100, width: 490, height: 300)
        let row: [String: Any] = ["kCGWindowOwnerPID": NSNumber(value: target.pid),
            "kCGWindowNumber": NSNumber(value: target.number), "kCGWindowBounds": accepted.dictionaryRepresentation]
        XCTAssertEqual(target.presentedFrame(in: row), accepted)
        XCTAssertNil(WindowTarget(pid: 124, number: 45).presentedFrame(in: row))
        XCTAssertNil(WindowTarget(pid: 123, number: 46).presentedFrame(in: row))
        var clock = NativeHintClock()
        clock.move(to: mapping.anchor)
        clock.move(to: edge)
        XCTAssertEqual(clock.advance(canCheck: true, now: 0), .follow)
        XCTAssertEqual(clock.advance(canCheck: true, now: 0.02), .check)
        XCTAssertEqual(clock.advance(canCheck: true, now: 0.08), .check)
        XCTAssertEqual(clock.advance(canCheck: true, now: 0.15), .check)
        XCTAssertEqual(clock.advance(canCheck: true, now: 1), .idle)
    }

    func testOneIntermediateReadCannotPinTheGridAcrossTheRecordedReversal() throws {
        let start = CGRect(x: 1800, y: 52, width: 1500, height: 1150)
        let press = CGPoint(x: 1920, y: 1050)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 0, width: 3337, height: 1397)]))
        let scale = 1397.0 / 1608
        let bottoms = [1252, 1002, 950, 911, 914, 923, 1032, 1089, 1160, 1187, 1191, 1185, 1157, 921, 809]
        for repeated in [false, true] {
            var history = NativeResize.History()
            var last = mapping.anchor
            for (i, y) in bottoms.enumerated() {
                let point = CGPoint(x: press.x - CGFloat(i), y: press.y + CGFloat(y) * scale - start.maxY)
                let edge = mapping.translate(point)
                let time = Double(i) / 30
                history.move(from: last, to: edge, at: time)
                last = edge
                let grid = mapping.previewFrame(start, edge: edge, measured: history.gridLimits)
                XCTAssertEqual(grid.maxY / scale, CGFloat(y), accuracy: 0.01)
                XCTAssertEqual(grid.minX, start.minX - CGFloat(i), accuracy: 0.01)
                if repeated || i <= 1 || (8...12).contains(i) {
                    var read = mapping.previewFrame(start, edge: edge)
                    if y < 1148 { read.size.height = 1148 * scale - start.minY }
                    _ = history.resolve(read, mapping: mapping, start: start, edge: edge, at: time + 0.001)
                }
            }
        }
    }

    func testGridRequiresRepeatedEvidenceAndReleasesVerifiedBounds() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 400)
        let press = CGPoint(x: 570, y: 470)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        var history = NativeResize.History()
        let edge = mapping.translate(CGPoint(x: 510, y: 530))
        let actual = CGRect(x: 100, y: 100, width: 480, height: 420)
        let raw = mapping.previewFrame(start, edge: edge)
        history.move(from: mapping.anchor, to: edge, at: 0)
        for time in [0.001, 0.06, 0.14] {
            let seam = history.resolve(actual, mapping: mapping, start: start, edge: edge, at: time)
            XCTAssertEqual(seam.frame, actual)
            let grid = mapping.previewFrame(start, edge: edge, measured: history.gridLimits)
            XCTAssertEqual(grid, time < 0.1 ? raw : actual)
        }
        let back = mapping.translate(CGPoint(x: 590, y: 450))
        XCTAssertEqual(mapping.previewFrame(start, edge: back, measured: history.gridLimits),
                       mapping.previewFrame(start, edge: back))
        _ = history.resolve(raw, mapping: mapping, start: start, edge: edge, at: 0.16)
        XCTAssertEqual(mapping.previewFrame(start, edge: edge, measured: history.gridLimits), raw)
    }

    func testContinuousPressureFindsBothBoundsBeforeRelease() throws {
        let start = CGRect(x: 1000, y: 50, width: 900, height: 950)
        let press = CGPoint(x: 1100, y: 920)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 0, width: 3337, height: 1397)]))
        for sign in [CGFloat(-1), 1] {
            var history = NativeResize.History()
            var last = mapping.anchor
            for tick in 0...20 {
                let time = Double(tick) / 60
                let delta = CGFloat(20 + tick * 10) * sign
                let edge = mapping.translate(CGPoint(x: press.x, y: press.y + delta))
                history.move(from: last, to: edge, at: time)
                last = edge
                var actual = start
                actual.size.height += min(abs(delta), 60) * sign
                let grid = mapping.previewFrame(start, edge: edge, measured: history.gridLimits)
                if tick >= 15 { XCTAssertEqual(grid, actual) }
                _ = history.resolve(actual, mapping: mapping, start: start, edge: edge, at: time + 0.001)
            }
        }
    }

    func testHorizontalTravelCannotConfirmARepeatedOldCornerFrame() throws {
        let start = CGRect(x: 1000, y: 50, width: 900, height: 950)
        let press = CGPoint(x: 1100, y: 920)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 0, width: 3337, height: 1397)]))
        for count in [7, 15] {
            var history = NativeResize.History()
            var last = mapping.anchor
            for tick in 0...(count + 1) {
                let time = Double(tick) / 60
                let y: CGFloat = tick == 0 ? 1252 : tick <= count ? 1002 : 911
                let edge = mapping.translate(CGPoint(x: press.x - CGFloat(tick * 2), y: press.y + y - 1000))
                history.move(from: last, to: edge, at: time)
                last = edge
                let grid = mapping.previewFrame(start, edge: edge, measured: history.gridLimits)
                XCTAssertEqual(grid.maxY, y)
                var frame = mapping.previewFrame(start, edge: edge)
                if (1...count).contains(tick) {
                    frame = start
                    frame.size.height = 1148 - start.minY
                }
                _ = history.resolve(frame, mapping: mapping, start: start, edge: edge, at: time + 0.0005)
            }
        }
    }

    func testFastResizeUsesTwoTargetedChecksAndDiscardsContradictoryEvidence() throws {
        let start = CGRect(x: 1000, y: 50, width: 900, height: 950)
        let press = CGPoint(x: 1100, y: 920)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 0, width: 3337, height: 1397)]))
        for agrees in [true, false] {
            var history = NativeResize.History()
            var last = mapping.anchor
            var checks = 0
            for (tick, y) in stride(from: 620, through: 220, by: -25).enumerated() {
                let time = Double(tick) / 60
                let edge = mapping.translate(CGPoint(x: press.x, y: press.y + CGFloat(y) - start.maxY))
                history.move(from: last, to: edge, at: time)
                last = edge
                let raw = mapping.previewFrame(start, edge: edge)
                let grid = mapping.previewFrame(start, edge: edge, measured: history.gridLimits)
                var ax = raw
                ax.size.height = max(490, raw.height)
                let check = history.shouldCheck(raw, actual: ax, target: .from(point: press, frame: start), at: time)
                if check { checks += 1 }
                if tick <= 7 { XCTAssertEqual(grid, raw) }
                _ = history.resolve(ax, mapping: mapping, start: start, edge: edge, at: time,
                                    witness: check ? (agrees ? ax : raw) : nil)
                if check && checks == 1 {
                    let shown = history.gridFrame(ax, mapping: mapping, start: start, edge: edge, at: time)
                    XCTAssertEqual(shown, agrees ? ax : raw)
                    XCTAssertEqual(mapping.previewFrame(start, edge: edge, measured: history.gridLimits), raw)
                    let more = CGPoint(x: edge.x - 3, y: edge.y - 10)
                    let between = history.intermediateFrame(mapping: mapping, start: start, edge: more, previous: shown)
                    XCTAssertEqual(between.minX, raw.minX - 3)
                    XCTAssertEqual(between.maxY, agrees ? ax.maxY : raw.maxY - 10)
                    var reversed = history
                    let back = CGPoint(x: edge.x, y: edge.y + 10)
                    reversed.move(from: edge, to: back, at: time + 0.005)
                    XCTAssertEqual(reversed.intermediateFrame(mapping: mapping, start: start, edge: back,
                                                              previous: shown), mapping.previewFrame(start, edge: back))
                }
                if tick >= 7 {
                    XCTAssertEqual(mapping.previewFrame(start, edge: edge, measured: history.gridLimits),
                                   agrees ? ax : raw)
                }
            }
            XCTAssertEqual(checks, agrees ? 2 : 1)
        }
    }

    func testMovingAXDoesNotSpendChecksNeededAtALaterLimit() throws {
        let start = CGRect(x: 1000, y: 50, width: 900, height: 950)
        let press = CGPoint(x: 1100, y: 920)
        let target = ResizeTarget.from(point: press, frame: start)
        let mapping = try XCTUnwrap(NativeResize(
            target: target, frame: start, press: press, displays: [CGRect(x: 0, y: 0, width: 3337, height: 1397)]))
        for alternate in [false, true] {
            var history = NativeResize.History()
            var last = mapping.anchor
            var previous = start
            var checks = [Int]()
            for tick in 0...30 {
                let time = Double(tick) / 60
                let edge = mapping.translate(CGPoint(x: press.x, y: press.y - CGFloat(30 + tick * 25)))
                history.move(from: last, to: edge, at: time)
                last = edge
                let raw = mapping.previewFrame(start, edge: edge)
                var actual = raw
                actual.size.height = max(490, raw.height)
                let ax = alternate && tick.isMultiple(of: 2) ? actual : previous
                previous = actual
                let check = history.shouldCheck(raw, actual: ax, target: target, at: time)
                if check { checks.append(tick) }
                _ = history.resolve(ax, mapping: mapping, start: start, edge: edge, at: time,
                                    witness: check ? actual : nil)
                if tick >= 22 {
                    XCTAssertEqual(mapping.previewFrame(start, edge: edge, measured: history.gridLimits), actual)
                }
            }
            XCTAssertEqual(checks, [20, 21])
        }
    }

    func testLateCompositorGetsOneRetryWithoutTreatingDisagreementAsProof() throws {
        let start = CGRect(x: 1000, y: 50, width: 900, height: 950)
        let press = CGPoint(x: 1100, y: 920)
        let target = ResizeTarget.from(point: press, frame: start)
        let mapping = try XCTUnwrap(NativeResize(
            target: target, frame: start, press: press, displays: [CGRect(x: 0, y: 0, width: 3337, height: 1397)]))
        var history = NativeResize.History()
        var last = mapping.anchor
        var checks = [Int]()
        for tick in 0...16 {
            let time = Double(tick) / 60
            let edge = mapping.translate(CGPoint(x: press.x, y: press.y - CGFloat(380 + tick * 25)))
            history.move(from: last, to: edge, at: time)
            last = edge
            let raw = mapping.previewFrame(start, edge: edge)
            var actual = raw
            actual.size.height = max(490, raw.height)
            let check = history.shouldCheck(raw, actual: actual, target: target, at: time)
            if check { checks.append(tick) }
            var delayed = actual
            if tick == 6 { delayed.size.height += 5 }
            _ = history.resolve(actual, mapping: mapping, start: start, edge: edge, at: time,
                                witness: check ? delayed : nil)
            let grid = mapping.previewFrame(start, edge: edge, measured: history.gridLimits)
            if tick == 8 { XCTAssertEqual(grid, raw) }
            if tick == 16 { XCTAssertEqual(grid, actual) }
        }
        XCTAssertEqual(checks, [6, 8])
    }

    func testRevisitedStopRequiresFreshEvidenceAndForgetsTravelBeyondIt() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 300)
        let press = CGPoint(x: 575, y: 250)
        let target = ResizeTarget.from(point: press, frame: start)
        let mapping = try XCTUnwrap(NativeResize(
            target: target, frame: start, press: press, displays: [display]))
        for released in [false, true] {
            var history = NativeResize.History()
            var last = mapping.anchor
            func sample(_ width: CGFloat, _ accepted: CGFloat, _ time: Double, verify: Bool) -> CGFloat {
                let point = CGPoint(x: press.x + width - start.width, y: press.y)
                let edge = mapping.translate(point)
                history.move(from: last, to: edge, at: time)
                last = edge
                let raw = mapping.previewFrame(start, edge: edge)
                var frame = start
                frame.size.width = accepted
                let check = history.shouldCheck(raw, actual: frame, target: target, at: time)
                if verify { XCTAssertTrue(check) }
                _ = history.resolve(frame, mapping: mapping, start: start, edge: edge, at: time,
                                    witness: verify && check ? frame : nil)
                return mapping.previewFrame(start, edge: edge, measured: history.gridLimits).width
            }
            XCTAssertEqual(sample(410, 450, 0, verify: false), 410)
            XCTAssertEqual(sample(390, 450, 0.02, verify: true), 390)
            XCTAssertEqual(sample(370, 450, 0.04, verify: true), 450)
            XCTAssertEqual(sample(430, 450, 0.16, verify: false), 450)
            XCTAssertEqual(sample(470, 470, 0.18, verify: false), 470)
            if released { XCTAssertEqual(sample(440, 440, 0.20, verify: false), 440) }
            XCTAssertEqual(sample(420, 450, 0.22, verify: false), 420)
            XCTAssertEqual(sample(400, 450, 0.24, verify: true), released ? 400 : 450)
        }
    }

    func testWitnessCannotPromoteAnOldFixedEdgeOrSurviveReversal() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 400)
        let press = CGPoint(x: 570, y: 470)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        var history = NativeResize.History()
        var previous = mapping.anchor
        for (tick, dx) in [-50, -60, -70, -20, -80].enumerated() {
            let edge = mapping.translate(CGPoint(x: press.x + CGFloat(dx), y: press.y - CGFloat(tick * 10)))
            let time = Double(tick) / 60
            history.move(from: previous, to: edge, at: time)
            previous = edge
            let requested = mapping.previewFrame(start, edge: edge)
            var actual = requested
            actual.size.width = 480
            var witness = actual
            if tick == 2 {
                witness.origin.x += 15
                witness.size.width -= 15
            }
            _ = history.resolve(actual, mapping: mapping, start: start, edge: edge, at: time,
                                witness: tick > 0 ? witness : nil)
            XCTAssertEqual(mapping.previewFrame(start, edge: edge, measured: history.gridLimits), requested)
        }
    }

    func testCornerHandleOffsetIsNotALimitWhenResumingAfterPause() throws {
        let start = CGRect(x: 1060, y: 250, width: 1120, height: 650)
        let press = CGPoint(x: 1200, y: 820)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 900, y: 148, width: 1440, height: 1100)]))
        var history = NativeResize.History()
        var last = mapping.anchor
        func sample(_ bottom: CGFloat, at time: Double) -> CGFloat {
            let edge = mapping.translate(CGPoint(x: press.x, y: press.y + bottom - start.maxY))
            history.move(from: last, to: edge, at: time)
            last = edge
            var frame = start
            frame.size.height = max(edge.y, 730) - start.minY
            _ = history.resolve(frame, mapping: mapping, start: start, edge: edge, at: time)
            return mapping.previewFrame(start, edge: edge, measured: history.gridLimits).maxY
        }
        _ = sample(1044, at: 0.26)
        _ = sample(803, at: 0.68)
        _ = sample(875, at: 1.69)
        _ = sample(875, at: 1.71)
        _ = sample(875, at: 1.76)
        _ = sample(875, at: 1.84)
        _ = sample(680, at: 2.16)
        _ = sample(875, at: 2.36)
        XCTAssertEqual(sample(907, at: 2.39), 902)
        XCTAssertEqual(sample(1005, at: 2.51), 1000)
        XCTAssertEqual(sample(984, at: 2.54), 979)
    }

    func testOneTickLagInOneDirectionDoesNotCalibrateTheHandle() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 400)
        let press = CGPoint(x: 570, y: 470)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        let step = start.maxY - mapping.anchor.y
        var history = NativeResize.History()
        var last = mapping.anchor
        for tick in 1...10 {
            let edge = CGPoint(x: last.x, y: last.y + step)
            let time = Double(tick) / 60
            history.move(from: last, to: edge, at: time)
            let old = mapping.previewFrame(start, edge: last)
            _ = history.resolve(old, mapping: mapping, start: start, edge: edge, at: time)
            XCTAssertEqual(mapping.previewFrame(start, edge: edge, measured: history.gridLimits),
                           mapping.previewFrame(start, edge: edge))
            last = edge
        }
    }

    func testOneWayMixedStepsAfterPauseDoNotTurnTheGripIntoAMaximum() throws {
        let start = CGRect(x: 1060, y: 250, width: 1120, height: 650)
        for press in [CGPoint(x: 1200, y: 820), CGPoint(x: 1600, y: 820)] {
            let mapping = try XCTUnwrap(NativeResize(
                target: .from(point: press, frame: start), frame: start, press: press,
                displays: [CGRect(x: 0, y: 0, width: 3337, height: 1397)]))
            let inset = start.maxY - mapping.anchor.y
            var history = NativeResize.History()
            var previous = mapping.anchor
            var travel: CGFloat = 0
            for tick in 0...29 {
                if tick <= 2 { travel += 10 }
                if tick >= 15 { travel += tick.isMultiple(of: 2) ? 13 : inset }
                let time = Double(tick) / 60
                let edge = mapping.translate(CGPoint(x: press.x, y: press.y + travel))
                history.move(from: previous, to: edge, at: time)
                previous = edge
                var actual = start
                actual.size.height = edge.y - start.minY
                _ = history.resolve(actual, mapping: mapping, start: start, edge: edge, at: time)
                let grid = mapping.previewFrame(start, edge: edge, measured: history.gridLimits)
                XCTAssertEqual(grid.maxY, actual.maxY, accuracy: inset)
            }
        }
    }

    func testReversedHistoricalSamplesDoNotCalibrateOrHideASmallRealLimit() throws {
        let start = CGRect(x: 1060, y: 250, width: 1120, height: 650)
        for press in [CGPoint(x: 1200, y: 820), CGPoint(x: 1600, y: 820)] {
            let mapping = try XCTUnwrap(NativeResize(
                target: .from(point: press, frame: start), frame: start, press: press,
                displays: [CGRect(x: 0, y: 0, width: 3337, height: 1397)]))
            let inset = start.maxY - mapping.anchor.y
            var history = NativeResize.History()
            var previous = mapping.anchor
            let path: [CGFloat] = [0, inset, 30, 60, 30 + inset, 20, 10, 0, -10, -20]
            for (tick, delta) in path.enumerated() {
                let time = Double(tick) / 60
                let edge = mapping.translate(CGPoint(x: press.x, y: press.y + delta))
                history.move(from: previous, to: edge, at: time)
                previous = edge
                var frame = mapping.previewFrame(start, edge: edge)
                if tick == 1 || tick == 4 { frame.size.height -= inset }
                _ = history.resolve(frame, mapping: mapping, start: start, edge: edge, at: time)
                XCTAssertEqual(history.gridLimits.height.offset, 0)
            }

            // The same discrepancy at one size only can be a real stop.
            let edge = mapping.translate(CGPoint(x: press.x, y: press.y + 80 + inset))
            history.move(from: previous, to: edge, at: 0.3)
            var actual = start
            actual.size.height += 80
            for time in [0.3, 0.36, 0.45] {
                _ = history.resolve(actual, mapping: mapping, start: start, edge: edge, at: time)
            }
            let farther = mapping.translate(CGPoint(x: press.x, y: press.y + 120))
            XCTAssertEqual(mapping.previewFrame(start, edge: farther, measured: history.gridLimits), actual)
        }
    }

    func testDifferentAcceptedSizesCanCrossAnOldStopWithoutExactPointerMatch() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 400)
        let press = CGPoint(x: 570, y: 470)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        for sign in [CGFloat(-1), 1] {
            var history = NativeResize.History()
            var last = mapping.anchor
            func sample(_ delta: CGFloat, _ observed: CGFloat, _ time: Double) -> CGFloat {
                let edge = mapping.translate(CGPoint(x: press.x + delta * sign, y: press.y))
                history.move(from: last, to: edge, at: time)
                last = edge
                var frame = start
                frame.size.width += observed * sign
                _ = history.resolve(frame, mapping: mapping, start: start, edge: edge, at: time)
                return (mapping.previewFrame(start, edge: edge, measured: history.gridLimits).width - start.width) * sign
            }
            _ = sample(60, 30, 0)
            XCTAssertEqual(sample(60, 30, 0.15), 30)
            XCTAssertEqual(sample(80, 65, 0.17), 30)
            XCTAssertEqual(sample(95, 82, 0.19), 95)
        }
    }

    func testClamp() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 300)
        let press = CGPoint(x: 575, y: 250)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        func edge(_ travel: CGFloat) -> CGPoint {
            mapping.translate(CGPoint(x: press.x - travel, y: press.y))
        }
        let accepted = CGRect(x: 100, y: 100, width: 490, height: 300)
        var clock = NativeHintClock()
        clock.move(to: mapping.anchor)
        clock.move(to: edge(40))
        XCTAssertEqual(clock.advance(canCheck: true, now: 0), .follow)
        let request = clock
        clock.completed(at: 0.01, elapsed: 0.01, interval: 1 / 60, empty: false)
        clock.move(to: edge(42))
        XCTAssertFalse(clock.canRead(at: 1 / 60))
        XCTAssertEqual(clock.advance(canCheck: false, now: 1 / 60), .follow)
        var history = NativeResize.History()
        _ = history.resolve(accepted, mapping: mapping, start: start, edge: request.point, at: 0.01)
        let measured = history.measured
        XCTAssertEqual(mapping.previewFrame(start, edge: clock.point, measured: measured).maxX, accepted.maxX)
        clock.move(to: edge(20))
        XCTAssertEqual(clock.use(request: request, elapsed: 0.004, interval: 1 / 60), .evidence)
        XCTAssertEqual(mapping.previewFrame(start, edge: clock.point, measured: measured).maxX, 590)
        XCTAssertEqual(mapping.previewFrame(start, edge: edge(5), measured: measured).maxX, 595)
    }

    func testConfirmedLimitsSurviveExactReversalUntilTheWindowAcceptsTravelBeyondThem() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 300)
        let press = CGPoint(x: 575, y: 250)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        var history = NativeResize.History()
        var last = mapping.anchor
        func edge(_ width: CGFloat) -> CGPoint {
            mapping.translate(CGPoint(x: press.x + width - start.width, y: press.y))
        }
        func sample(_ width: CGFloat, actual: CGFloat, tick: Int) -> CGFloat {
            let time = Double(tick) / 60
            history.move(from: last, to: edge(width), at: time)
            last = edge(width)
            var frame = start
            frame.size.width = actual
            return history.resolve(frame, mapping: mapping, start: start, edge: last, at: time + 0.001).frame.width
        }
        for (tick, width) in [460, 490, 450, 420, 400].enumerated() {
            XCTAssertEqual(sample(CGFloat(width), actual: 490, tick: tick), 490)
        }
        XCTAssertEqual(mapping.previewFrame(start, edge: edge(380), measured: history.measured).width, 490)
        // A previously refused size is now accepted, despite matching a recent input.
        XCTAssertEqual(sample(450, actual: 450, tick: 5), 450)
        XCTAssertEqual(mapping.previewFrame(start, edge: edge(430), measured: history.measured).width, 430)

        XCTAssertEqual(sample(560, actual: 540, tick: 6), 540)
        XCTAssertEqual(sample(540, actual: 540, tick: 7), 540)
        XCTAssertEqual(sample(620, actual: 540, tick: 8), 540)
        XCTAssertEqual(mapping.previewFrame(start, edge: edge(630), measured: history.measured).width, 540)
        XCTAssertEqual(sample(620, actual: 620, tick: 9), 620)
    }

    func testDelayedSizesDisproveOnlyLimitsCrossedOnTheSameLeg() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 300)
        let press = CGPoint(x: 575, y: 250)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        for sign in [CGFloat(-1), 1] {
            var history = NativeResize.History()
            var last = mapping.anchor
            var tick = 0
            func read(_ input: CGFloat, _ observed: CGFloat, shift: CGFloat = 0) -> CGFloat {
                let time = Double(tick) / 60
                tick += 1
                let edge = mapping.translate(CGPoint(x: press.x + sign * input, y: press.y))
                history.move(from: last, to: edge, at: time)
                last = edge
                var frame = start.offsetBy(dx: shift, dy: 0)
                frame.size.width += sign * observed
                let result = history.resolve(frame, mapping: mapping, start: start, edge: edge, at: time + 0.001)
                return (result.frame.width - start.width) * sign
            }
            XCTAssertEqual(read(40, 10), 10)
            XCTAssertEqual(read(50, 40), 10)
            XCTAssertEqual(read(60, 40), 10) // repeated old size
            XCTAssertEqual(read(45, 50), 10) // reversal
            XCTAssertEqual(read(55, 45), 10)
            XCTAssertEqual(read(65, 55, shift: 15), 55) // another fixed edge
            XCTAssertEqual(read(75, 65), 10)
            XCTAssertEqual(read(85, 10), 10) // real limit still holds
            XCTAssertEqual(read(95, 85), 10)
            XCTAssertEqual(read(105, 95), 105)
            XCTAssertEqual(read(115, 105), 115)
        }
    }

    func testOldCornerReadAfterReversalDoesNotInventMinimumOrHideOtherAxisConstraint() throws {
        let start = CGRect(x: 100, y: 100, width: 500, height: 400)
        let press = CGPoint(x: 570, y: 470)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        func edge(_ gap: CGFloat) -> CGPoint {
            mapping.translate(CGPoint(x: press.x + gap - 108, y: press.y + gap - 108))
        }
        var history = NativeResize.History()
        history.move(from: edge(90), to: edge(99), at: 0)
        history.move(from: edge(99), to: edge(86), at: 0.02)
        history.move(from: edge(86), to: edge(6), at: 0.10)
        let old = mapping.previewFrame(start, edge: edge(99))
        let current = mapping.previewFrame(start, edge: edge(6))
        let stale = history.resolve(old, mapping: mapping, start: start, edge: edge(6), at: 0.10)
        XCTAssertFalse(stale.measured)
        XCTAssertEqual(stale.frame, current)
        var constrained = old
        constrained.size.height = 350
        let mixed = history.resolve(constrained, mapping: mapping, start: start, edge: edge(6), at: 0.11)
        XCTAssertEqual(mixed.frame.width, current.width)
        XCTAssertEqual(mixed.frame.height, 350)
        let predicted = mapping.previewFrame(start, edge: edge(4), measured: history.measured)
        XCTAssertEqual(predicted.width, 396)
        XCTAssertEqual(predicted.height, 350)
        // The same value persisting beyond the lag window is an actual constraint.
        let settled = history.resolve(constrained, mapping: mapping, start: start, edge: edge(6), at: 0.25)
        XCTAssertTrue(settled.measured)
        XCTAssertEqual(settled.frame, constrained)
        XCTAssertEqual(mapping.previewFrame(start, edge: edge(4), measured: history.measured), constrained)
    }

    func testLeftResizePreservesOppositeEdgeAndExternalChangesAcrossRegrab() throws {
        let start = CGRect(x: 200, y: 100, width: 500, height: 400)
        let press = CGPoint(x: 230, y: 300)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press, displays: [display]))
        let a = mapping.translate(CGPoint(x: 240, y: 300))
        let b = mapping.translate(CGPoint(x: 270, y: 300))
        var history = NativeResize.History()
        history.move(from: a, to: b, at: 0)
        let old = mapping.previewFrame(start, edge: a)
        let result = history.resolve(old, mapping: mapping, start: start, edge: b, at: 0.1)
        XCTAssertEqual(result.frame.minX, 240)
        XCTAssertEqual(result.frame.maxX, start.maxX)
        let external = old.offsetBy(dx: 15, dy: 0)
        XCTAssertEqual(history.resolve(external, mapping: mapping, start: start, edge: b, at: 0.11).frame, external)
        history = NativeResize.History()
        XCTAssertTrue(history.resolve(old, mapping: mapping, start: start, edge: b, at: 0.11).measured)
    }

    func testPreviewKeepsFollowingWhileAnOlderFrameReadIsPending() {
        var preview = NativeResize.FramePreview()
        let a = CGPoint(x: 1856, y: 900)
        let b = CGPoint(x: 1753, y: 900)
        XCTAssertEqual(preview.advance(to: a, canCheck: true), .follow)
        XCTAssertEqual(preview.advance(to: a, canCheck: true), .check)
        XCTAssertFalse(preview.accepts(a, current: b))
        XCTAssertEqual(preview.advance(to: b, canCheck: false), .follow)
        XCTAssertEqual(preview.advance(to: b, canCheck: false), .idle)
        XCTAssertEqual(preview.advance(to: a, canCheck: false), .follow)
        XCTAssertFalse(preview.accepts(a, current: a))
        XCTAssertEqual(preview.advance(to: a, canCheck: true), .check)
        XCTAssertTrue(preview.accepts(a, current: a))
        XCTAssertEqual(preview.advance(to: a, canCheck: true), .idle)
    }

    func testRightHandWindowRedirectsBothDirectionsAndReleaseToItsLeftEdge() throws {
        let frame = CGRect(x: 1280, y: 40, width: 1276, height: 1390)
        let press = CGPoint(x: 1490, y: 700)
        let resize = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: frame), frame: frame, press: press, displays: [display]))
        for (type, delta) in [(CGEventType.leftMouseDown, 0), (.leftMouseDragged, 300),
            (.leftMouseDragged, -300), (.leftMouseUp, -300)]
        {
            let point = CGPoint(x: press.x + CGFloat(delta), y: press.y + 0.3 * CGFloat(delta))
            let event = try XCTUnwrap(CGEvent(
                mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
            event.flags = [.maskAlternate, .maskCommand, .maskAlphaShift]
            let pointer = resize.redirect(event, stripping: [.maskAlternate, .maskCommand])
            XCTAssertEqual(pointer.physical, point)
            XCTAssertEqual(pointer.restorePoint(at: event.location), point)
            XCTAssertNil(pointer.restorePoint(at: point))
            XCTAssertEqual(event.type, type)
            XCTAssertEqual(event.flags, .maskAlphaShift)
            XCTAssertEqual(event.location, CGPoint(x: 1282 + delta, y: 700))
        }
    }

    func testReleaseKeepsOriginalPointerAndDoesNotUndoNewMotion() throws {
        let frame = CGRect(x: 1240, y: 180, width: 1280, height: 1140)
        let press = CGPoint(x: 1610, y: 750)
        let resize = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: frame), frame: frame, press: press, displays: [display]))
        let released = CGPoint(x: 1616, y: 754)
        let up = try XCTUnwrap(CGEvent(
            mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: released, mouseButton: .left))
        let pointer = resize.redirect(up)
        XCTAssertEqual(pointer.edge, CGPoint(x: 1248, y: 750))
        XCTAssertEqual(pointer.restorePoint(at: pointer.edge), released)
        XCTAssertNil(pointer.restorePoint(at: CGPoint(x: 1300, y: 754)))
    }

    func testCornerLocksToDisplayAndUnreachableEdgeIsNotClicked() throws {
        let frame = CGRect(x: 0, y: 30, width: 1000, height: 800)
        let press = CGPoint(x: 120, y: 120)
        let target = ResizeTarget.from(point: press, frame: frame)
        let corner = try XCTUnwrap(NativeResize(target: target, frame: frame, press: press, displays: [display]))
        XCTAssertEqual(corner.anchor, CGPoint(x: 5, y: 35))
        XCTAssertEqual(corner.translate(.zero), corner.anchor)
        XCTAssertEqual(corner.translate(CGPoint(x: 150, y: 180)), CGPoint(x: 35, y: 95))
        XCTAssertNil(NativeResize(target: target, frame: frame.offsetBy(dx: -80, dy: 0),
            press: press, displays: [display]))
        XCTAssertNil(NativeResize(target: .move, frame: frame, press: frame.center, displays: [display]))
    }
}
