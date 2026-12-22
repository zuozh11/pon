import AppKit
import PonLayout

// AX can repeat the window position from several input events ago, even
// when the read itself completes quickly. Match it to the original grab,
// never to the pointer that happened to be current when we issued the read.
struct NativeGrabHistory {
    private var history: [(point: CGPoint, time: TimeInterval)] = []
    private var next = 0
    private var verifiedAt = -Double.infinity
    private var lastMove = -Double.infinity
    private var latest = CGPoint.zero
    // A fast AX call can repeat the same rectangle for many input events.
    // Remember which coordinates matched when it first arrived, before a
    // high-rate mouse can evict the corresponding input from the ring.
    private var reference: (point: CGPoint, x: TimeInterval, y: TimeInterval, drawn: CGPoint)?
    private var repeatsReference = false
    private var verifiedRest = false
    private var uncoupledRest: (point: CGPoint, time: TimeInterval)?
    private var alignedVertical: Bool?
    private var outward: CGFloat = 0
    private var ambiguousGrab: CGPoint?
    private var travelAt = -Double.infinity
    private var candidate: (reference: CGFloat, delta: CGFloat, time: TimeInterval)?
    private var correction = CGVector.zero
    private var lastTurn = -Double.infinity

    mutating func reset() { self = Self() }

    mutating func invalidatePreview(at now: TimeInterval) {
        travelAt = -.infinity
        lastTurn = now
    }

    private var previous: (frame: CGRect, source: WindowTarget, seams: [VisibleSplit], limit: CGFloat)?
    private(set) var flushAnchor: CGPoint?

    func adjustedPress(_ press: CGPoint) -> CGPoint {
        CGPoint(x: press.x - correction.dx, y: press.y - correction.dy)
    }

    @MainActor
    mutating func recordContact(
        _ frame: CGRect, source: WindowTarget, seams: [VisibleSplit], limit: CGFloat = SplitSeam.maximumGap(10)
    ) {
        // One sample at zero may simply be a window crossing the join.
        previous = (frame, source, seams, limit)
        // A short arm can touch the long window without completing a T.
        // It still constrains the drag, but never authorizes a shared grip.
        for seam in seams {
            guard let i = seam.targets.firstIndex(of: source), seam.seam.contactGap(at: i) <= 2 else { continue }
            if alignedVertical != seam.seam.vertical { candidate = nil }
            outward = i < seam.seam.split ? -1 : 1
            alignedVertical = seam.seam.vertical
        }
    }

    mutating func move(to point: CGPoint, now: TimeInterval) {
        // The resting point remained current until this input, even if the
        // last move was seconds ago. Retain it only after a stationary read
        // confirmed the original grab; a changed offset must be recalibrated.
        if now - lastMove >= 0.055 {
            invalidatePreview(at: now)
            repeatsReference = false
        }
        if verifiedRest {
            verifiedRest = false
            if abs(point.x - latest.x) <= 24, abs(point.y - latest.y) <= 24 {
                history[next == 0 ? history.count - 1 : next - 1].time = now
                verifiedAt = now
            } else {
                // A large first step does not authorize a large projection.
                // The previous resting frame can still arrive late.
                uncoupledRest = (latest, now)
                verifiedAt = -.infinity
            }
        }
        latest = point
        lastMove = now
        if history.count < 32 {
            history.append((point, now))
        } else {
            history[next] = (point, now)
            next = (next + 1) % history.count
        }
    }

    func previewInput(at now: TimeInterval) -> CGPoint? {
        if follows(at: now) { return latest }
        guard repeatsReference, let reference, now - lastMove < 0.055 else { return nil }
        // One expired axis must neither advance nor jump back to the old
        // frame. Once both expire the measurement takes over again.
        guard now - max(reference.x, reference.y) <= 0.18 else { return nil }
        var point = reference.drawn
        if now - reference.x <= 0.18 { point.x = latest.x }
        if now - reference.y <= 0.18 { point.y = latest.y }
        return point == reference.point ? nil : point
    }

    mutating func recordPreview(_ point: CGPoint) {
        if repeatsReference { reference?.drawn = point }
    }

    func follows(at now: TimeInterval) -> Bool {
        now - max(verifiedAt, travelAt) <= 0.18 && now - lastMove < 0.055
    }

