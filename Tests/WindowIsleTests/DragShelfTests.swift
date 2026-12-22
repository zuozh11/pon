import XCTest

@testable import Pull

final class DragShelfTests: XCTestCase {
    let screen = CGRect(x: 0, y: 30, width: 3337, height: 1367)

    @MainActor func testCompactIslandAppearsWithoutOwningTheDragAndSpringsFromTheTop() throws {
        for notch in [false, true] {
            let area = CGRect(x: -1693, y: -1100, width: 1693, height: 1100)
            var shelf = try XCTUnwrap(DragShelf(in: area, topInset: notch ? 37 : 30, notch: notch, canUndo: true))
            XCTAssertEqual(shelf.compact.size, notch ? CGSize(width: 210, height: 38) : CGSize(width: 196, height: 30))
            XCTAssertEqual(shelf.compact.midX, area.midX)
            XCTAssertEqual(shelf.compact.minY, area.minY)
            shelf.update(area.center, blocked: false)
            XCTAssertFalse(shelf.visible)
            XCTAssertFalse(shelf.undoSelected)
            shelf.update(shelf.compact.center, blocked: false)
            XCTAssertTrue(shelf.visible)
            XCTAssertNil(shelf.island.index(at: shelf.compact.center))
            let edge = CGPoint(x: area.minX + 230, y: area.minY)
            shelf.update(edge, blocked: false)
            XCTAssertFalse(shelf.visible)
            var hover = Hover()
            hover.update(edge, Island(screen: area), edge: !shelf.visible)
            XCTAssertEqual(hover.tile, .full)
            let overshoot = try XCTUnwrap(Overlay.Transition.expand.values.max())
            XCTAssertEqual(overshoot, 1.075)
            XCTAssertLessThan(120 + (shelf.frame.width - 120) * overshoot, Overlay.islandCanvas.width)
            XCTAssertEqual(Overlay.Transition.at(Overlay.Transition.appear.opacity, 2), 0.45)
            XCTAssertEqual(Overlay.Transition.at(Overlay.Transition.fold.values, 3), 0.58)
        }
    }

    func testTopCenterOnlyAndPhysicalScreenCoordinates() throws {
        for (bounds, inset) in [(screen, 30.0), (CGRect(x: 640, y: 1397, width: 1693, height: 1100), 37),
                                (CGRect(x: -1440, y: -600, width: 1440, height: 900), 0)] {
            var row = try XCTUnwrap(DragShelf(in: bounds, topInset: inset, canUndo: true))
            XCTAssertEqual(row.frame.minY, bounds.minY)
            XCTAssertEqual(row.frame.midX, bounds.midX, accuracy: 0.5)
            XCTAssertEqual(row.island.cells.count, 12)
            row.update(bounds.center, blocked: false)
            XCTAssertFalse(row.visible)
            row.update(row.undoRect.center, blocked: false)
            XCTAssertFalse(row.visible)
            XCTAssertFalse(row.undoSelected)
            let outside = CGPoint(x: bounds.midX - 180, y: bounds.minY + 1)
            row.update(outside, blocked: false)
            XCTAssertFalse(row.visible)
            row.update(CGPoint(x: bounds.midX, y: bounds.minY + 1), blocked: false)
            XCTAssertTrue(row.visible)
            XCTAssertFalse(row.undoSelected)
            XCTAssertGreaterThan(row.undoRect.minY, bounds.minY + inset)
            XCTAssertTrue(row.frame.contains(row.undoRect))
            XCTAssertNil(row.island.index(at: row.undoRect.center))
            row.update(outside, blocked: false)
            XCTAssertFalse(row.visible)
        }
    }

    func testDiagonalPathAndSwitchingFromOpenLayout() throws {
        for screen in [screen, CGRect(x: -500, y: 100, width: 500, height: 400)] {
            var row = try XCTUnwrap(DragShelf(in: screen, topInset: 37, canUndo: true))
            row.update(row.entrance.center, blocked: false)
            XCTAssertTrue(row.visible)
            let start = row.entrance.center
            XCTAssertFalse(row.undoSelected)
            let island = row.island
            XCTAssertNil(island.index(at: start))
            XCTAssertNil(island.index(at: island.frame.center))
            XCTAssertTrue(screen.contains(island.frame))
            for (index, cell) in island.cells.enumerated() {
                let end = cell.rect.applying(.init(scaleX: island.scale, y: island.scale)).offsetBy(dx: island.frame.minX, dy: island.frame.minY).center
                XCTAssertEqual(island.index(at: end), index)
                XCTAssertGreaterThan(end.y, screen.minY + 37)
                XCTAssertFalse(row.localUndo.intersects(cell.rect))
                for i in 0...40 {
                    let t = CGFloat(i) / 40
                    row.update(CGPoint(x: start.x + (end.x - start.x) * t,
                                       y: start.y + (end.y - start.y) * t), blocked: false)
                    XCTAssertTrue(row.visible)
                }
            }
            row.update(row.undoRect.center, blocked: false)
            XCTAssertTrue(row.undoSelected)
            row.update(start, blocked: false)
            XCTAssertFalse(row.undoSelected)
        }
    }

