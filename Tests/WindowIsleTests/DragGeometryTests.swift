import XCTest

@testable import Pull

final class DragGeometryTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 30, width: 1000, height: 800)

    private var display: DragDisplay { DragDisplay(frame: screen, workArea: screen) }

    func testFeedbackCoversEveryHandleWithoutMovingTheAnchoredEdges() {
        let start = CGRect(x: -1023, y: -375, width: 487, height: 324)
        for x in [193, 0, -191] {
            for y in [140, 0, -143] {
                let target = ResizeTarget.from(
                    point: CGPoint(x: start.midX + CGFloat(x), y: start.midY + CGFloat(y)), frame: start)
                var prior: CGRect?
                for offset in [0, 11, -31, 85, 160, -78, 342, -123] {
                    let delta = CGFloat(offset)
                    let frame = target.anchored(
                        size: CGSize(
                            width: start.width + (target.column == .middle ? 0 : delta),
                            height: start.height + (target.row == .middle ? 0 : delta)), in: start)
                    let canvas = target.feedbackCanvas(for: frame, keeping: prior)
                    XCTAssertTrue(canvas.contains(frame))
                    XCTAssertEqual(target.anchored(size: canvas.size, in: frame), canvas)
                    if target.column == .middle { XCTAssertEqual(canvas.width, frame.width) }
                    if target.row == .middle { XCTAssertEqual(canvas.height, frame.height) }
                    if let prior, prior.contains(frame) { XCTAssertEqual(canvas, prior) }
                    let local = frame.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
                    XCTAssertEqual(
                        target.region(in: local).offsetBy(dx: canvas.minX, dy: canvas.minY),
                        target.region(in: frame))
                    prior = canvas
                }
            }
        }
        let moved = start.offsetBy(dx: 326, dy: -140)
        XCTAssertEqual(ResizeTarget.move.feedbackCanvas(for: moved, keeping: start), moved)
    }

    func testReversingCornerResizeDoesNotAllocateForEachSize() {
        let target = ResizeTarget(column: .start, row: .start)
        let start = CGRect(x: 90, y: 120, width: 480, height: 320)
        var last: CGRect?
        var changes = 0
        for index in 0..<180 {
            let delta: CGFloat = [41.0, -53.0, 0][index % 3]
            let frame = target.anchored(size: CGSize(width: 480 - delta, height: 320 - delta), in: start)
            let current = target.feedbackCanvas(for: frame, keeping: last)
            if current != last { changes += 1 }
            last = current
        }
        XCTAssertLessThanOrEqual(changes, 3)
    }

    func testGridAndHitTestingAgreeOnAllNineHandles() {
        let start = screen.insetBy(dx: 50, dy: 50)
        for x in [100, 500, 900] {
            for y in [100, 400, 700] {
                let point = CGPoint(x: x, y: y)
                let target = ResizeTarget.from(point: point, frame: start)
                XCTAssertTrue(target.region(in: start).contains(point))
                var drag = DragGeometry(target: target, frame: start, press: point, displays: [display])
                let frame = drag.destination(at: CGPoint(x: x + 12, y: y + 15), actual: start)
                XCTAssertEqual(frame.width, start.width + (x == 500 ? 0 : x < 500 ? -12 : 12))
                XCTAssertEqual(frame.height, start.height + (y == 400 ? 0 : y < 400 ? -15 : 15))
            }
        }
    }

    func testTopEdgePreservesGrabHeightWhileMovingSideways() {
        let start = CGRect(x: 200, y: 100, width: 480, height: 320)
        let press = CGPoint(x: start.midX, y: start.midY)
        var drag = DragGeometry(target: .move, frame: start, press: press, displays: [display])
        var actual = start
        func move(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            actual = drag.destination(at: CGPoint(x: x, y: y), actual: actual)
            return actual.origin
        }

        XCTAssertEqual(move(440, 190), CGPoint(x: 200, y: 30))
        XCTAssertEqual(move(440, 0), CGPoint(x: 200, y: 30))
        XCTAssertEqual(move(510, 100), CGPoint(x: 270, y: 30))
        XCTAssertEqual(move(550, 190), CGPoint(x: 310, y: 30))
        XCTAssertEqual(move(550, 191), CGPoint(x: 310, y: 31))
    }

    func testTopEdgeFollowsPointerDisplayWhenWindowStraddlesOffsetScreens() {
        let external = CGRect(x: 0, y: 24, width: 2560, height: 1416)
        let builtin = CGRect(x: -1512, y: 525, width: 1512, height: 944)
        let start = CGRect(x: -1200, y: 525, width: 1400, height: 920)
        let press = CGPoint(x: -500, y: 985)
        var drag = DragGeometry(
            target: .move, frame: start, press: press, displays: [
                DragDisplay(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), workArea: external),
                DragDisplay(frame: CGRect(x: -1512, y: 487, width: 1512, height: 982), workArea: builtin),
            ])
        var actual = start
        func move(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            actual = drag.destination(at: CGPoint(x: x, y: y), actual: actual)
            return actual.origin
        }

        XCTAssertEqual(move(-300, 700), CGPoint(x: -1000, y: 525))
        XCTAssertEqual(move(-200, 487), CGPoint(x: -900, y: 525))
        XCTAssertEqual(move(-100, 985), CGPoint(x: -800, y: 525))
        XCTAssertEqual(move(-100, 986), CGPoint(x: -800, y: 526))
        XCTAssertEqual(move(50, 700), CGPoint(x: -650, y: 240))
        XCTAssertEqual(move(-50, 700), CGPoint(x: -750, y: 525))
    }

    func testCrossesMenuBarWithOneSampleOrMany() {
        let above = screen.offsetBy(dx: -100, dy: -830)
        let start = CGRect(x: 200, y: 100, width: 480, height: 320)
        var drag = DragGeometry(
            target: .move, frame: start, press: .zero,
            displays: [display, DragDisplay(frame: above, workArea: above)])
        let point = CGPoint(x: -250, y: -360)
        let expected = start.offsetBy(dx: point.x, dy: point.y)
        var single = drag
        XCTAssertEqual(single.destination(at: point, actual: start), expected)
        var actual = start
        for y in 1...360 {
            actual = drag.destination(at: CGPoint(x: -250, y: -y), actual: actual)
        }
        XCTAssertEqual(actual, expected)
    }

    func testReversesImmediatelyAtMinimumAndKeepsOppositeCornerFixed() {
        let target = ResizeTarget.from(point: screen.origin, frame: screen)
        var drag = DragGeometry(target: target, frame: screen, press: screen.origin, displays: [display])
        _ = drag.destination(at: CGPoint(x: 950, y: 800), actual: screen)
        let limited = CGRect(x: 600, y: 530, width: 400, height: 300)
        let result = drag.destination(at: CGPoint(x: 949, y: 799), actual: limited)
        XCTAssertEqual(result, CGRect(x: 599, y: 529, width: 401, height: 301))
    }
}
