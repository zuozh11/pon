import ApplicationServices
import XCTest

@testable import Pull

final class MissionGeometryTests: XCTestCase {
    func testSplitWindowsPreferCoveredRecentsAndKeepVisibleFallback() {
        let source = WindowTarget(pid: 10, number: 1)
        let neighbor = WindowTarget(pid: 10, number: 2)
        let hidden = WindowTarget(pid: 20, number: 3)
        let partial = WindowTarget(pid: 20, number: 4)
        let screen = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let left = CGRect(x: -1000, y: 0, width: 500, height: 600)
        let right = left.offsetBy(dx: 500, dy: 0)
        let pair = [(source, left), (neighbor, right)]
        let stack = pair + [(hidden, left), (partial, right.offsetBy(dx: 0, dy: 300))]
        let recent = [neighbor, partial, hidden]
        let order = WindowRecents.prioritized(
            recent, stack: stack, screen: screen, smartQuickSwitch: Preferences().smartQuickSwitch)
        XCTAssertEqual(order, [partial, hidden, neighbor])
        XCTAssertEqual(
            WindowRecents.prioritized(recent, stack: stack, screen: screen, smartQuickSwitch: false), recent)
        let visible = pair + [(partial, CGRect(x: -900, y: 600, width: 800, height: 200))]
        XCTAssertEqual(
            WindowRecents.prioritized([partial, neighbor], stack: visible, screen: screen, smartQuickSwitch: true),
            [partial, neighbor])
    }

    func testNavigationHintStaysOnScreenAndClearOfWindowsAndBadges() throws {
        let size = CGSize(width: 320, height: 28)
        let display = CGRect(x: -1200, y: 150, width: 1200, height: 800)
        let rect = try XCTUnwrap(MissionMarks.hint(size: size, in: display, avoiding: []))
        XCTAssertEqual(rect.midX, display.midX)
        XCTAssertEqual(rect.maxY, display.maxY - 10)
        XCTAssertNil(MissionMarks.hint(size: size, in: display, avoiding: [rect.offsetBy(dx: 0, dy: -18)]))
        XCTAssertNil(MissionMarks.hint(size: size, in: CGRect(x: 0, y: 0, width: 300, height: 500), avoiding: []))
    }

    func testPreviousMarkerFollowsDefaultWithKnownDistinctSource() {
        let source = WindowTarget(pid: 10, number: 1)
        let previous = WindowTarget(pid: 10, number: 2)
        let fallback = WindowTarget(pid: 20, number: 3)
        var recents = WindowRecents()
        recents.remember(previous)
        recents.remember(source)
        let order = recents.ordered([source, fallback, previous], excluding: source)
        func marker(_ target: WindowTarget?) -> WindowTarget? {
            MissionMarks.previousWindow(defaultTarget: target, source: source)
        }
        XCTAssertEqual(marker(order.first), previous)
        XCTAssertNil(marker(source))
        XCTAssertEqual(marker(fallback), fallback)
        XCTAssertNil(MissionMarks.previousWindow(defaultTarget: previous, source: nil))
        XCTAssertNil(marker(nil))
    }

    func testExitOpacityFollowsMovingEdgesAndCutsOffDesktopJumps() {
        let start = CGRect(x: 200, y: 100, width: 400, height: 200)
        let moved = start.offsetBy(dx: -6, dy: 2)
        let expanded = start.insetBy(dx: -6, dy: -3)
        XCTAssertEqual(MissionGeometry.exitOpacity(from: start, to: start), 1)
        let mid = MissionGeometry.exitOpacity(from: start, to: moved)
        XCTAssertEqual(mid, MissionGeometry.exitOpacity(from: start, to: expanded), accuracy: 0.001)
        XCTAssertEqual(mid, 0.5, accuracy: 0.001)
        XCTAssertEqual(MissionGeometry.exitOpacity(from: start, to: start.offsetBy(dx: 12, dy: 0)), 0)
        XCTAssertEqual(MissionGeometry.exitOpacity(from: start, to: start.offsetBy(dx: 200, dy: 0)), 0)
    }

