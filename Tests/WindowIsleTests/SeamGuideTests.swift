import XCTest
@testable import Pull

final class SeamGuideTests: XCTestCase {
    private let a = WindowTarget(pid: 111, number: 21)
    private let b = WindowTarget(pid: 111, number: 22)
    private let c = WindowTarget(pid: 333, number: 23)

    func testDestinationsPreserveOffsetGapAndClampedFramesOnExternalDisplay() throws {
        let screen = CGRect(x: -1440, y: 300, width: 1440, height: 900)
        let left = CGRect(x: -1450, y: 340, width: 710, height: 840)
        let right = CGRect(x: -722, y: 375, width: 712, height: 851)
        let seam = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: -731, y: 715),
            in: [left, right], on: screen)?.seam)
        let layout = SeamPreviewLayout(seam)
        XCTAssertEqual(layout.canvas, CGRect(x: -1450, y: 340, width: 1440, height: 886))
        XCTAssertEqual(layout.local(left), CGRect(x: 0, y: 46, width: 710, height: 840))
        XCTAssertEqual(layout.local(right), CGRect(x: 728, y: 0, width: 712, height: 851))
        for delta: CGFloat in [-2000, -81, 0, 104, 2000] {
            let moved = seam.moved(by: delta)
            let rects = moved.frames.map(layout.local)
            XCTAssertEqual(rects[1].minX - rects[0].maxX, 18)
            for (target, local) in zip(moved.frames, rects) {
                XCTAssertEqual(local.size, target.size)
                XCTAssertEqual(layout.canvas.minX + local.minX, target.minX)
                XCTAssertEqual(layout.canvas.maxY - local.maxY, target.minY)
            }
        }
    }

    func testGripHitRequiresPositiveEvidenceForEachCoveredPoint() throws {
        let left = CGRect(x: 10, y: 40, width: 848, height: 1390)
        let right = CGRect(x: 868, y: 40, width: 1682, height: 1390)
        let rows: [WindowSwap.Surface] = [(a, left), (b, right)]
        let gap = CGPoint(x: 863, y: 713)
        for delta: CGFloat in [-310, 160] {
            let end = CGPoint(x: gap.x + delta, y: gap.y)
            let owner = delta < 0 ? a : b
            let points = [gap, end]
            let circle = WindowTarget.Floating(target: c, frame: CGRect(x: end.x - 20, y: end.y - 20,
                                                                        width: 40, height: 40), level: 8)
            let layer = WindowTarget.Floating(target: c, frame: left.union(right), level: 8)
            var plan = LinkedLanding(center: end, origin: gap, frames: [left, right])
            let proof = try XCTUnwrap(GripHit.verified([layer], at: points, in: rows) {
                $0 == gap ? .desktop : .ordinary(owner)
            })
            plan.passThrough = proof.layers
            XCTAssertTrue(plan.recheck(rows, covers: plan.unverified([layer]), resolved: [a, b]))
            XCTAssertFalse(plan.recheck(rows, covers: plan.unverified([circle]), resolved: [a, b]))
            let replacement = WindowTarget.Floating(target: .init(pid: c.pid, number: 404),
                                                    frame: layer.frame, level: layer.level)
            XCTAssertFalse(plan.unverified([replacement]).isEmpty)
            XCTAssertNil(GripHit.verified([layer], at: points, in: rows) { _ in .ordinary(owner) })
            XCTAssertNil(GripHit.verified([circle], at: points, in: rows) { _ in .ordinary(c) })
            XCTAssertNil(GripHit.verified([circle], at: points, in: rows) { _ in .unknown })
            XCTAssertNil(GripHit.verified([circle], at: points, in: rows) { _ in .desktop })
            XCTAssertNil(GripHit.verified([circle], at: points, in: [(c, circle.frame)] + rows) { _ in .ordinary(owner) })
            XCTAssertEqual(GripHit.verified([circle], at: [gap], in: rows) { _ in XCTFail(); return .unknown }?.layers, [])
        }
    }

    @MainActor func testLandingRejectsCoversAndMissingPeersOnAnotherScreen() throws {
        let left = CGRect(x: -1400, y: -300, width: 640, height: 600)
        let right = left.offsetBy(dx: 659, dy: 4)
        let seam = try XCTUnwrap(SplitSeam(left, right))
        let region = CGRect(x: -760, y: -200, width: 19, height: 400)
        let split = VisibleSplit(seam: seam, targets: [a,b], region: region)
        let moved = seam.moved(by: 101)
        let stack: [WindowSwap.Surface] = [(a,left),(b,right)]
        let cover: WindowSwap.Surface = (c, CGRect(x: -700, y: -50, width: 100, height: 100))
        XCTAssertNil(split.landing(at: moved, handle: seam.handle, in: [cover] + stack, pressed: .init()))
        XCTAssertNotNil(split.landing(at: moved, handle: seam.handle, in: stack + [cover], pressed: .init()))
        XCTAssertNil(split.landing(at: moved, handle: seam.handle, in: [(a,left)], pressed: .init()))
    }

    @MainActor func testTAndHorizontalPreviewsKeepTheirOwnSpan() throws {
        let left = CGRect(x: 10, y: 10, width: 480, height: 810)
        let top = CGRect(x: 500, y: 10, width: 500, height: 400)
        let bottom = top.offsetBy(dx: 0, dy: 410)
        let stack: [WindowSwap.Surface] = [(a,left),(b,top),(c,bottom)]
        func split(_ point: CGPoint) throws -> VisibleSplit {
            try XCTUnwrap(VisibleSplit.at(point, windows: stack,
                screen: CGRect(x: 0, y: 0, width: 1010, height: 830), options: Preferences()))
        }
        let main = try split(CGPoint(x: 495, y: 230))
        XCTAssertEqual(main.targets.count, 3)
        let lower = WindowTarget(pid: 444, number: 77)
        let layers: [WindowSwap.Surface] = [(a, left), (lower, left), (b, top), (c, bottom)]
        let proposal = main.seam.moved(by: -75)
        let plan = try XCTUnwrap(main.landing(at: proposal, handle: main.seam.handle,
                                             in: layers, pressed: main.neighbors(in: layers)))
        XCTAssertTrue(plan.recheck(layers, covers: [], resolved: main.targets))
        XCTAssertNil(main.landing(at: proposal, handle: main.seam.handle, in: layers,
                                  pressed: main.neighbors(in: stack)))
        let group = SeamPreviewLayout(main.seam)
        XCTAssertEqual(main.seam.moved(by: -75).frames.map(group.local), [
            CGRect(x: 0, y: 0, width: 405, height: 810),
            CGRect(x: 415, y: 410, width: 575, height: 400),
            CGRect(x: 415, y: 0, width: 575, height: 400),
        ])
        let local = try split(CGPoint(x: 750, y: 415))
        let rows = SeamPreviewLayout(local.seam)
        XCTAssertEqual(local.seam.moved(by: 70).frames.map(rows.local), [
            CGRect(x: 0, y: 340, width: 500, height: 470),
            CGRect(x: 0, y: 0, width: 500, height: 330),
        ])
    }
}

