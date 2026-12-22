import AppKit
import XCTest
@testable import Pull

final class SettingsAccessTests: XCTestCase {
    @MainActor func testOnlyPublishedSettingsLifetimeCanPassWorkerChecks() async {
        SettingsAccess.open()
        defer { SettingsAccess.hide() }
        let target = WindowTarget(pid: getpid(), number: 79)
        let overlay = WindowTarget(pid: getpid(), number: 80)
        SettingsAccess.publish(target)
        let allowed = await Task.detached {
            SwapProbe.read([target, overlay])
        }.value
        XCTAssertEqual(allowed, [target: true, overlay: false])
        // A worker snapshot by itself never authorizes a main-thread write.
        XCTAssertNil(Window(settings: target))
        SettingsAccess.open()
        let replacement = WindowTarget(pid: getpid(), number: target.number)
        SettingsAccess.publish(replacement)
        XCTAssertNotEqual(target, replacement)
        let stale = await Task.detached { SwapProbe.read([target, replacement]) }.value
        XCTAssertEqual(stale, [target: false, replacement: true])
        XCTAssertTrue(Preferences().excludes(overlay))
        XCTAssertNil(overlay.axElement())
    }

    @MainActor func testCornerDragRespectsMinimumAfterHostingViewLaysOut() async throws {
        let app = NSApplication.shared
        let settings = Settings(defaults: nil)
        settings.trusted = true
        settings.keysReady = true
        settings.mouseReady = true
        let owner = SettingsWindow(settings, gallery: true)
        owner.makeWindow()
        let window = try XCTUnwrap(owner.window)
        defer { window.close() }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(window.minSize, SettingsAccess.minimum)

        // Exercise AppKit's own bottom-right resize loop without posting global input.
        let start = window.frame
        func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }
        let down = try mouse(.leftMouseDown, x: start.width - 2, y: 2)
        let begin = try mouse(.leftMouseDragged, x: start.width - 25, y: 22)
        let drag = try mouse(.leftMouseDragged, x: 73, y: start.height - 85)
        let up = try mouse(.leftMouseUp, x: 73, y: start.height - 85)
        for event in [begin, drag, up] { app.postEvent(event, atStart: false) }
        window.sendEvent(down)
        while let event = app.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast,
                                        inMode: .default, dequeue: true) {
            if event.window === window { window.sendEvent(event) }
            if event.type == .leftMouseUp { break }
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(window.frame.size, SettingsAccess.minimum)
        XCTAssertEqual(window.contentView?.bounds.size, SettingsAccess.minimum)
    }

    func testSettingsOnEitherSideHonorsMinimumAndExpandsBeyondOldMaximum() throws {
        XCTAssertEqual(SettingsAccess.clamped(.zero), CGSize(width: 834, height: 640))
        let left = CGRect(x: 10, y: 40, width: 1040, height: 1000)
        let right = left.offsetBy(dx: left.width + 10, dy: 0)
        let seam = try XCTUnwrap(SplitSeam(left, right))
        for delta: CGFloat in [-620, 620] {
            let a = LinkedResize.SettingsParticipant(left)
            let b = LinkedResize.SettingsParticipant(right)
            let end = try XCTUnwrap(LinkedResize.applyResize([a, b], start: seam, from: seam,
                verified: seam.position...seam.position, latest: { seam.moved(by: delta) }))
            XCTAssertEqual([a.frame, b.frame], end.frames.map(Optional.some))
            XCTAssertEqual(end.frames[0].minX, left.minX)
            XCTAssertEqual(end.frames[1].maxX, right.maxX)
            XCTAssertEqual(end.frames[1].minX - end.frames[0].maxX, 10)
            XCTAssertEqual(end.frames[delta < 0 ? 0 : 1].width, SettingsAccess.minimum.width)
            XCTAssertGreaterThan(end.frames[delta < 0 ? 1 : 0].width, 1120)
        }
    }
}