    func testWallpaperFollowsNativeMotionThroughPauseAndReversal() {
        let start = CGRect(x: -800, y: 0, width: 800, height: 600)
        let end = start.insetBy(dx: 200, dy: 150)
        let samples: [CGFloat] = [0, 0.25, 0.5, 0.5, 0.25, 0.75, 1]
        let progress = samples.map { t in
            MissionGeometry.wallpaperProgress(from: start, live: start.insetBy(dx: 200 * t, dy: 150 * t), to: end)
        }
        XCTAssertEqual(progress, [0, 0.15625, 0.5, 0.5, 0.15625, 0.84375, 1])
    }

    @MainActor
    func testWallpaperKeepsNearlyVisibleTileOnOffsetDisplay() throws {
        let screen = CGRect(x: -1512, y: 487, width: 1512, height: 982)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let desktop = MissionBackdrop.Screen(frame: screen, image: try XCTUnwrap(context.makeImage()))
        let front = WindowTarget(pid: 42, number: 1)
        let stack = [
            (front, CGRect(x: -1501, y: 523, width: 1492, height: 929)),
            (WindowTarget(pid: 43, number: 2), CGRect(x: -1502, y: 530, width: 1492, height: 929)),
            (WindowTarget(pid: 44, number: 3), CGRect(x: -1430, y: 520, width: 1400, height: 949)),
        ]
        XCTAssertEqual(MissionGeometry.wallpaperWeights(stack: stack, screen: screen)[front], 0.6)
        let live = CGRect(x: -1492, y: 1006.5, width: 751, height: 467.5)
        let tile = try XCTUnwrap(desktop.localTile(live))
        XCTAssertEqual(tile, CGRect(x: 20, y: 519.5, width: 751, height: 467.5))
        XCTAssertEqual(tile.maxY - screen.height, 5)
        let crop = desktop.crop(tile)
        XCTAssertEqual(crop.minY, tile.minY / screen.height, accuracy: 0.0001)
        XCTAssertEqual(crop.height, tile.height / screen.height, accuracy: 0.0001)
        XCTAssertNil(desktop.localTile(CGRect(x: -5, y: 700, width: 751, height: 467.5)))
    }

    @MainActor
    func testWallpaperReentryRetriesOnlyMissingOwnerBeforeAcceptingATie() async {
        let a = WindowTarget(pid: 42, number: 1)
        let b = WindowTarget(pid: 43, number: 2)
        let screen = CGRect(x: -1000, y: 480, width: 1000, height: 800)
        let left = CGRect(x: -1000, y: 500, width: 500, height: 760)
        let tiles = [a: left, b: left.offsetBy(dx: 500, dy: 0)]
        let (frames, weights) = await MissionBackdrop.resolve(
            ordered: [a, b], screen: screen, original: tiles, verify: true
        ) { requested in
            XCTAssertFalse(Thread.isMainThread)
            if requested == [a, b] { return [a: left] }
            XCTAssertEqual(requested, [b])
            return [b: left]
        }
        XCTAssertEqual(frames[b], left)
        XCTAssertEqual(weights, [a: 0.6])

        let (_, tied) = await MissionBackdrop.resolve(
            ordered: [a, b], screen: screen, original: frames, verify: true
        ) { requested in
            XCTAssertEqual(requested, [a, b])
            return tiles
        }
        XCTAssertTrue(tied.isEmpty)

        let c = WindowTarget(pid: 44, number: 3)
        let (_, overlapping) = await MissionBackdrop.resolve(
            ordered: [a, b, c], screen: screen, original: tiles, verify: false
        ) { _ in
            [a: left, b: left.offsetBy(dx: 500, dy: 0), c: left.offsetBy(dx: 250, dy: 0)]
        }
        XCTAssertEqual(overlapping, [a: 0.6, b: 0.6])
    }

    func testWallpaperContrastKeepsTheBrightEndpointAndClearsTies() {
        let a = WindowTarget(pid: 42, number: 1)
        let b = WindowTarget(pid: 42, number: 2)
        let c = WindowTarget(pid: 42, number: 3)
        let weights = MissionGeometry.wallpaperWeights(visibility: [a: 1, b: 0.75, c: 0.5])
        XCTAssertEqual(weights, [a: 0.6, b: 0.3])
        XCTAssertEqual(MissionGeometry.wallpaperWeights(visibility: [a: 0.8, b: 0.4]), [a: 0.48])
        XCTAssertTrue(MissionGeometry.wallpaperWeights(visibility: [a: 1, b: 1]).isEmpty)
        XCTAssertTrue(MissionGeometry.wallpaperWeights(visibility: [a: 0.3]).isEmpty)
    }

