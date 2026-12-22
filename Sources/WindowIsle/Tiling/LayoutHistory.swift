import CoreGraphics
import Foundation

/// Windows are identified by the owning PID and WindowServer ID. Records never
/// include screen images, window titles or other application data.
struct LayoutHistory {
    struct Slot: Equatable {
        let original: CGRect
        var placed: CGRect
    }
    struct Change: Equatable {
        let target: WindowTarget
        let before: CGRect
        var after: CGRect
        let previous: Slot?
    }
    struct Step: Equatable {
        let token: Int
        let title: String
        var changes: [Change]

        // The dragged member already left its recorded slot. Use the released
        // frame as rollback, and restore it once, directly to its destination.
        func undoingDrag(_ source: WindowTarget, start: CGRect, released: CGRect) -> [Change]? {
            var plan = Array(changes.reversed())
            if let i = plan.firstIndex(where: { $0.target == source }) {
                guard plan[i].after.matchesPlacement(start, tolerance: 2) else { return nil }
                plan[i].after = released
            } else {
                plan.insert(Change(target: source, before: start, after: released, previous: nil), at: 0)
            }
            return plan
        }

        func matches(_ snapshot: [WindowSwap.Surface]) -> Bool {
            !changes.isEmpty && changes.allSatisfy { change in
                snapshot.contains { $0.target == change.target && $0.frame.matchesPlacement(change.after, tolerance: 2) }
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
        mark: Bool = true, original: CGRect? = nil
    ) {
        guard before != after else { return }
        let previous = saved(for: target, at: before)
        if steps.last?.token != token {
            if steps.count == 20 { steps.removeFirst() }
            steps.append(Step(token: token, title: title, changes: []))
        }
        let last = steps.count - 1
        if let index = steps[last].changes.firstIndex(where: { $0.target == target }) {
            steps[last].changes[index].after = after
        } else {
            steps[last].changes.append(Change(target: target, before: before, after: after, previous: previous))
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

    mutating func pop(restored: Bool) {
        guard let step = steps.popLast(), restored else { return }
        for change in step.changes { slots[change.target] = change.previous }
    }
}

extension CGRect {
    /// Keep the same relative grab point when pulling a snapped window free.
    func restored(size: CGSize, press: CGPoint, location: CGPoint, titleBar: Bool) -> CGRect {
        let dx = (press.x - minX) * size.width / width
        let dy = (press.y - minY) * (titleBar ? 1 : size.height / height)
        return CGRect(
            x: (location.x - dx).rounded(), y: (location.y - dy).rounded(),
            width: size.width, height: size.height)
    }

    func centered(in area: CGRect) -> CGRect {
        let width = min(width, area.width)
        let height = min(height, area.height)
        return CGRect(
            x: (area.midX - width / 2).rounded(), y: (area.midY - height / 2).rounded(),
            width: width, height: height)
    }

    func transferred(from area: CGRect, to other: CGRect, gap: CGFloat) -> CGRect {
        for tile in Tile.allCases where matchesPlacement(tile.frame(area, gap: gap)) {
            return tile.frame(other, gap: gap)
        }
        let size = CGSize(width: min(width, other.width), height: min(height, other.height))
        func offset(_ position: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
            guard from > 0 else { return (to / 2).rounded() }
            return (min(1, max(0, position / from)) * to).rounded()
        }
        let x = offset(minX - area.minX, area.width - width, other.width - size.width)
        let y = offset(minY - area.minY, area.height - height, other.height - size.height)
        return CGRect(origin: CGPoint(x: other.minX + x, y: other.minY + y), size: size)
    }
}
