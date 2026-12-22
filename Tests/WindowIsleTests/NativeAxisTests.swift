import XCTest
@testable import Pull

final class NativeAxisTests: XCTestCase {
    @MainActor
    func testExitFromConstantReferenceAxis() throws {
        for vertical in [true, false] {
            for delta: CGFloat in [3, 4, 5, -3, -4, -5] {
                let direction: CGFloat = delta < 0 ? -1 : 1
                func point(_ normal: CGFloat, _ cross: CGFloat) -> CGPoint {
                    vertical ? CGPoint(x: normal, y: cross) : CGPoint(x: cross, y: normal)
                }
                let base = CGRect(x: 0, y: 0, width: 400, height: 400)
                func frame(_ normal: CGFloat, _ cross: CGFloat) -> CGRect {
                    let p = point(normal, cross)
                    return base.offsetBy(dx: p.x, dy: p.y)
                }
                let window = WindowTarget(pid: 1, number: 1)
                let fixed = frame(-401, 0)
                let seam = try XCTUnwrap(SplitSeam(fixed, base))
                var history = NativeGrabHistory()
                let near = VisibleSplit(seam: seam, targets: [.init(pid: 2, number: 2), window],
                                        region: seam.strip, previewOnly: true)
                history.recordContact(base, source: window, seams: [near])
                // Before turning, many inputs have the same cross coordinate.
                // Only the last one can yield the measured offset within 6pt.
                for i in 0...10 {
                    let n = 65 + CGFloat(i - 10) * direction * 4
                    history.move(to: point(n, 65), now: Double(i) * 0.015)
                }
                let old = frame(65 + delta, 65)
                var ambiguous = history
                if direction < 0 {
                    let right = try XCTUnwrap(SplitSeam(base, frame(401, 0)))
                    ambiguous.recordContact(base, source: window, seams: [
                        VisibleSplit(seam: right, targets: near.targets.reversed(), region: right.strip, previewOnly: true)
                    ])
                }
                ambiguous.move(to: point(65 + direction, 65), now: 0.151)
                ambiguous.move(to: point(65 + 2 * direction, 67), now: 0.165)
                XCTAssertTrue(ambiguous.isEarlier(old, original: base, press: .zero, now: 0.167, allowTravel: true))
                for i in 1...7 {
                    let t = 0.15 + Double(i) * 0.015
                    history.move(to: point(65 + CGFloat(i) * 2 * direction, 65 + CGFloat(i) * 2), now: t)
                    XCTAssertTrue(history.isEarlier(old, original: base,
                                                    press: .zero, now: t + 0.002))
                    XCTAssertTrue(history.follows(at: t + 0.002))
                    XCTAssertEqual(history.adjustedPress(.zero), .zero)
                }
                var cancelled = history
                cancelled.reset()
                cancelled.move(to: point(65, 65), now: 0.26)
                XCTAssertFalse(cancelled.follows(at: 0.26))

                var reversed = history
                reversed.move(to: point(65 + 10 * direction, 75), now: 0.26)
                reversed.invalidatePreview(at: 0.26)
                XCTAssertTrue(reversed.isEarlier(old, original: base, press: .zero, now: 0.262))
                XCTAssertEqual(reversed.adjustedPress(.zero), .zero)

                var held = history
                let stop = try XCTUnwrap(SplitSeam(frame(65 + delta - 401, 65), old))
                held.recordContact(old, source: window, seams: [
                    VisibleSplit(seam: stop, targets: near.targets, region: stop.strip, previewOnly: true)
                ])
                held.move(to: point(65 + delta - 10, 65), now: 0.26)
                XCTAssertFalse(held.isEarlier(old, original: base, press: .zero, now: 0.262))
                XCTAssertNotNil(held.flushAnchor)
                XCTAssertEqual(held.adjustedPress(.zero), .zero)

                XCTAssertTrue(history.isEarlier(frame(65 + 12 * direction + delta, 77), original: base,
                                                press: .zero, now: 0.26))
                XCTAssertEqual(history.adjustedPress(.zero), point(-delta, 0))
            }
        }
    }

    @MainActor
    func testDelayedCornerDuringDiagonalExitDoesNotStopBothAxes() throws {
        let window = WindowTarget(pid: 1, number: 1)
        let other = WindowTarget(pid: 2, number: 2)
        let base = CGRect(x: 0, y: 0, width: 400, height: 400)
        for vertical in [true, false] {
            for sign: CGFloat in [1, -1] {
                func point(_ n: CGFloat, _ t: CGFloat) -> CGPoint {
                    vertical ? CGPoint(x: n * sign, y: t) : CGPoint(x: t, y: n * sign)
                }
                func frame(_ n: CGFloat, _ t: CGFloat) -> CGRect {
                    let p = point(n, t)
                    return base.offsetBy(dx: p.x, dy: p.y)
                }
                let pair = sign > 0 ? [other, window] : [window, other]
                let fixed = frame(-401, 0)
                let seam = try XCTUnwrap(sign > 0 ? SplitSeam(fixed, base) : SplitSeam(base, fixed))
                let near = VisibleSplit(seam: seam, targets: pair, region: seam.strip, previewOnly: true)
                for delta: CGFloat in [2, 3, 4, 5, 6] {
                    var history = NativeGrabHistory()
                    history.recordContact(base, source: window, seams: [near])
                    for i in 0...10 {
                        history.move(to: point(35 + 3 * CGFloat(i), 65), now: Double(i) * 0.015)
                    }
                    let old = frame(65 + delta, 65)
                    for i in 1...9 {
                        let t = 0.15 + Double(i) * 0.015
                        let p = 65 + 2 * CGFloat(i)
                        history.move(to: point(p, p), now: t)
                        XCTAssertTrue(history.isEarlier(old, original: base, press: .zero, now: t + 0.002, allowTravel: true))
                        XCTAssertTrue(history.follows(at: t + 0.002))
                        XCTAssertEqual(history.adjustedPress(.zero), .zero)
                    }
                    if delta <= 3 {
                        var constrained = history
                        XCTAssertFalse(constrained.isEarlier(old, original: base, press: .zero, now: 0.29,
                                                             allowTravel: false))
                        XCTAssertFalse(constrained.follows(at: 0.29))
                        var expired = history
                        expired.move(to: point(87, 87), now: 0.32)
                        XCTAssertTrue(expired.isEarlier(old, original: base, press: .zero, now: 0.322, allowTravel: true))
                        XCTAssertFalse(expired.isEarlier(old, original: base, press: .zero, now: 0.332, allowTravel: true))
                        var reversed = history
                        reversed.move(to: point(81, 81), now: 0.29)
                        reversed.invalidatePreview(at: 0.29)
                        XCTAssertFalse(reversed.follows(at: 0.29))
                        XCTAssertFalse(reversed.isEarlier(old, original: base, press: .zero, now: 0.292, allowTravel: true))
                        XCTAssertTrue(history.isEarlier(frame(81 + delta, 81), original: base, press: .zero, now: 0.29))
                        XCTAssertEqual(history.adjustedPress(.zero), .zero)
                    }
                }
            }
        }
    }
}
