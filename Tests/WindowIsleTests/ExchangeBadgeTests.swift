import AppKit
import XCTest
@testable import Pull

final class ExchangeBadgeTests: XCTestCase {
    @MainActor func testHoverMovesIconsBeforeReleaseIsArmed() throws {
        let target = WindowTarget(pid: 53, number: 72)
        let badge = ExchangeBadge(size: CGSize(width: 128, height: 84),
                                  source: nil, destination: nil, tint: .systemYellow)
        let icon = try XCTUnwrap(badge.layer?.sublayers?.last)
        let start = icon.position
        let initial = badge.accessibilityLabel()
        var dwell = DragDwell()
        func move(_ next: DragDwell.Target?, _ time: Double, releasing: Bool = false) {
            dwell.update(next, at: time, releasing: releasing)
            badge.highlight(dwell.hoveredExchange == target, armed: dwell.armed, animated: false)
        }
        move(nil, 0)
        XCTAssertEqual(icon.position, start)
        move(.exchange(target), 1)
        let frame = CGRect(x: -650, y: 23, width: 560, height: 827)
        let ready = [WindowSwap.Invitation(item: (target, frame), zone: frame.swapZone, area: frame)]
        XCTAssertNil(dwell.exchangePreview(in: []))
        XCTAssertEqual(dwell.exchangePreview(in: ready)?.frame, frame)
        XCTAssertFalse(dwell.armed)
        let end = icon.position
        XCTAssertLessThan(end.x, start.x)
        XCTAssertEqual(badge.accessibilityLabel(), initial)
        move(.exchange(target), 1.21, releasing: true)
        XCTAssertNil(dwell.exchangePreview(in: ready))
        XCTAssertFalse(dwell.armed)
        XCTAssertEqual(icon.position, start)
        move(.exchange(target), 2)
        move(nil, 2.1)
        XCTAssertNil(dwell.exchangePreview(in: ready))
        XCTAssertEqual(icon.position, start)
        move(.exchange(target), 2.2)
        move(.exchange(target), 2.3)
        XCTAssertFalse(dwell.armed)
        move(.exchange(target), 2.43)
        XCTAssertTrue(dwell.armed)
        XCTAssertEqual(dwell.exchangePreview(in: ready)?.frame, frame)
        XCTAssertEqual(icon.position, end)
        XCTAssertNotEqual(badge.accessibilityLabel(), initial)
        move(nil, 2.44)
        XCTAssertEqual(icon.position, start)
        XCTAssertEqual(badge.accessibilityLabel(), initial)
    }

    @MainActor func testFullScreenSystemCoverRequiresAnOrdinaryHitThroughTheVerifiedPair() throws {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let left = CGRect(x: 10, y: 40, width: 950, height: 1390)
        let right = CGRect(x: 976, y: 43, width: 1567, height: 1390)
        let helper = WindowTarget(pid: 1570, number: 129)
        let standard = WindowTarget(pid: 1570, number: 115)
        let peer = WindowTarget(pid: 2346, number: 253)
        let system = WindowTarget(pid: 50, number: 25)
        let level = Int(CGWindowLevelForKey(.dockWindow))
        XCTAssertEqual(level, 20)
        let layer = WindowTarget.Floating(target: system, frame: screen, level: 20)
        let stack: [WindowSwap.Surface] = [(helper, left), (standard, left), (peer, right)]
        func covers(_ point: CGPoint, _ hit: CGWindowID?, trusted: Bool = true,
                    layers: [WindowTarget.Floating]? = nil) -> [CGRect] {
            WindowStack.blockingLayers(layers ?? [layer], screens: [screen], windows: stack, clipped: [:],
                                      point: point, systemOwner: { $0 == system && trusted },
                                      hit: { XCTAssertEqual(point, $0); return hit }).map(\.frame)
        }
        let atPress = covers(right.center, peer.number)
        XCTAssertTrue(atPress.isEmpty)
        var drag = WindowSwap(source: stack[2], down: right.center, area: screen, windows: stack, floating: atPress)
        let offer = try XCTUnwrap(drag.invitations.first)
        XCTAssertNil(drag.accepted(offer, replies: [helper: false]))
        let verified = try XCTUnwrap(drag.accepted(offer, replies: [helper: false, standard: true]))
        let target = try XCTUnwrap(drag.destination(at: left.center))
        XCTAssertEqual(target.target, standard)
        func release(_ layers: [CGRect]) -> CGRect? {
            drag.releasedSource(for: target, at: left.center, zone: verified.zone, live: (stack, layers, [:]))
        }
        XCTAssertEqual(release(covers(left.center, standard.number)), right)
        XCTAssertNil(release(covers(left.center, system.number)))
        XCTAssertNil(release(covers(left.center, nil)))
        XCTAssertNil(release(covers(left.center, peer.number)))
        XCTAssertNil(release(covers(left.center, standard.number, trusted: false)))
        let control = WindowTarget.Floating(target: system, frame: left.swapZone, level: level)
        XCTAssertNil(release(covers(left.center, standard.number, layers: [layer, control])))
        let menu = WindowTarget.Floating(target: system, frame: screen, level: level + 1)
        XCTAssertNil(release(covers(left.center, standard.number, layers: [menu])))
    }

