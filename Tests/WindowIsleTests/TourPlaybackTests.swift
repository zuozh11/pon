import XCTest
@testable import Pull

final class TourPlaybackTests: XCTestCase {
    func testFullTourStopsAtLastLessonAndDirectSelectionStopsAtChosenScene() {
        var state = TourPlayback()
        var item = OverviewLesson.handle
        XCTAssertEqual(OverviewLesson.chapters, [.snap, .mission, .motion])
        XCTAssertEqual(OverviewLesson.allCases.filter { $0.destination == .motion }, [.move, .resize, .grid])
        XCTAssertEqual(OverviewLesson.island.next, .focus)
        XCTAssertEqual(OverviewLesson.handle.offset, 0)
        XCTAssertEqual(OverviewLesson.depth.next, .move)
        for lesson in OverviewLesson.allCases {
            XCTAssertTrue(state.playing)
            XCTAssertEqual(lesson, item)
            item = state.finish(lesson)
        }
        XCTAssertEqual(item, .grid)
        XCTAssertFalse(state.playing)
        XCTAssertTrue(state.practicing)
        state.start(single: true)
        XCTAssertEqual(state.finish(.handle), .handle)
        XCTAssertTrue(state.practicing)
        XCTAssertFalse(state.playing)
    }

    func testPonPracticeSeparatesWithoutSnappingAndTransfersToTheHandle() throws {
        let options = OverviewLesson.handle.example(Preferences())
        var scene = OverviewLesson.handle.frame(at: 0, options: options)
        let initial = scene.windows.map(\.frame)
        let down = initial[1].center
        var drag = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: down, scene: scene, options: options, time: 0))
        let near = CGPoint(x: down.x - 80, y: down.y)
        drag.update(&scene, to: near, options: options, time: 0.15)
        XCTAssertEqual(scene.ponElapsed, 0)
        XCTAssertNotNil(scene.handle)
        XCTAssertEqual(scene.windows[1].frame, initial[1].offsetBy(dx: -80, dy: 0))
        let contact = scene.handle
        drag.update(&scene, to: down, options: options, time: 0.2)
        XCTAssertEqual(scene.smokeCenter, contact)
        XCTAssertNotNil(scene.ponElapsed)
        XCTAssertNil(scene.handle)
        drag.update(&scene, to: near, options: options, time: 0.4)
        drag.finish(&scene, options: options)
        XCTAssertEqual(scene.ponElapsed, 0)
        let handle = try XCTUnwrap(scene.handle)
        var grip = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: handle, scene: scene, options: options, time: 0.5))
        grip.update(&scene, to: CGPoint(x: handle.x + 42, y: handle.y), options: options, time: 0.6)
        XCTAssertNil(scene.ponElapsed)
        XCTAssertEqual(scene.windows[0].frame.width, initial[0].width + 42)
        XCTAssertEqual(scene.windows[1].frame.maxX, initial[1].maxX - 80)
        XCTAssertEqual(scene.windows[1].frame.minX - scene.windows[0].frame.maxX, options.spacing)
    }

    func testContactPlaysOnEntryAndClearsOnSeparation() throws {
        let options = Preferences()
        var scene = OverviewLesson.handle.frame(at: 0, options: options)
        let down = scene.windows[1].frame.center
        var drag = try XCTUnwrap(StudioScene.Drag(pane: .snap, at: down, scene: scene, options: options, time: 0))
        func move(_ distance: CGFloat, at time: TimeInterval) {
            drag.update(&scene, to: CGPoint(x: down.x - distance, y: down.y), options: options, time: time)
        }
        let entry = 80 + options.spacing - SplitSeam.maximumGap(options.spacing)
        move(entry - 1, at: 0.1)
        XCTAssertNil(scene.handle)
        move(entry, at: 0.11)
        XCTAssertNotNil(scene.handle)
        XCTAssertEqual(scene.ponElapsed, 0)
        scene.ponElapsed = 0.02
        move(80, at: 0.13)
        XCTAssertEqual(scene.ponElapsed, 0.02)
        move(98, at: 0.14)
        XCTAssertNil(scene.handle)
        XCTAssertNotNil(scene.smokeCenter)
        XCTAssertNotNil(scene.ponElapsed)
        move(90, at: 0.25)
        XCTAssertEqual(scene.ponElapsed, 0)
        move(38, at: 0.26)
        drag.finish(&scene, options: options)
        XCTAssertNil(scene.handle)
    }

    func testHandleTourKeepsThePairTogetherAfterTheBurstAndResize() {
        let lesson = OverviewLesson.handle
        let options = lesson.example(Preferences())
        func frame(_ time: Double) -> StudioScene { lesson.frame(at: time / lesson.seconds, options: options) }
        XCTAssertNil(frame(1.0).handle)
        XCTAssertNotNil(frame(1.6).ponElapsed)
        XCTAssertNotNil(frame(1.9).ponElapsed)
        XCTAssertNotNil(frame(3.2).handle)
        XCTAssertNil(frame(3.2).ponElapsed)
        XCTAssertNotNil(frame(4.5).handle)
        XCTAssertGreaterThan(frame(4.5).windows[0].frame.width, frame(2.2).windows[0].frame.width)
        XCTAssertEqual(frame(4.5).windows[1].frame.maxX, frame(2.2).windows[1].frame.maxX)
        XCTAssertNil(frame(4.5).ponElapsed)
        XCTAssertFalse(frame(lesson.seconds).pressed)
    }

    func testEdgesUseTwoDropsWhileTheIslandOffersAChoice() {
        let options = OverviewLesson.edges.example(Preferences())
        let left = Tile.left.frame(StudioScene.screen, gap: options.spacing)
        let right = Tile.right.frame(StudioScene.screen, gap: options.spacing)
        func edge(_ t: Double) -> StudioScene { OverviewLesson.edges.frame(at: t, options: options) }
        XCTAssertNil(edge(0.21).preview)
        XCTAssertEqual(edge(0.27).preview, left)
        XCTAssertEqual(edge(0.7).windows.first?.frame, left)
        XCTAssertEqual(edge(0.7).preview, right)
        XCTAssertEqual(edge(1).windows.map(\.frame), [left, right])
        XCTAssertEqual(edge(1).handle, StudioScene.screen.center)
        for step in 0...60 { XCTAssertNil(edge(Double(step) / 60).pending) }

        func island(_ t: Double) -> StudioScene { OverviewLesson.island.frame(at: t, options: options) }
        XCTAssertEqual(island(0.1).shelf?.visible, false)
        XCTAssertEqual(island(0.46).slot, 1)
        XCTAssertEqual(island(0.46).preview, left)
        XCTAssertEqual(island(0.66).pending, .right)
        XCTAssertEqual(island(0.76).hoveredCandidate, .gallery)
        XCTAssertTrue(island(0.76).pressed)
        XCTAssertEqual(island(1).windows.map(\.id), [.writing, .gallery])
        XCTAssertNil(island(1).pending)
    }

    func testTallTourKeepsTheIslandAndGripAlignedWithPractice() throws {
        let viewport = StudioViewport(CGSize(width: 640, height: 400))
        let options = OverviewLesson.island.example(Preferences())
        let film = OverviewLesson.island.frame(at: 0.46, options: options, heightScale: viewport.heightScale)
        let island = try XCTUnwrap(film.island)
        let cell = island.cells[1].rect
        let center = CGPoint(x: (island.frame.minX + cell.midX) / 2, y: (island.frame.minY + cell.midY) / 2)
        XCTAssertEqual(try XCTUnwrap(film.pointer).y, viewport.point(center).y, accuracy: 0.01)

        var scene = OverviewLesson.island.practice(options)
        let grip = try XCTUnwrap(scene.handle)
        func drag(_ p: CGPoint) -> StudioScene.Drag? {
            StudioScene.Drag(pane: .snap, at: viewport.point(p), scene: scene,
                             options: options, time: 0, heightScale: viewport.heightScale)
        }
        XCTAssertEqual(drag(CGPoint(x: grip.x, y: 200))?.divider, grip)
        XCTAssertNil(drag(CGPoint(x: grip.x, y: 230))?.divider)
        var move = try XCTUnwrap(drag(CGPoint(x: 158, y: 200)))
        move.update(&scene, to: viewport.point(.init(x: 320, y: 5)), options: options, time: 0.1)
        move.update(&scene, to: viewport.point(center), options: options, time: 0.2)
        XCTAssertEqual(scene.slot, 1)
        XCTAssertEqual(scene.preview, film.preview)
    }

    func testJumpFromLongSceneAndRepeatedSelectionStartAtZero() {
        var state = TourPlayback()
        let longScene = TourPosition(generation: state.generation, seconds: OverviewLesson.island.seconds)
        state.start(single: true)
        XCTAssertEqual(longScene.elapsed(in: state), 0)
        let partial = TourPosition(generation: state.generation, seconds: 1.2)
        state.togglePause()
        state.togglePause()
        XCTAssertEqual(partial.elapsed(in: state), 1.2)
        state.start(single: true)
        XCTAssertEqual(partial.elapsed(in: state), 0)
    }

    func testEverySceneHandsOffWithoutChangingSettingsOrLeavingAnActiveCursor() {
        var settings = Preferences()
        settings.commandTab = false
        settings.divider = false
        settings.quickIsland = false
        for item in OverviewLesson.allCases {
            let example = item.example(settings)
            let scene = item.practice(example)
            XCTAssertFalse(item.frame(at: 0.5, options: example).windows.isEmpty)
            XCTAssertFalse(scene.windows.isEmpty)
            XCTAssertNil(scene.pointer)
            XCTAssertFalse(scene.pressed)
            XCTAssertTrue(scene.keys.isEmpty)
            XCTAssertEqual(scene.windows.map(\.frame), item.frame(at: 1, options: example).windows.map(\.frame))
            if item.destination == .snap { XCTAssertNotNil(scene.handle) }
        }
        XCTAssertFalse(settings.commandTab || settings.divider || settings.quickIsland)
    }
}