    func testStraightStrokesFromPhysicalTopReachEveryTarget() throws {
        for width: CGFloat in [360, 500, 1693, 3337] {
            let bounds = CGRect(x: -width, y: -820, width: width, height: 820)
            let shelf = try XCTUnwrap(DragShelf(in: bounds, topInset: 37, canUndo: true))
            let model = shelf.island
            let tiles = model.cells.map {
                $0.rect.applying(.init(scaleX: model.scale, y: model.scale))
                    .offsetBy(dx: model.frame.minX, dy: model.frame.minY).center
            }
            let edge = shelf.entrance.width / 2 - 1
            for x in [-edge, -100, 0, 100, edge] where abs(x) <= edge {
                let start = CGPoint(x: bounds.midX + x, y: bounds.minY)
                for end in tiles + [shelf.undoRect.center] {
                    var row = shelf
                    for i in 0...400 {
                        let t = CGFloat(i) / 400
                        let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                        row.update(p, blocked: false)
                        XCTAssertTrue(row.visible)
                    }
                    if end == shelf.undoRect.center {
                        XCTAssertTrue(row.undoSelected)
                    } else {
                        XCTAssertNotNil(model.index(at: end))
                        XCTAssertFalse(row.undoSelected)
                    }
                }
            }
        }
    }

    func testUndoIsImmediateButRequiresAValidHoverOnRelease() throws {
        for allowed in [false, true] {
            var shelf = try XCTUnwrap(DragShelf(in: screen, canUndo: allowed))
            shelf.update(shelf.entrance.center, blocked: false)
            shelf.update(shelf.undoRect.center, blocked: false, releasing: true)
            XCTAssertFalse(shelf.undoSelected)
            shelf.update(shelf.undoRect.center, blocked: false)
            XCTAssertEqual(shelf.undoSelected, allowed)
            shelf.update(shelf.undoRect.center, blocked: false, releasing: true)
            XCTAssertEqual(shelf.undoSelected, allowed)
            shelf.update(shelf.undoRect.center, blocked: true)
            XCTAssertFalse(shelf.visible)
            XCTAssertFalse(shelf.undoSelected)
        }
    }

    func testOnlyEdgeAndExchangeRequireDwell() {
        var hold = DragDwell()
        let badge = DragDwell.Target.exchange(WindowTarget(pid: 12, number: 55))
        for target in [DragDwell.Target.edge(.left), badge] {
            hold.update(target, at: 0, releasing: false)
            XCTAssertFalse(hold.armed)
            hold.update(target, at: 0.219, releasing: true)
            XCTAssertFalse(hold.armed)
            hold.update(.edge(.right), at: 1, releasing: false)
            hold.update(target, at: 1.21, releasing: false)
            hold.update(target, at: 1.429, releasing: false)
            XCTAssertFalse(hold.armed)
            hold.update(target, at: 1.431, releasing: false)
            XCTAssertTrue(hold.armed)
            hold.update(nil, at: 1.58, releasing: false)
            XCTAssertNil(hold.deadline)
            XCTAssertFalse(hold.armed)
        }
    }

    func testUndoRequiresEveryMemberInItsRecordedPosition() throws {
        let a = WindowTarget(pid: 42, number: 5), b = WindowTarget(pid: 42, number: 6)
        var history = LayoutHistory()
        for target in [a, b] { history.record(target, before: .zero, after: screen, token: 5, title: "pair") }
        let step = try XCTUnwrap(history.last)
        XCTAssertFalse(step.matches([(a, screen)]))
        XCTAssertFalse(step.matches([(a, screen), (b, screen.offsetBy(dx: 10, dy: 0))]))
        XCTAssertTrue(step.matches([(a, screen), (b, screen)]))
        let release = screen.offsetBy(dx: 70, dy: 30)
        let plan = try XCTUnwrap(step.undoingDrag(a, start: screen, released: release))
        XCTAssertEqual(plan.map(\.target), [b, a])
        XCTAssertEqual(plan.map(\.after), [screen, release])
        XCTAssertNil(step.undoingDrag(a, start: release, released: screen))
        let other = WindowTarget(pid: 42, number: 7)
        let separate = try XCTUnwrap(step.undoingDrag(other, start: screen, released: release))
        XCTAssertEqual(separate.map(\.target), [other, b, a])
        XCTAssertEqual(separate.first?.before, screen)
    }

    func testIslandSelectionKeepsDragGridUntilEdgePreview() {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let island = Island.near(area.center, in: area)
        var hover = Hover()
        hover.update(area.center, island)
        XCTAssertTrue(hover.expanded)
        XCTAssertFalse(hover.previewsEdge)
        let box = island.cells[0].rect
        hover.update(CGPoint(x: island.frame.minX + box.midX, y: island.frame.minY + box.midY), island)
        XCTAssertTrue(hover.expanded)
        XCTAssertFalse(hover.previewsEdge)
        XCTAssertEqual(hover.tile, .full)
        XCTAssertTrue(hover.remaining.isEmpty)
        let screen = Island(screen: area)
        hover.update(CGPoint(x: 1, y: area.midY), screen)
        XCTAssertEqual(hover.tile, .left)
        XCTAssertTrue(hover.previewsEdge)
        hover.update(area.center, screen)
        XCTAssertFalse(hover.previewsEdge)
    }

    func testIslandFitsAboveOrFallsBackBelow() {
        let area = CGRect(x: -1440, y: 80, width: 1440, height: 840)
        let point = CGPoint(x: -720, y: 190)
        let below = Island.near(point, in: area)
        XCTAssertEqual(below.frame.minY, point.y + 36)
        let above = Island.near(area.center, in: area)
        XCTAssertEqual(above.frame.maxY, area.midY - 36)
        for island in [above, below] {
            XCTAssertTrue(area.contains(island.frame))
            XCTAssertEqual(island.frame.height, 158)
            for (i, cell) in island.cells.enumerated() {
                let p = CGPoint(x: island.frame.minX + cell.rect.midX, y: island.frame.minY + cell.rect.midY)
                XCTAssertEqual(island.index(at: p), i)
            }
        }
    }
}