extension SeamGuideTests {
    func testHandoffRequiresBothExactUnobstructedWindowsOnOneDisplay() {
        let screen = CGRect(x: -1440, y: 300, width: 1440, height: 900)
        let left = CGRect(x: -1430, y: 336, width: 700, height: 850)
        let right = CGRect(x: -711, y: 340, width: 701, height: 846)
        func group(_ second: CGRect, _ owner: WindowTarget) -> SeamHandoff.Group {
            .init(targets: [a, owner], frames: [left, second], display: 1, bounds: screen, scale: 2)
        }
        func row(_ target: WindowTarget, _ frame: CGRect, layer: Int = 0, sharing: Int = 1) -> [String: Any] {
            ["kCGWindowOwnerPID": NSNumber(value: target.pid), "kCGWindowNumber": NSNumber(value: target.number),
             "kCGWindowLayer": layer, "kCGWindowAlpha": 1.0, "kCGWindowSharingState": sharing,
             "kCGWindowBounds": frame.dictionaryRepresentation]
        }
        let pair = group(right, b)
        let original = [row(a, left), row(b, right)]
        let floating = row(c, left.insetBy(dx: 200, dy: 200), layer: 3)
        XCTAssertEqual(pair.source, CGRect(x: 10, y: 36, width: 1420, height: 850))
        XCTAssertEqual(pair.pixels(right), CGRect(x: 1438, y: 8, width: 1402, height: 1692))
        XCTAssertTrue(pair.exposed(original + [floating], ignoring: []))
        XCTAssertFalse(pair.exposed([floating] + original, ignoring: []))
        let guide = row(.init(pid: getpid(), number: 87), CGRect(x: -800, y: 340, width: 8, height: 846), layer: 2)
        XCTAssertFalse(pair.exposed([guide] + original, ignoring: []))
        XCTAssertTrue(pair.exposed([guide] + original, ignoring: [87]))
        XCTAssertFalse(pair.exposed([guide, floating] + original, ignoring: [87]))
        XCTAssertFalse(pair.exposed([row(a, left)], ignoring: []))
        XCTAssertFalse(pair.exposed([row(a, left), row(b, right.offsetBy(dx: 1, dy: 0))], ignoring: []))
        XCTAssertFalse(pair.exposed([row(a, left), row(b, right, sharing: 0)], ignoring: []))
        XCTAssertFalse(pair.exposed([row(a, left), row(.init(pid: 999, number: b.number), right)], ignoring: []))
        XCTAssertFalse(group(right.offsetBy(dx: 800, dy: 0), b).valid)
        XCTAssertFalse(group(right.offsetBy(dx: -20, dy: 0), b).valid)
        XCTAssertFalse(group(right, .init(pid: getpid(), number: 42)).valid)
    }

