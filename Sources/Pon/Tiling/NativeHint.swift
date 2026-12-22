import AppKit
import PonLayout

// This stack drives a noninteractive hint only. Pressing the actual handle
// still resolves the live windows and the exposed seam again.
struct NativeHintSnapshot: Sendable {
    private let stack: [WindowSwap.Surface]
    let index: Int
    var source: WindowSwap.Surface { stack[index] }

    init?(source: WindowTarget, in stack: [WindowSwap.Surface]) {
        guard let index = stack.firstIndex(where: { $0.target == source }) else { return nil }
        self.stack = stack
        self.index = index
    }

    // Native resize handles extend beyond the visible window. An AX hit
    // inside the next window must not redirect the hint to that window.
    init?(press: CGPoint, in stack: [WindowSwap.Surface]) {
        guard
            let index = stack.firstIndex(where: {
                $0.frame.insetBy(dx: -8, dy: -8).contains(press)
            })
        else { return nil }
        self.stack = stack
        self.index = index
    }

    func changed(_ window: WindowTarget?, frame: CGRect?) -> Bool {
        guard window == source.target, let frame, frame.isUsable else { return false }
        return !frame.matchesPlacement(source.frame, tolerance: 2)
    }

    // Do not spend the first in-range tick on prediction alone. This uses
    // only the press snapshot; the measured, exposed seam still decides.
    func entersRange(from previous: CGRect, press: CGPoint, point: CGPoint, spacing: CGFloat) -> Bool {
        let projected = source.frame.offsetBy(dx: point.x - press.x, dy: point.y - press.y)
        return stack.indices.contains { i in
            i != index && SplitSeam.probe(for: projected, beside: stack[i].frame, spacing: spacing) != nil
                && SplitSeam.probe(for: previous, beside: stack[i].frame, spacing: spacing) == nil
        }
    }

    // Visual estimate only. A new seam still requires an observed frame.
    func preview(
        from press: CGPoint, to point: CGPoint, measured: (point: CGPoint, frame: CGRect)? = nil,
        moving: Bool = false
    ) -> [WindowSwap.Surface] {
        updating(projectedFrame(from: press, to: point, measured: measured, moving: moving))
    }

    func projectedFrame(
        from press: CGPoint, to point: CGPoint, measured: (point: CGPoint, frame: CGRect)? = nil,
        moving: Bool
    ) -> CGRect {
        // Native alignment can change the distance from the pointer to the
        // window. Keep the original edge hit but rebase travel after a read.
        let start = measured?.frame ?? source.frame
        let origin = measured?.point ?? press
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        func edge(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> ResizeTarget.Band {
            abs(value - lower) <= 8 ? .start : abs(value - upper) <= 8 ? .end : .middle
        }
        let target = ResizeTarget(
            column: edge(press.x, source.frame.minX, source.frame.maxX),
            row: edge(press.y, source.frame.minY, source.frame.maxY))
        if moving || target == .move { return start.offsetBy(dx: dx, dy: dy) }
        let size = CGSize(
            width: max(1, start.width + dx * CGFloat(target.column.rawValue)),
            height: max(1, start.height + dy * CGFloat(target.row.rawValue)))
        return target.anchored(size: size, in: start)
    }

    @MainActor
    func confirmsContact(
        frame: CGRect, from press: CGPoint, request: CGPoint, latest: CGPoint, moving: Bool,
        observed: [VisibleSplit], matches: ([WindowSwap.Surface]) -> [VisibleSplit]
    ) -> Bool {
        let current = projectedFrame(from: press, to: latest, moving: moving)
        if frame == current { return true }
        guard !observed.isEmpty else { return false }
        // A handle inset or rounding can move an edge by a point or two.
        // A read stuck at the request (or moving back) is not confirmation.
        let prior = projectedFrame(from: press, to: request, moving: moving)
        func tracks(_ from: CGFloat, _ actual: CGFloat, _ to: CGFloat) -> Bool {
            abs(actual - to) <= 2 && (from == to || (actual - from) * (to - from) > 0)
        }
        guard prior != current,
            tracks(prior.minX, frame.minX, current.minX), tracks(prior.maxX, frame.maxX, current.maxX),
            tracks(prior.minY, frame.minY, current.minY), tracks(prior.maxY, frame.maxY, current.maxY)
        else { return false }
        // Reuse the same stack and visibility rules. The extra match is
        // confined to short, overlapping reads near an actual contact.
        let expected = matches(updating(current))
        return observed.count == expected.count
            && observed.allSatisfy { split in
                !split.previewOnly
                    && expected.contains {
                        !$0.previewOnly && SeamArrival.Pair($0) == SeamArrival.Pair(split)
                    }
            }
    }

    // Quartz takes raw window IDs. Validate the one requested window before
    // substituting its visible geometry for a lagging accessibility read.
    func entryFrame(describe: (CFArray) -> CFArray? = { CGWindowListCreateDescriptionFromArray($0) }) -> CGRect? {
        let target = source.target
        var id = UnsafeRawPointer(bitPattern: UInt(target.number))
        guard id != nil, let ids = CFArrayCreate(nil, &id, 1, nil),
            let rows = describe(ids) as? [[String: Any]], rows.count == 1,
            let row = rows.first, row["kCGWindowIsOnscreen"] as? Bool == true,
            row["kCGWindowLayer"] as? Int == 0,
            let frame = target.presentedFrame(in: row), frame.size == source.frame.size
        else { return nil }
        return frame
    }

    func updating(_ frame: CGRect?) -> [WindowSwap.Surface] {
        guard let frame, frame.isUsable else { return [] }
        var windows = stack
        windows[index].frame = frame
        return windows
    }
}

// A mouse event can precede the WindowServer commit by several refreshes.
// Keep checking briefly after the last movement, including after a failed read.
struct NativeHintClock {
    enum Step { case follow, check, idle }
    private(set) var point = CGPoint.zero
    private(set) var generation = 0
    private var rendered: Int?
    var hasPendingMove: Bool { rendered != generation }
    private var travel = CGVector.zero
    private(set) var reversal = 0
    private(set) var slow = false

