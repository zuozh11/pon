import CoreGraphics
import Foundation
import PonLayout

/// Windows are identified by the owning PID and WindowServer ID. Records never
/// include screen images, window titles or other application data.
struct LayoutHistory {
    struct Slot: Equatable {
        let original: CGRect
        var placed: CGRect
    }
    struct Display: Equatable {
        let id: CGDirectDisplayID
        let area: CGRect
    }
    struct Change: Equatable {
        let target: WindowTarget
        let before: CGRect
        var after: CGRect
        let previous: Slot?
        let display: Display?

        func stillPlaced(at frame: CGRect) -> Bool {
            frame.matchesPlacement(after, tolerance: 2)
        }
    }
    // Only explicit two-window layouts have a unique partner. Physical seam
    // detection stays independent, including manually aligned and T layouts.
    typealias Pair = [WindowTarget: CGRect]
    private(set) var pairs: [Pair] = []

    mutating func connect(_ pair: Pair) {
        guard pair.count == 2 else { return }
        pairs.removeAll { old in old.keys.contains { pair[$0] != nil } }
        pairs.append(pair)
    }

    mutating func prunePairs(_ valid: (Pair) -> Bool) {
        pairs.removeAll { !valid($0) }
    }

    struct Step: Equatable {
        let token: Int
        let title: String
        var changes: [Change]
        var previousPairs: [Pair] = []

        // Match the dragged member at press time. By release it has already
        // left its recorded slot. Other members must still occupy theirs.
        func undoingDrag(_ source: WindowTarget, start: CGRect, released: CGRect) -> [Change] {
            var plan = Array(changes.reversed())
            if let i = plan.firstIndex(where: { $0.target == source }) {
                if plan[i].stillPlaced(at: start) {
                    plan[i].after = released
                } else {
                    plan.remove(at: i)
                }
            }
            return plan
        }

        func canUndo(in snapshot: [WindowSwap.Surface], excluding: (WindowTarget) -> Bool) -> Bool {
            changes.contains { change in
                !excluding(change.target)
                    && snapshot.contains {
                        $0.target == change.target && change.stillPlaced(at: $0.frame)
                    }
            }
        }
    }

    private(set) var slots: [WindowTarget: Slot] = [:]
    private(set) var steps: [Step] = []
    var last: Step? { steps.last }

    func saved(for target: WindowTarget, at frame: CGRect) -> Slot? {
        guard let record = slots[target], record.placed.matchesPlacement(frame, tolerance: 2)
        else { return nil }
        return record
    }

    mutating func record(
        _ target: WindowTarget, before: CGRect, after: CGRect, token: Int, title: String,
        mark: Bool = true, original: CGRect? = nil, display: Display? = nil, pairing: Bool = false
    ) {
        guard before != after || pairing else { return }
        let previous = saved(for: target, at: before)
        if steps.last?.token != token {
            if steps.count == 20 { steps.removeFirst() }
            steps.append(Step(token: token, title: title, changes: []))
        }
        let last = steps.count - 1
        if let pair = pairs.first(where: { $0[target] != nil }) {
            if pair[target]?.matchesPlacement(before, tolerance: 2) == true,
                !steps[last].previousPairs.contains(pair)
            {
                steps[last].previousPairs.append(pair)
            }
            pairs.removeAll { $0 == pair }
        }
        if let index = steps[last].changes.firstIndex(where: { $0.target == target }) {
            steps[last].changes[index].after = after
        } else {
            steps[last].changes.append(
                Change(
                    target: target, before: before, after: after,
                    previous: previous, display: display))
        }
        if mark {
            if slots.count >= 128, slots[target] == nil, let first = slots.keys.first {
                slots[first] = nil
            }
            slots[target] = Slot(original: original ?? previous?.original ?? before, placed: after)
        } else {
            slots[target] = nil
        }
    }

    mutating func retract(_ target: WindowTarget, token: Int) {
        guard let last = steps.last, last.token == token,
            let index = last.changes.firstIndex(where: { $0.target == target })
        else { return }
        slots[target] = last.changes[index].previous
        steps[steps.count - 1].changes.remove(at: index)
        if steps.last?.changes.isEmpty == true { steps.removeLast() }
    }

    // Consume each member independently. A transient AX miss is retryable,
    // a closed or deliberately moved window must never be targeted again.
    mutating func finishUndo(restored: [WindowTarget: CGRect], retry: Set<WindowTarget>) {
        guard var step = steps.popLast() else { return }
        for change in step.changes where !retry.contains(change.target) {
            if let actual = restored[change.target], var previous = change.previous {
                previous.placed = actual
                slots[change.target] = previous
            } else {
                slots[change.target] = nil
            }
        }
        pairs.removeAll { pair in pair.keys.contains { restored[$0] != nil } }
        for pair in step.previousPairs where pair.keys.contains(where: { restored[$0] != nil }) {
            guard
                pair.allSatisfy({ id, frame in
                    (restored[id] ?? id.currentFrame)?.matchesPlacement(frame, tolerance: 2) == true
                }), !pairs.contains(where: { other in other.keys.contains { pair[$0] != nil } })
            else { continue }
            connect(pair)
        }
        step.changes.removeAll { !retry.contains($0.target) }
        if !step.changes.isEmpty { steps.append(step) }
    }
}
