import XCTest

@testable import Pull

final class LegacyGeometryTests: XCTestCase {
    @MainActor
    func testNearbyDuringWindowMove() {
        let point = CGPoint(x: 720, y: 450)
        let area = CGRect(x: 0, y: 30, width: 1440, height: 870)
        let island = Island.near(point, in: area)
        var hover = Hover()
        hover.update(point, island)
        XCTAssertTrue(hover.expanded)
        XCTAssertNil(hover.tile)
        hover.update(CGPoint(x: island.frame.minX + 182 * island.scale, y: island.frame.minY + 75 * island.scale), island)
        XCTAssertEqual(hover.tile, .left)
    }

    func testPassiveHitRejectsOwnProcess() {
        XCTAssertNil(Window(.zero, in: getpid()))
    }

    func testNativeDragThroughOverlay() {
        let helper = WindowTarget(pid: 42, number: 3)
        let main = WindowTarget(pid: 42, number: 1)
        let other = WindowTarget(pid: 42, number: 2)
        let start = CGRect(x: -1635, y: 520, width: 1636, height: 940)
        let down = CGPoint(x: -800, y: 539)
        let stack: [WindowSwap.Surface] = [
            (helper, start), (other, CGRect(x: -1618, y: 532, width: 66, height: 20)), (main, start),
        ]
        guard let snapshot = helper.pressSnapshot(main, at: down, in: stack, verifyOverlay: { true }) else {
            return XCTFail("The standard window received the title-bar hit")
        }
        XCTAssertEqual(snapshot.first { $0.frame.contains(down) }?.target, main)
        let edge = CGPoint(x: -1512, y: 600)
        let moved = start.offsetBy(dx: edge.x - down.x, dy: edge.y - down.y)
        XCTAssertTrue(moved.followsDrag(from: start, down: down, to: edge, visibleTop: 519))
        XCTAssertFalse(start.followsDrag(from: start, down: down, to: edge, visibleTop: 519))
        XCTAssertNil(helper.pressSnapshot(main, at: down, in: stack) { false })
        XCTAssertNil(helper.pressSnapshot(other, at: down, in: stack) { true })
        let blocker = WindowTarget(pid: 43, number: 4)
        for middle in [other, blocker] {
            let obscured: [WindowSwap.Surface] = [(helper, start), (middle, start), (main, start)]
            XCTAssertNil(helper.pressSnapshot(main, at: down, in: obscured) { true })
        }
    }

    func testRetileWithTitleBarPinnedBelowMenu() {
        let screen = CGRect(x: 0, y: 0, width: 2880, height: 1620)
        let island = Island(screen: screen)
        let start = Tile.left.frame(CGRect(x: 0, y: 30, width: 2880, height: 1590), gap: 10)
        let down = CGPoint(x: 998, y: 64)
        let top = CGPoint(x: 1440, y: 0)
        let live = start.offsetBy(dx: top.x - down.x, dy: 30 - start.minY)
        var hover = Hover()
        if live.followsDrag(from: start, down: down, to: top, visibleTop: 30) {
            hover.update(top, island)
        }
        XCTAssertFalse(hover.expanded)
        XCTAssertEqual(hover.tile, .full)
        XCTAssertFalse(start.followsDrag(from: start, down: down, to: top, visibleTop: 30))
        XCTAssertFalse(live.insetBy(dx: 0, dy: 5).followsDrag(from: start, down: down, to: top, visibleTop: 30))
    }