    func testHandoffClipsPixelsButChecksFullFinderFrame() {
        let display = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        let left = CGRect(x: 10, y: 40, width: 1828, height: 1347)
        let right = CGRect(x: 1859, y: 103, width: 1468, height: 1348)
        let pair = SeamHandoff.Group(targets: [a,b], frames: [left,right], display: 1, bounds: display, scale: 2)
        func row(_ target: WindowTarget, _ frame: CGRect) -> [String: Any] {
            ["kCGWindowOwnerPID": NSNumber(value: target.pid), "kCGWindowNumber": NSNumber(value: target.number),
             "kCGWindowLayer": 0, "kCGWindowAlpha": 1.0, "kCGWindowSharingState": 1,
             "kCGWindowBounds": frame.dictionaryRepresentation]
        }
        let other = CGRect(x: 640, y: 1397, width: 1693, height: 37)
        let rows = [row(a, left), row(b, right)]
        XCTAssertTrue(pair.exposed([row(c, other)] + rows, ignoring: []))
        XCTAssertFalse(pair.exposed([row(c, other.offsetBy(dx: 0, dy: -1))] + rows, ignoring: []))
        XCTAssertFalse(pair.exposed([row(a, left), row(b, right.intersection(display))], ignoring: []))
        XCTAssertEqual(pair.source, CGRect(x: 10, y: 40, width: 3317, height: 1357))
        XCTAssertEqual(pair.pixels(right), CGRect(x: 3698, y: 126, width: 2936, height: 2588))
        let top = CGRect(x: 1859, y: 103, width: 1468, height: 600)
        let bottom = CGRect(x: 1859, y: 720, width: 1468, height: 731)
        let triple = SeamHandoff.Group(targets: [a,b,c], frames: [left,top,bottom], display: 1, bounds: display, scale: 2)
        XCTAssertTrue(triple.exposed([row(c, bottom), row(b, top), row(a, left)], ignoring: []))
        XCTAssertEqual(triple.pixels(bottom), CGRect(x: 3698, y: 1360, width: 2936, height: 1354))
    }

    func testHandoffRejectsEmptyOrPartlyMissingCapture() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8,
            bytesPerRow: 384, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bounds = CGRect(x: 0, y: 0, width: 96, height: 96)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(bounds)
        XCTAssertFalse(SeamHandoff.Group.hasContent(try XCTUnwrap(ctx.makeImage())))
        ctx.setFillColor(gray: 0.3, alpha: 1)
        ctx.fill(bounds.insetBy(dx: 20, dy: 20))
        XCTAssertTrue(SeamHandoff.Group.hasContent(try XCTUnwrap(ctx.makeImage())))
        ctx.clear(bounds.insetBy(dx: 30, dy: 30))
        XCTAssertFalse(SeamHandoff.Group.hasContent(try XCTUnwrap(ctx.makeImage())))
    }
}
