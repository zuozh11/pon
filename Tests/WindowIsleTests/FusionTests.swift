import XCTest

@testable import WindowIsle

final class FusionTests: XCTestCase {
    let main = CGRect(x: 0, y: 30, width: 3337, height: 1367)
    let builtIn = CGRect(x: 640, y: 1434, width: 1693, height: 1063)
    let origin = WindowTarget(pid: 111, number: 23)
    let second = WindowTarget(pid: 111, number: 24)
    let third = WindowTarget(pid: 333, number: 25)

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

    func testNearbySpaceDoesNotSelectUntilPointerEntersCell() {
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
        let model = Island(screen: main, notch: false)
        hover.update(CGPoint(x: 13, y: 470), model, threshold: 8)
        XCTAssertNil(hover.tile)
        hover.update(CGPoint(x: 13, y: 470), model, threshold: 24)
        XCTAssertEqual(hover.tile, .left)
        XCTAssertTrue(hover.remaining.isEmpty)
        hover.update(CGPoint(x: 10, y: 470), model, edge: false)
        XCTAssertNil(hover.tile)
        hover.update(CGPoint(x: main.midX, y: main.minY + 9), model, picker: false)
        XCTAssertFalse(hover.expanded)
        XCTAssertEqual(hover.tile, .full)
        hover.update(main.center, model, edge: false, picker: false)
        XCTAssertTrue(hover.allowsSwap)
        XCTAssertTrue(hover.hidden)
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

    func testSettingsLoadMissingKeysAndClampOutOfRange() throws {
        let suite = "local.windowisle.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["edge": false, "gap": 55.0, "holdDelay": -1.0, "centerFraction": 0.82], forKey: Settings.key)
        let result = Preferences.load(defaults)
        XCTAssertFalse(result.edge)
        XCTAssertTrue(result.island)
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