    func testWallpaperContrastAdaptsToClustersWithoutRankingWindows() {
        func adjusted(_ opacity: [CGFloat]) -> [CGFloat] {
            let ids = opacity.indices.map { WindowTarget(pid: 42, number: CGWindowID($0 + 1)) }
            let visibility = Dictionary(uniqueKeysWithValues: zip(ids, opacity.map { (100 - $0) / 60 }))
            let weights = MissionGeometry.wallpaperWeights(visibility: visibility)
            return ids.map { 100 * (1 - (weights[$0] ?? 0)) }
        }
        let clustered = adjusted([40, 43, 46, 70])
        XCTAssertEqual(clustered.first, 40)
        XCTAssertEqual(clustered.last, 100)
        XCTAssertEqual(clustered[1], 48.97, accuracy: 0.01)
        XCTAssertEqual(clustered[2], 57.93, accuracy: 0.01)
        XCTAssertEqual(adjusted([46, 43, 43, 70, 40]), [clustered[2], clustered[1], clustered[1], 100, 40])
        let spread = adjusted([40, 55, 75, 90])
        XCTAssertEqual(spread[1], 58.08, accuracy: 0.01)
        XCTAssertEqual(spread[2], 81.92, accuracy: 0.01)
        let close = adjusted([40, 40.01, 46, 70])
        XCTAssertTrue(zip(close, close.dropFirst()).allSatisfy { $0 < $1 })
        XCTAssertLessThan(close[1], 40.05)
    }

    func testWallpaperBlendCountsOverlapsOnceAndClipsEachDisplay() {
        let screen = CGRect(x: -100, y: 200, width: 100, height: 100)
        let ids = (1...4).map { WindowTarget(pid: 20, number: CGWindowID($0)) }
        let stack = [
            (ids[0], CGRect(x: -120, y: 200, width: 60, height: 100)),
            (ids[1], CGRect(x: -80, y: 200, width: 40, height: 100)),
            (ids[2], screen), (ids[3], screen),
        ]
        let weights = MissionGeometry.wallpaperWeights(stack: stack, screen: screen)
        XCTAssertEqual(weights[ids[0]], 0.6)
        XCTAssertEqual(weights, MissionGeometry.wallpaperWeights(
            visibility: [ids[0]: 1, ids[1]: 0.5, ids[2]: 0.4, ids[3]: 0]))
        XCTAssertNil(weights[ids[3]])
    }

    func testFocusMarksAvoidCoveredWindowsAndStayOnScreen() throws {
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let tile = CGRect(x: 20, y: 400, width: 300, height: 200)
        let inset = tile.offsetBy(dx: 0, dy: -30)
        let corners = MissionMarks.origin(on: inset, in: screen, avoiding: [])
        XCTAssertEqual(corners.count, 4)
        let topLeft = try XCTUnwrap(corners[.topLeft])
        XCTAssertEqual(topLeft.origin, CGPoint(x: inset.minX - 6.5, y: inset.minY - 6.5))
        for (corner, box) in corners {
            let ink = corner.path(in: box).copy(strokingWithWidth: MissionMarks.Corner.stroke,
                                               lineCap: .butt, lineJoin: .round, miterLimit: 1)
            XCTAssertEqual(ink.boundingBoxOfPath, box)
            let x = corner.left ? box.minX : box.maxX
            let y = corner.top ? box.minY : box.maxY
            let dx: CGFloat = corner.left ? 1 : -1
            let dy: CGFloat = corner.top ? 1 : -1
            // Both arms extend beyond the close button, even at the top left.
            XCTAssertTrue(ink.contains(CGPoint(x: x + dx * 25, y: y + dy * 5.5)))
            XCTAssertTrue(ink.contains(CGPoint(x: x + dx * 5.5, y: y + dy * 25)))
            XCTAssertFalse(ink.contains(CGPoint(x: x + dx * 5, y: y + dy * 5)))
            XCTAssertTrue(ink.contains(CGPoint(x: x + dx * 6, y: y + dy * 6)))
            XCTAssertFalse(ink.contains(CGPoint(x: inset.midX, y: inset.midY)))
        }
        let visible = MissionMarks.origin(on: inset, in: screen, avoiding: [topLeft])
        XCTAssertEqual(visible.count, 3)
        XCTAssertNil(visible[.topLeft])
        XCTAssertEqual(MissionMarks.origin(on: tile, in: screen, avoiding: []).count, 2)
        let label = try XCTUnwrap(MissionMarks.label(on: tile, width: 320, in: screen, avoiding: []))
        XCTAssertTrue(tile.contains(label))
        XCTAssertTrue(MissionMarks.origin(on: inset, in: screen, avoiding: [inset]).isEmpty)
        XCTAssertNil(MissionMarks.label(on: tile, width: 120, in: screen, avoiding: [tile]))
    }

