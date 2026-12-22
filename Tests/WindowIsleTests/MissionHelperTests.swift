import XCTest
@testable import Pull

final class MissionHelperTests: XCTestCase {
    let helper = WindowTarget(pid: 1570, number: 129)
    let standard = WindowTarget(pid: 1570, number: 115)
    let chat = WindowTarget(pid: 2346, number: 253)
    let hidden = WindowTarget(pid: 17, number: 60)
    let left = CGRect(x: 10, y: 40, width: 950, height: 1390)
    let right = CGRect(x: 976, y: 43, width: 1567, height: 1390)
    let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)

    func testOnlyAdjacentExactPairsWithPositiveAXProofAreCollapsed() {
        let stack: [WindowSwap.Surface] = [(helper, left), (standard, left), (chat, right)]
        let real = FixedHelpers(stack) { _ in false }
        XCTAssertEqual(real.windows.map(\.target), [helper, standard, chat])
        XCTAssertTrue(real.pending.isEmpty)
        let unknown = FixedHelpers(stack) { _ in nil }
        XCTAssertEqual(unknown.windows.map(\.target), [helper, standard, chat])
        XCTAssertEqual(unknown.pending, [helper])
        let protected: [[WindowSwap.Surface]] = [
            [(helper, left), (standard, left.offsetBy(dx: 1, dy: 0))],
            [(helper, left), (chat, left)],
            [(helper, left), (chat, right), (standard, left)]
        ]
        for layers in protected {
            let result = FixedHelpers(layers) { _ in XCTFail("Not a potential helper pair"); return true }
            XCTAssertEqual(result.windows.map(\.target), layers.map(\.target))
        }
    }

    func testFocusedHelperPreservesPerDisplayOrderWithoutDuplicateEntries() {
        var recents = WindowRecents()
        var history = ScreenHistory()
        for target in [standard, chat, helper] {
            recents.remember(target)
            history.remember(target, on: 1)
        }
        history.remember(hidden, on: 2)
        let aliases = [helper: standard]
        recents.normalize(aliases)
        history.normalize(aliases)
        XCTAssertEqual(recents.history, [standard, chat])
        let entries = history.entries(candidates: [1: [chat, standard], 2: [hidden]],
                                      stack: [(standard, left), (chat, right)],
                                      displays: [1: screen, 2: screen.offsetBy(dx: 0, dy: 1440)],
                                      smartQuickSwitch: true)
        XCTAssertEqual(entries[1]?.current, standard)
        XCTAssertEqual(entries[1]?.recent, [chat])
        XCTAssertEqual(entries[2]?.current, hidden)
    }

    func testVisiblePairDoesNotOutrankARealCover() {
        let stack: [WindowSwap.Surface] = [(helper, left), (standard, left), (chat, right)]
        let checked = FixedHelpers(stack) { $0.front == self.helper && $0.back == self.standard }
        let clean = checked.windows
        XCTAssertEqual(clean.map(\.target), [standard, chat])
        XCTAssertTrue(MissionGeometry.wallpaperWeights(stack: clean, screen: screen).isEmpty)
        var history = ScreenHistory()
        for id in [hidden, standard, chat] { history.remember(id, on: 1) }
        history.remember(helper, on: 1)
        history.remember(chat, on: 1)
        history.normalize(checked.aliases)
        func entry(_ smart: Bool, _ stack: [WindowSwap.Surface]) -> ScreenHistory.Entry? {
            history.entries(candidates: [1: stack.map(\.target)], stack: stack, displays: [1: screen],
                            smartQuickSwitch: smart)[1]
        }
        let layered = clean + [(hidden, right)]
        XCTAssertEqual(entry(true, layered)?.recent, [hidden, standard])
        XCTAssertEqual(entry(false, layered)?.recent, [standard, hidden])
        XCTAssertEqual(entry(true, clean)?.recent, [standard])
    }
}
