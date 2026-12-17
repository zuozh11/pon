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

    func testManualSwapUsesSharedEdgeAndCentralThirtyPercent() {
        let a = CGRect(x: 80, y: 100, width: 720, height: 640)
        let b = CGRect(x: 818, y: 115, width: 1000, height: 600)
        XCTAssertTrue(a.canSwap(with: b, in: main))
        XCTAssertEqual(b.swapZone, CGRect(x: 1168, y: 325, width: 300, height: 180))
        XCTAssertFalse(a.canSwap(with: b.offsetBy(dx: -30, dy: 0), in: main))
        XCTAssertFalse(a.canSwap(with: b.offsetBy(dx: 10, dy: 0), in: main))
    }

    func testAlternateGapsPreserveEveryTileAndSeam() {
        for display in [main, builtIn, CGRect(x: -1512, y: -900, width: 1512, height: 860)] {
            for value in stride(from: 4, through: 24, by: 2) {
                let gap = CGFloat(value)
                for group in Island.layouts + [[.top, .bottom], [.first, .middle, .last]] {
                    let frames = group.map { $0.frame(display, gap: gap) }
                    for a in frames {
                        XCTAssertTrue(display.contains(a))
                        XCTAssertTrue(a.isSplitSlot(in: display, gap: gap))
                        for b in frames where a != b {
                            XCTAssertFalse(a.intersects(b))
                            XCTAssertTrue(a.canSwap(with: b, in: display, gap: gap))
                        }
                    }
                    let first = frames[0]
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
            for offset: CGFloat in [249, 751] {
                XCTAssertNil(split.hoverHandle(at: point(offset)))
                XCTAssertFalse(split.hoverFrame.contains(point(offset)))
            }
            for (offset, expected): (CGFloat, CGFloat) in [
                (250, 350), (300, 350), (350, 350), (435, 435), (650, 650), (700, 650), (750, 650),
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
        let point = CGPoint(x: 917, y: 145)
        let clipped = try XCTUnwrap(seam.exposedStrip(at: point, covers: [obstacle]))
        XCTAssertEqual(clipped.maxY, 330)
        let split = VisibleSplit(seam: seam, targets: [origin, second], region: clipped)
        XCTAssertEqual(try XCTUnwrap(split.hoverHandle(at: point)).midY, 159.7, accuracy: 0.001)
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

    func testNearbyShakeDoesNotSelectUntilPointerEntersCell() {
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

    func testDepthOnlyJoinsNativeOverviewWithoutRestoringOldNavigation() throws {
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
        XCTAssertTrue(depthOnly.hasOverview)
        XCTAssertTrue(depthOnly.overviewNavigation)
        XCTAssertFalse(depthOnly.overviewKeyNavigation)
    }

    func testSystemOverviewNavigationRequiresExplicitConfirmation() {
        var options = Preferences()
        options.commandTab = false
        options.closeControls = false
        options.appIcons = false
        XCTAssertTrue(options.overviewNavigation)
        var gesture = SwitchGesture(at: 1, delay: 0, reverse: false, external: true)
        func input(_ code: UInt16, _ flags: CGEventFlags = []) -> SwitchGesture.Input? {
            gesture.input(code, flags: flags, reverseKey: options.reverseKeyCode)
        }
        XCTAssertEqual(input(48), .navigate(reverse: false))
        XCTAssertEqual(input(48, .maskShift), .navigate(reverse: true))
        XCTAssertEqual(input(123, [.maskNumericPad, .maskSecondaryFn]), .pair(.left))
        gesture.pair(.left)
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
        XCTAssertEqual(gesture.input(123, flags: .maskCommand, reverseKey: 50), .pair(.left))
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

    func testNavigationReverseAndPreviewCancellation() {
        var hold = SwitchGesture(at: 1, delay: 0.18, reverse: true)
        XCTAssertEqual(hold.offset, 0)
        hold.navigate(reverse: true)
        XCTAssertEqual(SwitchGesture.index(base: 0, offset: hold.offset, count: 4), 3)
        hold.pair(.left)
        XCTAssertEqual(hold.pair, .left)
        hold.pair(.right)
        XCTAssertEqual(hold.pair, .right)
        hold.pair(.right)
        XCTAssertNil(hold.pair)
        hold.cancel()
        hold.pair(.left)
        hold.navigate(reverse: false)
        XCTAssertEqual(hold.steps, -2)
        XCTAssertNil(hold.pair)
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

    @MainActor
    func testPartnerHintOnlyOnceOnNewInstall() throws {
        let suite = "local.windowisle.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fresh = Settings(defaults: defaults)
        XCTAssertFalse(fresh.partnerHintDone)
        fresh.options.gap = 12
        let resumed = Settings(defaults: defaults)
        XCTAssertFalse(resumed.partnerHintDone)
        resumed.finishPartnerHint()
        XCTAssertTrue(Settings(defaults: defaults).partnerHintDone)

        defaults.removePersistentDomain(forName: suite)
        defaults.set(["edge": true], forKey: Settings.key)
        XCTAssertTrue(Settings(defaults: defaults).partnerHintDone)
        XCTAssertTrue(Settings(defaults: nil).partnerHintDone)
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
        XCTAssertEqual(result.holdDelay, 0)
        XCTAssertEqual(result.centerFraction, 0.50)
    }

    @MainActor
    func testMouseThresholdAndPureModifier() {
        XCTAssertFalse(DragGesture.moved(from: .zero, to: CGPoint(x: 2.99, y: 0)))
        XCTAssertTrue(DragGesture.moved(from: .zero, to: CGPoint(x: 3, y: 0)))
        XCTAssertTrue(DragGesture.controlOnly([.maskControl, .maskAlphaShift]))
        XCTAssertFalse(DragGesture.controlOnly([.maskControl, .maskAlternate]))
        XCTAssertFalse(DragGesture.controlOnly([]))
    }
    func testPartnerTabCycleKeepsOrderAndHonorsResizing() {
        var cycle = PartnerCycle()
        XCTAssertEqual(
            cycle.step(visible: [third, second, origin], recents: [second, third], reverse: false), second)
        XCTAssertEqual(cycle.step(visible: [origin, third, second], recents: [origin], reverse: false), third)
        XCTAssertEqual(cycle.step(visible: [second, origin, third], recents: [], reverse: true), second)
        XCTAssertEqual(cycle.step(visible: [origin], recents: [], reverse: false), origin)
        XCTAssertNil(cycle.step(visible: [], recents: [origin], reverse: false))
        for tile in Tile.allCases {
            if let other = tile.partner {
                XCTAssertFalse(tile.frame(main).intersects(other.frame(main)))
                XCTAssertEqual(other.partner, tile)
                XCTAssertEqual(tile.frame(main).union(other.frame(main)), Tile.full.frame(main))
            }
        }
    }

    func testArrowModifiersTolerateHardwareFunctionFlag() {
        XCTAssertEqual(SwitchGesture.arrow(123, flags: [.maskCommand, .maskSecondaryFn, .maskNumericPad]), .left)
        XCTAssertNil(SwitchGesture.arrow(124, flags: [.maskCommand, .maskControl]))
        XCTAssertNil(SwitchGesture.arrow(125, flags: []))
        XCTAssertFalse(SwitchGesture.accepts([.maskCommand, .maskSecondaryFn]))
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