    func testCloseHoverTracksThumbnailExceptForVisibleButton() {
        let root = AXUIElementCreateApplication(getpid())
        func item(_ id: CGWindowID, x: CGFloat) -> OverviewItem {
            let frame = CGRect(x: x, y: 0, width: 100, height: 100)
            return OverviewItem(element: root, target: WindowTarget(pid: getpid(), number: id),
                                frame: frame, live: frame, display: 1)
        }
        let left = item(1, x: -105)
        let right = item(2, x: 0)
        let snapshot = OverviewSnapshot(process: getpid(), root: root, items: [left, right])
        func hover(_ x: CGFloat, _ y: CGFloat, after previous: OverviewItem?) -> OverviewItem? {
            snapshot.cross(at: CGPoint(x: x, y: y), previous: previous) { point in
                snapshot.items.first { $0.frame.contains(point) }
            }
        }

        XCTAssertNil(hover(103, 50, after: nil))
        let active = hover(99, 50, after: nil)
        XCTAssertTrue(right.matches(active))
        XCTAssertNil(hover(100, 50, after: active))
        XCTAssertNil(hover(-3, 0, after: nil))
        XCTAssertTrue(right.matches(hover(-3, 0, after: active)))
        XCTAssertTrue(left.matches(hover(-6, 0, after: active)))
    }

    private func tile(
        _ id: CGWindowID, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 100, _ height: CGFloat = 100
    ) -> MissionTile {
        MissionTile(id: id, frame: CGRect(x: x, y: y, width: width, height: height))
    }

    private func order(_ tiles: [MissionTile]) -> [CGWindowID] {
        MissionGeometry.ordered(tiles).map(\.id)
    }

    func testOverviewAllowsOnlyTheCurrentSettingsWindowAndNeverQuitsPull() {
        let options = Preferences()
        let settings = WindowTarget(pid: getpid(), number: 7)
        let overlay = WindowTarget(pid: getpid(), number: 8)
        XCTAssertTrue(options.excludes(settings.pid))
        XCTAssertTrue(settings.allowsOverview(options, settings: settings))
        XCTAssertFalse(settings.allowsOverview(options, settings: settings, quit: true))
        XCTAssertFalse(overlay.allowsOverview(options, settings: settings))
        XCTAssertFalse(settings.allowsOverview(options, settings: nil))
        XCTAssertFalse(settings.allowsOverview(options, settings: WindowTarget(pid: getpid() + 1, number: 7)))
    }

    func testGridIsReadDownEachColumnFromTheLeft() {
        let grid = [
            tile(6, 200, 100, 60, 60), tile(3, 200, 0, 60, 60), tile(4, 0, 100, 60, 60),
            tile(2, 100, 0, 60, 60), tile(1, 0, 0, 60, 60), tile(5, 100, 100, 60, 60),
        ]
        XCTAssertEqual(order(grid), [1, 4, 2, 5, 3, 6])
        XCTAssertEqual(order([grid[0]]), [6])
        XCTAssertEqual(order([]), [])
    }

