import XCTest

@testable import Pull

final class LibraryAndMotionTests: XCTestCase {
    private let area = CGRect(x: -1520, y: -960, width: 1500, height: 928)

    @MainActor
    func testCrossDisplayDropRechecksOnlyLatestGesture() async throws {
        let placement = Placement(Settings(defaults: nil))
        let target = WindowTarget(pid: 42, number: 7)
        let dest = Tile.br.frame(CGRect(x: 0, y: 25, width: 3337, height: 1372), gap: 10)
        var visible = CGRect(x: 640, y: -1100, width: 1693, height: 1100)
        placement.verifyDrop(target, at: dest, read: {
            XCTFail("Cancelled gesture read the new window position")
            return nil
        }) { _ in XCTFail("Cancelled gesture completed") }
        placement.advance()
        var result: CGRect?
        placement.verifyDrop(target, at: dest, read: { visible }) { result = $0 }
        visible = dest
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(result, dest)
        XCTAssertFalse(placement.correcting)
    }

    @MainActor
    func testSameDisplayDropRequiresCorrectCorner() async throws {
        let placement = Placement(Settings(defaults: nil))
        let screen = CGRect(x: 0, y: 25, width: 3337, height: 1372)
        let bottom = Tile.br.frame(screen, gap: 10)
        let top = Tile.tr.frame(screen, gap: 10)
        var results: [CGRect?] = []
        for (number, frame) in [top, bottom].enumerated() {
            placement.verifyDrop(WindowTarget(pid: 42, number: UInt32(number + 1)), at: top, read: { frame }) {
                results.append($0)
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(results, [top, nil])
    }

    func testLayoutRoundTripPreservesOddOriginsAndDraggedDividers() throws {
        let other = CGRect(x: 640, y: 1434, width: 1693, height: 1063)
        for screen in [area, other] {
            for gap: CGFloat in [4, 10, 20, 24] {
                for tile in Tile.allCases {
                    let frame = tile.frame(screen, gap: gap)
                    let item = SavedLayout.Slot(
                        bundle: "test", name: "Notes", rect: frame, area: screen, spacing: gap)
                    let stored = try JSONEncoder().encode(item)
                    let read = try JSONDecoder().decode(SavedLayout.Slot.self, from: stored)
                    XCTAssertEqual(read.frame(on: screen, spacing: gap), frame)
                }
                let seam = try XCTUnwrap(
                    SplitSeam(
                        Tile.left.frame(screen, gap: gap), Tile.right.frame(screen, gap: gap),
                        spacing: gap)
                ).moved(by: -90)
                let left = SavedLayout.Slot(
                    bundle: "notes", name: "Notes", rect: seam.first, area: screen, spacing: gap)
                let right = SavedLayout.Slot(
                    bundle: "canvas", name: "Canvas", rect: seam.second, area: screen, spacing: gap)
                let l = left.frame(on: other, spacing: gap)
                let r = right.frame(on: other, spacing: gap)
                XCTAssertEqual(r.minX - l.maxX, gap)
                XCTAssertEqual(l.union(r), Tile.full.frame(other, gap: gap))
            }
        }
    }

    func testFavoriteShelfHasNeutralEntranceAndSeparateTargets() {
        for screen in [area, CGRect(x: 100, y: -750, width: 560, height: 720)] {
            for point in [
                screen.center, CGPoint(x: screen.minX + 1, y: screen.minY + 1),
                CGPoint(x: screen.maxX - 1, y: screen.maxY - 1),
            ] {
                for count in 0...5 {
                    let model = Island.near(point, in: screen, favorites: count)
                    XCTAssertEqual(model.shelf.count, min(3, count))
                    XCTAssertNil(model.index(at: point))
                    XCTAssertNil(model.favorite(at: point))
                    XCTAssertTrue(screen.insetBy(dx: -0.1, dy: -0.1).contains(model.frame))
                    for (i, box) in model.shelf.enumerated() {
                        let p = CGPoint(
                            x: model.frame.minX + box.midX * model.scale,
                            y: model.frame.minY + box.midY * model.scale)
                        XCTAssertEqual(model.favorite(at: p), i)
                        XCTAssertNil(model.index(at: p))
                    }
                    for (i, cell) in model.cells.enumerated() {
                        let p = CGPoint(
                            x: model.frame.minX + cell.rect.midX * model.scale,
                            y: model.frame.minY + cell.rect.midY * model.scale)
                        XCTAssertEqual(model.index(at: p), i)
                        XCTAssertNil(model.favorite(at: p))
                    }
                }
            }
        }
    }

    func testFavoriteReservesDraggedWindowAndSurvivingSiblings() {
        let a = SavedLayout.Candidate(id: .init(pid: 1, number: 2), name: "A", bundle: "a", rect: area)
        let b = SavedLayout.Candidate(id: .init(pid: 1, number: 3), name: "B", bundle: "a", rect: area)
        let c = SavedLayout.Candidate(id: .init(pid: 1, number: 4), name: "C", bundle: "a", rect: area)
        let d = SavedLayout.Candidate(id: .init(pid: 2, number: 5), name: "D", bundle: "d", rect: area)
        let slot = SavedLayout.Slot(bundle: "a", name: "Notes", rect: area, area: area, spacing: 10)
        let layout = SavedLayout(name: "Reading", slots: [slot, slot])
        XCTAssertEqual(layout.match([b, c, a], preferred: [a.id, b.id], dragging: b.id)?.source, 1)
        XCTAssertEqual(
            layout.match([b, c, a], preferred: [a.id, b.id], dragging: c.id)?.windows.map(\.id), [c.id, b.id])
        XCTAssertEqual(
            layout.match([c, a], preferred: [a.id, b.id], dragging: c.id)?.windows.map(\.id), [a.id, c.id])
        XCTAssertNil(layout.match([a, b, d], preferred: [], dragging: d.id))
        XCTAssertNil(layout.match([a, b], preferred: [], dragging: c.id))
    }

    func testSameApplicationUsesSpecificWindowWhenStillPresent() {
        let a = SavedLayout.Candidate(id: .init(pid: 1, number: 2), name: "A", bundle: "a", rect: area)
        let b = SavedLayout.Candidate(id: .init(pid: 1, number: 3), name: "B", bundle: "a", rect: area)
        let c = SavedLayout.Candidate(id: .init(pid: 1, number: 4), name: "C", bundle: "a", rect: area)
        let slot = SavedLayout.Slot(bundle: "a", name: "Notes", rect: area, area: area, spacing: 10)
        let layout = SavedLayout(name: "Reading", slots: [slot, slot])
        XCTAssertEqual(layout.matches([b, c, a], preferred: [a.id, b.id])?.map(\.id), [a.id, b.id])
        XCTAssertEqual(layout.matches([b, c], preferred: [a.id, b.id])?.map(\.id), [c.id, b.id])
        XCTAssertNil(layout.matches([b], preferred: []))
    }

    @MainActor
    func testPersistenceDoesNotWriteWindowTitlesOrIDs() throws {
        let suite = "local.windowisle.verify." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = Settings(defaults: defaults)
        original.options.ignored = ["example.ignored"]
        original.options.centerFraction = 0.4
        original.options.hotkeys = ["left": Shortcut(code: 123, flags: [.maskControl, .maskAlternate])]
        let choice = SavedLayout.Candidate(
            id: .init(pid: 300, number: 4567), name: "Notes", bundle: "test.notes",
            rect: area, title: "private document title")
        original.library.save(name: "Writing", choices: [choice], area: area, spacing: 10)
        let bytes = try XCTUnwrap(defaults.data(forKey: "Pull.layouts.v1"))
        let text = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        XCTAssertFalse(text.contains(choice.title))
        XCTAssertFalse(text.contains("4567"))
        let copy = Settings(defaults: defaults)
        XCTAssertEqual(original.options, copy.options)
        XCTAssertEqual(original.library.layouts, copy.library.layouts)
        XCTAssertTrue(copy.library.preferred(copy.library.layouts[0]).isEmpty)
        copy.library.remove(copy.library.layouts[0].id)
        XCTAssertTrue(LayoutLibrary(defaults: defaults).layouts.isEmpty)
    }

    func testReserveEditingChords() {
        for code: UInt16 in [123, 124, 125, 126, 6, 7, 8, 9, 51] {
            XCTAssertFalse(Shortcut(code: code, flags: [.maskCommand, .maskShift]).isAllowed)
        }
        XCTAssertFalse(Shortcut(code: 123, flags: [.maskCommand]).isAllowed)
        XCTAssertTrue(Shortcut(code: 123, flags: [.maskCommand, .maskAlternate]).isAllowed)
    }

    func testRetargetingDropPreservesPositionAndVelocity() {
        var arc = FlightArc(start: CGPoint(x: 82, y: 91), end: CGPoint(x: 524, y: 70), at: 4)
        for i in 1...16 {
            let t = 4.0 + Double(i) / 33
            let current = arc.sample(t)
            let end = i.isMultiple(of: 2) ? CGPoint(x: 195, y: 72) : CGPoint(x: 388, y: 106)
            arc = FlightArc(start: current.point, velocity: current.velocity, end: end, at: t)
            XCTAssertEqual(arc.sample(t).point, current.point)
            XCTAssertEqual(arc.sample(t).velocity, current.velocity)
        }
        XCTAssertEqual(arc.sample(10).point, arc.end)
        XCTAssertEqual(arc.sample(10).velocity, .zero)
    }

    func testSpringIsBoundedAt120HzAndStopsExactly() {
        var motion = PreviewSpring(from: .init(x: -100, y: 180, width: 2, height: 2), to: area, at: 0)
        for i in 1...180 {
            let time = Double(i) / 120
            let before = motion.sample(time)
            XCTAssertTrue(before.rect.isUsable)
            if i.isMultiple(of: 12) {
                let next = Tile.allCases[i % Tile.allCases.count].frame(area)
                motion = PreviewSpring(from: before.rect, to: next, at: time, velocity: before.velocity)
                let after = motion.sample(time)
                XCTAssertTrue(after.rect.matchesPlacement(before.rect, tolerance: 0.001))
                XCTAssertEqual(after.velocity.x, before.velocity.x, accuracy: 0.001)
                XCTAssertEqual(after.velocity.y, before.velocity.y, accuracy: 0.001)
            }
        }
        XCTAssertEqual(motion.sample(4).rect, motion.to)
        XCTAssertEqual(motion.sample(4).velocity.w, 0)
    }
}
