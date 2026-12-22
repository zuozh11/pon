import AppKit
import PonLayout

/// One gesture can finish several windows, including later companion choices.
/// Only contacts actually celebrated in this gesture suppress a landing.
@MainActor
struct LayoutArrival {
    private var ticket: Int?
    private var cancelled: Int?
    private var expected: [WindowTarget: CGRect] = [:]
    private var played: [SeamArrival.Pair] = []

    private mutating func begin(_ token: Int) {
        guard ticket != token else { return }
        self = LayoutArrival()
        ticket = token
    }

    mutating func cancel(_ token: Int?) {
        self = LayoutArrival()
        cancelled = token
    }

    @discardableResult
    mutating func landed(_ target: WindowTarget, at frame: CGRect, token: Int) -> Bool {
        guard token != cancelled else { return false }
        begin(token)
        expected[target] = frame
        return true
    }

    @discardableResult
    mutating func remember(_ split: VisibleSplit, token: Int) -> Bool {
        guard token != cancelled else { return false }
        begin(token)
        let pair = SeamArrival.Pair(split)
        guard !played.contains(where: { SeamArrival.continuous($0, pair) }) else { return false }
        played.append(pair)
        return true
    }

    func presented(in stack: [WindowSwap.Surface]) -> Bool {
        expected.allSatisfy { target, frame in
            stack.first { $0.target == target }?.frame.matchesPlacement(frame) == true
        }
    }

    mutating func consume(
        token: Int, windows: [WindowSwap.Surface], screens: [DragDisplay], options: Preferences,
        covers: [CGRect] = [], reserved: [CGRect] = []
    ) -> [VisibleSplit] {
        guard ticket == token else { return [] }
        defer { expected.removeAll(keepingCapacity: true) }
        guard options.divider, options.animate, presented(in: windows) else { return [] }
        var results: [VisibleSplit] = []
        for index in windows.indices where expected[windows[index].target] != nil {
            for screen in screens where screen.frame.intersects(windows[index].frame) {
                let others = screens.map(\.frame).filter { $0 != screen.frame }
                let matches = VisibleSplit.liveAll(
                    for: index, windows: windows, screen: screen.frame,
                    options: options, workArea: screen.workArea, otherScreens: others)
                for match in matches where !match.previewOnly {
                    // Reuse the actual hit test. A projected approach or a
                    // hidden slot under a pending picker isn't a usable grip.
                    guard
                        let split = VisibleSplit.at(
                            match.hintCenter, windows: windows, screen: screen.frame,
                            options: options, workArea: screen.workArea, otherScreens: others),
                        split.targets == match.targets, split.seam.vertical == match.seam.vertical,
                        split.hoverHandle(at: split.hintCenter) != nil,
                        !covers.contains(where: { $0.contains(split.hintCenter) }),
                        !reserved.contains(where: { slot in
                            split.seam.frames.contains { slot.contains($0.center) }
                        }),
                        remember(split, token: token)
                    else { continue }
                    results.append(split)
                }
            }
        }
        return results
    }
}
