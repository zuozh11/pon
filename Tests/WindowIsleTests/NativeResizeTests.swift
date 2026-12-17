import CoreGraphics
import XCTest

@testable import Pull

final class NativeResizeTests: XCTestCase {
    private let display = CGRect(x: 0, y: 30, width: 2560, height: 1410)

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
            event.flags = .maskControl
            let pointer = resize.redirect(event)
            XCTAssertEqual(pointer.physical, point)
            XCTAssertEqual(pointer.restorePoint(at: event.location), point)
            XCTAssertNil(pointer.restorePoint(at: point))
            XCTAssertEqual(event.type, type)
            XCTAssertFalse(event.flags.contains(.maskControl))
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
