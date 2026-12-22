import ApplicationServices
import XCTest

@testable import Pull

final class ControlLookupTests: XCTestCase {
    @MainActor
    func testConsumedDragHandsTheFirstFreeCrossingItsReleasePoint() throws {
        let focus = SmartFocus()
        let left = WindowTarget(pid: 10, number: 1)
        let stack = FocusStack(windows: [
            .init(target: WindowTarget(pid: 10, number: 2), frame: CGRect(x: 810, y: 40, width: 120, height: 900)),
            .init(target: left, frame: CGRect(x: 0, y: 40, width: 800, height: 900)),
        ])
        // Moving a small window to the right exposes the old press point.
        // The very first free movement lands back in the left window.
        func route(_ type: CGEventType, x: CGFloat, pass: Bool) throws {
            let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type,
                mouseCursorPosition: CGPoint(x: x, y: 400), mouseButton: .left))
            XCTAssertEqual(EventHub.routeDrag(type, event: event, focus: focus) { pass }, pass)
        }
        try route(.leftMouseDown, x: 400, pass: false)
        let pressed = focus.input.generation
        XCTAssertEqual(focus.input.point.x, 400)
        try route(.leftMouseDragged, x: 850, pass: false)
        XCTAssertEqual(focus.input.generation, pressed)
        try route(.leftMouseUp, x: 866, pass: false)
        XCTAssertNotEqual(focus.input.generation, pressed)
        // A forwarded release belongs to the passive observer.
        try route(.leftMouseUp, x: 420, pass: true)
        let next = CGPoint(x: 790, y: 400)
        let previous = try XCTUnwrap(focus.input.move(to: next, at: 1, blocked: false))
        XCTAssertEqual(previous, CGPoint(x: 866, y: 400))
        XCTAssertEqual(stack.entry(from: previous, to: next), left)
    }

    func testRightGripChecksTheVerticalBarAndItsThumbOnTheExactWindow() throws {
        let window = WindowTarget(pid: 10, number: 123)
        let other = WindowTarget(pid: 10, number: 124)
        let start = CGRect(x: 10, y: 40, width: 1423, height: 1250)
        let press = CGPoint(x: 1305, y: 714)
        let mapping = try XCTUnwrap(NativeResize(
            target: .from(point: press, frame: start), frame: start, press: press,
            displays: [CGRect(x: 0, y: 30, width: 3337, height: 1367)]))
        XCTAssertEqual(mapping.anchor, CGPoint(x: 1432, y: 714))
        typealias Control = AXWindow.GripControl
        let bar = Control(role: kAXScrollBarRole, window: window, orientation: kAXVerticalOrientationValue, frame: nil)
        XCTAssertFalse(bar.allowsRightGrip(of: window) { XCTFail("Unexpected parent query"); return nil })
        XCTAssertFalse(bar.allowsRightGrip(of: other) { nil })
        let thumb = Control(role: kAXValueIndicatorRole, window: window, orientation: nil, frame: nil)
        XCTAssertFalse(thumb.allowsRightGrip(of: window) { bar })
        XCTAssertFalse(thumb.allowsRightGrip(of: window) { nil })
        XCTAssertFalse(thumb.allowsRightGrip(of: window) {
            Control(role: kAXScrollBarRole, window: other, orientation: kAXVerticalOrientationValue, frame: nil)
        })
        XCTAssertTrue(thumb.allowsRightGrip(of: window) {
            Control(role: kAXScrollBarRole, window: window, orientation: kAXHorizontalOrientationValue, frame: nil)
        })
        let rim = CGRect(x: 1417, y: 90, width: 16, height: 1140)
        XCTAssertFalse(Control(role: kAXScrollBarRole, window: window, orientation: nil, frame: rim)
            .allowsRightGrip(of: window) { nil })
        XCTAssertTrue(Control(role: kAXListRole, window: window, orientation: nil, frame: rim)
            .allowsRightGrip(of: window) { bar })
    }

    func testExpiredRightGripProbeCannotAuthorizeNativeDown() {
        let app = AXUIElementCreateApplication(0)
        XCTAssertFalse(AXWindow.clearRightGrip(on: app, at: .zero, deadline: .now()))
    }

    func testLateHitDoesNotStartFallbackAheadOfNextPress() {
        let resume = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let fallback = DispatchSemaphore(value: 0)
        var timeouts = 0
        let start = DispatchTime.now()
        let first = AXFrameApplier.begin(at: .zero, displays: [], locate: { point, deadline in
            AXWindow.locate(point, deadline: deadline, hitTest: { _, _ in
                started.signal()
                _ = resume.wait(timeout: .now() + 1)
                return .notImplemented
            }, visible: {
                fallback.signal()
                Thread.sleep(forTimeInterval: 0.06)
                return []
            })
        }, onTimeout: { timeouts += 1 })
        XCTAssertNil(first)
        XCTAssertEqual(started.wait(timeout: .now()), .success)
        XCTAssertEqual(timeouts, 1)
        let secondStart = DispatchTime.now()
        resume.signal()
        let second = AXFrameApplier.begin(at: .zero, displays: [], locate: { point, deadline in
            AXWindow.locate(point, deadline: deadline, hitTest: { _, _ in .notImplemented }, visible: { [] })
        }, onTimeout: { timeouts += 1 })
        print("press ns", secondStart.uptimeNanoseconds - start.uptimeNanoseconds,
              "regrab ns", DispatchTime.now().uptimeNanoseconds - secondStart.uptimeNanoseconds)
        XCTAssertNil(second)
        XCTAssertEqual(timeouts, 1)
        XCTAssertEqual(fallback.wait(timeout: .now()), .timedOut)
    }
}