    func testStaggeredColumnsAndOverlappingStacks() {
        XCTAssertEqual(
            order([
                tile(4, 130, 100, 60, 80), tile(2, 0, 100, 60, 80),
                tile(3, 120, 0, 80, 80), tile(1, 10, 0, 80, 80),
            ]), [1, 2, 3, 4])
        XCTAssertEqual(order([tile(2, 0, 100, 100, 60), tile(1, 2, 0, 100, 60)]), [1, 2])
        XCTAssertEqual(
            order([
                tile(3, 0, 80, 60, 60), tile(1, 0, 0, 60, 60), tile(2, 0, 40, 60, 60),
            ]), [1, 2, 3])
        XCTAssertEqual(order([tile(20, 0, 0), tile(10, 0, 0)]), [10, 20])
    }

    func testColumnSpanResistsOutliersAndChainedOffsets() {
        XCTAssertEqual(
            order([
                tile(1, 0, 100, 60, 60), tile(2, 100, 0, 60, 60), tile(3, 1000, 0, 60, 60),
            ]), [1, 2, 3])
        XCTAssertEqual(
            order([
                tile(3, 120, 0, 100, 60), tile(2, 60, 100, 100, 60), tile(1, 0, 0, 100, 60),
            ]), [1, 2, 3])
        XCTAssertEqual(
            order([
                tile(1, 0, 100), tile(2, 60, 200), tile(3, 120, 0), tile(4, 400, 0),
            ]), [1, 2, 3, 4])
    }

    func testOnlySupportedMiddleWindowsJoinAnExistingColumn() {
        let column = [tile(1, 0, 0), tile(2, 0, 300)]
        XCTAssertEqual(order(column + [tile(3, 60, 150)]), [1, 3, 2])
        XCTAssertEqual(order(column + [tile(3, 70, 150)]), [1, 2, 3])
        XCTAssertEqual(order(column + [tile(3, 60, 20)]), [1, 2, 3])
        XCTAssertEqual(order(column + [tile(3, 60, 450)]), [1, 2, 3])
        XCTAssertEqual(
            order([
                tile(1, 0, 0, 100, 80), tile(2, 0, 300, 100, 80),
                tile(3, 60, 110, 100, 80), tile(4, 120, 220, 100, 80),
            ]), [1, 3, 2, 4])
    }

    func testMissionTabScreenshotLayoutsAcrossScalesAndDisplayOrigins() {
        let layouts: [([MissionTile], [CGWindowID])] = [
            (
                [
                    tile(4, 1215, 543, 818, 466), tile(2, 758, 64, 830, 466),
                    tile(3, 413, 603, 792, 466), tile(1, 11, 122, 740, 472),
                ], [1, 3, 2, 4]
            ),
            (
                [
                    tile(2, 1204, 111, 833, 477), tile(3, 765, 598, 840, 471),
                    tile(4, 396, 64, 801, 471), tile(1, 14, 549, 740, 472),
                ], [1, 4, 3, 2]
            ),
            (
                [
                    tile(1, 13, 61, 583, 373), tile(2, 14, 562, 577, 366),
                    tile(3, 776, 96, 400, 250), tile(4, 603, 442, 575, 366),
                    tile(5, 669, 861, 437, 269), tile(6, 1189, 63, 654, 389),
                    tile(7, 1615, 464, 419, 296), tile(8, 1189, 771, 624, 367),
                ], [1, 2, 3, 4, 5, 6, 7, 8]
            ),
            (
                [
                    tile(1, 14, 65, 548, 349), tile(2, 142, 648, 381, 239),
                    tile(3, 570, 62, 553, 355), tile(4, 555, 427, 548, 349),
                    tile(5, 552, 808, 416, 256), tile(6, 1130, 62, 622, 371),
                    tile(7, 1443, 444, 592, 348), tile(8, 1035, 790, 397, 279),
                ], [1, 2, 3, 4, 5, 6, 7, 8]
            ),
        ]
        for (tiles, expected) in layouts {
            XCTAssertEqual(order(tiles), expected)
            for scale: CGFloat in [0.5, 1, 2.5] {
                for jitter: CGFloat in [-8, 0, 8] {
                    let shifted = tiles.enumerated().reversed().map { index, original in
                        let f = original.frame
                        let dx = index.isMultiple(of: 2) ? -jitter : jitter
                        return tile(
                            original.id, -2400 + (f.minX + dx) * scale, 300 + f.minY * scale,
                            f.width * scale, f.height * scale)
                    }
                    XCTAssertEqual(order(shifted), expected, "scale=\(scale), jitter=\(jitter)")
                }
            }
        }
    }

