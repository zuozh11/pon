import AppKit
import XCTest

@testable import Pull

final class SmartFocusTests: XCTestCase {
    @MainActor func testFocusAndLandingShareTheSystemLayerHit() async {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let browser = WindowTarget(pid: 7, number: 117)
        let dock = WindowTarget(pid: 8, number: 25)
        let box = CGRect(x: 868, y: 40, width: 1682, height: 1390)
        let layer = WindowTarget.Floating(target: dock, frame: screen, level: 20)
        let raw = FocusStack(windows: [.init(target: dock, frame: screen, level: 20),
                                       .init(target: browser, frame: box)])
        XCTAssertNil(raw.entry(from: .zero, to: box.center))
        for number in [browser.number, dock.number, nil] {
            let live = await raw.checkingSystemLayer(at: box.center, bounds: screen,
                systemOwner: { $0 == dock }, hit: { _ in number })
            let covers = WindowStack.blockingLayers([layer], screens: [screen], windows: [(browser, box)],
                clipped: [:], point: nil, systemOwner: { $0 == dock }, hit: { _ in number })
            XCTAssertEqual(covers.isEmpty, number == browser.number)
            XCTAssertEqual(live.entry(from: .zero, to: box.center), covers.isEmpty ? browser : nil)
        }
        let blocked = await raw.checkingSystemLayer(at: box.center, bounds: screen,
            systemOwner: { _ in false }, hit: { _ in browser.number })
        XCTAssertNil(blocked.entry(from: .zero, to: box.center))
    }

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

    func testOcclusionIsLocalToThePointerDisplay() {
        let external = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        let builtIn = CGRect(x: 640, y: 1397, width: 1693, height: 1100)
        let finder = WindowTarget(pid: 10, number: 1)
        let source = CGPoint(x: 1000, y: 600)
        let destination = CGPoint(x: 2000, y: 600)
        let target = FocusStack.Surface(target: finder, frame: CGRect(x: 1631, y: 103, width: 1706, height: 1348))
        let bar = FocusStack.Surface(target: .init(pid: 20, number: 2),
            frame: CGRect(x: 1631, y: 1397, width: 702, height: 37), level: 24)
        let peer = FocusStack.Surface(target: .init(pid: 30, number: 3),
            frame: CGRect(x: 1631, y: 1444, width: 692, height: 7))
        let outside = FocusStack.Surface(target: .init(pid: 40, number: 4),
            frame: CGRect(x: 3000, y: 1397, width: 100, height: 12))
        var stack = FocusStack(windows: [bar, peer, outside, target], display: external)
        XCTAssertEqual(stack.entry(from: source, to: destination), finder)
        XCTAssertNil(stack.entry(from: destination, to: target.frame.center))
        stack.display = builtIn
        XCTAssertNil(stack.entry(from: source, to: CGPoint(x: 2000, y: 1440)))
        let inside = FocusStack.Surface(target: bar.target, frame: bar.frame.offsetBy(dx: 0, dy: -1), level: bar.level)
        XCTAssertNil(FocusStack(windows: [inside, target], display: external).entry(from: source, to: destination))
        var menu = peer
        menu.level = FocusStack.menuLevel
        XCTAssertNil(FocusStack(windows: [menu, target], display: external)
            .entry(from: source, to: destination, isPassivePanel: { _ in false }))
    }