    func testEdgeIslandOriginalRoutes() {

        // The final step commits the placement and reveals the already prepared picker.
        precondition(SnapMotion.duration > 0 && SnapMotion.duration < 0.1)
        precondition(SnapMotion.steps.first! > 0 && SnapMotion.steps.last == 1)
        precondition(zip(SnapMotion.steps, SnapMotion.steps.dropFirst()).allSatisfy { $0 < $1 })
        print("Passed: snap moves immediately and reaches its target in under 100 ms of animation")

        let main = Island(screen: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        let area = CGRect(x: 0, y: 30, width: 2560, height: 1410)
        var h = Hover()
        var model = main
        func check(_ x: Int, _ y: Int, _ expected: Tile?) {
            h.update(CGPoint(x: x, y: y), model)
            if h.index == nil { precondition(h.remaining.isEmpty, "Only island cells may offer choices") }
            XCTAssertEqual(h.tile, expected, "\(x),\(y) \(String(describing:h.tile))")
        }
        check(1280, 42, nil)
        precondition(!h.expanded)
        check(1280, 40, nil)
        precondition(!h.expanded)
        model = Island.near(CGPoint(x: 1280, y: 0), in: main.screen)
        // Sample each cell in island-local coordinates on both displays.
        let samples: [(x: Int, y: Int, tile: Tile, remaining: [Tile])] = [
            (90, 81, .full, []),
            (182, 81, .left, [.right]), (237, 81, .right, [.left]),
            (311, 81, .leading, [.last]), (366, 81, .last, [.leading]),
            (422, 81, .left, [.tr, .br]), (477, 60, .tr, [.left, .br]), (477, 102, .br, [.left, .tr]),
            (542, 60, .tl, [.bl, .tr, .br]), (542, 102, .bl, [.tl, .tr, .br]),
            (597, 60, .tr, [.tl, .bl, .br]), (597, 102, .br, [.tl, .bl, .tr]),
        ]
        for (i, p) in samples.enumerated() {
            check(Int(model.frame.minX) + p.x, Int(model.frame.minY) + p.y, p.tile)
            XCTAssertEqual(h.index, i)
            XCTAssertEqual(h.remaining, p.remaining)
        }
        model = main
        check(2559, 1, .tr)
        check(0, 0, .tl)
        check(2559, 1, .tr)
        check(2559, 1439, .br)
        check(1, 1439, .bl)
        check(2559, 90, .top)
        check(0, 1350, .bottom)
        check(0, 600, .left)
        check(2559, 600, .right)
        check(1800, 0, .full)
        check(1650, 1439, .middle)
        check(700, 1439, .first)
        check(1150, 1439, .leading)
        check(1900, 1439, .last)
        check(1400, 1439, .trailing)
        check(1240, 400, nil)
        precondition(
            Tile.right.frame(area, preview: true) == CGRect(x: 1280, y: 40, width: 1270, height: 1390))
        precondition(Tile.right.frame(area) == CGRect(x: 1285, y: 40, width: 1265, height: 1390))
        precondition(Tile.middle.frame(area) == CGRect(x: 858, y: 40, width: 843, height: 1390))
        for scale in [1.0, 1.5, 2.0] {
            for width in [1440, 1512, 1920, 2560, 3008] {
                let visible = CGRect(x: -CGFloat(width), y: 520, width: CGFloat(width), height: 860)
                for tile in Tile.allCases {
                    let r = tile.frame(visible)
                    precondition(visible.contains(r) && (r.width * scale) > 0)
                }
                precondition(Tile.right.frame(visible).minX - Tile.left.frame(visible).maxX == 10)
            }
        }
        print("Passed: island, edges, transitions, preview, placement, negative origin")

        // Built-in display in the recording. A correct size at the drag origin must
        // never count as a successful snap or open the companion on top of the window.
        let notebook = Island(screen: CGRect(x: 0, y: 0, width: 1693, height: 1100))
        let notebookArea = CGRect(x: 0, y: 37, width: 1693, height: 1063)
        var notebookHover = Hover()
        let nearby = Island.near(CGPoint(x: 846, y: 22), in: notebook.screen)
        for (i, p) in samples.enumerated() {
            let point = CGPoint(
                x: nearby.frame.minX + CGFloat(p.x), y: nearby.frame.minY + CGFloat(p.y))
            notebookHover.update(point, nearby, edge: false)
            XCTAssertEqual(notebookHover.index, i)
            XCTAssertEqual(notebookHover.tile, p.tile)
            XCTAssertEqual(notebookHover.remaining, p.remaining)
        }
        for (path, tile, target, wrongOrigin) in [
            (
                [CGPoint(x: 1692, y: 250)], Tile.right, CGRect(x: 851, y: 47, width: 832, height: 1043),
                CGPoint(x: 606, y: 247)
            ),
            (
                [CGPoint(x: 770, y: 3), CGPoint(x: 827, y: 126)], .leading,
                CGRect(x: 10, y: 47, width: 1113, height: 1043), CGPoint(x: 242, y: 251)
            ),
            (
                [CGPoint(x: 1190, y: 1)], .full, CGRect(x: 10, y: 47, width: 1673, height: 1043),
                CGPoint(x: 155, y: 37)
            ),
        ] {
            for point in path { notebookHover.update(point, tile == .leading ? nearby : notebook) }
            precondition(notebookHover.tile == tile && tile.frame(notebookArea) == target)
            precondition(target.matchesPlacement(target))
            precondition(target.offsetBy(dx: 1, dy: -1).matchesPlacement(target))
            precondition(!CGRect(origin: wrongOrigin, size: target.size).matchesPlacement(target))
            precondition(!target.offsetBy(dx: 3, dy: 0).matchesPlacement(target))
            precondition(!target.offsetBy(dx: 0, dy: -3).matchesPlacement(target))
            precondition(!target.insetBy(dx: 2, dy: 0).matchesPlacement(target))
            precondition(!target.insetBy(dx: 0, dy: 2).matchesPlacement(target))
        }
        print("Passed: right edge, nearby island, maximize and misplaced window rejection")

        // A second display can change the global origin without changing the gap.
        let chat = CGRect(x: 650, y: 1444, width: 831, height: 1043)
        let editor = CGRect(x: 1492, y: 1444, width: 831, height: 1043)
        let linked = SplitSeam(chat, editor)!
        for (delta, leftWidth, rightWidth) in [(44, 875, 787), (-36, 795, 867), (0, 831, 831)] {
            let moved = linked.moved(by: CGFloat(delta))
            precondition(moved.gap == 11)
            precondition(moved.first.width == CGFloat(leftWidth) && moved.second.width == CGFloat(rightWidth))
            precondition(moved.first.minX == 650 && moved.second.maxX == 2323)
        }
        let externalArea = CGRect(x: 0, y: 30, width: 3337, height: 1367)
        let selected = Tile.right.frame(externalArea)
        precondition(selected == CGRect(x: 1673, y: 40, width: 1654, height: 1347))
        let compact = CGRect(x: 2210, y: 192, width: 831, height: 1043)
        precondition(!compact.matchesPlacement(selected))
        precondition(!compact.offsetBy(dx: 2, dy: 0).matchesPlacement(compact, tolerance: 2))
        precondition(compact.offsetBy(dx: -1, dy: 1).matchesPlacement(compact, tolerance: 2))
        print("Passed: secondary display seam and external display companion geometry")

        // Measured on Wins with two test windows on a 2560 × 1440 display.
        let left = CGRect(x: 10, y: 40, width: 1265, height: 1390)
        let right = CGRect(x: 1285, y: 40, width: 1265, height: 1390)
        let pair = SplitSeam(right, left)!
        precondition(pair.first == left && pair.second == right && pair.vertical)
        precondition(pair.strip.contains(CGPoint(x: 1282, y: 200)))
        precondition(!pair.strip.contains(CGPoint(x: 1290, y: 735)))
        precondition(pair.handle == CGRect(x: 1266, y: 693, width: 28, height: 84))
        let shifted = pair.moved(by: 150)
        precondition(shifted.first == CGRect(x: 10, y: 40, width: 1415, height: 1390))
        precondition(shifted.second == CGRect(x: 1435, y: 40, width: 1115, height: 1390))
        precondition(shifted.handle == CGRect(x: 1416, y: 693, width: 28, height: 84))
        precondition(shifted.moved(by: -150) == pair)
        precondition(SplitSeam(left, right.offsetBy(dx: 10, dy: 0))?.gap == 20)
        precondition(SplitSeam(left, right.offsetBy(dx: 60, dy: 0)) == nil)
        precondition(SplitSeam(left, right.offsetBy(dx: 0, dy: 25))?.strip.height == 1365)
        precondition(SplitSeam(left, right.offsetBy(dx: 0, dy: 800)) == nil)
        precondition(SplitSeam(left, left) == nil)
        for r in [area, CGRect(x: -1512, y: 520, width: 1512, height: 929)] {
            for (a, b) in [
                (Tile.left, Tile.right), (.top, .bottom), (.first, .trailing), (.leading, .last), (.tl, .bl),
                (.tr, .br), (.tl, .tr),
            ] {
                let seam = SplitSeam(a.frame(r), b.frame(r))!
                for delta in [-8000.0, -123.5, 0, 115.5, 8000] {
                    let moved = seam.moved(by: delta)
                    precondition(moved.first.union(moved.second) == seam.first.union(seam.second))
                    precondition(moved.dragTrack == seam.dragTrack)
                    precondition(seam.dragTrack.contains(moved.handle))
                    precondition(
                        moved.gap == seam.gap
                            && min(moved.first.width, moved.first.height, moved.second.width, moved.second.height)
                                >= 64
                    )
                }
            }
        }
        print("Passed: linked dividers, gap, outer anchors, horizontal and vertical limits")

        // The recorded desktop has one full-height window beside two stacked ones.
        // Exercise both sides of the junction, including the empty area at its center.
        for display in [
            externalArea, notebookArea.offsetBy(dx: 640, dy: 1397), area.offsetBy(dx: -2560, dy: -220),
        ] {
            let l = Tile.left.frame(display)
            let tr = Tile.tr.frame(display)
            let br = Tile.br.frame(display)
            let tl = Tile.tl.frame(display)
            let bl = Tile.bl.frame(display)
            let x = l.maxX + 5
            let y = tr.maxY + 5
            func locate(_ x: CGFloat, _ y: CGFloat, _ frames: [CGRect]) -> SplitSeam? {
                guard let result = SplitSeam.locate(at: CGPoint(x: x, y: y), in: frames, on: display)
                else { return nil }
                precondition(result.indices.map { frames[$0] } == result.seam.frames)
                return result.seam
            }
            let stack = [br, l, tr, display]
            let center = locate(x, y, stack)!
            precondition(center.vertical && center.split == 1 && center.frames == [l, tr, br])
            for probe in [tr.midY, tr.maxY, y, br.minY, br.midY] {
                precondition(locate(x, probe, stack) == center)
            }
            precondition(locate(x, tr.midY, [l, tr]) == nil)
            precondition(locate(x, tr.midY, [l, br.offsetBy(dx: 3, dy: 0), tr])?.frames.count == 3)
            precondition(locate(x, tr.midY, [l, br.offsetBy(dx: 0, dy: 7), tr])?.frames.count == 3)
            precondition(
                locate(x, tr.midY, [CGRect(x: x - 80, y: y - 70, width: 160, height: 140)] + stack) == nil)
            precondition(locate(x, y, [l, tr, br.offsetBy(dx: 0, dy: display.height)]) == nil)
            let local = locate(tr.midX, y, stack)!
            precondition(!local.vertical && local.frames == [tr, br] && local.handle.midX == floor(tr.midX))
            let horizontal = local.moved(by: 55)
            let adjusted = [l] + horizontal.frames
            let after = locate(x, y, adjusted)!
            precondition(after.frames == adjusted)
            let moved = after.moved(by: 120)
            precondition(
                moved.frames[0] == CGRect(x: l.minX, y: l.minY, width: l.width + 120, height: l.height))
            for i in 1...2 {
                let r = adjusted[i]
                precondition(
                    moved.frames[i] == CGRect(x: r.minX + 120, y: r.minY, width: r.width - 120, height: r.height))
            }
            precondition(locate(x + 120, y, moved.frames) == moved)
            precondition(moved.moved(by: -120) == after)
            let grid = [tr, bl, br, tl, display]
            // Cancelling the last choice must leave the two completed pairs usable.
            let incomplete = [tr, br, tl]
            precondition(locate(x, tl.midY, incomplete)?.frames == [tl, tr])
            precondition(locate(tr.midX, y, incomplete)?.frames == [tr, br])
            precondition(locate(x, br.midY, incomplete) == nil)
            let column = locate(x, y, grid)!
            precondition(column.vertical && column.frames == [tl, bl, tr, br])
            precondition(locate(x, bl.midY, grid) == column)
            let wider = column.moved(by: 72)
            precondition(wider.frames[0].width == tl.width + 72 && wider.frames[1].width == bl.width + 72)
            precondition(wider.frames[2].width == tr.width - 72 && wider.frames[3].width == br.width - 72)
            for columnX in [tl.midX, tr.midX] {
                let row = locate(columnX, y, grid)!
                precondition(
                    !row.vertical && row.frames == [tl, tr, bl, br] && row.handle.midX == floor(columnX))
                let taller = row.moved(by: 56)
                precondition(
                    taller.frames[0].height == tl.height + 56 && taller.frames[1].height == tr.height + 56)
                precondition(taller.frames[2].minY == bl.minY + 56 && taller.frames[3].minY == br.minY + 56)
                precondition(locate(columnX, y + 56, taller.frames) == taller)
            }
            for group in [center, after, column, local, locate(tr.midX, y, grid)!] {
                for delta in [-10000.0, -0.5, 0, 173.5, 10000] {
                    let next = group.moved(by: delta)
                    precondition(next.first.union(next.second) == group.first.union(group.second))
                    precondition(next.dragTrack == group.dragTrack && next.gap == 10)
                    precondition(next.frames.allSatisfy { min($0.width, $0.height) >= 64 })
                }
            }
            for tiles in [
                [Tile.left, .right], [.top, .bottom], [.leading, .last], [.first, .trailing],
                [.first, .middle, .last],
            ] {
                let windows = tiles.map { $0.frame(display) }
                for (a, b) in zip(windows, windows.dropFirst()) {
                    let expected = SplitSeam(a, b)!
                    precondition(locate(expected.strip.midX, expected.strip.midY, windows) == expected)
                }
            }
        }
        print("Passed: three and four windows, junctions, partial layouts, occlusion and thirds")

        for display in [area, notebookArea, CGRect(x: -3337, y: 36, width: 3337, height: 1361)] {
            let left = Tile.left.frame(display)
            let top = Tile.tr.frame(display)
            let bottom = Tile.br.frame(display)
            let rows = SplitSeam(top, bottom)!.moved(by: 63)
            let column = SplitSeam.locate(
                at: CGPoint(x: left.maxX + 5, y: top.midY), in: [left] + rows.frames, on: display)!
            for frames in [
                column.seam.moved(by: -81).frames, rows.frames, Tile.quarters.map { $0.frame(display) },
                [Tile.first, .middle, .last].map { $0.frame(display) },
                [Tile.top, .bottom].map { $0.frame(display) }, Tile.wideLeft.map { $0.frame(display) },
            ] {
                for frame in frames {
                    precondition(frame.swapZone.contains(frame.center))
                }
            }
        }
        var swapHover = Hover()
        for (p, allowed) in [
            (CGPoint(x: 1800, y: 500), true), (.init(x: 2559, y: 1), false),
            (.init(x: 1280, y: 20), true), (.init(x: 1390, y: 55), true), (.init(x: 1800, y: 500), true),
        ] {
            swapHover.update(p, main)
            precondition(swapHover.allowsSwap == allowed)
        }
        print(
            "Passed: centered exchange panels, edge and picker priority"
        )
    }
}