    enum Use { case present, anchor, evidence }

    func use(request: Self, elapsed: TimeInterval, interval: TimeInterval) -> Use {
        guard reversal == request.reversal else { return .evidence }
        if elapsed > 2 * interval {
            // Even on a consistently slow display, a second stationary check
            // must eventually correct the preview. Never do this across input.
            return generation == request.generation && request.checks >= 2 ? .present : .evidence
        }
        if generation != request.generation, elapsed >= interval || rendered != request.rendered {
            return .anchor
        }
        return .present
    }
    func contactUse(
        request: Self, elapsed: TimeInterval, interval: TimeInterval,
        matchesLatest: @autoclosure () -> Bool
    ) -> Use {
        let result = use(request: request, elapsed: elapsed, interval: interval)
        if result == .present, request.generation != generation, !matchesLatest() { return .anchor }
        return result
    }

    // Input may lead the compositor. Keep AX on the first crossing and
    // substitute at most one later slot if the same approach is unresolved.
    private var pendingEntry: Int?
    private(set) var sampledEntry = false

    mutating func sampleEntry(entering: Bool) -> Bool {
        guard entering, !slow, !sampledEntry else {
            pendingEntry = nil
            return false
        }
        defer { pendingEntry = reversal }
        sampledEntry = pendingEntry == reversal
        return sampledEntry
    }

    private var stoppedAt: TimeInterval = 0
    private var checks = 0
    private var resumeAt: TimeInterval = 0

    func canRead(at now: TimeInterval) -> Bool { now >= resumeAt }

    mutating func completed(at now: TimeInterval, elapsed: TimeInterval, interval: TimeInterval, empty: Bool) {
        // Avoid back-to-back slow calls. The pointer continues to animate.
        slow = elapsed >= interval || empty
        if empty {
            resumeAt = now + 0.08
        } else if elapsed > interval / 2 {
            resumeAt = now + min(0.05, elapsed * 2)
        }
    }

    mutating func move(to current: CGPoint) {
        guard point != current else { return }
        if generation > 0 {
            let dx = current.x - point.x
            let dy = current.y - point.y
            if dx * travel.dx < 0 || dy * travel.dy < 0 {
                reversal &+= 1
                resumeAt = 0
            }
            if dx != 0 { travel.dx = dx }
            if dy != 0 { travel.dy = dy }
        }
        generation &+= 1
        point = current
    }

    mutating func advance(canCheck: Bool, now: TimeInterval) -> Step {
        if rendered != generation {
            rendered = generation
            stoppedAt = now
            checks = 0
            return .follow
        }
        let delays = [0.0, 0.055, 0.14]
        guard canCheck, checks < delays.count, now - stoppedAt >= delays[checks] else { return .idle }
        checks += 1
        return .check
    }
}