    func testPointerUsesHalfOpenEdgesAndPrefersTheUniqueHit() throws {
        XCTAssertNil(MissionGeometry.pointer(.zero, in: []))
        let left = tile(1, -10, 0, 10, 100)
        let right = tile(2, 0, 0)
        let hit = try XCTUnwrap(MissionGeometry.pointer(CGPoint(x: 0, y: 50), in: [left, right]))
        XCTAssertEqual(hit.index, 1)
        XCTAssertTrue(hit.hit)
        XCTAssertEqual(MissionGeometry.pointer(.zero, in: [right])?.hit, true)
        XCTAssertEqual(MissionGeometry.pointer(CGPoint(x: 0, y: 100), in: [right])?.hit, false)
    }

    func testPointerRanksByEdgeThenCentreThenInputOrder() throws {
        let outside = try XCTUnwrap(
            MissionGeometry.pointer(
                .zero,
                in: [
                    tile(1, 10, -5, 10, 10), tile(2, -1002, -50, 1000, 100),
                ]))
        XCTAssertEqual(outside.index, 1)
        XCTAssertFalse(outside.hit)

        let overlap = try XCTUnwrap(
            MissionGeometry.pointer(
                CGPoint(x: 80, y: 50),
                in: [
                    tile(1, 0, 0), tile(2, 40, 0),
                ]))
        XCTAssertEqual(overlap.index, 1)
        XCTAssertFalse(overlap.hit)
        let tie = try XCTUnwrap(MissionGeometry.pointer(.zero, in: [tile(2, 0, 0), tile(1, 0, 0)]))
        XCTAssertEqual(tie.index, 0)
        XCTAssertFalse(tie.hit)
    }

    func testExposedPointUsesLargestRemainingStrip() {
        let target = tile(1, 0, 0)
        XCTAssertEqual(MissionGeometry.exposedPoint(for: target, among: [target]), CGPoint(x: 50, y: 50))
        let group = [target, tile(2, 30, 0)]
        XCTAssertEqual(MissionGeometry.exposedPoint(for: target, among: group), CGPoint(x: 15, y: 50))
        let covered = group + [tile(3, 0, 20, 30, 30)]
        XCTAssertEqual(MissionGeometry.exposedPoint(for: target, among: covered), CGPoint(x: 15, y: 75))
        XCTAssertNil(MissionGeometry.exposedPoint(for: target, among: [target, tile(2, -10, -10, 120, 120)]))
    }

    func testExposedPointRejectsCutPiecesNarrowerThanEightPoints() {
        let target = tile(1, 0, 0)
        XCTAssertNil(MissionGeometry.exposedPoint(for: target, among: [tile(2, 7, 0)]))
        XCTAssertNil(MissionGeometry.exposedPoint(for: target, among: [tile(2, 0, 7)]))
        XCTAssertEqual(MissionGeometry.exposedPoint(for: target, among: [tile(2, 8, 0)]), CGPoint(x: 4, y: 50))
    }

    func testStabilityMatchesByIDAndAllowsTwoPointsPerComponent() {
        let a = tile(1, 100, 10, 50, 50)
        let b = tile(2, 200, 10, 50, 50)
        XCTAssertFalse(MissionGeometry.stable([], []))
        XCTAssertFalse(MissionGeometry.stable([a], [a, b]))
        XCTAssertFalse(MissionGeometry.stable([a], [tile(3, 100, 10, 50, 50)]))
        XCTAssertTrue(MissionGeometry.stable([a, b], [a, b]))
        XCTAssertTrue(MissionGeometry.stable([a, b], [b, tile(1, 102, 8, 52, 48)]))
        XCTAssertFalse(MissionGeometry.stable([a, b], [a, tile(2, 250, 10, 50, 50)]))
        XCTAssertFalse(MissionGeometry.stable([a], [tile(1, 100, 10, 50, 47.9)]))
    }