    func testIndependentSpacesClipBothSidesOfTheCrossingAndKeepTheMenuProtected() {
        let external = FocusStack.Screen(CGRect(x: 0, y: 0, width: 3337, height: 1397), top: 30)
        let internalScreen = FocusStack.Screen(CGRect(x: 640, y: 1397, width: 1693, height: 1100), top: 1434)
        let finder = WindowTarget(pid: 10, number: 11047)
        let chat = WindowTarget(pid: 20, number: 11208)
        let above = CGRect(x: 1861, y: 103, width: 1466, height: 1348)
        let below = CGRect(x: 657, y: 1410, width: 1673, height: 1067)
        let menu = FocusStack.Surface(target: .init(pid: 30, number: 3),
            frame: CGRect(x: 640, y: 1397, width: 1693, height: 37), level: 24)
        let x = CGPoint(x: 2100, y: 1380), y = CGPoint(x: 2100, y: 1435)
        func stack(_ separate: [FocusStack.Screen]) -> FocusStack {
            FocusStack(windows: [menu,
                .init(target: finder, frame: above, visible: FocusStack.Screen.visible(above, separate: separate)),
                .init(target: chat, frame: below, visible: FocusStack.Screen.visible(below, separate: separate))],
                display: internalScreen.content)
        }
        var independent = stack([external, internalScreen])
        XCTAssertEqual(independent.hit(x), finder)
        XCTAssertEqual(independent.hit(y), chat)
        XCTAssertEqual(independent.entry(from: x, to: y), chat)
        XCTAssertEqual(independent.recheckOrigin(destination: x, latest: y, crossing: nil), x)
        let bar = CGPoint(x: 2100, y: 1425)
        XCTAssertNil(independent.entry(from: x, to: bar))
        XCTAssertEqual(independent.entry(from: bar, to: y), chat)
        independent.display = external.content
        XCTAssertEqual(independent.entry(from: y, to: x), finder)

        let shared = stack([])
        XCTAssertEqual(shared.hit(y), finder)
        XCTAssertNil(shared.entry(from: x, to: y))
        XCTAssertNil(shared.entry(from: x, to: CGPoint(x: 2000, y: 1800)))
    }

    func testManagedDisplayProtectsVisibleTitleBarEvenWhenMostOfWindowIsBelow() {
        let upper = FocusStack.Screen(CGRect(x: 0, y: 0, width: 3337, height: 1397), top: 30, id: 1)
        let lower = FocusStack.Screen(CGRect(x: 640, y: 1397, width: 1693, height: 1100), top: 1434, id: 2)
        let screens = [upper, lower]
        let chat = CGRect(x: 657, y: 1280, width: 1673, height: 1043)
        let finder = CGRect(x: 1859, y: 103, width: 1468, height: 1348)
        let app = WindowTarget(pid: 10, number: 1)
        let peer = WindowTarget(pid: 20, number: 2)
        func stack(_ owner: CGDirectDisplayID?) -> FocusStack {
            FocusStack(windows: [
                .init(target: app, frame: chat, visible: FocusStack.Screen.visible(chat, separate: screens) { owner }),
                .init(target: peer, frame: finder, visible: FocusStack.Screen.visible(finder, separate: screens) { 1 })
            ], display: upper.content)
        }
        let point = CGPoint(x: 2100, y: 1300), previous = CGPoint(x: 300, y: 300)
        XCTAssertEqual(stack(1).hit(point), app)
        XCTAssertNil(stack(1).entry(from: previous, to: finder.center))
        XCTAssertEqual(stack(2).hit(point), peer)
        XCTAssertEqual(stack(2).entry(from: previous, to: finder.center), peer)
        XCTAssertEqual(stack(nil).hit(point), peer)
        XCTAssertEqual(stack(99).hit(point), peer)
        XCTAssertNil(stack(1).hit(CGPoint(x: 2100, y: 1443)))
        let one = CGRect(x: 50, y: 100, width: 500, height: 400)
        XCTAssertEqual(FocusStack.Screen.visible(one, separate: screens) { XCTFail(); return nil }, one)
        XCTAssertEqual(FocusStack.Screen.visible(chat, separate: []) { XCTFail(); return nil }, chat)
    }

    func testRoundTripDuringLookupDoesNotConsumeReentry() {
        let a = WindowTarget(pid: 10, number: 1), b = WindowTarget(pid: 10, number: 2)
        let left = CGRect(x: 10, y: 40, width: 1423, height: 1347)
        let right = CGRect(x: 1553, y: 40, width: 1774, height: 1347)
        let stack = FocusStack(windows: [.init(target: a, frame: left), .init(target: b, frame: right)])
        let x = CGPoint(x: 1350, y: 632), y = CGPoint(x: 1790, y: 632)
        // A periodic lookup started inside B. While it was pending, the
        // pointer crossed to A and back to B. The old lookup has no target.
        XCTAssertNil(stack.entry(from: right.center, to: y))
        let origin = stack.recheckOrigin(destination: y, latest: y, crossing: x)
        XCTAssertEqual(origin.flatMap { stack.entry(from: $0, to: y) }, b)
        XCTAssertNil(stack.recheckOrigin(destination: y, latest: right.center, crossing: y))
        XCTAssertEqual(stack.recheckOrigin(destination: y, latest: x, crossing: nil), y)
    }

