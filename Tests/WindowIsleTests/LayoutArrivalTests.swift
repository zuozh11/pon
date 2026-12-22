import XCTest
@testable import Pull

@MainActor final class LayoutArrivalTests: XCTestCase {
    private let a = WindowTarget(pid: 101, number: 11)
    private let b = WindowTarget(pid: 102, number: 12)
    private let c = WindowTarget(pid: 103, number: 13)
    private let screen = DragDisplay(frame: CGRect(x: 0, y: 0, width: 3337, height: 1397),
                                     workArea: CGRect(x: 0, y: 30, width: 3337, height: 1367))

    func testSameFrameHelperIsNotAChoiceOrTheDraggedWindowsOwnNeighbor() async throws {
        let helper = WindowTarget(pid: 1570, number: 129)
        let left = WindowTarget(pid: 1570, number: 115)
        let right = WindowTarget(pid: 2346, number: 253)
        let area = CGRect(x: 0, y: 30, width: 2560, height: 1410)
        let frame = CGRect(x: 10, y: 40, width: 1117, height: 1390)
        let stack: [WindowSwap.Surface] = [(helper, frame), (left, frame),
            (right, CGRect(x: 1140, y: 40, width: 1410, height: 1390))]
        let filter: @Sendable ([WindowSwap.Surface]) -> [WindowSwap.Surface] = { windows in
            XCTAssertFalse(Thread.isMainThread)
            return FixedHelpers(windows) { $0.front == helper && $0.back == left }.windows
        }
        for source in [left, right] {
            let candidates = Set(stack.map(\.target)).subtracting([source])
            var result: Set<WindowTarget>?
            let check = WindowTarget.checkHelpers(in: stack, candidates: candidates, filter: filter) { result = $0 }
            await check?.value
            XCTAssertEqual(result, [source == left ? right : left])
        }
        let cancelled = WindowTarget.checkHelpers(in: stack, candidates: [helper], filter: filter) { _ in XCTFail() }
        cancelled?.cancel()
        await cancelled?.value
        func fitted(_ verified: WindowTarget?) -> CGRect? {
            let neighbors = TilingEngine.exposedNeighbors(in: stack, source: left, helper: verified, options: Preferences())
            return Tile.right.smartFill(in: area, gap: 10, neighbors: neighbors)
        }
        XCTAssertEqual(fitted(nil)?.minX, 1137)
        XCTAssertNil(fitted(helper))
        let display = DragDisplay(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), workArea: area)
        var arrival = LayoutArrival()
        arrival.landed(left, at: frame, token: 1)
        let clean = FixedHelpers(stack) { $0.front == helper && $0.back == left }.windows
        XCTAssertEqual(arrival.consume(token: 1, windows: clean, screens: [display], options: Preferences())
            .first?.targets, [left, right])
    }

    func testPickerCompletesAnEarlierPairOnlyAfterClosingAndSameGestureDoesNotReplay() throws {
        let left = Tile.left.frame(screen.workArea)
        let right = Tile.right.frame(screen.workArea)
        let pair: [WindowSwap.Surface] = [(a, left), (b, right)]
        var state = LayoutArrival()
        func land(_ id: WindowTarget, _ frame: CGRect, token: Int = 1,
                  stack: [WindowSwap.Surface]? = nil, slots: [CGRect] = []) -> [VisibleSplit] {
            state.landed(id, at: frame, token: token)
            return state.consume(token: token, windows: stack ?? pair, screens: [screen],
                                 options: Preferences(), reserved: slots)
        }
        XCTAssertTrue(land(b, right, stack: [(a, left.insetBy(dx: 70, dy: 0)), (b, right)]).isEmpty)
        XCTAssertTrue(land(b, right, slots: [left]).isEmpty)
        let result = land(a, left)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(try XCTUnwrap(result.first).targets, [a, b])
        XCTAssertTrue(land(a, left).isEmpty)
        state.cancel(1)
        XCTAssertFalse(state.landed(b, at: right, token: 1))
        XCTAssertTrue(land(b, right, token: 1).isEmpty)
        XCTAssertEqual(land(b, right, token: 2).count, 1)
        state.remember(result[0], token: 3) // A real contact already fired before this drop.
        XCTAssertTrue(land(a, left, token: 3).isEmpty)
    }

    func testMultiWindowLandingCoalescesBothSidesAndKeepsIndependentSeams() {
        let frames = [Tile.left, .tr, .br].map { $0.frame(screen.workArea) }
        let stack: [WindowSwap.Surface] = [(a, frames[0]), (b, frames[1]), (c, frames[2])]
        var state = LayoutArrival()
        for item in stack { state.landed(item.target, at: item.frame, token: 4) }
        let splits = state.consume(token: 4, windows: stack, screens: [screen], options: Preferences())
        XCTAssertEqual(splits.count, 2)
        XCTAssertEqual(splits.first { $0.seam.vertical }?.targets, [a, b, c])
        XCTAssertEqual(splits.first { !$0.seam.vertical }?.targets, [b, c])
        XCTAssertTrue(splits.allSatisfy { $0.hoverHandle(at: $0.hintCenter) != nil })
    }

    func testStalePresentationCoverNoOpAndSettingsNeverCelebrate() {
        let left = Tile.left.frame(screen.workArea)
        let right = Tile.right.frame(screen.workArea)
        let stack: [WindowSwap.Surface] = [(a, left), (b, right)]
        let cover = CGRect(x: left.maxX - 20, y: 0, width: 60, height: screen.frame.height)
        var state = LayoutArrival()
        state.landed(a, at: left, token: 5)
        XCTAssertFalse(state.presented(in: [(a, left.offsetBy(dx: 45, dy: 0)), (b, right)]))
        XCTAssertFalse(state.presented(in: [(c, left), (b, right)]))
        XCTAssertTrue(state.consume(token: 4, windows: stack, screens: [screen], options: Preferences()).isEmpty)
        XCTAssertTrue(state.consume(token: 5, windows: [(c, cover)] + stack, screens: [screen], options: Preferences()).isEmpty)
        state.landed(a, at: left, token: 5)
        XCTAssertTrue(state.consume(token: 5, windows: stack, screens: [screen], options: Preferences(), covers: [cover]).isEmpty)
        for divider in [false, true] {
            var options = Preferences()
            options.divider = divider
            options.animate = !divider
            state.landed(a, at: left, token: 5)
            XCTAssertTrue(state.consume(token: 5, windows: stack, screens: [screen], options: options).isEmpty)
        }
        XCTAssertTrue(state.consume(token: 5, windows: stack, screens: [screen], options: Preferences()).isEmpty)
    }
}