    func testLandingToleranceUsesOneEighthOfShorterTargetSideCappedAt24() {
        let small = CGRect(x: 200, y: 0, width: 50, height: 50)
        XCTAssertTrue(MissionGeometry.landed(small, live: CGRect(x: 201, y: 0, width: 51, height: 50)))
        XCTAssertFalse(MissionGeometry.landed(small, live: CGRect(x: 800, y: 0, width: 850, height: 600)))
        let wide = CGRect(x: 0, y: 0, width: 300, height: 80)
        XCTAssertTrue(MissionGeometry.landed(wide, live: CGRect(x: 10, y: -10, width: 310, height: 70)))
        XCTAssertFalse(MissionGeometry.landed(wide, live: CGRect(x: 0, y: 0, width: 300, height: 90.1)))
        let large = CGRect(x: 0, y: 0, width: 600, height: 500)
        XCTAssertTrue(MissionGeometry.landed(large, live: large.offsetBy(dx: -24, dy: 24)))
        XCTAssertFalse(MissionGeometry.landed(large, live: large.offsetBy(dx: 0, dy: 24.1)))
    }
}

extension MissionGeometryTests {
    func testScreenHistoryAlternatingFocus() {
        let a = WindowTarget(pid: 1, number: 1), b = WindowTarget(pid: 1, number: 2)
        let c = WindowTarget(pid: 1, number: 3), d = WindowTarget(pid: 2, number: 4)
        let e = WindowTarget(pid: 2, number: 5)
        let left = CGRect(x: -800, y: 0, width: 800, height: 600)
        let right = left.offsetBy(dx: 800, dy: 0)
        var history = ScreenHistory()
        history.remember(e, on: 2)
        history.remember(b, on: 1)
        history.remember(d, on: 2)
        history.remember(a, on: 1)
        history.remember(c, on: 2)
        func entries(_ smart: Bool) -> [CGDirectDisplayID: ScreenHistory.Entry] {
            history.entries(
                candidates: [1: [a, b], 2: [c, e, d]],
                stack: [(a, left), (b, left), (c, right.insetBy(dx: 300, dy: 0)),
                        (e, right.insetBy(dx: 200, dy: 0)), (d, CGRect(x: 10, y: 0, width: 100, height: 100))],
                displays: [1: left, 2: right], smartQuickSwitch: smart)
        }
        let both = entries(true)
        XCTAssertEqual(both[1]?.current, a)
        XCTAssertEqual(both[1]?.recent, [b])
        XCTAssertEqual(both[2]?.current, c)
        XCTAssertEqual(both[2]?.recent, [e, d])
        XCTAssertEqual(entries(false)[2]?.recent, [d, e])
        history.remember(b, on: 1)
        XCTAssertEqual(entries(true)[1]?.recent, [a])
        XCTAssertEqual(entries(true)[2]?.recent, [e, d])
    }

    func testScreenHistoryMovedClosedAndDisconnected() {
        let a = WindowTarget(pid: 1, number: 1), b = WindowTarget(pid: 1, number: 2)
        let c = WindowTarget(pid: 2, number: 3)
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        var history = ScreenHistory()
        history.remember(b, on: 1)
        history.remember(c, on: 2)
        history.remember(a, on: 1)
        let moved = history.entries(candidates: [1: [b], 2: [a, c]], stack: [],
                                    displays: [1: frame, 2: frame.offsetBy(dx: 800, dy: 0)], smartQuickSwitch: true)
        XCTAssertEqual(moved[1]?.current, b)
        XCTAssertEqual(moved[1]?.recent, [])
        XCTAssertEqual(moved[2]?.current, c)
        XCTAssertEqual(moved[2]?.recent, [a])
        let remaining = history.entries(candidates: [1: [a, b]], stack: [], displays: [1: frame],
                                        smartQuickSwitch: true)
        XCTAssertNil(remaining[2])
        XCTAssertEqual(remaining[1]?.current, b)
        XCTAssertEqual(remaining[1]?.recent, [a])
    }
}
