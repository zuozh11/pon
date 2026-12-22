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

    @MainActor func testLockedDividerIgnoresNewCoverButRejectsReplacedPeer() throws {
        let left = CGRect(x: -1400, y: -300, width: 640, height: 600)
        let right = left.offsetBy(dx: 659, dy: 4)
        let seam = try XCTUnwrap(SplitSeam(left, right))
        let split = VisibleSplit(seam: seam, targets: [a,b], region: seam.strip)
        let stack: [WindowStack.Surface] = [(a,left),(b,right)]
        let locked = LinkedParticipants(split, in: stack)
        let cover = left.union(right)
        for id in [c, WindowTarget(pid: a.pid, number: 77)] {
            XCTAssertTrue(locked.recheck([(id,cover)] + stack.reversed(), resolved: split.targets))
        }
        XCTAssertFalse(locked.recheck([(a,left),(c,right)], resolved: split.targets))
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
        XCTAssertTrue(LinkedParticipants(main, in: stack).recheck(layers, resolved: main.targets))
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