    @MainActor func testOnlyVisibleCapsuleAcceptsSwapAndBlocksOtherWindows() throws {
        let a = WindowTarget(pid: 813, number: 14)
        let b = WindowTarget(pid: 814, number: 15)
        let area = CGRect(x: -1693, y: -1440, width: 1693, height: 1440)
        let from = CGRect(x: -1680, y: -1430, width: 480, height: 800)
        for size in [CGSize(width: 880, height: 720), CGSize(width: 73, height: 51)] {
            let to = CGRect(origin: CGPoint(x: -990.5, y: -1400.5), size: size)
            let stack: [WindowSwap.Surface] = [(a, from), (b, to)]
            var swap = WindowSwap(source: (a, from), down: from.center, area: area, windows: stack)
            let item = try XCTUnwrap(swap.invitations.first)
            let zone = item.zone
            let corner = CGRect(x: zone.minX, y: zone.minY, width: 2, height: 2)
            let shadow = CGPoint(x: zone.midX, y: zone.maxY + 1)
            let inner = CGPoint(x: zone.minX + 1, y: zone.midY)
            let hit = try XCTUnwrap(swap.destination(at: inner))
            XCTAssertEqual(hit.target, b)
            for point in [corner.center, shadow] {
                XCTAssertTrue(zone.swapCanvas.contains(point))
                XCTAssertNil(swap.destination(at: point))
                XCTAssertNil(swap.releasedSource(for: hit, at: point, zone: zone, live: (stack, [], [:])))
            }
            XCTAssertEqual(swap.releasedSource(for: hit, at: inner, zone: zone, live: (stack, [corner], [:])), from)
            let cover = corner.offsetBy(dx: 0, dy: zone.height / 2)
            XCTAssertNil(swap.releasedSource(for: hit, at: inner, zone: zone, live: (stack, [cover], [:])))
            XCTAssertEqual(WindowSwap(source: stack[0], down: from.center, area: area,
                                      windows: stack, floating: [corner]).invitations.count, 1)
            XCTAssertTrue(WindowSwap(source: stack[0], down: from.center, area: area,
                                     windows: stack, floating: [cover]).invitations.isEmpty)
            let view = ExchangeBadge(size: zone.swapCanvas.size, source: nil, destination: nil, tint: .systemYellow)
            let plate = try XCTUnwrap(view.layer?.sublayers?.first)
            XCTAssertEqual(plate.frame.width, zone.width, accuracy: 0.001)
            XCTAssertEqual(plate.frame.height, zone.height, accuracy: 0.001)
            XCTAssertEqual(plate.cornerRadius, zone.height / 2, accuracy: 0.001)
            XCTAssertTrue(view.subviews.isEmpty)
            let label = view.accessibilityLabel()
            let icon = try XCTUnwrap(view.layer?.sublayers?.last)
            let start = icon.position
            view.highlight(true, animated: false)
            XCTAssertNotEqual(label, view.accessibilityLabel())
            XCTAssertLessThan(icon.position.x, start.x)
            view.highlight(false, animated: false)
            XCTAssertEqual(icon.position, start)
            XCTAssertTrue(icon.animationKeys()?.isEmpty ?? true)
        }
    }
}
