import XCTest

@testable import Pull

final class FusionTests: XCTestCase {
    let main = CGRect(x: 0, y: 30, width: 3337, height: 1367)
    let builtIn = CGRect(x: 640, y: 1434, width: 1693, height: 1063)
    let origin = WindowTarget(pid: 111, number: 23)
    let second = WindowTarget(pid: 111, number: 24)
    let third = WindowTarget(pid: 333, number: 25)

    @MainActor
    func testLinkedGripTracksAcceptedSeamWithinExposedSegment() throws {
        let left = CGRect(x: 100, y: 100, width: 500, height: 700)
        let right = left.offsetBy(dx: 510, dy: 0)
        let seam = try XCTUnwrap(SplitSeam(left, right))
        let exposed = CGRect(x: 600, y: 200, width: 10, height: 600)
        var split = VisibleSplit(seam: seam, targets: [origin, second], region: exposed)
        split.seam = seam.moved(by: 120)
        XCTAssertEqual(split.hintCenter, CGPoint(x: 725, y: 500))
        split.seam = seam.moved(by: 0)
        XCTAssertEqual(split.hintCenter, CGPoint(x: 605, y: 500))
    }

    @MainActor
    func testSettingsOnlyClipsTheSeamWhenInFront() throws {
        let left = CGRect(x: 100, y: 100, width: 500, height: 700)
        let right = left.offsetBy(dx: 510, dy: 0)
        let settings = WindowTarget(pid: getpid(), number: 99)
        let cover = CGRect(x: 400, y: 300, width: 450, height: 300)
        var stack: [WindowSwap.Surface] = [(settings, cover), (origin, left), (second, right)]
        func split(_ y: CGFloat) -> VisibleSplit? {
            VisibleSplit.at(CGPoint(x: 605, y: y), windows: stack, screen: main, options: Preferences())
        }
        XCTAssertNil(split(450))
        XCTAssertEqual(try XCTUnwrap(split(200)).panelFrame.maxY, cover.minY)
        XCTAssertEqual(try XCTUnwrap(split(700)).panelFrame.minY, cover.maxY)
        stack[0].frame.origin.x = 613
        XCTAssertEqual(try XCTUnwrap(split(450)).panelFrame.maxX, 613)
        stack[0].frame = cover
        stack.append(stack.removeFirst())
        XCTAssertEqual(try XCTUnwrap(split(450)).region.height, left.height)
        stack = [(settings, left), (second, right)]
        XCTAssertNil(split(450))
    }

    @MainActor
    func testLiveDividerUsesActualEdgesAndRejectsCover() throws {
        let left = CGRect(x: 100, y: 100, width: 500, height: 700)
        let right = CGRect(x: 610, y: 100, width: 500, height: 700)
        var windows: [WindowSwap.Surface] = [(origin, left), (second, right)]
        func live() -> VisibleSplit? {
            VisibleSplit.live(for: 0, windows: windows, screen: main, options: Preferences())
        }
        XCTAssertEqual(try XCTUnwrap(live()).region.midX, 605)
        windows[0].frame.size.width -= 20
        XCTAssertNil(live())
        windows[0].frame.origin.x += 20
        XCTAssertEqual(try XCTUnwrap(live()).region.midY, 450)
        windows.insert((third, CGRect(x: 550, y: 300, width: 120, height: 300)), at: 1)
        XCTAssertNil(live())
    }

    @MainActor
    func testOffscreenGripFollowsVisibleGapAndRecoversBeforeGrowing() throws {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let workArea = CGRect(x: 0, y: 30, width: 2560, height: 1410)
        let layouts: [(CGFloat, CGFloat, CGFloat)] = [
            (2286, 2296, 480), (1544, 1561, 480), (1544, 1561, 986), (1544, 1561, 1265),
            (1483, 1493, 1067), (1483, 1493, 1063),
        ]
        for (edge, x, width) in layouts {
            let left = CGRect(x: 10, y: 40, width: edge - 10, height: 1390)
            let right = CGRect(x: x, y: 42, width: width, height: 1390)
            let stack: [WindowSwap.Surface] = [(second, right), (origin, left)]
            let point = CGPoint(x: (edge + x) / 2, y: 736)
            let hover = try XCTUnwrap(VisibleSplit.at(
                point, windows: stack, screen: display, options: Preferences(), workArea: workArea))
            XCTAssertEqual(VisibleSplit.live(
                for: 0, windows: stack, screen: display, options: Preferences(), workArea: workArea), hover)
            XCTAssertTrue(try XCTUnwrap(hover.hoverHandle(at: point)).contains(point))
            XCTAssertEqual(hover.targets, [origin, second])
            let start = hover.seam
            XCTAssertEqual(start.moved(by: 0).frames, [left, right])
            XCTAssertTrue(display.contains(start.dragTrack))
            let partial = start.moved(by: -80)
            XCTAssertEqual(partial.first.width, left.width - 80)
            XCTAssertEqual(partial.second.minX, x - 80)
            XCTAssertEqual(partial.second.maxX, max(right.maxX - 80, min(right.maxX, 2550)))
            if right.maxX == 2560 {
                XCTAssertEqual(start.moved(by: -4).second, right.offsetBy(dx: -4, dy: 0))
                XCTAssertEqual(start.moved(by: -10).second, right.offsetBy(dx: -10, dy: 0))
                XCTAssertEqual(start.moved(by: -11).second.width, right.width + 1)
            }
            let full = start.moved(by: -320)
            XCTAssertEqual(full.second.maxX, min(right.maxX, 2550))
            XCTAssertEqual(full.gap, x - edge)
            XCTAssertEqual(start.adjusted(full, forExcess: 240, growingFirst: false), partial)
            XCTAssertEqual(start.moved(by: 10000).second.minX, min(right.maxX, display.maxX) - 64)
            let cover = CGRect(x: edge - 10, y: 700, width: 60, height: 90)
            XCTAssertNil(VisibleSplit.at(
                point, windows: [(third, cover)] + stack, screen: display, options: Preferences()))
        }
    }

