import AppKit
import PonLayout

/// The pointer may continue into a flush join while the window stays still.
/// Only consume travel perpendicular to that edge. Along-edge travel and the
/// other axis of a corner drag must keep updating independently.
struct NativeHintTracking {
    private struct Hold {
        let anchor: CGFloat
        let sign: CGFloat
        var confirmed: CGFloat = 0

        mutating func observe(_ position: CGFloat) {
            confirmed = max(confirmed, min(38, sign * (position - anchor)))
        }

        func advance(to current: CGFloat, from previous: inout CGFloat) -> Bool {
            let inward = sign * (current - anchor)
            // Crossing the confirmed hold in one tick must equal visiting
            // the anchor first. Only travel beyond it moves the window.
            if confirmed > 0, inward < 0 {
                previous = anchor
                return false
            }
            guard
                (confirmed > 0 && inward <= confirmed)
                    || (sign * (current - previous) >= 0 && inward <= 38)
            else { return false }
            previous = current
            return true
        }
    }

    private(set) var sample: (point: CGPoint, frame: CGRect)?
    private var horizontal: Hold?
    private var vertical: Hold?
    private(set) var moving = false
    var freeMove: Bool { moving && horizontal == nil && vertical == nil }
    private var observedAt = -Double.infinity
    // Inclusive pointer bounds for retaining every measured contact. Crossing
    // either axis needs a single shared read, even with a verified grab.
    private var lower = CGPoint.zero
    private var upper = CGPoint.zero
    private var flushMin = CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity)
    private var flushMax = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
    private var previewInset = CGVector.zero

    // Only constrain the normal axis until the read tells us whether
    // macOS held or crossed the seam. A real overlap clears these bounds.
    func previewPoint(_ point: CGPoint) -> CGPoint {
        func bounded(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat, _ inset: CGFloat) -> CGFloat {
            let result = min(high, max(low, value))
            guard result != value, abs(result - value) <= 38 else { return value }
            // A single narrow-gap reading refines only an already clamped
            // drawing. Keep the physical crossing and sampling limits intact.
            return (result - value) * inset > 0 ? result + inset : result
        }
        return CGPoint(
            x: bounded(point.x, flushMin.x, flushMax.x, previewInset.dx),
            y: bounded(point.y, flushMin.y, flushMax.y, previewInset.dy))
    }

    func followsGrab(_ original: CGRect, press: CGPoint, point: CGPoint, now: TimeInterval) -> Bool {
        point.x >= lower.x && point.x <= upper.x && point.y >= lower.y && point.y <= upper.y
            && point.x > flushMin.x && point.x < flushMax.x && point.y > flushMin.y && point.y < flushMax.y
            && canDrawGrab(original, press: press, point: point, now: now)
    }

    // Translate only to a received pointer position. The original grab must
    // still agree with the last real frame, including on the stationary axis.
    func canDrawGrab(_ original: CGRect, press: CGPoint, point: CGPoint, now: TimeInterval) -> Bool {
        guard freeMove, let sample,
            now - observedAt <= 0.025, original.size == sample.frame.size,
            abs(point.x - sample.point.x) <= 24, abs(point.y - sample.point.y) <= 24
        else { return false }
        return abs(sample.frame.minX - original.minX - (sample.point.x - press.x)) <= 1
            && abs(sample.frame.minY - original.minY - (sample.point.y - press.y)) <= 1
    }

    mutating func classify(start: CGRect, frame: CGRect) {
        if start.size != frame.size {
            moving = false
        } else if !start.matchesPlacement(frame, tolerance: 2) {
            // A title bar can be within the eight-point resize margin.
            moving = true
        }
    }

    // A delayed source position is not a new base for travel. It still
    // tells us where the stationary peer is, in original grab coordinates.
    @MainActor
    mutating func recordBoundary(at point: CGPoint, source: WindowTarget, seams: [VisibleSplit]) {
        guard freeMove else { return }
        previewInset = .zero
        for split in seams {
            guard let i = split.targets.firstIndex(of: source) else { continue }
            let gap = split.seam.contactGap(at: i)
            let leading = i < split.seam.split
            if split.previewOnly && gap == 1 {
                if split.seam.vertical {
                    previewInset.dx = leading ? -gap : gap
                } else {
                    previewInset.dy = leading ? -gap : gap
                }
            }
            if split.seam.vertical {
                if leading { flushMax.x = point.x + gap } else { flushMin.x = point.x - gap }
            } else {
                if leading { flushMax.y = point.y + gap } else { flushMin.y = point.y - gap }
            }
        }
    }

    @MainActor
    mutating func accept(
        _ frame: CGRect, at point: CGPoint, source: WindowTarget, seams: [VisibleSplit],
        limit: CGFloat = SplitSeam.maximumGap(10), flushAnchor: CGPoint? = nil,
        now: TimeInterval = CACurrentMediaTime()
    ) {
        observedAt = now
        lower = CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity)
        upper = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
        previewInset = .zero
        flushMin = lower
        flushMax = upper
        var x: Hold?
        var y: Hold?
        for split in seams {
            guard let index = split.targets.firstIndex(of: source) else { continue }
            let sign: CGFloat = index < split.seam.split ? 1 : -1
            let gap = split.seam.contactGap(at: index)
            // A held edge consumes pointer travel. The prediction boundary
            // must stay at the same anchor even if the next read is late.
            let held =
                gap == 0
                || (gap == 1
                    && flushAnchor.map {
                        split.holdsFlushEdge(of: source, since: $0, from: $0, to: point, tolerance: 1)
                    } == true)
            if held {
                if split.seam.vertical {
                    x = horizontal?.sign == sign ? horizontal : Hold(anchor: flushAnchor?.x ?? point.x, sign: sign)
                } else {
                    y = vertical?.sign == sign ? vertical : Hold(anchor: flushAnchor?.y ?? point.y, sign: sign)
                }
            }
            if split.seam.vertical {
                let edge = held ? (x?.anchor ?? point.x) : point.x + sign * gap
                if sign > 0 { flushMax.x = edge } else { flushMin.x = edge }
            } else {
                let edge = held ? (y?.anchor ?? point.y) : point.y + sign * gap
                if sign > 0 { flushMax.y = edge } else { flushMin.y = edge }
            }
            if !split.previewOnly, gap <= limit {
                let remaining = limit - gap
                if split.seam.vertical {
                    if sign > 0 { lower.x = point.x - remaining } else { upper.x = point.x + remaining }
                } else {
                    if sign > 0 { lower.y = point.y - remaining } else { upper.y = point.y + remaining }
                }
            }
        }
        x?.observe(point.x)
        y?.observe(point.y)
        horizontal = x
        vertical = y
        sample = (point, frame)
    }

    mutating func advance(to point: CGPoint) -> Bool {
        guard var previous = sample else { return false }
        var unlocked = false
        if let hold = horizontal, !hold.advance(to: point.x, from: &previous.point.x) {
            horizontal = nil
            unlocked = true
        }
        if let hold = vertical, !hold.advance(to: point.y, from: &previous.point.y) {
            vertical = nil
            unlocked = true
        }
        sample = previous
        return unlocked
    }
}
