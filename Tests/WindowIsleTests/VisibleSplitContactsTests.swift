import XCTest
@testable import Pull

final class VisibleSplitContactsTests: XCTestCase {
    @MainActor func testCoveredRowMidpointUsesAnExposedPartOfTheSameT() throws {
        let options = Preferences()
        for transform in [CGAffineTransform.identity, .init(scaleX: -1, y: 1),
                          .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0),
                          .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)] {
            let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397).applying(transform)
            for lower in [true, false] {
                let top = CGRect(x: 1618, y: 40, width: 1500, height: 654)
                let bottom = CGRect(x: 1618, y: 700, width: 1500, height: 687)
                let row = (lower ? bottom : top).offsetBy(dx: 6, dy: 0)
                let cover = CGRect(x: 1620, y: row.midY - 5, width: 2, height: 10)
                let long = CGRect(x: 10, y: 40, width: 1608, height: 1347)
                let stack: [WindowSwap.Surface] = [cover, row, long, lower ? top : bottom].enumerated().map {
                    (WindowTarget(pid: 11, number: UInt32($0.offset + 1)), $0.element.applying(transform))
                }
                let live = VisibleSplit.liveAll(for: 1, windows: stack, screen: screen, options: options,
                                                includeApproach: true)
                XCTAssertEqual(live.count, 2)
                let main = try XCTUnwrap(live.first { $0.targets.count == 3 })
                XCTAssertFalse(main.previewOnly)
                XCTAssertFalse(main.contains(stack[0].frame.center))
                let local = main.approachPair(for: stack[1].target)
                XCTAssertEqual(local.seam.gap, 6)
                XCTAssertFalse(local.region.intersects(stack[0].frame))
                XCTAssertTrue(main.contains(local.hintCenter))
                XCTAssertEqual(VisibleSplit.at(main.hintCenter, windows: stack, screen: screen, options: options), main)
                var blocked = stack
                blocked[0].frame = CGRect(x: 1619, y: row.minY, width: 5, height: row.height).applying(transform)
                let hidden = VisibleSplit.liveAll(for: 1, windows: blocked, screen: screen,
                                                  options: options, includeApproach: true)
                XCTAssertFalse(hidden.contains { $0.seam.vertical == main.seam.vertical })
                var pair = Array(stack.prefix(3))
                pair[2].frame = CGRect(x: 10, y: row.minY, width: 1608, height: row.height).applying(transform)
                XCTAssertTrue(VisibleSplit.liveAll(for: 1, windows: pair, screen: screen,
                                                   options: options, includeApproach: true).isEmpty)
            }
        }
    }

    @MainActor func testFlushTJunctionPrefersGrabbableMainGripOverLocalEndpoint() throws {
        let options = Preferences()
        for transform in [CGAffineTransform.identity, .init(scaleX: 1, y: -1),
                          .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0),
                          .init(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)] {
            let screen = CGRect(x: 0, y: 0, width: 1400, height: 1600).applying(transform)
            for gap: CGFloat in [0, 1, 6] {
                let frames = [
                    CGRect(x: 10, y: 40, width: 1380, height: 760),
                    CGRect(x: 10, y: 800 + gap, width: 685, height: 700),
                    CGRect(x: 705, y: 800 + gap, width: 685, height: 700)
                ]
                let stack: [WindowSwap.Surface] = frames.enumerated().map {
                    (WindowTarget(pid: 11, number: UInt32($0.offset + 1)), $0.element.applying(transform))
                }
                let live = VisibleSplit.liveAll(for: 1, windows: stack, screen: screen,
                                                options: options, includeApproach: true)
                let main = try XCTUnwrap(live.first { $0.targets.count == 3 })
                XCTAssertEqual(main.hintCenter, CGPoint(x: 700, y: 800 + gap / 2).applying(transform))
                let local = try XCTUnwrap(live.first { $0.targets.count == 2 })
                for grip in [main, local] {
                    let hit = try XCTUnwrap(VisibleSplit.at(grip.hintCenter, windows: stack, screen: screen,
                                                           options: options))
                    XCTAssertEqual(hit, grip)
                    XCTAssertNotNil(hit.hoverHandle(at: grip.hintCenter))
                }
            }
        }
    }

    @MainActor func testSmallCoverOnlyClipsItsPartOfTheWiderOpening() throws {
        let options = Preferences()
        for transform in [CGAffineTransform.identity, .init(scaleX: -1, y: 1),
                          .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0),
                          .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)] {
            let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397).applying(transform)
            let pair = [CGRect(x: 10, y: 40, width: 1608, height: 1347),
                        CGRect(x: 1624, y: 40, width: 1500, height: 1347)].map { $0.applying(transform) }
            let outside = CGPoint(x: transform.a < 0 || transform.b < 0 ? 1618 : 1624, y: 697)
            XCTAssertNil(SplitSeam.locate(at: outside.applying(transform), in: pair, on: screen))
            for gap: CGFloat in [6, 24] {
                for y: CGFloat in [1300, 800] {
                    let frames = [
                        CGRect(x: 1620, y: y, width: 2, height: 10),
                        CGRect(x: 1618 + gap, y: 700, width: 1500, height: 687),
                        CGRect(x: 10, y: 40, width: 1608, height: 1347),
                        CGRect(x: 1618, y: 40, width: 1500, height: 654)
                    ]
                    let stack: [WindowSwap.Surface] = frames.enumerated().map {
                        (WindowTarget(pid: 11, number: UInt32($0.offset + 1)), $0.element.applying(transform))
                    }
                    func hit(_ p: CGPoint) -> VisibleSplit? {
                        VisibleSplit.at(p, windows: stack, screen: screen, options: options)
                    }
                    let junction = CGPoint(x: 1618 + gap / 2, y: 697).applying(transform)
                    let covered = stack[0].frame.center
                    let beside = CGPoint(x: 1623, y: y + 5).applying(transform)
                    XCTAssertNil(hit(covered))
                    let main = try XCTUnwrap(hit(junction))
                    XCTAssertEqual(main.targets.count, 3)
                    XCTAssertEqual(hit(main.hintCenter), main)
                    XCTAssertEqual(hit(beside), main)
                    XCTAssertFalse(main.contains(covered))
                    let (_, wider, mask) = try XCTUnwrap(main.staggeredAreas)
                    if y == 800 {
                        func local(_ point: CGPoint) -> CGPoint {
                            CGPoint(x: point.x - main.hoverFrame.minX - wider.minX,
                                    y: main.hoverFrame.maxY - point.y - wider.minY)
                        }
                        let path = try XCTUnwrap(mask)
                        XCTAssertFalse(path.contains(local(covered)))
                        XCTAssertTrue(path.contains(local(beside)))
                        XCTAssertTrue(path.contains(local(junction)))
                    } else {
                        XCTAssertNil(mask)
                    }
                    let live = VisibleSplit.liveAll(for: 1, windows: stack, screen: screen,
                                                    options: options, includeApproach: true)
                    XCTAssertEqual(live.count, 2)
                    XCTAssertTrue(live.contains(main))
                }
            }
        }
    }

    @MainActor func testInternalControlsDoNotHideTJunctionButSeamCoversStillBlock() throws {
        let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        let frames = [
            CGRect(x: 32, y: 62, width: 1636, height: 1303),
            CGRect(x: 1678, y: 62, width: 1627, height: 756),
            CGRect(x: 1678, y: 828, width: 1527, height: 537)
        ]
        let controls = frames.map { CGRect(x: $0.minX + 6, y: $0.minY + 6, width: 66, height: 20) }
        let options = Preferences()
        let main = CGPoint(x: 1673, y: 713)
        let junction = CGPoint(x: 1673, y: 823)
        func hit(_ point: CGPoint, extra: [CGRect]) -> VisibleSplit? {
            let stack: [WindowSwap.Surface] = (extra + frames).enumerated().map {
                (WindowTarget(pid: 26628, number: UInt32($0.offset + 1)), $0.element)
            }
            return VisibleSplit.at(point, windows: stack, screen: screen, options: options)
        }
        XCTAssertEqual(hit(main, extra: [])?.seam.frames, frames)
        XCTAssertEqual(hit(main, extra: controls)?.seam.frames, frames)
        XCTAssertEqual(hit(junction, extra: controls)?.seam.frames, frames)
        XCTAssertNil(hit(junction, extra: [CGRect(x: 1650, y: 816, width: 66, height: 20)] + controls))
        XCTAssertNil(hit(main, extra: [CGRect(x: 1672, y: 700, width: 2, height: 30)] + controls))
    }

    @MainActor func testStaggeredTJunctionUsesOnlyExposedGaps() throws {
        let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        let options = Preferences()
        let long = CGRect(x: 10, y: 40, width: 1608, height: 1347)
        let gaps: [(CGFloat, CGFloat)] = [(0, 6), (2, 10), (15, 24), (24, 15), (0, 24), (18, 9), (17, 9)]
        for (a, b) in gaps {
            let upper = CGRect(x: long.maxX + a, y: 40, width: 1450, height: 654)
            let lower = CGRect(x: long.maxX + b, y: 700, width: 1610, height: 687)
            let stack: [WindowSwap.Surface] = [lower, long, upper].enumerated().map {
                (WindowTarget(pid: 11, number: UInt32($0.offset + 1)), $0.element)
            }
            func hit(_ point: CGPoint) -> VisibleSplit? {
                VisibleSplit.at(point, windows: stack, screen: screen, options: options)
            }
            let x = long.maxX + max(a, b) / 2
            let join = CGPoint(x: x, y: 697)
            let main = try XCTUnwrap(hit(join))
            XCTAssertEqual(main.seam.frames, [long, upper, lower])
            XCTAssertEqual(hit(main.hintCenter), main)
            let (common, wider, _) = try XCTUnwrap(main.staggeredAreas)
            func panelReceives(_ point: CGPoint) -> Bool {
                let local = CGPoint(x: point.x - main.hoverFrame.minX, y: main.hoverFrame.maxY - point.y)
                return common.contains(local) || wider.contains(local)
            }
            XCTAssertTrue(panelReceives(join))
            XCTAssertNotNil(main.hoverHandle(at: join))
            for row in [upper, lower] {
                let y: CGFloat = row == upper ? 680 : 720
                let inside = CGPoint(x: row.minX + 1, y: y)
                XCTAssertFalse(panelReceives(inside))
                XCTAssertNil(hit(inside))
                let middle = CGPoint(x: (long.maxX + row.minX) / 2, y: y)
                XCTAssertTrue(panelReceives(middle))
                XCTAssertEqual(hit(middle), main)
            }
            for index in [0, 2] {
                let preview = VisibleSplit.liveAll(for: index, windows: stack, screen: screen,
                                                   options: options, includeApproach: true)
                XCTAssertEqual(preview.filter(\.seam.vertical), [main])
                XCTAssertEqual(preview.first { !$0.seam.vertical }?.seam.frames, [upper, lower])
            }
        }
    }

    @MainActor func testRecordedTJunctionGrabsOneMainGripFromEitherRow() throws {
        let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        let options = Preferences()
        // Pixel bounds from the 1920 x 804 capture. A fourth window shows
        // through the row gap but is not part of the resize.
        func rect(_ l: CGFloat, _ t: CGFloat, _ r: CGFloat, _ b: CGFloat) -> CGRect {
            CGRect(x: l, y: t, width: r - l, height: b - t)
                .applying(.init(scaleX: screen.width / 1920, y: screen.height / 804))
        }
        let cases = [
            (rect(6, 23, 956.8, 798), rect(966, 23, 1914, 408), rect(970.3, 412, 1915, 803)),
            (rect(6, 23, 956.8, 798), rect(966, 23, 1914, 408), rect(962, 413, 1914, 805)),
            (rect(6, 23, 930.5, 798), rect(941, 22, 1906, 504), rect(940.5, 508, 1903, 773)),
            (rect(6, 23, 930.5, 798), rect(941, 22, 1906, 496), rect(941, 500, 1903, 765))
        ]
        // Rounding the 4.7s gaps to 16 and 8 pt puts the wider
        // midpoint exactly on the other row's window, outside the strip.
        let (long, upper, lower) = cases[1]
        let rounded = (long, upper.offsetBy(dx: long.maxX + 16 - upper.minX, dy: 0),
                       lower.offsetBy(dx: long.maxX + 8 - lower.minX, dy: 0))
        for (long, upper, lower) in cases + [rounded] {
            let stack: [WindowSwap.Surface] = [lower, long, upper, screen].enumerated().map {
                (WindowTarget(pid: 11, number: UInt32($0.offset + 1)), $0.element)
            }
            let junction = CGPoint(x: (long.maxX + min(upper.minX, lower.minX)) / 2,
                                   y: (upper.maxY + lower.minY) / 2)
            func hit(_ point: CGPoint) -> VisibleSplit? {
                VisibleSplit.at(point, windows: stack, screen: screen, options: options)
            }
            let main = try XCTUnwrap(hit(junction))
            XCTAssertTrue(main.hoverFrame.contains(junction))
            XCTAssertEqual(main.seam.frames, [long, upper, lower])
            XCTAssertEqual(main.hoverHandle(at: junction)?.midY, main.hintCenter.y)
            XCTAssertEqual(hit(main.hintCenter), main)
            for x in stride(from: main.region.minX + 0.1, to: main.region.maxX, by: 1) {
                XCTAssertEqual(hit(CGPoint(x: x, y: junction.y)), main)
            }
            for row in [upper, lower] {
                XCTAssertEqual(hit(CGPoint(x: junction.x, y: row.midY)), main)
            }
            XCTAssertEqual(main.seam.moved(by: 40).frames.map(\.minX), [long.minX, upper.minX + 40, lower.minX + 40])
            for i in 0..<3 {
                let contacts = VisibleSplit.liveAll(for: i, windows: stack, screen: screen, options: options)
                XCTAssertEqual(contacts.filter(\.seam.vertical), [main])
                if i != 1 {
                    let local = try XCTUnwrap(contacts.first { !$0.seam.vertical })
                    XCTAssertEqual(local.seam.frames, [upper, lower])
                    XCTAssertFalse(local.hoverFrame.intersects(main.hoverFrame))
                }
            }
            XCTAssertNil(hit(CGPoint(x: long.maxX - 1, y: junction.y)))
        }
    }

    @MainActor func testManualTUsesSharedEdgeAcrossUnevenRows() throws {
        let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        let long = CGRect(x: 10, y: 40, width: 1603, height: 1347)
        let top = CGRect(x: 1624, y: 40, width: 1398, height: 836)
        let bottom = CGRect(x: 1629, y: 883, width: 1645, height: 504)
        let options = Preferences()
        func windows(_ frames: [CGRect]) -> [WindowSwap.Surface] {
            frames.enumerated().map { (WindowTarget(pid: 11, number: UInt32($0.offset + 1)), $0.element) }
        }
        let point = CGPoint(x: 1618, y: 713)
        func hit(_ frames: [CGRect]) -> VisibleSplit? {
            VisibleSplit.at(point, windows: windows(frames), screen: screen, options: options)
        }
        for width in [1398, 900] {
            var upper = top
            upper.size.width = CGFloat(width)
            let stack = windows([bottom, long, upper])
            let main = try XCTUnwrap(hit([bottom, long, upper]))
            XCTAssertEqual(main.seam.frames, [long, upper, bottom])
            XCTAssertEqual(main.hoverHandle(at: CGPoint(x: 1618, y: 850))?.midY, long.midY)
            XCTAssertEqual(main.seam.moved(by: 50).frames.map(\.minX), [10, 1674, 1679])
            XCTAssertEqual(main.seam.moved(by: 50).frames.map(\.maxX), [1663, upper.maxX, bottom.maxX])
            let both = VisibleSplit.liveAll(for: 0, windows: stack, screen: screen, options: options)
            XCTAssertEqual(both.filter(\.seam.vertical), [main])
            XCTAssertEqual(both.first { !$0.seam.vertical }?.seam.frames, [upper, bottom])
        }
        let aligned = bottom.offsetBy(dx: -5, dy: 0)
        XCTAssertEqual(hit([long, top, aligned])?.targets.count, 3)
        let rotated = [top, long, bottom].map {
            CGRect(x: $0.minY, y: $0.minX, width: $0.height, height: $0.width)
        }
        let horizontal = VisibleSplit.at(
            CGPoint(x: point.y, y: point.x), windows: windows(rotated),
            screen: CGRect(x: 0, y: 0, width: 1397, height: 3337), options: options)
        XCTAssertEqual(horizontal?.seam.frames, [rotated[1], rotated[0], rotated[2]])
        for split in [try XCTUnwrap(hit([long, top, aligned])), try XCTUnwrap(horizontal)] {
            let region = split.region
            for fraction: CGFloat in [0.29, 0.31, 0.69, 0.71] {
                let position = split.seam.vertical
                    ? CGPoint(x: region.midX, y: region.minY + region.height * fraction)
                    : CGPoint(x: region.minX + region.width * fraction, y: region.midY)
                let active = (0.30...0.70).contains(fraction)
                XCTAssertEqual(split.hoverFrame.contains(position), active)
                let grip = split.hoverHandle(at: position)
                XCTAssertEqual(grip != nil, active)
                if let grip {
                    XCTAssertEqual(split.seam.vertical ? grip.midY : grip.midX,
                                   split.seam.vertical ? region.midY : region.midX, accuracy: 0.001)
                }
            }
        }
        XCTAssertNil(hit([long, top]))
        XCTAssertNil(hit([long, top, bottom.offsetBy(dx: 0, dy: 40)]))
        XCTAssertNil(hit([long, top, bottom.offsetBy(dx: 0, dy: 1400)]))
        XCTAssertNil(hit([bottom.insetBy(dx: -20, dy: -1), long, top, bottom]))
    }

    @MainActor func testBothSidesOfCornerPreviewAndJoinOnceAcrossT() {
        let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        let work = CGRect(x: 0, y: 30, width: 3337, height: 1367)
        var windows: [WindowSwap.Surface] = [
            (WindowTarget(pid: 11, number: 1), CGRect(x: 1755, y: 777, width: 1653, height: 679)),
            (WindowTarget(pid: 22, number: 2), CGRect(x: 10, y: 40, width: 1653, height: 1347)),
            (WindowTarget(pid: 33, number: 3), CGRect(x: 1673, y: 40, width: 1654, height: 668))
        ]
        func contacts(_ index: Int, preview: Bool = false) -> [VisibleSplit] {
            VisibleSplit.liveAll(for: index, windows: windows, screen: screen, options: Preferences(),
                                 workArea: work, includeApproach: preview)
        }
        XCTAssertEqual(contacts(0, preview: true).map(\.seam.gap).sorted(), [69, 92])
        XCTAssertTrue(contacts(0).isEmpty)
        // Once joined, both rows share the full exposed center.
        for y in [720, 719, 718, 717, 716] {
            windows[0].frame.origin = CGPoint(x: 1673, y: y)
            let corner = contacts(0, preview: true)
            let left = corner.first(where: \.seam.vertical)
            XCTAssertEqual(left?.hintCenter.y, windows[1].frame.midY)
            XCTAssertEqual(corner.count, 2)
        }
        windows[0].frame.origin = CGPoint(x: 1673, y: 718)
        XCTAssertEqual(contacts(0).map(\.seam.gap), [10, 10])
        XCTAssertEqual(contacts(0).filter(\.seam.vertical).count, 1)
        XCTAssertEqual(contacts(1).map(\.targets.count), [3])
        windows[0].frame.size.height = 660 // Keep both variants fully on-screen.
        for (dx, dy) in [(0, 0), (9, 14)] {
            windows[0].frame.origin = CGPoint(x: 1663 + dx, y: 708 + dy)
            XCTAssertEqual(contacts(0).map(\.seam.gap).sorted(), [CGFloat(dx), CGFloat(dy)])
            XCTAssertEqual(contacts(0, preview: true).count, 2)
            XCTAssertEqual(contacts(1).count, 1)
            let hit = VisibleSplit.at(CGPoint(x: 1663 + dx / 2, y: 1000), windows: windows,
                                      screen: screen, options: Preferences())
            XCTAssertEqual(hit?.targets.count, 3)
        }
        // A distant third tile can support a bow but never a settled grip.
        windows[2].frame.origin.x = 1708
        XCTAssertFalse(contacts(0).contains(where: \.seam.vertical))
        XCTAssertEqual(contacts(0, preview: true).first(where: \.seam.vertical)?.previewOnly, true)
        let upper = windows.removeLast()
        XCTAssertTrue(contacts(0, preview: true).isEmpty)
        windows.append(upper)
        windows.insert((WindowTarget(pid: 44, number: 4), CGRect(x: 1640, y: 10, width: 65, height: 1370)), at: 0)
        XCTAssertFalse(contacts(1, preview: true).contains(where: \.seam.vertical))
    }

    @MainActor func testOnlyPreviouslyHeldEdgesTolerateAlignmentDrift() {
        let screen = CGRect(x: 0, y: 0, width: 3337, height: 1397)
        var windows: [WindowSwap.Surface] = [
            (WindowTarget(pid: 11, number: 1), CGRect(x: 1663, y: 708, width: 1653, height: 668)),
            (WindowTarget(pid: 22, number: 2), CGRect(x: 10, y: 40, width: 1653, height: 1347)),
            (WindowTarget(pid: 33, number: 3), CGRect(x: 1673, y: 40, width: 1654, height: 668))
        ]
        func preview(_ held: [VisibleSplit]) -> [VisibleSplit] {
            VisibleSplit.liveAll(for: 0, windows: windows, screen: screen, options: Preferences(),
                                 includeApproach: true, held: held)
        }
        let held = preview([])
        XCTAssertEqual(held.count, 2)
        windows[0].frame.origin = CGPoint(x: 1662, y: 706)
        XCTAssertTrue(preview([]).isEmpty)
        XCTAssertEqual(preview(held).map(\.seam.gap), [0, 0])
        XCTAssertNil(VisibleSplit.at(CGPoint(x: 1663, y: 1100), windows: windows,
                                     screen: screen, options: Preferences()))
        windows[0].frame.origin = CGPoint(x: 1658, y: 703)
        XCTAssertTrue(preview(held).isEmpty)
        XCTAssertTrue(held.allSatisfy { $0.toleratesMiss(in: windows) })
        windows[0].frame.origin.x += 500
        XCTAssertFalse(held.contains { $0.toleratesMiss(in: windows) })
    }
}