    @MainActor
    func testDividerRecoversConfiguredMarginInsideMenuAndDock() throws {
        let screen = CGRect(x: -1500, y: -900, width: 1500, height: 900)
        let workArea = CGRect(x: -1440, y: -870, width: 1440, height: 810)
        var options = Preferences()
        options.gap = 18
        let top = CGRect(x: -1340, y: -870, width: 1200, height: 380)
        let bottom = CGRect(x: -1340, y: -473, width: 1200, height: 493)
        let row = try XCTUnwrap(VisibleSplit.at(
            CGPoint(x: -700, y: -480), windows: [(origin, top), (second, bottom)],
            screen: screen, options: options, workArea: workArea)).seam
        XCTAssertEqual(row.moved(by: 8).first, top.offsetBy(dx: 0, dy: 8))
        XCTAssertEqual(row.moved(by: 100).first.minY, -852)
        XCTAssertEqual(row.moved(by: -120).second.maxY, -78)
        XCTAssertEqual(row.moved(by: -120).gap, 17)
        XCTAssertEqual(row.adjusted(row.moved(by: -120), forExcess: 70, growingFirst: false).second,
                       bottom.offsetBy(dx: 0, dy: -50))
        let left = CGRect(x: -1500, y: -800, width: 730, height: 700)
        let right = CGRect(x: -753, y: -800, width: 720, height: 700)
        let pair = try XCTUnwrap(VisibleSplit.live(
            for: 1, windows: [(origin, left), (second, right)],
            screen: screen, options: options, workArea: workArea)).seam
        XCTAssertEqual(pair.moved(by: 100).first.minX, -1422)
        XCTAssertEqual(pair.moved(by: -100).second.maxX, -33)
        XCTAssertEqual(pair.moved(by: 100).gap, 17)
        XCTAssertEqual(pair.moved(by: 0).frames, [left, right])
    }

    @MainActor
    func testOffscreenGripClipsLongEdgesAndRespectsOtherDisplays() throws {
        let display = CGRect(x: -1000, y: 200, width: 1000, height: 800)
        let left = CGRect(x: -1150, y: 100, width: 650, height: 2200)
        let right = CGRect(x: -490, y: 400, width: 600, height: 1800)
        let stack: [WindowSwap.Surface] = [(origin, left), (second, right)]
        let split = try XCTUnwrap(VisibleSplit.live(for: 0, windows: stack, screen: display, options: Preferences()))
        XCTAssertEqual(split.region, CGRect(x: -500, y: 400, width: 10, height: 600))
        XCTAssertEqual(split.hintCenter, CGPoint(x: -495, y: 700))
        XCTAssertEqual(split.seam.moved(by: 100).first, left.offsetBy(dx: 100, dy: 0))
        XCTAssertEqual(split.seam.moved(by: 200).first.minX, display.minX + 10)
        XCTAssertEqual(split.seam.moved(by: -100).second, right.offsetBy(dx: -100, dy: 0))
        let below = display.offsetBy(dx: 0, dy: 800)
        let stacked = try XCTUnwrap(SplitSeam.locate(
            at: split.hintCenter, in: [left, right], on: display, otherScreens: [below]))
        XCTAssertEqual(stacked.seam.moved(by: -100).second, right.offsetBy(dx: -100, dy: 0))
        let other = display.offsetBy(dx: 1000, dy: 0)
        let across = try XCTUnwrap(SplitSeam.locate(
            at: split.hintCenter, in: [left, right], on: display, otherScreens: [other]))
        XCTAssertEqual(across.seam.moved(by: -100).second.maxX, right.maxX)
        let shifted = across.seam.moved(by: 400)
        let again = try XCTUnwrap(SplitSeam.locate(
            at: shifted.handle.center, in: shifted.frames, on: display, otherScreens: [other]))
        XCTAssertEqual(again.seam.moved(by: -150).second.maxX, right.maxX)
        XCTAssertNil(SplitSeam.locate(
            at: CGPoint(x: -5, y: 600), in: [left.offsetBy(dx: 490, dy: 0), right.offsetBy(dx: 490, dy: 0)],
            on: display, otherScreens: [other]))
        XCTAssertNil(SplitSeam.locate(at: CGPoint(x: -495, y: 1100), in: [left, right], on: display))
    }

