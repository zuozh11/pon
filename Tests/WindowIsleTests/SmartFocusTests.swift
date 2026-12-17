import AppKit
import XCTest

@testable import Pull

final class SmartFocusTests: XCTestCase {
    func testEntryFollowsFrontToBackOrderAcrossScreensAndWindowsOfOneApp() {
        let a = WindowTarget(pid: 10, number: 1)
        let b = WindowTarget(pid: 10, number: 2)
        let c = WindowTarget(pid: 20, number: 3)
        let left = CGRect(x: -500, y: 0, width: 500, height: 600)
        let pair: [FocusStack.Surface] = [
            .init(target: a, frame: left), .init(target: b, frame: left.offsetBy(dx: 500, dy: 0))
        ]
        let x = CGPoint(x: -400, y: 200)
        let y = CGPoint(x: 400, y: 200)
        let split = FocusStack(windows: pair)
        XCTAssertEqual(split.entry(from: x, to: y), b)
        XCTAssertEqual(split.entry(from: y, to: x), a)
        XCTAssertNil(split.entry(from: x, to: x))
        XCTAssertNil(split.entry(from: x, to: left.center))

        let cover = CGRect(x: -100, y: 100, width: 200, height: 200)
        let both = FocusStack(windows: [.init(target: c, frame: cover)] + pair)
        XCTAssertNil(both.entry(from: y, to: x))
        XCTAssertNil(both.entry(from: x, to: y))
        XCTAssertEqual(both.entry(from: x, to: cover.center), c)

        let moved = cover.offsetBy(dx: -100, dy: 0)
        let one = FocusStack(windows: [.init(target: c, frame: moved)] + pair)
        XCTAssertNil(one.entry(from: y, to: x))
        XCTAssertEqual(one.entry(from: y, to: moved.center), c)
        XCTAssertEqual(one.entry(from: moved.center, to: y), b)
    }

    func testMovingCursorIsNotAnOccluder() {
        XCTAssertFalse(FocusStack.accepts(level: Int(CGWindowLevelForKey(.cursorWindow))))
        XCTAssertTrue(FocusStack.accepts(level: Int(CGWindowLevelForKey(.floatingWindow))))
        XCTAssertTrue(FocusStack.accepts(level: FocusStack.menuLevel))
        XCTAssertTrue(FocusStack.accepts(level: 0))
    }

    func testMenuAndTypingProtection() {
        let settings = WindowTarget(pid: getpid(), number: 10)
        let menu = WindowTarget(pid: 20, number: 11)
        let frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        let stack = FocusStack(windows: [
            .init(target: menu, frame: frame.offsetBy(dx: 500, dy: 0), level: FocusStack.menuLevel),
            .init(target: settings, frame: frame)
        ])
        XCTAssertNil(stack.entry(from: CGPoint(x: -1, y: 20), to: frame.center))
        XCTAssertTrue(Preferences().smartFocus)
        XCTAssertTrue(settings.allowsOverview(Preferences(), settings: settings))
        XCTAssertFalse(settings.allowsOverview(Preferences(), settings: nil))

        var input = FocusInput()
        input.key(at: 1, typingKey: true)
        XCTAssertEqual(input.move(to: frame.center, at: 1.01, blocked: false), .zero)
        let pending = input.generation
        input.key(at: 1.2, typingKey: true)
        XCTAssertNotEqual(input.generation, pending)
        XCTAssertNil(input.move(to: .zero, at: 1.3, blocked: false))
        XCTAssertNil(input.move(to: .zero, at: 2, blocked: false))
        XCTAssertEqual(input.move(to: frame.center, at: 2.1, blocked: false), .zero)

        let beforeDrag = input.generation
        XCTAssertNil(input.move(to: .zero, at: 3, blocked: true))
        XCTAssertNotEqual(input.generation, beforeDrag)
        XCTAssertNil(input.move(to: .zero, at: 4, blocked: false))
        let beforeSwitch = input.generation
        input.key(at: 5, typingKey: false)
        XCTAssertNotEqual(input.generation, beforeSwitch)
    }
}
