import AppKit
import XCTest

@testable import Pull

final class LibraryAndMotionTests: XCTestCase {
    private let area = CGRect(x: -1520, y: -960, width: 1500, height: 928)

    @MainActor
    func testCrossDisplayDropRechecksOnlyLatestGesture() async throws {
        let placement = Placement(Settings(defaults: nil))
        let target = WindowTarget(pid: 42, number: 7)
        let dest = Tile.br.frame(CGRect(x: 0, y: 25, width: 3337, height: 1372), gap: 10)
        var visible = CGRect(x: 640, y: -1100, width: 1693, height: 1100)
        placement.verifyDrop(target, at: dest, read: {
            XCTFail("Cancelled gesture read the new window position")
            return nil
        }) { _ in XCTFail("Cancelled gesture completed") }
        placement.advance()
        var result: CGRect?
        placement.verifyDrop(target, at: dest, read: { visible }) { result = $0 }
        visible = dest
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(result, dest)
        XCTAssertFalse(placement.correcting)
    }

    @MainActor
    func testSameDisplayDropRequiresCorrectCorner() async throws {
        let placement = Placement(Settings(defaults: nil))
        let screen = CGRect(x: 0, y: 25, width: 3337, height: 1372)
        let bottom = Tile.br.frame(screen, gap: 10)
        let top = Tile.tr.frame(screen, gap: 10)
        var results: [CGRect?] = []
        for (number, frame) in [top, bottom].enumerated() {
            placement.verifyDrop(WindowTarget(pid: 42, number: UInt32(number + 1)), at: top, read: { frame }) {
                results.append($0)
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(results, [top, nil])
    }

    @MainActor
    func testNativeMenuUsesOnlyAvailableActions() {
        let settings = Settings(defaults: nil)
        settings.trusted = true
        settings.mouseReady = true
        settings.keysReady = true
        settings.options.hotkeys = [
            Action.maximize.rawValue: Shortcut(code: 126, flags: [.maskControl, .maskAlternate]),
            Action.center.rawValue: Shortcut(code: 2, flags: [.maskCommand, .maskShift]),
            Action.restore.rawValue: Shortcut(code: 36, flags: [.maskAlternate]),
            Action.pair.rawValue: Shortcut(code: 41, flags: [.maskControl]),
            Action.solo.rawValue: Shortcut(code: 49, flags: [.maskControl, .maskAlternate]),
        ]
        let menu = NSMenu()
        menu.autoenablesItems = false
        StatusController.populate(menu, settings: settings, target: nil, hasUpdate: false, receiver: nil)
        XCTAssertFalse(menu.item(withTitle: Action.maximize.title)?.isEnabled ?? true)
        XCTAssertFalse(menu.item(withTitle: Action.undo.title)?.isEnabled ?? true)
        XCTAssertEqual(menu.item(withTitle: Action.maximize.title)?.keyEquivalent, "\u{f700}")
        XCTAssertEqual(menu.item(withTitle: Action.maximize.title)?.keyEquivalentModifierMask, [.control, .option])
        XCTAssertEqual(menu.item(withTitle: Action.center.title)?.keyEquivalent, "d")
        XCTAssertEqual(menu.item(withTitle: Action.center.title)?.keyEquivalentModifierMask, [.shift, .command])
        XCTAssertEqual(menu.item(withTitle: Action.restore.title)?.keyEquivalent, "\r")
        XCTAssertEqual(menu.item(withTitle: Action.pair.title)?.keyEquivalent, ";")
        XCTAssertEqual(menu.item(withTitle: Action.solo.title)?.keyEquivalent, " ")
        XCTAssertEqual(menu.items.suffix(2).map(\.keyEquivalent), [",", "q"])
        XCTAssertFalse(menu.items.contains { !$0.isSeparatorItem && $0.image == nil })
        XCTAssertNil(menu.item(withTitle: L10n.text("app.menu.update", L10n.brand)))
        settings.options.hotkeys[Action.maximize.rawValue] = Shortcut(code: 111, flags: [.maskControl])
        settings.options.hotkeys[Action.center.rawValue] = nil
        settings.undoTitle = "Fixture"
        StatusController.populate(
            menu, settings: settings, target: WindowTarget(pid: 3, number: 5), hasUpdate: true, receiver: nil)
        XCTAssertEqual(menu.items.first?.title, L10n.text("app.menu.update", L10n.brand))
        XCTAssertTrue(menu.item(withTitle: Action.maximize.title)?.isEnabled == true)
        XCTAssertTrue(menu.item(withTitle: Action.undo.title)?.isEnabled == true)
        XCTAssertEqual(menu.item(withTitle: Action.maximize.title)?.keyEquivalent, "\u{f70f}")
        XCTAssertEqual(menu.item(withTitle: Action.maximize.title)?.keyEquivalentModifierMask, .control)
        XCTAssertEqual(menu.item(withTitle: Action.center.title)?.keyEquivalent, "")
    }

    func testReturningWindowShortcutsRespectPreviouslyActiveBindings() {
        let key = Shortcut(code: 36, flags: [.maskAlternate])
        var options = Preferences()
        options.hotkeys = ["restore": key, "pair": key, "solo": key, "undo": key, "left": key]
        options.normalize()
        XCTAssertEqual(options.activeHotkeys, ["undo": key])
        XCTAssertEqual(options.hotkeys["left"], key)
        options.hotkeys["undo"] = nil
        XCTAssertTrue(options.activeHotkeys.isEmpty)
    }

    @MainActor
    func testSettingsSaveLeavesLegacyLayoutDataUntouched() throws {
        let suite = "local.windowisle.verify." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = Data("[{\"legacy\":1}]".utf8)
        defaults.set(data, forKey: "Pull.layouts.v1")
        let original = Settings(defaults: defaults)
        original.options.ignored = ["example.ignored"]
        original.options.centerFraction = 0.4
        original.options.hotkeys = ["left": Shortcut(code: 123, flags: [.maskControl, .maskAlternate])]
        let copy = Settings(defaults: defaults)
        XCTAssertEqual(original.options, copy.options)
        XCTAssertEqual(data, defaults.data(forKey: "Pull.layouts.v1"))
    }

    func testReserveEditingChords() {
        for code: UInt16 in [123, 124, 125, 126, 6, 7, 8, 9, 51] {
            XCTAssertFalse(Shortcut(code: code, flags: [.maskCommand, .maskShift]).isAllowed)
        }
        XCTAssertFalse(Shortcut(code: 123, flags: [.maskCommand]).isAllowed)
        XCTAssertTrue(Shortcut(code: 123, flags: [.maskCommand, .maskAlternate]).isAllowed)
    }

    func testRetargetingDropPreservesPositionAndVelocity() {
        var arc = FlightArc(start: CGPoint(x: 82, y: 91), end: CGPoint(x: 524, y: 70), at: 4)
        for i in 1...16 {
            let t = 4.0 + Double(i) / 33
            let current = arc.sample(t)
            let end = i.isMultiple(of: 2) ? CGPoint(x: 195, y: 72) : CGPoint(x: 388, y: 106)
            arc = FlightArc(start: current.point, velocity: current.velocity, end: end, at: t)
            XCTAssertEqual(arc.sample(t).point, current.point)
            XCTAssertEqual(arc.sample(t).velocity, current.velocity)
        }
        XCTAssertEqual(arc.sample(10).point, arc.end)
        XCTAssertEqual(arc.sample(10).velocity, .zero)
    }

    @MainActor
    func testLandingRetargetsLayersWithoutResizingItsCanvas() throws {
        let canvas = CGRect(x: -2560, y: -1440, width: 2560, height: 1440)
        let area = CGRect(x: -2560, y: -1410, width: 2560, height: 1410)
        let surface = LandingSurface(frame: CGRect(origin: .zero, size: canvas.size))
        let original = surface.bounds
        let cursor = CGPoint(x: -1280, y: -1370)
        let begin = CACurrentMediaTime()
        var prior: PreviewSpring?
        for (i, tile) in [Tile.left, .tr, .full, .br, .leading, .last, .tl].enumerated() {
            let time = begin + Double(i) / 60
            let rect = tile.frame(area)
            let end = CGRect(x: rect.minX - canvas.minX, y: canvas.maxY - rect.maxY,
                             width: rect.width, height: rect.height)
            let sample = prior?.sample(time)
            let start = sample?.rect ?? CGRect(x: 1279, y: 1369, width: 2, height: 2)
            surface.land(rect, in: canvas, from: cursor, continuing: i != 0, animated: true, at: time)
            let fill = try XCTUnwrap(surface.layer?.sublayers?.first as? CAGradientLayer)
            let path = try XCTUnwrap(fill.animation(forKey: "position") as? CAKeyframeAnimation)
            let sizes = try XCTUnwrap(fill.animation(forKey: "bounds.size") as? CAKeyframeAnimation)
            let first = try XCTUnwrap(path.values?.first as? NSValue).pointValue
            XCTAssertEqual(first.x, start.midX, accuracy: 0.001)
            XCTAssertEqual(first.y, start.midY, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(sizes.values?.first as? NSValue).sizeValue.width, start.width, accuracy: 0.001)
            XCTAssertEqual(fill.frame, end)
            XCTAssertEqual(surface.bounds, original)
            XCTAssertEqual(path.duration, 0.28)
            prior = PreviewSpring(from: start, to: end, at: time, velocity: sample?.velocity ?? .init())
        }
        surface.fadeLanding(Overlay.Transition.fade.opacity, duration: 0.2)
        surface.land(area, in: canvas, from: cursor, continuing: true, animated: false)
        let fill = try XCTUnwrap(surface.layer?.sublayers?.first)
        XCTAssertEqual(fill.frame, CGRect(origin: .zero, size: area.size))
        XCTAssertNil(fill.animation(forKey: "bounds.size"))
        XCTAssertNil(surface.layer?.animation(forKey: "landingFade"))
        surface.resetLanding()
        surface.updateLayer()
        XCTAssertEqual(fill.frame, original)
    }

    func testSpringIsBoundedAt120HzAndStopsExactly() {
        var motion = PreviewSpring(from: .init(x: -100, y: 180, width: 2, height: 2), to: area, at: 0)
        for i in 1...180 {
            let time = Double(i) / 120
            let before = motion.sample(time)
            XCTAssertTrue(before.rect.isUsable)
            if i.isMultiple(of: 12) {
                let next = Tile.allCases[i % Tile.allCases.count].frame(area)
                motion = PreviewSpring(from: before.rect, to: next, at: time, velocity: before.velocity)
                let after = motion.sample(time)
                XCTAssertTrue(after.rect.matchesPlacement(before.rect, tolerance: 0.001))
                XCTAssertEqual(after.velocity.x, before.velocity.x, accuracy: 0.001)
                XCTAssertEqual(after.velocity.y, before.velocity.y, accuracy: 0.001)
            }
        }
        XCTAssertEqual(motion.sample(4).rect, motion.to)
        XCTAssertEqual(motion.sample(4).velocity.w, 0)
    }
}