    func testPopupLevelHelperStillOccludesAndDoesNotHideMenusOnAnotherDisplay() {
        let left = WindowTarget(pid: 10, number: 1)
        let right = WindowTarget(pid: 20, number: 2)
        let helper = WindowTarget(pid: 30, number: 3)
        let menu = WindowTarget(pid: 30, number: 4)
        let a = CGRect(x: 10, y: 40, width: 1316, height: 1390)
        let b = CGRect(x: 1336, y: 40, width: 1214, height: 1390)
        let other = CGRect(x: -106, y: 661, width: 60, height: 33)
        let split: [FocusStack.Surface] = [.init(target: right, frame: b), .init(target: left, frame: a)]
        let panel = FocusStack.Surface(target: helper, frame: other, level: FocusStack.menuLevel)
        let stack = FocusStack(windows: [panel] + split)
        func verified(_ target: WindowTarget) -> Bool { target == helper }

        XCTAssertEqual(stack.entry(from: b.center, to: a.center, isPassivePanel: verified), left)
        XCTAssertEqual(stack.entry(from: a.center, to: b.center, isPassivePanel: verified), right)
        XCTAssertNil(stack.entry(from: a.center, to: a.origin, isPassivePanel: verified))

        let popup = FocusStack.Surface(target: menu, frame: other, level: FocusStack.menuLevel)
        let tracking = FocusStack(windows: [panel, popup] + split)
        XCTAssertNil(tracking.entry(from: other.center, to: a.center, isPassivePanel: verified))
        let cover = FocusStack.Surface(target: helper, frame: other.offsetBy(dx: 100, dy: 0), level: FocusStack.menuLevel)
        let covered = FocusStack(windows: [cover] + split)
        XCTAssertNil(covered.entry(from: b.center, to: a.center, isPassivePanel: verified))
    }

    func testVerifiedHelperResolvesToSameWindowThroughFinalPointerCheck() {
        let helper = WindowTarget(pid: 10, number: 1)
        let main = WindowTarget(pid: 10, number: 2)
        let frame = CGRect(x: -1501, y: 523, width: 1492, height: 929)
        let from = CGPoint(x: 1600, y: 800)
        let edge = CGPoint(x: -16, y: 800)
        let pair: [FocusStack.Surface] = [.init(target: helper, frame: frame), .init(target: main, frame: frame)]
        func resolve(_ stack: inout FocusStack) -> WindowTarget? {
            stack.resolveEntry(from: from, to: edge, options: Preferences(), settings: nil) {
                $0 == helper && $1 == main && $2 == edge
            }
        }

        var snapshot = FocusStack(windows: pair)
        XCTAssertEqual(resolve(&snapshot), main)
        XCTAssertEqual(snapshot.hit(frame.center), main)
        XCTAssertNil(snapshot.entry(from: edge, to: frame.center))

        // An intervening surface away from the pointer still covers the real window.
        let cover = FocusStack.Surface(target: .init(pid: 20, number: 3),
                                       frame: CGRect(x: -900, y: 600, width: 120, height: 120))
        var live = FocusStack(windows: [pair[0], cover, pair[1]])
        XCTAssertNil(resolve(&live))
        var unverified = FocusStack(windows: pair)
        XCTAssertEqual(unverified.resolveEntry(from: from, to: edge, options: Preferences(), settings: nil) {
            _, _, _ in false
        }, helper)
        XCTAssertEqual(unverified.hit(edge), helper)
    }

