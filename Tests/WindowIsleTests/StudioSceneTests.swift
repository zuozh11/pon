import XCTest
@testable import Pull

final class StudioSceneTests: XCTestCase {
    func testGripPracticeKeepsTheActiveBandFixedWhenTheBarMoves() throws {
        let options = Preferences()
        var scene = StudioScene()
        scene.pair(at: 320, gap: options.spacing)
        let frame = scene.windows[0].frame
        func point(_ fraction: CGFloat) -> CGPoint {
            CGPoint(x: 320, y: frame.minY + fraction * frame.height)
        }
        scene.handle = try XCTUnwrap(scene.handlePosition(at: point(0.31)))
        XCTAssertEqual(try XCTUnwrap(scene.handle).y, point(0.38).y, accuracy: 0.001)
        XCTAssertNil(scene.handlePosition(at: point(0.29)))
        let upper = point(0.69)
        XCTAssertNil(StudioScene.Drag(pane: .snap, at: upper, scene: scene, options: options, time: 0)?.divider)
        scene.handle = try XCTUnwrap(scene.handlePosition(at: upper))
        let hit = try XCTUnwrap(scene.handle)
        var drag = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: hit, scene: scene, options: options, time: 0))
        drag.update(&scene, to: CGPoint(x: 345, y: frame.maxY), options: options, time: 0.1)
        XCTAssertEqual(try XCTUnwrap(scene.handle).y, point(0.62).y, accuracy: 0.001)
    }

    func testDragTakesOverAtDisplayedFrameAndKeepsTheChosenZoneAndSpacing() throws {
        var options = Preferences()
        options.centerFraction = 0.50
        var move = StudioScene.playback(.motion, at: 0.3, options: options)
        let original = try XCTUnwrap(move.windows.first?.frame)
        let press = CGPoint(x: original.minX + 5, y: original.midY)
        var resize = try XCTUnwrap(StudioScene.Drag(pane: .motion, at: press, scene: move, options: options, time: 0))
        resize.update(&move, to: CGPoint(x: press.x + 60, y: press.y), options: options, time: 0.1)
        XCTAssertEqual(move.windows[0].frame.maxX, original.maxX, accuracy: 0.001)
        XCTAssertEqual(move.windows[0].frame.width, original.width - 60, accuracy: 0.001)

        options.gap = 16
        var tile = StudioScene.playback(.snap, at: 1, options: options)
        XCTAssertNil(tile.preview)
        XCTAssertNil(tile.island)
        let handle = try XCTUnwrap(tile.handle)
        var drag = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: handle, scene: tile, options: options, time: 0))
        drag.update(&tile, to: CGPoint(x: handle.x - 100, y: handle.y), options: options, time: 0.1)
        let left = tile.windows[0].frame, right = tile.windows[1].frame
        XCTAssertEqual(right.minX - left.maxX, options.spacing)
        XCTAssertEqual(left.minX, options.spacing)
        XCTAssertEqual(StudioScene.screen.maxX - right.maxX, options.spacing)
        XCTAssertEqual(tile.handle?.x, handle.x - 100)
    }

    func testOnlyUncoveredWindowsTakeFocusAndSingleModeNeverMovesNeighbor() throws {
        var options = Preferences()
        var mission = StudioScene.playback(.mission, at: 0, options: options)
        mission.focus(at: CGPoint(x: 50, y: 60), automatic: true)
        XCTAssertEqual(mission.focused, .writing)
        mission.focus(at: CGPoint(x: 520, y: 100), automatic: true)
        XCTAssertEqual(mission.focused, .calendar)

        options.companions = false
        var tile = StudioScene.playback(.snap, at: 0, options: options)
        let neighbor = tile.windows[0].frame
        var drag = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: CGPoint(x: 305, y: 144),
                                                  scene: tile, options: options, time: 0))
        drag.update(&tile, to: CGPoint(x: 337, y: 144), options: options, time: 0.1)
        let shelf = try XCTUnwrap(tile.shelf)
        XCTAssertFalse(shelf.visible)
        drag.update(&tile, to: CGPoint(x: 320, y: 5), options: options, time: 0.15)
        XCTAssertNil(tile.preview)
        XCTAssertTrue(tile.shelf?.visible == true)
        XCTAssertNil(tile.dwellDeadline)
        let island = try XCTUnwrap(tile.island)
        let point = CGPoint(x: (island.frame.minX + island.cells[1].rect.midX) / 2,
                            y: (island.frame.minY + island.cells[1].rect.midY) / 2)
        drag.update(&tile, to: point, options: options, time: 0.6)
        XCTAssertEqual(tile.slot, 1)
        drag.finish(&tile, options: options)
        XCTAssertEqual(tile.windows[0].frame, neighbor)
        XCTAssertNil(tile.pending)
        XCTAssertNil(tile.handle)
    }

    func testInteractiveTilesResizeFromTheEdgeOrModifiedInteriorAndPreviewTheChosenFillMode() throws {
        var options = Preferences()
        let initial = StudioScene.playback(.snap, at: 1, options: options)
        let left = initial.windows[0].frame
        for modified in [true, false] {
            var scene = initial
            let offset: CGFloat = modified ? 53 : 5
            let point = CGPoint(x: left.maxX - offset, y: left.midY - 62)
            var resize = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: point, scene: scene, options: options,
                                                        time: 0, modified: modified))
            resize.update(&scene, to: CGPoint(x: point.x - 40, y: point.y), options: options, time: 0.1)
            XCTAssertEqual(scene.windows.first?.frame, initial.windows[1].frame)
            XCTAssertEqual(scene.windows.last?.frame.width, left.width - 40)
            XCTAssertEqual(scene.windows.last?.frame.minX, left.minX)
            XCTAssertNil(scene.preview)
        }
        var scene = initial
        options.islandMode = .choose
        scene.showFillMode(options)
        XCTAssertEqual(scene.pending, .right)
        options.islandMode = .automatic
        scene.showFillMode(options)
        XCTAssertNil(scene.pending)
        XCTAssertNotNil(scene.handle)
    }

    func testChoosingEitherCompanionPreservesItAcrossResizing() throws {
        var options = Preferences()
        options.islandMode = .choose
        for gap in [4.0, 24] {
            options.gap = gap
            for side in [Tile.right, .left] {
                for kind in [MiniWindow.Kind.gallery, .calendar] {
                    var scene = StudioScene()
                    let placed: Tile = side == .right ? .left : .right
                    let frame = placed.frame(StudioScene.screen, gap: gap)
                    scene.offerChoices(in: side, gap: gap, beside: .init(.writing, frame))
                    XCTAssertEqual(scene.windows.count, 3)
                    XCTAssertFalse(scene.windows[0].frame.intersects(scene.windows[1].frame))
                    let card = try XCTUnwrap(scene.windows.first { $0.id == kind })
                    XCTAssertTrue(side.frame(StudioScene.screen, gap: gap).contains(card.frame))
                    XCTAssertTrue(scene.hoverCandidate(at: card.frame.center))
                    XCTAssertEqual(scene.hoveredCandidate, kind)
                    XCTAssertTrue(scene.hoverCandidate(at: nil))
                    scene.acceptCandidate(at: frame.center, gap: gap)
                    XCTAssertEqual(scene.pending, side)
                    XCTAssertNil(scene.handle)
                    scene.acceptCandidate(at: card.frame.center, gap: gap)
                    XCTAssertNil(scene.pending)
                    let pair = scene.windows.map(\.id)
                    XCTAssertEqual(pair, side == .right ? [.writing, kind] : [kind, .writing])
                    let handle = try XCTUnwrap(scene.handle)
                    var drag = try XCTUnwrap(StudioScene.Drag(
                        pane: .snap, at: handle, scene: scene, options: options, time: 0))
                    drag.update(&scene, to: CGPoint(x: 370, y: 120), options: options, time: 0.1)
                    XCTAssertEqual(scene.windows.map(\.id), pair)
                }
            }
        }
    }

    func testIslandFullUsesOneLayoutCellWithoutDelayOrCompanions() throws {
        var options = Preferences()
        options.quickIsland = true
        options.islandMode = .choose
        var scene = StudioScene.playback(.snap, at: 0, options: options)
        var drag = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: CGPoint(x: 300, y: 125),
                                                  scene: scene, options: options, time: 0))
        drag.update(&scene, to: CGPoint(x: 320, y: 5), options: options, time: 0.01)
        let island = try XCTUnwrap(scene.island)
        XCTAssertEqual(island.cells[0].layout, [.full])
        XCTAssertEqual(island.cells[0].rect.size, island.cells[1].rect.union(island.cells[2].rect).size)
        let point = CGPoint(x: (island.frame.minX + island.cells[0].rect.midX) / 2,
                            y: (island.frame.minY + island.cells[0].rect.midY) / 2)
        drag.update(&scene, to: point, options: options, time: 0.011)
        XCTAssertNil(scene.dwellDeadline)
        XCTAssertEqual(scene.slot, 0)
        let full = Tile.full.frame(StudioScene.screen, gap: options.spacing)
        XCTAssertEqual(scene.preview, full)
        drag.finish(&scene, options: options)
        XCTAssertNil(scene.pending)
        XCTAssertEqual(scene.windows.last?.frame, full)
    }

    func testTopEntranceCancelsEdgeAndOnlyTheRestOfTheTopCanFill() throws {
        var options = Preferences()
        options.edge = true
        options.quickIsland = true
        var scene = StudioScene.playback(.snap, at: 0, options: options)
        var drag = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: CGPoint(x: 300, y: 125),
                                                  scene: scene, options: options, time: 0))
        let side = CGPoint(x: 125, y: 1), center = CGPoint(x: 320, y: 1)
        drag.update(&scene, to: side, options: options, time: 1)
        XCTAssertNotNil(scene.dwellDeadline)
        drag.update(&scene, to: center, options: options, time: 1.2)
        drag.update(&scene, to: center, options: options, time: 2)
        XCTAssertNil(scene.dwellDeadline)
        XCTAssertNil(scene.preview)
        XCTAssertTrue(scene.shelf?.visible == true)
        drag.update(&scene, to: side, options: options, time: 2.1)
        XCTAssertNil(scene.preview)
        XCTAssertFalse(scene.shelf?.visible == true)
        drag.update(&scene, to: side, options: options, time: 2.33)
        XCTAssertEqual(scene.preview, Tile.full.frame(StudioScene.screen, gap: options.spacing))
    }

    func testEdgeWaitsIndependentlyOfDragActionsAndAnimation() throws {
        var options = Preferences()
        options.edge = true
        options.quickIsland = false
        options.animate = false
        var scene = StudioScene.playback(.snap, at: 0, options: options)
        var drag = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: CGPoint(x: 300, y: 125),
                                                  scene: scene, options: options, time: 0))
        let left = CGPoint(x: 1, y: 125)
        drag.update(&scene, to: left, options: options, time: 1)
        XCTAssertNil(scene.preview)
        XCTAssertNil(scene.shelf)
        let deadline = try XCTUnwrap(scene.dwellDeadline)
        drag.update(&scene, to: left, options: options, time: deadline)
        XCTAssertEqual(scene.preview, Tile.left.frame(StudioScene.screen, gap: options.spacing))
        drag.update(&scene, to: CGPoint(x: 1, y: 1), options: options, time: 1.3)
        XCTAssertNil(scene.preview)
    }

    func testManualFillShowsTwoChoicesBeforeSelectingAndAutoShowsOne() {
        var options = Preferences()
        options.islandMode = .choose
        let demo = WindowDemo(topic: .fill(.choose), options: options)
        let first = demo.frame(0.36).scene
        XCTAssertEqual(first.windows.map(\.id), [.calendar, .gallery, .writing])
        XCTAssertEqual(first.hoveredCandidate, .calendar)
        XCTAssertFalse(first.pressed)
        let second = demo.frame(0.64).scene
        XCTAssertEqual(second.hoveredCandidate, .gallery)
        XCTAssertTrue(second.pressed)
        XCTAssertEqual(demo.frame(1).scene.windows.map(\.id), [.gallery, .writing])
        XCTAssertEqual(StudioScene.playback(.snap, at: 0.66, options: options).hoveredCandidate, .calendar)
        XCTAssertEqual(StudioScene.playback(.snap, at: 0.72, options: options).hoveredCandidate, .gallery)
        XCTAssertNotNil(StudioScene.playback(.snap, at: 1, options: options).handle)
        let auto = WindowDemo(topic: .fill(.automatic), options: options)
        XCTAssertEqual(auto.frame(0.26).scene.windows.count, 2)
        XCTAssertNil(auto.frame(0.26).scene.pointer)
        options.dragModifiers = [.control, .option, .command, .fn]
        XCTAssertEqual(options.studioKeycaps, ["⌃", "fn", "⌥", "⌘"])
    }

    func testPlaybackUsesActiveKeysAndLeavesAnIdleDesktop() {
        var options = Preferences()
        options.dragModifiers = [.control, .option]
        XCTAssertEqual(StudioScene.playback(.motion, at: 0.3, options: options).keys, ["⌃", "⌥"])
        let final = StudioScene.playback(.motion, at: 1, options: options)
        XCTAssertNil(final.zone)
        XCTAssertTrue(final.keys.isEmpty)
        XCTAssertEqual(StudioScene.playback(.mission, at: 0.07, options: options).overview, 0)
        XCTAssertEqual(StudioScene.playback(.mission, at: 0.07, options: options).keys, ["⌘", "Tab"])
        XCTAssertEqual(StudioScene.playback(.mission, at: 0.28, options: options).keys, ["⌘"])
        var overview = StudioScene.playback(.mission, at: 1, options: options)
        let original = overview.selected
        overview.cycleSelection(backward: false)
        XCTAssertNotEqual(overview.selected, original)
        overview.cycleSelection(backward: false)
        overview.cycleSelection(backward: false)
        XCTAssertEqual(overview.selected, original)
    }
}