    @MainActor
    func arrivingContacts(
        _ frame: CGRect, snapshot: NativeHintSnapshot, press: CGPoint, now: TimeInterval,
        observed: [VisibleSplit], limit: CGFloat, matches: ([WindowSwap.Surface]) -> [VisibleSplit]
    ) -> [VisibleSplit] {
        // A newly measured edge can prove entry even when AX is one input
        // behind. Never promote it to the current grab or infer departure.
        guard !observed.isEmpty, previous?.frame != frame else { return [] }
        let down = adjustedPress(press)
        guard
            history.contains(where: {
                $0.time > lastTurn && now - $0.time < 0.055
                    && snapshot.projectedFrame(from: down, to: $0.point, moving: true) == frame
            })
        else { return [] }
        let current = snapshot.projectedFrame(from: down, to: latest, moving: true)
        let expected = matches(snapshot.updating(current))
        let prior = previous?.frame ?? snapshot.source.frame
        return observed.filter { split in
            guard !split.previewOnly, let i = split.targets.firstIndex(of: snapshot.source.target) else {
                return false
            }
            let seam = split.seam
            let sign: CGFloat = i < seam.split ? -1 : 1
            let gap = seam.contactGap(at: i)
            let progress = sign * (seam.coordinate(prior.origin) - seam.coordinate(frame.origin))
            let remaining = sign * (seam.coordinate(frame.origin) - seam.coordinate(current.origin))
            return (0...limit).contains(gap) && progress > 0 && remaining >= 0 && remaining <= gap
                && expected.contains { !$0.previewOnly && SeamArrival.Pair($0) == SeamArrival.Pair(split) }
        }
    }

    @MainActor
    mutating func isEarlier(
        _ frame: CGRect, original: CGRect, press: CGPoint, now: TimeInterval,
        freeMove: Bool = false, allowTravel: @autoclosure () -> Bool = false
    ) -> Bool {
        // Pausing stops drawing at 55 ms. Do not promote a known old
        // contact to a fresh one until the final stationary check.
        let pause = now - lastMove
        if freeMove, repeatsReference, pause >= 0.055, pause < 0.14,
            let reference, let previous, previous.frame == frame,
            previous.seams.contains(where: { split in
                guard !split.previewOnly, let i = split.targets.firstIndex(of: previous.source) else {
                    return false
                }
                let seam = split.seam
                let gap = seam.contactGap(at: i)
                let time = seam.vertical ? reference.x : reference.y
                let delta = seam.coordinate(latest) - seam.coordinate(reference.point)
                let projected = gap + (i < seam.split ? -delta : delta)
                // Both pulling apart and crossing through can leave the contact range.
                return now - time <= 0.18 && gap <= previous.limit
                    && !(0...previous.limit).contains(projected)
            })
        {
            return true
        }
        travelAt = -.infinity
        repeatsReference = false
        flushAnchor = nil
        verifiedRest = false
        if !freeMove || previous?.frame != frame || now - lastMove >= 0.055 { reference = nil }
        guard frame.size == original.size, lastMove.isFinite else {
            verifiedAt = -.infinity
            return false
        }
        let down = adjustedPress(press)
        let grab = CGPoint(x: down.x + frame.minX - original.minX, y: down.y + frame.minY - original.minY)
        func matches(_ p: CGPoint) -> Bool {
            abs(p.x - grab.x) <= 1 && abs(p.y - grab.y) <= 1
        }
        if matches(latest) {
            if freeMove { reference = (grab, lastMove, lastMove, grab) }
            uncoupledRest = nil
            verifiedRest = now - lastMove >= 0.055
            verifiedAt = lastMove
            return false
        }
        guard now - lastMove < 0.14 else {
            verifiedAt = -.infinity
            return false
        }
        if let previous, previous.frame == frame,
            previous.seams.contains(where: {
                $0.holdsFlushEdge(of: previous.source, since: grab, from: grab, to: latest, tolerance: 1)
            })
        {
            // The same real edge survived further pointer travel. Preserve
            // the true contact point, not the deeper pointer at confirmation.
            flushAnchor = grab
            verifiedAt = -.infinity
            return false
        }
        if let rest = uncoupledRest, now - rest.time <= 0.18, matches(rest.point) {
            return true
        }
        uncoupledRest = nil
        if let prior = history.first(where: { now - $0.time <= 0.18 && matches($0.point) }) {
            if freeMove, reference == nil { reference = (grab, prior.time, prior.time, grab) }
            verifiedAt = max(verifiedAt, prior.time)
            return true
        }
        if calibrate(grab, now: now, allowTravel: allowTravel) { return true }
        verifiedAt = -.infinity
        guard freeMove, now - lastMove < 0.055 else { return false }
        if reference?.point != grab {
            var x = -Double.infinity
            var y = -Double.infinity
            for item in history where now - item.time <= 0.18 {
                if abs(item.point.x - grab.x) <= 1 { x = max(x, item.time) }
                if abs(item.point.y - grab.y) <= 1 { y = max(y, item.time) }
            }
            reference = (grab, x, y, grab)
            return false
        }
        // Never combine two input times into an observed window. Only
        // the passive preview may move independently on the supported axes.
        repeatsReference = true
        if previewInput(at: now) != nil { return true }
        repeatsReference = false
        return false
    }