    func testMovingCursorIsNotAnOccluder() {
        XCTAssertFalse(FocusStack.accepts(level: Int(CGWindowLevelForKey(.cursorWindow))))
        XCTAssertTrue(FocusStack.accepts(level: Int(CGWindowLevelForKey(.floatingWindow))))
        XCTAssertTrue(FocusStack.accepts(level: FocusStack.menuLevel))
        XCTAssertTrue(FocusStack.accepts(level: 0))
    }

    @MainActor
    func testSettingsHoverActivatesOnceWhileAppKitStillReportsInactive() {
        let focus = SmartFocus()
        var requests = 0
        var keys = 0
        let token = focus.input.generation
        func activate() -> Bool {
            requests += 1
            return true
        }
        focus.focusSettings(token: token, active: false, activate: activate) { keys += 1 }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(keys, 1)
        focus.focusSettings(token: token, active: true, activate: activate) { keys += 1 }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(keys, 2)
    }

    @MainActor
    func testSettingsHoverDoesNotRetryOrRaiseAfterCancellation() {
        let focus = SmartFocus()
        let token = focus.input.generation
        var requests = 0
        focus.focusSettings(token: token, active: false, activate: {
            requests += 1
            return false
        }) { XCTFail("Declined activation must not raise the window") }
        focus.focusSettings(token: token, active: false, activate: {
            requests += 1
            focus.input.cancel(at: .zero)
            return true
        }) { XCTFail("A newer input superseded this request") }
        focus.focusSettings(token: token, active: false, activate: {
            requests += 1
            return true
        }) { XCTFail("Cancelled lookup should be discarded") }
        XCTAssertEqual(requests, 2)
    }

    @MainActor
    func testExchangeDiscardsPendingHoverAndAcceptsFirstNewCrossing() throws {
        let focus = SmartFocus()
        let source = WindowTarget(pid: 21, number: 1)
        let hit = WindowTarget(pid: 21, number: 2)
        let stack = FocusStack(windows: [
            .init(target: hit, frame: CGRect(x: -500, y: 0, width: 500, height: 600)),
            .init(target: source, frame: CGRect(x: 0, y: 0, width: 500, height: 600))
        ])
        let old = focus.input.generation
        let release = CGPoint(x: 200, y: 300)
        focus.exchanged(at: release, time: 500)
        XCTAssertNotEqual(old, focus.input.generation)
        XCTAssertFalse(focus.acceptsMovement(at: 499))
        XCTAssertFalse(focus.acceptsMovement(at: 500))
        XCTAssertTrue(focus.acceptsMovement(at: 501))
        let inside = CGPoint(x: 199, y: 300)
        let previous = try XCTUnwrap(focus.input.move(to: inside, at: 1, blocked: false))
        XCTAssertEqual(previous, release)
        XCTAssertNil(stack.entry(from: previous, to: inside))
        let across = CGPoint(x: -1, y: 300)
        let start = try XCTUnwrap(focus.input.move(to: across, at: 1.001, blocked: false))
        XCTAssertEqual(stack.entry(from: start, to: across), hit)
    }

    func testFirstCrossingAfterMissedModifierRelease() {
        var options = Preferences()
        options.dragModifiers = [.option]
        var input = FocusInput()
        let left = CGPoint(x: 1350, y: 632), right = CGPoint(x: 1790, y: 632)
        input.cancel(at: left)
        let blocked = FocusInput.blocksFocus([], options: options)
        XCTAssertEqual(input.move(to: right, at: 1, blocked: blocked), left)
        for flag in [CGEventFlags.maskAlternate, .maskCommand, .maskControl] {
            XCTAssertTrue(FocusInput.blocksFocus(flag, options: options))
        }
    }

    func testMenuAndTypingProtection() {
        let settings = WindowTarget(pid: getpid(), number: 10)
        let menu = WindowTarget(pid: 20, number: 11)
        let frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        let stack = FocusStack(windows: [
            .init(target: menu, frame: frame.offsetBy(dx: 500, dy: 0), level: FocusStack.menuLevel),
            .init(target: settings, frame: frame)
        ])
        XCTAssertNil(stack.entry(from: CGPoint(x: -1, y: 20), to: frame.center, isPassivePanel: { _ in false }))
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
