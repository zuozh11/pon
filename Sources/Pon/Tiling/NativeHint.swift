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
        guard let index = stack.firstIndex(where: {
            $0.frame.insetBy(dx: -8, dy: -8).contains(press)
        }) else { return nil }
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
        let dx = point.x - origin.x, dy = point.y - origin.y
        func edge(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> ResizeTarget.Band {
            abs(value - lower) <= 8 ? .start : abs(value - upper) <= 8 ? .end : .middle
        }
        let target = ResizeTarget(column: edge(press.x, source.frame.minX, source.frame.maxX),
                                  row: edge(press.y, source.frame.minY, source.frame.maxY))
        if moving || target == .move { return start.offsetBy(dx: dx, dy: dy) }
        let size = CGSize(width: max(1, start.width + dx * CGFloat(target.column.rawValue)),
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
        return observed.count == expected.count && observed.allSatisfy { split in
            !split.previewOnly && expected.contains {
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
    func contactUse(request: Self, elapsed: TimeInterval, interval: TimeInterval,
                    matchesLatest: @autoclosure () -> Bool) -> Use {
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
        if empty { resumeAt = now + 0.08 }
        else if elapsed > interval / 2 { resumeAt = now + min(0.05, elapsed * 2) }
    }

    mutating func move(to current: CGPoint) {
        guard point != current else { return }
        if generation > 0 {
            let dx = current.x - point.x, dy = current.y - point.y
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
        if history.count < 32 { history.append((point, now)) }
        else {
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
        guard history.contains(where: {
            $0.time > lastTurn && now - $0.time < 0.055 &&
                snapshot.projectedFrame(from: down, to: $0.point, moving: true) == frame
        }) else { return [] }
        let current = snapshot.projectedFrame(from: down, to: latest, moving: true)
        let expected = matches(snapshot.updating(current))
        let prior = previous?.frame ?? snapshot.source.frame
        return observed.filter { split in
            guard !split.previewOnly, let i = split.targets.firstIndex(of: snapshot.source.target) else { return false }
            let seam = split.seam
            let sign: CGFloat = i < seam.split ? -1 : 1
            let gap = seam.contactGap(at: i)
            let progress = sign * (seam.coordinate(prior.origin) - seam.coordinate(frame.origin))
            let remaining = sign * (seam.coordinate(frame.origin) - seam.coordinate(current.origin))
            return (0...limit).contains(gap) && progress > 0 && remaining >= 0 && remaining <= gap &&
                expected.contains { !$0.previewOnly && SeamArrival.Pair($0) == SeamArrival.Pair(split) }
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
               guard !split.previewOnly, let i = split.targets.firstIndex(of: previous.source) else { return false }
               let seam = split.seam
               let gap = seam.contactGap(at: i)
               let time = seam.vertical ? reference.x : reference.y
               let delta = seam.coordinate(latest) - seam.coordinate(reference.point)
               let projected = gap + (i < seam.split ? -delta : delta)
               // Both pulling apart and crossing through can leave the contact range.
               return now - time <= 0.18 && gap <= previous.limit
                   && !(0...previous.limit).contains(projected)
           }) { return true }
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
        if let previous, previous.frame == frame, previous.seams.contains(where: {
            $0.holdsFlushEdge(of: previous.source, since: grab, from: grab, to: latest, tolerance: 1)
        }) {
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
            var x = -Double.infinity, y = -Double.infinity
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
        var below = false, above = false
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
                now - prior.time <= 0.18, abs(prior.reference - reference) > 2 {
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
            guard (confirmed > 0 && inward <= confirmed)
                || (sign * (current - previous) >= 0 && inward <= 38) else { return false }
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
        return CGPoint(x: bounded(point.x, flushMin.x, flushMax.x, previewInset.dx),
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
                if split.seam.vertical { previewInset.dx = leading ? -gap : gap }
                else { previewInset.dy = leading ? -gap : gap }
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
        limit: CGFloat = SplitSeam.maximumGap(10), flushAnchor: CGPoint? = nil, now: TimeInterval = CACurrentMediaTime()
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
            let held = gap == 0 || (gap == 1 && flushAnchor.map {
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