    // After a system hold the grab may change along its normal. Use the
    // unaffected coordinate as a timestamp only when it identifies a unique
    // point. Repeated copies of one stale frame cannot confirm an offset.
    private mutating func calibrate(_ grab: CGPoint, now: TimeInterval, allowTravel: () -> Bool) -> Bool {
        guard let vertical = alignedVertical else { return false }
        let reference = vertical ? grab.y : grab.x
        let normal = vertical ? grab.x : grab.y
        let offset = vertical ? correction.dx : correction.dy
        var match: (position: CGFloat, time: TimeInterval)?
        let current = vertical ? latest.x : latest.y
        let crossMoved = abs((vertical ? latest.y : latest.x) - reference) > 1
        var departing = crossMoved
        var oldest = Double.infinity
        var below = false
        var above = false
        var agrees = true
        for item in history where now - item.time <= 0.18 {
            let cross = vertical ? item.point.y : item.point.x
            guard abs(cross - reference) <= 1 else { continue }
            let position = vertical ? item.point.x : item.point.y
            // A long axis-aligned approach can have many equal cross
            // coordinates. Only feasible offsets can make the match ambiguous.
            let delta = normal - position
            guard abs(delta) <= 6, abs(offset + delta) <= 6 else { continue }
            // Two adjacent diagonal inputs can bracket a rounded sample.
            // They may confirm a prior unique offset only if both agree
            // with it within the same one-point measurement tolerance.
            if let prior = candidate, agrees {
                agrees = abs(prior.delta - delta) <= 1
            }
            below = below || cross < reference
            above = above || cross > reference
            oldest = min(oldest, item.time)
            if (current - position) * outward <= 0 { departing = false }
            if match != nil { ambiguousGrab = grab }
            match = (position, item.time)
        }
        guard let match else { return false }
        // Every feasible point precedes this diagonal exit. Their offsets
        // disagree, so follow only the unmodified grab. Aging out a point
        // cannot turn another copy of the same frame into a calibration.
        if ambiguousGrab == grab {
            guard oldest >= lastTurn else { return false }
            if agrees, below, above, let prior = candidate, prior.time >= lastTurn,
                now - prior.time <= 0.18, abs(prior.reference - reference) > 2
            {
                confirm(prior.delta, vertical: vertical)
                verifiedAt = oldest
                return true
            }
            guard departing, allowTravel() else { return false }
            verifiedAt = -.infinity
            travelAt = oldest
            return true
        }
        let delta = normal - match.position
        if let prior = candidate, now - prior.time <= 0.18, abs(prior.delta - delta) <= 1 {
            if abs(prior.reference - reference) > 2 {
                confirm(delta, vertical: vertical)
            }
        } else {
            candidate = (reference, delta, now)
        }
        verifiedAt = max(verifiedAt, match.time)
        return true
    }

    private mutating func confirm(_ delta: CGFloat, vertical: Bool) {
        if vertical { correction.dx += delta } else { correction.dy += delta }
        alignedVertical = nil
        candidate = nil
        ambiguousGrab = nil
    }
}
