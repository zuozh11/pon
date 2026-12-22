import XCTest
@testable import Pull

final class NativeGrabContactTests: XCTestCase {
    @MainActor
    func testPredictedDepartureRequiresMeasuredSeparationBeforeRearming() throws {
        let reversal: [CGFloat] = [24, 27, 30, 33, 36, 35, 32, 29, 27, 24, 24]
        for vertical in [true, false] {
            let fixed = CGRect(x: 0, y: 0, width: 400, height: 400)
            let source = WindowTarget(pid: 11, number: 1)
            let press = vertical ? CGPoint(x: 600, y: 20) : CGPoint(x: 20, y: 600)
            func frame(_ gap: CGFloat) -> CGRect {
                fixed.offsetBy(dx: vertical ? 400 + gap : 0, dy: vertical ? 0 : 400 + gap)
            }
            func pair(_ gap: CGFloat) -> VisibleSplit? {
                guard let seam = SplitSeam(fixed, frame(gap)) else { return nil }
                return VisibleSplit(seam: seam, targets: [.init(pid: 12, number: 2), source], region: seam.strip)
            }
            func replay(_ gaps: [CGFloat], held: Bool = false) -> SeamArrival.Action {
                var arrival = SeamArrival(original: pair(10))
                var tracking = NativeHintTracking()
                var clock = NativeHintClock()
                var bursts = 0
                for (i, gap) in gaps.enumerated() {
                    let now = Double(i) / 120
                    let point = CGPoint(x: press.x + (vertical ? gap - 10 : 0),
                                        y: press.y + (vertical ? 0 : gap - 10))
                    clock.move(to: point)
                    let follow = clock.advance(canCheck: true, now: now) == .follow
                    let draw = follow && tracking.canDrawGrab(frame(10), press: press, point: point, now: now)
                    let skipRead = follow && tracking.followsGrab(frame(10), press: press, point: point, now: now)
                    if i == 1 {
                        XCTAssertTrue(draw)
                        XCTAssertFalse(skipRead)
                    }
                    if draw {
                        _ = tracking.advance(to: point)
                        _ = arrival.update(pair(gap), measured: false, now: now)
                    }
                    if skipRead { continue }
                    let actual = held ? min(24, gap) : gap
                    let split = pair(actual)
                    tracking.classify(start: frame(10), frame: frame(actual))
                    tracking.accept(frame(actual), at: point, source: source,
                                    seams: split.map { [$0] } ?? [], now: now + 0.002)
                    if arrival.update(split, measured: true, now: now + 0.002) == .celebrate { bursts += 1 }
                }
                if arrival.update(pair(24), measured: true, now: 0.15) == .celebrate { bursts += 1 }
                XCTAssertLessThanOrEqual(bursts, 1)
                return bursts == 1 ? .celebrate : .show
            }
            XCTAssertEqual(replay(reversal), .celebrate)
            XCTAssertEqual(replay(reversal, held: true), .show)
            XCTAssertEqual(replay([24, 27, 30, 27, 24, 24]), .show)
        }
    }
}
