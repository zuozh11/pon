import XCTest
@testable import Pull

final class GripCursorTests: XCTestCase {
    func testHoverDragDirectionAndSystemTakeover() {
        var cursor = GripCursor()
        var seed: UInt32 = 1
        var installs = 0
        var reads = 0
        func move(_ time: Double, vertical: Bool = true) {
            cursor.ensure(
                vertical: vertical, now: time, read: { reads += 1; return seed },
                current: { false }, install: { installs += 1; seed += 1 })
        }
        for i in 0..<1000 { move(Double(i) / 1000) }
        XCTAssertEqual(installs, 1)
        XCTAssertLessThanOrEqual(reads, 121)
        move(1, vertical: false)
        XCTAssertEqual(installs, 2)
        seed += 1
        move(1.01, vertical: false)
        move(1.15, vertical: false)
        XCTAssertEqual(installs, 3)
        cursor = GripCursor()
        move(1.151, vertical: false)
        XCTAssertEqual(installs, 4)
    }

    func testPostDeliveryCheckBypassesThrottleWithoutReinstallingAStableCursor() {
        var cursor = GripCursor()
        var seed: UInt32 = 1
        var installs = 0
        func check(_ time: Double, afterDelivery: Bool = false) {
            cursor.ensure(vertical: true, now: time, recheck: afterDelivery,
                          read: { seed }, current: { false }, install: { installs += 1; seed += 1 })
        }
        check(0)
        check(0.001, afterDelivery: true)
        XCTAssertEqual(installs, 1)
        seed += 1
        check(0.002)
        XCTAssertEqual(installs, 1)
        check(0.003, afterDelivery: true)
        XCTAssertEqual(installs, 2)
        check(0.004, afterDelivery: true)
        XCTAssertEqual(installs, 2)
    }

    func testDelayedTakeoverAfterEntryIsRepairedOnceBeforeTheHoverPoll() {
        var cursor = GripCursor()
        var seed: UInt32 = 7
        var count = 0
        func enter(_ now: Double) {
            cursor.ensure(vertical: true, now: now, recheck: true, read: { seed },
                          current: { false }, install: { count += 1; seed += 1 })
        }
        enter(0)
        enter(0.001)
        enter(1.0 / 60)
        XCTAssertEqual(count, 1)
        seed += 1
        enter(0.018)
        enter(2.0 / 60)
        XCTAssertEqual(count, 2)
    }

    func testOnlyCurrentWhiteCapsuleAcceptsAPressOnEitherAxis() {
        for vertical in [true, false] {
            let canvas = CGRect(x: -1000, y: 1370, width: 600, height: 600)
            for length: CGFloat in [40, 51, 54, 62] {
                let size = vertical ? CGSize(width: 5, height: length) : CGSize(width: length, height: 5)
                let frame = CGRect(origin: .zero, size: size).centered(in: canvas)
                let ink = GripFootprint(frame: frame)
                XCTAssertTrue(ink.canStart(at: frame.center, buttonsDown: false))
                XCTAssertFalse(ink.canStart(at: frame.center, buttonsDown: true))
                XCTAssertFalse(ink.contains(CGPoint(x: frame.minX + 0.1, y: frame.minY + 0.1)))
                XCTAssertEqual(ink.local(to: canvas).size, frame.size)
                for offset: CGFloat in [-110, -59, -34, 34, 58, 110] {
                    let point = vertical ? CGPoint(x: frame.midX, y: frame.midY + offset)
                                         : CGPoint(x: frame.midX + offset, y: frame.midY)
                    XCTAssertFalse(ink.contains(point))
                }
                let beside = vertical ? CGPoint(x: frame.midX + 3, y: frame.midY)
                                      : CGPoint(x: frame.midX, y: frame.midY + 3)
                XCTAssertFalse(ink.contains(beside))
            }
        }
    }

    func testReturningToBlankRestoresOnlyOurOwnCursorOnce() {
        var cursor = GripCursor()
        var seed: UInt32 = 1
        var restored = 0
        func enter() {
            cursor.ensure(vertical: true, now: 0, read: { seed }, current: { false }, install: { seed += 1 })
        }
        func leave() {
            cursor.release(read: { seed }, current: { true }, restore: { restored += 1 })
        }
        enter()
        leave()
        leave()
        XCTAssertEqual(restored, 1)
        enter()
        seed += 1
        leave()
        XCTAssertEqual(restored, 1)
    }

    func testLateEntryUsesCurrentInkEvenWithQueuedBoundaryEvents() {
        let bar = GripFootprint(frame: CGRect(x: 119, y: 256, width: 5, height: 54))
        var cursor = GripCursor()
        var seed: UInt32 = 0
        var installs = 0
        for (i, x) in [119, 120, 121, 122, 123, 121, 120].enumerated() {
            XCTAssertTrue(bar.canStart(at: CGPoint(x: x, y: 283), buttonsDown: false))
            if i == 3 { seed += 1 }
            cursor.ensure(vertical: true, now: 1 + Double(i) / 120, recheck: true,
                          read: { seed }, current: { false }, install: { seed += 1; installs += 1 })
        }
        XCTAssertEqual(installs, 2)
        for x: CGFloat in [118.99, 124, 125] {
            XCTAssertFalse(bar.canStart(at: CGPoint(x: x, y: 283), buttonsDown: false))
        }
    }

    func testAppKitFallback() {
        var cursor = GripCursor()
        var installs = 0
        for i in 0...3 {
            cursor.ensure(vertical: true, now: Double(i), read: { nil },
                          current: { i != 2 }, install: { installs += 1 })
        }
        XCTAssertEqual(installs, 2)
    }
}