    func testOffscreenGridSharesTravelAndLeavesThirdColumnAlone() throws {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let top = CGRect(x: 10, y: 10, width: 480, height: 480)
        let bottom = CGRect(x: 10, y: 500, width: 480, height: 620)
        let upper = CGRect(x: 500, y: 10, width: 580, height: 480)
        let lower = CGRect(x: 500, y: 500, width: 680, height: 700)
        let grid = [top, bottom, upper, lower]
        for y: CGFloat in [250, 495, 750] {
            let seam = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 495, y: y), in: grid, on: display)).seam
            XCTAssertEqual(seam.frames, grid)
            let moved = seam.moved(by: -100)
            XCTAssertEqual(moved.frames.map(\.width), [380, 380, 590, 680])
            XCTAssertEqual(moved.frames.map(\.minX), [10, 10, 400, 400])
        }
        let row = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 750, y: 495), in: grid, on: display)).seam
        XCTAssertEqual(row.handle.midX, 750)
        XCTAssertEqual(row.moved(by: -150).frames.map(\.maxY), [340, 340, 990, 1050])
        let point = CGPoint(x: 495, y: 250)
        let incomplete = try XCTUnwrap(SplitSeam.locate(at: point, in: [top, bottom, upper], on: display))
        XCTAssertEqual(incomplete.indices, [0, 2])
        let third = CGRect(x: 10, y: 10, width: 220, height: 480)
        let middle = CGRect(x: 240, y: 10, width: 250, height: 480)
        let pair = try XCTUnwrap(SplitSeam.locate(at: point, in: [third, middle, upper], on: display))
        XCTAssertEqual(pair.indices, [1, 2])
        let above = CGRect(x: 10, y: -90, width: 480, height: 580)
        let horizontal = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 250, y: 495), in: [above, bottom], on: display))
        XCTAssertEqual(horizontal.seam.moved(by: 80).first, above.offsetBy(dx: 0, dy: 80))
        XCTAssertEqual(horizontal.seam.moved(by: 80).second.height, bottom.height - 80)
    }

    @MainActor
    func testNativeTitleBarHintKeepsNeighborsAndUpdatesOnlyTheVerifiedWindow() throws {
        let start = CGRect(x: 1100, y: 25, width: 500, height: 700)
        let neighbor = CGRect(x: 100, y: 100, width: 500, height: 700)
        let stack: [WindowSwap.Surface] = [(second, neighbor), (origin, start)]
        let hint = try XCTUnwrap(NativeHintSnapshot(source: origin, in: stack))
        let paired = CGRect(x: 610, y: 100, width: 500, height: 700)
        for frame in [start, paired, start, paired] {
            let windows = hint.updating(frame)
            XCTAssertEqual(windows.map(\.frame), [neighbor, frame])
            let split = VisibleSplit.live(for: 1, windows: windows, screen: main, options: Preferences())
            XCTAssertEqual(split?.region.midX, frame == paired ? 605 : nil)
        }
        XCTAssertTrue(hint.updating(nil).isEmpty)
        XCTAssertEqual(stack[1].frame, start)
        let wrongOwner = WindowTarget(pid: origin.pid + 1, number: origin.number)
        XCTAssertNil(NativeHintSnapshot(source: wrongOwner, in: stack))
    }

    func testOutsideEdgeHintFollowsTheFrontWindowWithoutReadingTheDesktop() throws {
        let left = CGRect(x: 30, y: 40, width: 470, height: 680)
        let right = CGRect(x: 510, y: 40, width: 640, height: 680)
        let background = CGRect(x: 10, y: 34, width: 1520, height: 960)
        let press = CGPoint(x: 507, y: 320)
        let hint = try XCTUnwrap(NativeHintSnapshot(
            press: press, in: [(origin, right), (second, left), (third, background)]))
        XCTAssertEqual(hint.source.target, origin)
        XCTAssertFalse(hint.changed(third, frame: background))
        XCTAssertFalse(hint.changed(origin, frame: nil))
        XCTAssertFalse(hint.changed(origin, frame: right))
        let apart = hint.preview(from: press, to: CGPoint(x: 615, y: 325))
        XCTAssertTrue(hint.changed(origin, frame: apart[0].frame))
        XCTAssertEqual(apart[0].frame, CGRect(x: 618, y: 40, width: 532, height: 680))
        XCTAssertEqual(apart[1].frame, left)
        XCTAssertEqual(hint.preview(from: press, to: press)[0].frame, right)
        let title = CGPoint(x: 790, y: 55)
        XCTAssertEqual(hint.preview(from: title, to: CGPoint(x: 800, y: 100))[0].frame,
                       right.offsetBy(dx: 10, dy: 45))
    }

    @MainActor
    func testNativeResizeHintUsesTranslatedEdgeAndFrozenNeighbor() throws {
        let start = CGRect(x: 100, y: 100, width: 470, height: 700)
        let neighbor = CGRect(x: 610, y: 100, width: 500, height: 700)
        for press in [CGPoint(x: 520, y: 450), CGPoint(x: 520, y: 730)] {
            let mapping = try XCTUnwrap(NativeResize(
                target: .from(point: press, frame: start), frame: start, press: press, displays: [main]))
            var stack: [WindowSwap.Surface] = [(origin, start), (second, neighbor)]
            for delta in [30, 0] {
                let edge = mapping.translate(CGPoint(x: press.x + CGFloat(delta), y: press.y))
                stack[0].frame = mapping.previewFrame(start, edge: edge)
                let split = VisibleSplit.live(for: 0, windows: stack, screen: main, options: Preferences())
                XCTAssertEqual(split?.region.midX, delta == 30 ? 605 : nil)
                XCTAssertEqual(stack[1].frame, neighbor)
            }
        }
    }

    func testDuplicateCaptionsUseOrdinalsAfterAddingApplicationName() {
        let raw = [origin: "文档", second: "编辑器 · 文档"]
        XCTAssertTrue(CandidateLabels.distinct(raw, app: "编辑器", total: 2).isEmpty)
        let multiple = [origin: "2", second: "日记"]
        XCTAssertEqual(CandidateLabels.distinct(multiple, app: "编辑器", total: 2), [second: "编辑器 · 日记"])
        XCTAssertTrue(CandidateLabels.distinct([origin: "编辑器", second: ""], app: "编辑器", total: 2).isEmpty)
        XCTAssertEqual(
            CandidateLabels.distinct([origin: "编辑器 2", second: "首页"], app: "编辑器", total: 2),
            [origin: "编辑器 2", second: "编辑器 · 首页"])
    }

    @MainActor
    func testSwapThroughVerifiedFixedHelperInEitherDirection() throws {
        let helper = WindowTarget(pid: 1570, number: 129)
        let standard = WindowTarget(pid: 1570, number: 115)
        let chat = WindowTarget(pid: 2346, number: 253)
        let left = CGRect(x: 10, y: 40, width: 950, height: 1390)
        let right = CGRect(x: 976, y: 43, width: 1567, height: 1390)
        let area = CGRect(x: 0, y: 30, width: 2560, height: 1410)
        let stack: [WindowSwap.Surface] = [(helper, left), (standard, left), (chat, right)]
        var swap = WindowSwap(source: stack[2], down: CGPoint(x: 1500, y: 55), area: area, windows: stack)
        let box = try XCTUnwrap(swap.invitations.first)
        XCTAssertEqual(swap.behind[helper], standard)
        XCTAssertNil(swap.accepted(box, replies: [helper: false]))
        let actual = try XCTUnwrap(swap.accepted(box, replies: [helper: false, standard: true]))
        XCTAssertEqual(actual.item.target, standard)
        let hit = try XCTUnwrap(swap.destination(at: left.center))
        XCTAssertEqual(hit.target, standard)
        let moved = right.offsetBy(dx: -1000, dy: 25)
        func release(_ windows: [WindowSwap.Surface], floating: [CGRect] = []) -> CGRect? {
            swap.releasedSource(for: hit, at: left.center, zone: box.zone, live: (windows, floating, [:]))
        }
        let live: [WindowSwap.Surface] = [(chat, moved), (helper, left), (standard, left)]
        XCTAssertEqual(release(live), moved)
        XCTAssertNil(release(live, floating: [left.swapZone]))
        XCTAssertNil(release([(chat, moved), (standard, left)]))
        XCTAssertNil(release([(chat, moved), (helper, left.offsetBy(dx: 1, dy: 0)), (standard, left)]))
        XCTAssertNil(release([(chat, moved), (helper, left), (origin, left), (standard, left)]))
        XCTAssertNil(release([(origin, left)] + live))
        XCTAssertNil(release([(chat, moved), (WindowTarget(pid: 1570, number: 130), left), (standard, left)]))

        var reverse = WindowSwap(source: stack[1], down: left.center, area: area, windows: stack, sourceHelper: helper)
        let destination = try XCTUnwrap(reverse.destination(at: right.center))
        let over = left.offsetBy(dx: 1200, dy: 0)
        XCTAssertEqual(reverse.releasedSource(for: destination, at: right.center, zone: right.swapZone,
            live: ([(helper, over), (standard, over), (chat, right)], [], [:])), over)
        XCTAssertNil(reverse.releasedSource(for: destination, at: right.center, zone: right.swapZone,
            live: ([(helper, left), (standard, over), (chat, right)], [], [:])))

        let down = CGPoint(x: right.midX - 45, y: right.midY)
        XCTAssertTrue(right.swapZone.swapContains(down))
        var covered = WindowSwap(source: (chat, over), down: down, area: area,
            windows: [(chat, over), (helper, right), (standard, right)])
        let hidden = try XCTUnwrap(covered.invitations.first)
        _ = covered.accepted(hidden, replies: [helper: false, standard: true])
        XCTAssertNil(covered.destination(at: right.center))
        XCTAssertEqual(covered.reveal(afterMovingSourceTo: left).first?.item.target, standard)
        XCTAssertNil(covered.destination(at: right.center), "A press inside the badge must leave it first")
        XCTAssertNil(covered.destination(at: left.center))
        XCTAssertEqual(covered.destination(at: right.center)?.target, standard)
    }

    @MainActor
    func testSwapBothDirectionsAtRecordedPointsWithoutTiling() throws {
        let chat = CGRect(x: 650, y: 1444, width: 1673, height: 1043)
        let finder = CGRect(x: 0, y: 30, width: 2124, height: 1347)
        let browser = CGRect(x: 2141, y: 42, width: 1183, height: 1347)
        let stack: [WindowSwap.Surface] = [(origin, chat), (second, finder), (third, browser)]
        for item in stack.dropFirst() {
            var drag = WindowSwap(source: item, down: item.frame.center, area: main, windows: stack,
                                  otherAreas: [builtIn])
            let badge = try XCTUnwrap(drag.invitations.first { $0.item.target == origin })
            XCTAssertEqual(badge.zone.width, 127.68, accuracy: 0.001)
            XCTAssertEqual(badge.zone.height, 50.4, accuracy: 0.001)
            // The smaller capsule excludes these former edge hits.
            for point in [CGPoint(x: 1558, y: 1946), CGPoint(x: 1495, y: 1992), CGPoint(x: 1558, y: 1966)] {
                XCTAssertNil(drag.destination(at: point))
            }
            for point in [CGPoint(x: 1546, y: 1966), CGPoint(x: 1541, y: 1946), chat.center] {
                let hit = try XCTUnwrap(drag.destination(at: point))
                XCTAssertEqual(hit.frame, chat)
                XCTAssertTrue(drag.stillFits(hit, in: [builtIn, main]))
                XCTAssertFalse(drag.stillFits(hit, in: [main]))
                XCTAssertNil(drag.destination(at: CGPoint(x: badge.zone.maxX + 1, y: point.y)))
            }
            var reverse = WindowSwap(source: stack[0], down: chat.center, area: builtIn, windows: stack,
                                     otherAreas: [main])
            XCTAssertEqual(reverse.destination(at: item.frame.center)?.frame, item.frame)
        }
    }

    @MainActor
    func testSwapWaitsForFullExposureOncePerTarget() {
        let left = CGRect(x: 10, y: 40, width: 1653, height: 1347)
        let right = left.offsetBy(dx: 1663, dy: 0)
        var swap = WindowSwap(source: (origin, main), down: CGPoint(x: 200, y: 50), area: main,
                              windows: [(origin, main), (second, left), (third, right)])
        XCTAssertNil(swap.destination(at: left.center))
        XCTAssertTrue(swap.reveal(afterMovingSourceTo: main.offsetBy(dx: 0, dy: 700)).isEmpty)
        XCTAssertEqual(swap.reveal(afterMovingSourceTo: main.offsetBy(dx: 1100, dy: 0)).first?.item.target, second)
        XCTAssertEqual(swap.destination(at: left.center)?.target, second)
        XCTAssertNil(swap.destination(at: right.center))
        XCTAssertEqual(swap.reveal(afterMovingSourceTo: main.offsetBy(dx: 0, dy: 780)).count, 1)
        XCTAssertTrue(swap.reveal(afterMovingSourceTo: main).isEmpty)
        XCTAssertEqual(swap.destination(at: right.center)?.target, third)
    }

    @MainActor
    func testSwapDisarmsUnderPressAndRearmsOnlyAfterExit() {
        let a = CGRect(x: 90, y: 200, width: 720, height: 480)
        let b = a.offsetBy(dx: 110, dy: 35)
        func begin(_ point: CGPoint) -> WindowSwap {
            WindowSwap(source: (origin, a), down: point, area: main, windows: [(origin, a), (second, b)])
        }
        var drag = begin(b.center)
        XCTAssertNil(drag.destination(at: CGPoint(x: b.midX + 60, y: b.midY)))
        XCTAssertNil(drag.destination(at: a.center))
        XCTAssertNil(drag.destination(at: b.center))
        XCTAssertTrue(drag.reveal(afterMovingSourceTo: a).isEmpty)
        XCTAssertEqual(drag.reveal(afterMovingSourceTo: a.offsetBy(dx: 900, dy: 0)).count, 1)
        XCTAssertEqual(drag.destination(at: b.center)?.target, second)
        var nudge = begin(CGPoint(x: b.swapZone.minX - 1, y: b.midY))
        XCTAssertNil(nudge.destination(at: CGPoint(x: b.swapZone.minX + 3, y: b.midY)))
        _ = nudge.reveal(afterMovingSourceTo: a.offsetBy(dx: 900, dy: 0))
        XCTAssertEqual(nudge.destination(at: b.center)?.frame, b)
        XCTAssertNil(nudge.destination(at: a.center))
    }

    @MainActor
    func testSwapExposedBadgeUsesCompleteFramesAndIgnoresOtherSpaceTail() throws {
        let source = CGRect(x: -50, y: 120, width: 520, height: 510)
        let peer = CGRect(x: 1500, y: 1400, width: 325, height: 170)
        let cover = CGRect(x: 1250, y: 103, width: 840, height: 1370)
        let stack: [WindowSwap.Surface] = [(origin, source), (third, cover), (second, peer)]
        func drag(clipped: [WindowTarget: CGRect] = [:], floating: [CGRect] = []) -> WindowSwap {
            WindowSwap(source: (origin, source), down: source.center, area: main, windows: stack,
                       otherAreas: [builtIn], floating: floating, clipped: clipped, excluded: { $0 == self.third.pid })
        }
        let clipped = [third: cover.intersection(main)]
        var allowed = drag(clipped: clipped)
        XCTAssertEqual(allowed.destination(at: peer.center)?.frame, peer)
        XCTAssertTrue(drag().invitations.isEmpty)
        XCTAssertTrue(drag(clipped: clipped, floating: [peer.swapZone]).invitations.isEmpty)
        XCTAssertEqual(Placement.swapSource(origin, hit: stack[2], at: peer.center, in: stack, clipped: clipped), source)
        XCTAssertNil(Placement.swapSource(origin, hit: stack[2], at: peer.center, in: stack))
        let overhang = CGRect(x: 1557, y: 103, width: 1770, height: 1348)
        var reverse = WindowSwap(source: (second, peer), down: peer.center, area: builtIn,
                                 windows: [(origin, overhang)], otherAreas: [main])
        XCTAssertEqual(reverse.destination(at: overhang.center)?.frame, overhang)
        let distant = CGRect(x: 1850, y: 200, width: 520, height: 510)
        var detached = WindowSwap(source: (origin, source), down: source.center, area: main, windows: [(second, distant)])
        XCTAssertEqual(detached.destination(at: distant.center)?.frame, distant)
        let small = CGRect(x: 1000, y: 250, width: 108, height: 80)
        XCTAssertTrue(small.contains(small.swapZone))
        XCTAssertLessThan(small.swapZone.width, 166)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 40, height: 15).swapZone.isNull)
    }

    func testStageStripRespectsDisplayEdgesAndExistingInsets() {
        let display = CGRect(x: -1600, y: -100, width: 1600, height: 1000)
        let visible = CGRect(x: -1600, y: -70, width: 1600, height: 900)
        for right in [false, true] {
            let area = Preferences.reservingStageStrip(in: visible, display: display, onRight: right)
            XCTAssertEqual(area, CGRect(x: right ? -1600 : -1424, y: -70, width: 1424, height: 900))
            XCTAssertEqual(Preferences.reservingStageStrip(in: area, display: display, onRight: right), area)
            let leftTile = Tile.left.frame(area)
            let rightTile = Tile.right.frame(area)
            XCTAssertEqual(leftTile.union(rightTile), Tile.full.frame(area))
            XCTAssertEqual(rightTile.minX - leftTile.maxX, 10)
        }
    }

    func testAlternateGapsPreserveEveryTileAndSeam() {
        for display in [main, builtIn, CGRect(x: -1512, y: -900, width: 1512, height: 860)] {
            for value in stride(from: 4, through: 24, by: 2) {
                let gap = CGFloat(value)
                for group in Island.layouts + [[.top, .bottom], [.first, .middle, .last]] {
                    let frames = group.map { $0.frame(display, gap: gap) }
                    for a in frames {
                        XCTAssertTrue(display.contains(a))
                        for b in frames where a != b {
                            XCTAssertFalse(a.intersects(b))
                        }
                    }
                    let first = frames[0]
                    if group == [.full] {
                        XCTAssertEqual(first, display.insetBy(dx: gap, dy: gap))
                        continue
                    }
                    let p =
                        group == [.top, .bottom]
                        ? CGPoint(x: first.midX, y: first.maxY + gap / 2)
                        : CGPoint(x: first.maxX + gap / 2, y: first.midY)
                    guard let split = SplitSeam.locate(at: p, in: frames, on: display, spacing: gap) else {
                        return XCTFail("missing seam, \(gap), \(group)")
                    }
                    XCTAssertEqual(split.indices.count, group == [.first, .middle, .last] ? 2 : group.count)
                    XCTAssertEqual(split.seam.moved(by: 57).gap, split.seam.gap)
                }
            }
        }
    }

    @MainActor
    func testGripFollowsThePointerAndStaysAtTheGrabbedPosition() throws {
        let tile = CGRect(x: 40, y: 60, width: 1000, height: 1000)
        for neighbor in [tile.offsetBy(dx: 1010, dy: 0), tile.offsetBy(dx: 0, dy: 1010)] {
            let seam = try XCTUnwrap(SplitSeam(tile, neighbor))
            let gap = seam.strip
            let split = VisibleSplit(seam: seam, targets: [origin, second], region: gap)
            func point(_ offset: CGFloat) -> CGPoint {
                seam.vertical
                    ? CGPoint(x: gap.midX, y: gap.minY + offset)
                    : CGPoint(x: gap.minX + offset, y: gap.midY)
            }
            for offset: CGFloat in [299, 701] {
                XCTAssertNil(split.hoverHandle(at: point(offset)))
                XCTAssertFalse(split.hoverFrame.contains(point(offset)))
            }
            for (offset, expected): (CGFloat, CGFloat) in [
                (300, 380), (340, 380), (380, 380), (435, 435), (620, 620), (660, 620), (700, 620),
            ] {
                let handle = try XCTUnwrap(split.hoverHandle(at: point(offset)))
                XCTAssertEqual(handle.center, point(expected))
                let track = seam.dragTrack(for: handle)
                XCTAssertEqual(track.center, point(expected))
                XCTAssertEqual(seam.moved(by: 130).dragTrack(for: handle), track)
            }
        }
    }

    @MainActor
    func testGripUsesOnlyTheExposedSegmentAndFitsShortGaps() throws {
        let left = CGRect(x: 40, y: 60, width: 870, height: 1060)
        let right = CGRect(x: 927, y: 68, width: 900, height: 1040)
        let seam = try XCTUnwrap(SplitSeam(left, right))
        let obstacle = CGRect(x: 880, y: 330, width: 180, height: 120)
        let point = CGPoint(x: 917, y: 150)
        let clipped = try XCTUnwrap(seam.exposedStrip(at: point, covers: [obstacle]))
        XCTAssertEqual(clipped.maxY, 330)
        let split = VisibleSplit(seam: seam, targets: [origin, second], region: clipped)
        XCTAssertEqual(try XCTUnwrap(split.hoverHandle(at: point)).midY, 167.56, accuracy: 0.001)
        XCTAssertNil(split.hoverHandle(at: CGPoint(x: 917, y: 300)))
        XCTAssertNil(seam.exposedStrip(at: CGPoint(x: 920, y: 380), covers: [obstacle]))
        XCTAssertEqual(seam.exposedStrip(at: CGPoint(x: 917, y: 1107), covers: [obstacle])?.minY, 450)

        let near = CGPoint(x: 917, y: 84)
        let short = try XCTUnwrap(seam.exposedStrip(at: near, covers: [obstacle.offsetBy(dx: 0, dy: -212)]))
        let small = VisibleSplit(seam: seam, targets: [origin, second], region: short)
        let handle = try XCTUnwrap(small.hoverHandle(at: near))
        XCTAssertEqual(handle.minY, short.minY)
        XCTAssertEqual(handle.maxY, short.maxY)
    }

    func testManualSeamPreservesGapAndOffsetsUnlessHandleIsCovered() throws {
        let left = CGRect(x: 100, y: 80, width: 1400, height: 1200)
        let right = CGRect(x: 1517, y: 87, width: 1650, height: 1186)
        let hover = CGPoint(x: 1508, y: 350)
        for spacing: CGFloat in [4, 10] {
            let split = try XCTUnwrap(
                SplitSeam.locate(at: hover, in: [right, left], on: main, spacing: spacing))
            XCTAssertEqual(split.indices, [1, 0])
            let moved = split.seam.moved(by: 80)
            XCTAssertEqual(moved.first, CGRect(x: 100, y: 80, width: 1480, height: 1200))
            XCTAssertEqual(moved.second, CGRect(x: 1597, y: 87, width: 1570, height: 1186))
        }

        let top = CGRect(x: 110, y: 50, width: 1210, height: 500)
        let bottom = CGRect(x: 90, y: 572, width: 1180, height: 510)
        let row = try XCTUnwrap(SplitSeam.locate(at: CGPoint(x: 600, y: 571), in: [top, bottom], on: main))
        XCTAssertEqual(row.seam.strip, CGRect(x: 110, y: 550, width: 1160, height: 22))
        XCTAssertEqual(row.seam.moved(by: -60).gap, 22)

        // The pointer is in the open gap, but a foreground window hides the grip.
        let cover = CGRect(x: 1400, y: 600, width: 220, height: 160)
        XCTAssertNil(SplitSeam.locate(at: hover, in: [cover, right, left], on: main))
    }

    func testNearbyPickerDoesNotSelectUntilPointerEntersCell() {
        for area in [main, builtIn, CGRect(x: -510, y: 200, width: 510, height: 620)] {
            for p in [
                area.center, CGPoint(x: area.minX + 5, y: area.minY + 6),
                CGPoint(x: area.maxX - 8, y: area.maxY - 15),
            ] {
                let island = Island.near(p, in: area)
                XCTAssertTrue(area.insetBy(dx: -0.01, dy: -0.01).contains(island.frame))
                XCTAssertNil(island.index(at: p))
                for (i, cell) in island.cells.enumerated() {
                    var hover = Hover()
                    let point = CGPoint(
                        x: island.frame.minX + cell.rect.midX * island.scale,
                        y: island.frame.minY + cell.rect.midY * island.scale)
                    hover.update(point, island)
                    XCTAssertEqual(hover.index, i)
                    XCTAssertEqual(hover.tile, cell.tile)
                    XCTAssertEqual(hover.remaining, cell.layout.filter { $0 != cell.tile })
                    XCTAssertFalse(hover.allowsSwap)
                }
            }
        }
    }

    func testEdgePickerAndSwapCanBeSwitchedIndependently() {
        var hover = Hover()
        let model = Island(screen: main)
        hover.update(CGPoint(x: 13, y: 470), model, threshold: 8)
        XCTAssertNil(hover.tile)
        hover.update(CGPoint(x: 13, y: 470), model, threshold: 24)
        XCTAssertEqual(hover.tile, .left)
        XCTAssertTrue(hover.remaining.isEmpty)
        hover.update(CGPoint(x: 10, y: 470), model, edge: false)
        XCTAssertNil(hover.tile)
        hover.update(CGPoint(x: main.midX, y: main.minY + 9), model)
        XCTAssertFalse(hover.expanded)
        XCTAssertEqual(hover.tile, .full)
        hover.update(main.center, model, edge: false)
        XCTAssertTrue(hover.allowsSwap)
        XCTAssertFalse(hover.expanded)
    }

    func testGridAlwaysMatchesLookupWithCustomCenter() {
        for c: CGFloat in [0.15, 0.20, 0.25, 0.35, 0.5] {
            for x in stride(from: 0, to: Int(builtIn.width), by: 61) {
                for y in stride(from: 0, to: Int(builtIn.height), by: 47) {
                    let p = CGPoint(x: builtIn.minX + CGFloat(x), y: builtIn.minY + CGFloat(y))
                    let target = ResizeTarget.from(point: p, frame: builtIn, center: c)
                    let zone = target.region(in: builtIn, center: c)
                    XCTAssertTrue(zone.contains(p))
                }
            }
        }
    }

    func testReanchorKeepsRealPointAcrossResize() {
        let slot = Tile.left.frame(builtIn)
        let p = slot.center
        let restored = slot.restored(size: CGSize(width: 700, height: 500), press: p, location: p, titleBar: false)
        XCTAssertEqual(restored.midX, p.x, accuracy: 0.5)
        XCTAssertEqual(restored.midY, p.y, accuracy: 0.5)
        let bar = CGPoint(x: p.x, y: slot.minY + 12)
        let moved = slot.restored(size: restored.size, press: bar, location: p, titleBar: true)
        XCTAssertEqual(moved.minY, p.y - 12, accuracy: 0.5)
    }

    func testMovingToAnotherScreenRespectsTileAndBounds() {
        for tile in Tile.allCases {
            XCTAssertEqual(tile.frame(main).transferred(from: main, to: builtIn, gap: 10), tile.frame(builtIn))
        }
        for frame in [main, main.offsetBy(dx: -3200, dy: 0), main.insetBy(dx: 1080, dy: 266)] {
            XCTAssertTrue(builtIn.contains(frame.transferred(from: main, to: builtIn, gap: 10)))
        }
    }

    func testUndoCompanionGroupAndPreserveOriginalAfterSeam() {
        var ledger = LayoutHistory()
        let a = CGRect(x: 680, y: 300, width: 500, height: 640)
        let b = a.offsetBy(dx: 230, dy: 50)
        let left = Tile.left.frame(main)
        let right = Tile.right.frame(main)
        ledger.record(origin, before: a, after: left, token: 5, title: "分屏")
        ledger.record(second, before: b, after: right, token: 5, title: "分屏")
        XCTAssertEqual(ledger.steps.count, 1)
        XCTAssertEqual(ledger.last?.changes.count, 2)
        let seam = SplitSeam(left, right)!.moved(by: 121)
        ledger.record(origin, before: left, after: seam.first, token: 6, title: "联动")
        ledger.record(second, before: right, after: seam.second, token: 6, title: "联动")
        XCTAssertEqual(ledger.saved(for: origin, at: seam.first)?.original, a)
        XCTAssertNil(ledger.saved(for: origin, at: left))
        ledger.pop(restored: true)
        XCTAssertEqual(ledger.saved(for: origin, at: left)?.original, a)
        ledger.pop(restored: true)
        XCTAssertEqual(ledger.slots, [:])
    }

    func testHistoryBoundedAndDoesNotTrackOtherOwnerWithReusedID() {
        var ledger = LayoutHistory()
        for i in 1...160 {
            ledger.record(
                WindowTarget(pid: Int32(i), number: 1), before: main, after: builtIn, token: i, title: "x")
        }
        XCTAssertEqual(ledger.steps.count, 20)
        XCTAssertLessThanOrEqual(ledger.slots.count, 128)
        XCTAssertNil(ledger.saved(for: WindowTarget(pid: 999, number: 1), at: builtIn))
        ledger.pop(restored: false)
        XCTAssertEqual(ledger.steps.count, 19)
    }

    func testRecoveryRequiresBothCommandStatesToClear() {
        for session in [CGEventFlags(), .maskCommand] {
            for hardware in [CGEventFlags(), .maskCommand] {
                let flags = SwitchGesture.recoveredFlags(session: session, hardware: hardware)
                XCTAssertEqual(
                    flags.contains(.maskCommand), session.contains(.maskCommand) || hardware.contains(.maskCommand))
            }
        }
        XCTAssertEqual(
            SwitchGesture.recoveredFlags(session: .maskShift, hardware: [.maskControl, .maskCommand]),
            [.maskShift, .maskCommand])
    }

    func testDisablingSwitchingLeavesSystemOverviewUntouched() throws {
        let suite = "local.windowisle.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var saved: [String: Any] = [
            "commandTab": false, "originGlow": false, "blueSelection": false, "arrowPair": false,
            "appIcons": false, "closeControls": false, "quitShortcut": false,
        ]
        defaults.set(saved, forKey: Settings.key)
        XCTAssertFalse(Preferences.load(defaults).hasOverview)
        saved["depthStrength"] = 1.0
        defaults.set(saved, forKey: Settings.key)
        let depthOnly = Preferences.load(defaults)
        XCTAssertFalse(depthOnly.hasOverview)
        XCTAssertEqual(depthOnly.depthStrength, 1)
        XCTAssertTrue(depthOnly.smartFocus)
    }

    func testSystemOverviewNavigationRequiresExplicitConfirmation() {
        var gesture = SwitchGesture(at: 1, delay: 0, reverse: false, external: true)
        func input(_ code: UInt16, _ flags: CGEventFlags = []) -> SwitchGesture.Input? {
            gesture.input(code, flags: flags, reverseKey: Preferences().reverseKeyCode)
        }
        XCTAssertEqual(input(48), .navigate(reverse: false))
        XCTAssertEqual(input(48, .maskShift), .navigate(reverse: true))
        XCTAssertNil(input(123, [.maskNumericPad, .maskSecondaryFn]))
        XCTAssertFalse(gesture.releaseCommand([], at: 2))
        XCTAssertFalse(gesture.released)
        XCTAssertEqual(input(36), .confirm)
        XCTAssertEqual(input(76, .maskNumericPad), .confirm)
        XCTAssertNil(input(123, .maskControl))
        XCTAssertNil(input(48, .maskAlternate))
        XCTAssertNil(input(36, .maskCommand))
        gesture.cancel()
        XCTAssertNil(input(36))
    }

    func testCommandOverviewStillRequiresCommand() {
        var gesture = SwitchGesture(at: 1, delay: 0.18, reverse: false)
        XCTAssertNil(gesture.input(48, flags: [], reverseKey: 50))
        XCTAssertNil(gesture.input(36, flags: [], reverseKey: 50))
        XCTAssertNil(gesture.input(123, flags: .maskCommand, reverseKey: 50))
        XCTAssertFalse(gesture.releaseCommand(.maskCommand, at: 2))
        XCTAssertTrue(gesture.releaseCommand([], at: 3))
        XCTAssertTrue(gesture.released)
    }

    func testHoldBoundaryAndDelayedReleaseProcessing() {
        var tap = SwitchGesture(at: 10, delay: 0.18, reverse: false)
        tap.release(at: 10.179)
        XCTAssertFalse(tap.isLong(12))
        var hold = SwitchGesture(at: 10, delay: 0.18, reverse: false)
        XCTAssertFalse(hold.isLong(10.179))
        XCTAssertTrue(hold.isLong(10.18))
        hold.release(at: 10.18)
        XCTAssertTrue(hold.isLong(14))
        hold.navigate(reverse: true)
        XCTAssertEqual(hold.offset, 0)
        XCTAssertTrue(SwitchGesture(at: 1, delay: 0, reverse: false).isLong(1))
    }

    func testNavigationReverseAndCancellation() {
        var hold = SwitchGesture(at: 1, delay: 0.18, reverse: true)
        XCTAssertEqual(hold.offset, 0)
        hold.navigate(reverse: true)
        XCTAssertEqual(SwitchGesture.index(base: 0, offset: hold.offset, count: 4), 3)
        hold.cancel()
        hold.navigate(reverse: false)
        XCTAssertEqual(hold.steps, -2)
        XCTAssertNil(SwitchGesture.index(base: 1, offset: -2, count: 0))
    }

    func testRecentWindowOrderHonorsIDAndDisplay() {
        var recent = WindowRecents()
        for item in [second, third, origin, second, origin] { recent.remember(item) }
        XCTAssertEqual(recent.history, [origin, second, third])
        XCTAssertEqual(recent.ordered([origin, third, second], excluding: origin), [second, third])
        XCTAssertEqual(recent.ordered([origin, third], excluding: origin), [third])
        for i in 1...130 { recent.remember(WindowTarget(pid: 123, number: UInt32(i))) }
        XCTAssertEqual(recent.history.count, 128)
    }

    func testShortcutsKeepSystemChords() {
        for code: UInt16 in [12, 13, 48, 49, 50, 53] {
            XCTAssertFalse(Shortcut(code: code, flags: .maskCommand).isAllowed)
        }
        XCTAssertFalse(Shortcut(code: 12, flags: []).isAllowed)
        XCTAssertTrue(Shortcut(code: 124, flags: [.maskControl, .maskAlternate]).isAllowed)
        XCTAssertTrue(SwitchGesture.accepts([.maskShift, .maskCommand]))
        XCTAssertFalse(SwitchGesture.accepts([.maskControl, .maskCommand]))
    }

    func testSettingsLoadMissingKeysAndClampOutOfRange() throws {
        let suite = "local.windowisle.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["edge": false, "gap": 55.0, "holdDelay": -1.0, "centerFraction": 0.82], forKey: Settings.key)
        let result = Preferences.load(defaults)
        XCTAssertEqual(result.depthStrength, 1)
        for (value, expected) in [(-1.0, 0.0), (0.4, 0.4), (2.0, 1.0)] {
            defaults.set(["depthStrength": value], forKey: Settings.key)
            XCTAssertEqual(Preferences.load(defaults).depthStrength, expected)
        }
        XCTAssertFalse(result.edge)
        XCTAssertFalse(result.originGlow)
        XCTAssertTrue(result.blueSelection)
        defaults.set(["originGlow": true], forKey: Settings.key)
        XCTAssertTrue(Preferences.load(defaults).originGlow)
        XCTAssertTrue(result.quickIsland)
        defaults.set(["island": false, "quickIsland": true], forKey: Settings.key)
        XCTAssertFalse(Preferences.load(defaults).quickIsland)
        XCTAssertEqual(result.gap, 24)
        XCTAssertEqual(result.holdDelay, 0.18)
        XCTAssertEqual(result.centerFraction, 0.50)
    }

    @MainActor
    func testMouseThresholdAndPureModifier() {
        XCTAssertFalse(DragGesture.moved(from: .zero, to: CGPoint(x: 2.99, y: 0)))
        XCTAssertTrue(DragGesture.moved(from: .zero, to: CGPoint(x: 3, y: 0)))
        XCTAssertTrue(Preferences().matchesDrag([.maskControl, .maskAlphaShift]))
        XCTAssertFalse(Preferences().matchesDrag([.maskControl, .maskAlternate]))
        XCTAssertFalse(Preferences().matchesDrag([]))
    }

    func testSelectableDragChordsAndOptionBypass() {
        var options = Preferences()
        XCTAssertTrue(options.bypassesTiling([.maskAlternate, .maskControl]))
        for bits in 0..<16 {
            let keys = Set(DragModifier.allCases.enumerated().compactMap { i, key in
                bits & (1 << i) == 0 ? nil : key
            })
            options.dragModifiers = keys
            XCTAssertEqual(options.matchesDrag(options.dragFlags), !keys.isEmpty)
            XCTAssertFalse(options.matchesDrag(options.dragFlags.union(.maskShift)))
            XCTAssertEqual(options.bypassesTiling(.maskAlternate), !keys.contains(.option))
        }
        options.dragModifiers = [.option, .control]
        XCTAssertEqual(options.dragModifierSymbols, "⌃⌥")
        XCTAssertTrue(options.matchesDrag([.maskControl, .maskAlternate]))
        XCTAssertFalse(options.matchesDrag(.maskControl))
        XCTAssertFalse(options.matchesDrag(.maskAlternate))
        XCTAssertFalse(options.bypassesTiling([.maskControl, .maskAlternate]))
        XCTAssertFalse(SwitchGesture.accepts([.maskCommand, .maskSecondaryFn]))
    }

    func testRetiredOptionsAndHiddenShortcutsAreInertOnUpgrade() throws {
        let suite = "local.windowisle.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcut = Shortcut(code: 124, flags: [.maskControl, .maskAlternate])
        let shortcutObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(shortcut))
        defaults.set([
            "dragModifiers": ["unknown"], "controlDrag": false, "controlSnap": false, "swap": false,
            "restoreOnDrag": false, "thumbnails": false, "autoFill": false, "sensitivity": 24, "closeControls": false,
            "reverseKeyCode": 11, "holdDelay": 0.5, "hotkeys": ["left": shortcutObject],
            "ignored": ["org.example"]
        ] as [String: Any], forKey: Settings.key)
        let prefs = Preferences.load(defaults)
        XCTAssertEqual(prefs.dragModifiers, [.control])
        XCTAssertEqual(prefs.islandMode, .automatic)
        XCTAssertTrue(prefs.canSnapFromCenter && prefs.swap && prefs.restoreOnDrag && prefs.usesThumbnails)
        XCTAssertEqual(prefs.holdDelay, 0.18)
        XCTAssertEqual(prefs.reverseKeyCode, 50)
        XCTAssertEqual(prefs.ignored, ["org.example"])
        XCTAssertFalse(prefs.closeControls || prefs.closeShortcut)
        XCTAssertEqual(prefs.hotkeys["left"], shortcut)
        XCTAssertTrue(prefs.activeHotkeys.isEmpty)
        defaults.set(["dragModifiers": ["fn", "command"], "closeControls": false, "closeShortcut": true] as [String: Any],
                     forKey: Settings.key)
        let changed = Preferences.load(defaults)
        XCTAssertTrue(changed.matchesDrag([.maskSecondaryFn, .maskCommand]))
        XCTAssertFalse(changed.closeControls)
        XCTAssertTrue(changed.closeShortcut)
    }

    func testFailedCompanionRetractsOnlyItsOwnHistory() {
        var h = LayoutHistory()
        h.record(origin, before: main, after: Tile.left.frame(main), token: 4, title: "A")
        h.record(second, before: builtIn, after: Tile.right.frame(main), token: 4, title: "B")
        h.retract(second, token: 4)
        XCTAssertEqual(h.last?.changes.map(\.target), [origin])
        XCTAssertNil(h.slots[second])
    }
}
