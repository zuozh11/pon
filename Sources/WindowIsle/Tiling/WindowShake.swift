import Foundation

/// Keep only the endpoints of three horizontal strokes. Measure from the
/// extremum, so tiny backtracks don't count as turns on high-rate mice.
struct WindowShake {
    private struct Sample {
        let point: CGPoint
        let time: TimeInterval
    }
    private var path: [Sample] = []

    // Center wide swings between the turns so the pointer can finish its
    // return stroke without running off the opposite side of the panel.
    var centerX: CGFloat? {
        guard path.count == 4 else { return nil }
        return (path[1].point.x + path[2].point.x) / 2
    }

    mutating func reset() { path.removeAll(keepingCapacity: true) }

    mutating func observe(_ point: CGPoint, at time: TimeInterval, screenWidth: CGFloat = 2560) -> Bool {
        let next = Sample(point: point, time: time)
        guard let last = path.last, time >= last.time, time - last.time <= 0.34,
            abs(point.y - last.point.y) <= max(30, abs(point.x - last.point.x) * 0.4)
        else {
            path = [next]
            return false
        }
        let dx = point.x - last.point.x
        if path.count == 1 {
            if abs(dx) >= 6 { path.append(next) }
            return false
        }

        let direction = last.point.x - path[path.count - 2].point.x
        if dx * direction > 0 {
            path[path.count - 1] = next
        } else if abs(dx) >= 6 {
            if path.count == 4 { path.removeFirst() }
            path.append(next)
        } else {
            return false
        }

        guard path.count == 4 else { return false }
        let start = path[0].point, first = path[1].point, second = path[2].point
        let lead = abs(first.x - start.x)
        let swing = abs(second.x - first.x)
        let back = abs(point.x - second.x)

        // Both turns must retrace a meaningful part of the preceding move.
        // A long drag followed by two small placement corrections is not a shake.
        guard swing >= 24, lead >= max(14, swing * 0.22),
            swing >= lead * 0.28, back >= max(14, swing * 0.20)
        else { return false }

        // Measure the whole gesture, not three separate speed tests. A longer
        // out-and-back earns extra time, but lingering on the return does not.
        let budget = min(0.72, max(0.48, (lead + swing) / 1200))
        guard time - path[0].time <= budget else { return false }
        let span = max(start.x, first.x, second.x, point.x) - min(start.x, first.x, second.x, point.x)
        let vertical = abs(first.y - start.y) + abs(second.y - first.y) + abs(point.y - second.y)
        return span <= screenWidth * 0.45 && vertical <= (lead + swing + back) * 0.55
            && abs(point.y - second.y) <= max(10, back * 0.65)
    }
}
