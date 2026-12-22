import AppKit
import PonLayout

/// Redirect one confirmed modified drag to the window's native resize handle.
/// Keep the hardware pointer at the user's hand and translate only delivered events.
struct NativeResize {
    let anchor: CGPoint
    private let press: CGPoint
    private let inset: CGFloat
    private let target: ResizeTarget
    private let limits: CGRect

    init?(target: ResizeTarget, frame: CGRect, press: CGPoint, displays: [CGRect]) {
        guard target != .move else { return nil }
        // A vertical scrollbar can occupy all but the last point of the
        // right edge. Keep the down inside the verified window, on its rim.
        let inset: CGFloat
        if target.row == .middle && target.column == .end {
            inset = 1
        } else {
            inset = target.column != .middle && target.row != .middle ? 5 : 2
        }
        let anchor = CGPoint(
            x: target.column == .middle
                ? press.x : target.column == .start ? frame.minX + inset : frame.maxX - inset,
            y: target.row == .middle ? press.y : target.row == .start ? frame.minY + inset : frame.maxY - inset)
        guard frame.contains(anchor),
            let display = displays.first(where: { $0.contains(press) && $0.contains(anchor) })
        else { return nil }
        self.target = target
        self.anchor = anchor
        self.inset = inset
        self.press = press
        let safe = display.insetBy(dx: 8 + inset, dy: 8 + inset)
        limits = safe.union(CGRect(origin: anchor, size: .zero))
    }

    func translate(_ point: CGPoint) -> CGPoint {
        let x = anchor.x + (point.x - press.x)
        let y = anchor.y + (point.y - press.y)
        return CGPoint(
            x: target.column == .middle ? anchor.x : min(max(x, limits.minX), limits.maxX),
            y: target.row == .middle ? anchor.y : min(max(y, limits.minY), limits.maxY))
    }

    // Reaching a known limit exactly does not remove it. A window can
    // change its constraints mid-drag, so accept a verified size beyond it.
    struct Limits {
        struct Axis {
            var minimum: CGFloat = 1
            var maximum: CGFloat = .infinity
            var offset: CGFloat = 0
            var alignment: CGFloat?
            var crossing: (size: CGFloat, request: CGFloat)?
            var late: (size: CGFloat, time: TimeInterval)?
            var confirmedMinimum: CGFloat = 1
            var confirmedMaximum: CGFloat = .infinity
            struct Candidate {
                let size: CGFloat
                var gap: CGFloat
                let since: TimeInterval
                var witness: (gap: CGFloat, other: CGFloat)?
                var retryAt: TimeInterval?
                var provisional = false
                var attempts = 0
                var interrupted = false
                var historical = false
            }
            var candidate: Candidate?
            // A previously verified stop is only a reason to check sooner.
            // It never clamps a new approach without a fresh observation.
            var remembered: (size: CGFloat, minimum: Bool)?

            // Only compare fresh sizes. A delayed response can trail the
            // pointer by exactly the handle inset throughout a steady drag.
            mutating func align(_ size: CGFloat, requested: CGFloat, inset: CGFloat) {
                guard offset == 0 else { return }
                guard abs(requested - size - inset) <= 0.5 else {
                    alignment = nil
                    return
                }
                if let first = alignment, abs(size - first) > inset {
                    offset = inset
                    candidate = nil
                } else if alignment == nil {
                    alignment = size
                }
            }

            func recognizes(_ size: CGFloat, gap: CGFloat) -> Bool {
                guard let remembered else { return false }
                return abs(remembered.size - size) <= 1 && remembered.minimum == (gap > 0)
            }

            func needsCheck(_ raw: CGFloat, actual: CGFloat, fixed: CGFloat, at time: TimeInterval) -> Bool {
                guard abs(fixed) <= 1, let candidate, abs(actual - candidate.size) <= 1,
                    candidate.attempts < 2, time >= (candidate.retryAt ?? -.infinity)
                else { return false }
                let gap = actual - raw
                // At a new collision the compositor may still report the
                // preceding frame. Save both checks for sustained pressure.
                guard
                    abs(candidate.gap) >= 24 || time - candidate.since >= 0.025
                        || recognizes(candidate.size, gap: gap)
                else { return false }
                return abs(gap) >= 24 && gap * candidate.gap > 0 && abs(gap) >= abs(candidate.gap)
                    && abs(confirmed.clamp(raw) - candidate.size) > 1
            }

            mutating func reversed() {
                crossing = nil
                guard candidate?.provisional != true else { return }
                candidate = nil
            }

            // A compositor sample may itself be one frame old. Two agreements
            // must correspond to fresh travel, never two polls of a still frame.
            mutating func observe(
                _ actual: CGFloat, requested: CGFloat, at time: TimeInterval,
                corroborated: Bool, other: CGFloat, agrees: Bool?, followsInput: Bool
            ) {
                let gap = actual - requested
                guard abs(gap) > 1 else {
                    candidate = nil
                    return
                }
                if let held = candidate, held.provisional, gap * held.gap > 0,
                    abs(actual - held.size) > 1, !held.interrupted, agrees == nil
                {
                    // A single unverified outlier must not drop a supported stop.
                    candidate?.interrupted = true
                    return
                }
                if let held = candidate, held.provisional, gap * held.gap > 0,
                    abs(actual - held.size) <= 1, abs(gap) < abs(held.gap), agrees != false
                {
                    // Returning through unused travel is still outside the
                    // observed range. Drop the provisional stop on crossing.
                    if !held.interrupted, time - held.since >= History.confirmationDelay, corroborated {
                        remembered = (actual, gap > 0)
                    }
                    candidate?.witness = nil
                    return
                }
                guard var prior = candidate, abs(actual - prior.size) <= 1,
                    gap * prior.gap > 0, abs(gap) >= abs(prior.gap)
                else {
                    candidate = Candidate(size: actual, gap: gap, since: time)
                    return
                }
                let advancing = abs(gap) > abs(prior.gap)
                prior.gap = gap
                prior.interrupted = false
                if agrees == true, corroborated {
                    if advancing && recognizes(actual, gap: gap) {
                        prior.provisional = true
                    } else if let earlier = prior.witness,
                        abs(gap) > abs(earlier.gap) || abs(other - earlier.other) > 1
                    {
                        prior.provisional = true
                    }
                }
                if let agrees {
                    prior.witness = agrees ? (gap, other) : nil
                    // A compositor frame between input and AX can itself lag.
                    // Delay the remaining probe longer if it already follows input.
                    prior.retryAt = agrees ? nil : time + (followsInput ? 0.25 : 1.0 / 30)
                    if !agrees { prior.provisional = false }
                }
                candidate = prior
                guard prior.retryAt == nil, time - prior.since >= History.confirmationDelay,
                    advancing || (corroborated && (!prior.historical || prior.provisional))
                else { return }
                if actual < confirmedMinimum { confirmedMinimum = 1 }
                if actual > confirmedMaximum { confirmedMaximum = .infinity }
                if gap > 0 { confirmedMinimum = actual } else { confirmedMaximum = actual }
            }

            mutating func accept(_ actual: CGFloat, requested: CGFloat) {
                late = nil
                if actual < minimum { minimum = 1 }
                if actual > maximum { maximum = .infinity }
                if actual > requested + 1 { minimum = actual }
                if actual < requested - 1 { maximum = actual }
                // A moving window can disprove a stop without ever landing
                // exactly on the requested coordinate. Require two samples
                // travelling farther out on the same side of the limit.
                let beyond = min(actual, requested) > confirmedMaximum || max(actual, requested) < confirmedMinimum
                let previous = crossing
                crossing = beyond ? (actual, requested) : nil
                let crossed =
                    beyond
                    && previous.map {
                        let sign: CGFloat = actual > confirmedMaximum ? 1 : -1
                        return (actual - $0.size) * sign > 1 && (requested - $0.request) * sign > 0
                    } == true
                if abs(actual - requested) <= 1 || crossed {
                    if let known = remembered,
                        known.minimum ? actual < known.size - 1 : actual > known.size + 1
                    {
                        remembered = nil
                    }
                    if actual < confirmedMinimum { confirmedMinimum = 1 }
                    if actual > confirmedMaximum { confirmedMaximum = .infinity }
                }
            }

            var confirmed: Axis {
                var result = Axis(minimum: confirmedMinimum, maximum: confirmedMaximum, offset: offset)
                // A provisional stop only applies while still outside the bound.
                if let candidate, candidate.provisional {
                    if candidate.gap > 0 {
                        result.minimum = candidate.size
                    } else {
                        result.maximum = candidate.size
                    }
                }
                return result
            }

            func clamp(_ value: CGFloat) -> CGFloat { min(max(value, minimum), maximum) }
        }

        var width = Axis()
        var height = Axis()
    }

    func previewFrame(_ start: CGRect, edge: CGPoint, measured: Limits = Limits()) -> CGRect {
        let size = CGSize(
            width: measured.width.clamp(
                start.width - measured.width.offset + (edge.x - anchor.x) * CGFloat(target.column.rawValue)),
            height: measured.height.clamp(
                start.height - measured.height.offset + (edge.y - anchor.y) * CGFloat(target.row.rawValue)))
        return target.anchored(size: size, in: start)
    }

    // The read may already include newer events on the same leg.
    // Only the raw, unclamped destination can prove that the measured
    // window has caught up. A learned limit is not contact evidence.
    func caughtUp(_ frame: CGRect, start: CGRect, edge: CGPoint) -> Bool {
        frame == previewFrame(start, edge: edge)
    }

    // A fast AX reply may still describe a previous translated drag. Keep
    // departed positions, including the last point before a long pause.
    struct History {
        static let lagWindow: TimeInterval = 0.1
        static let confirmationDelay: TimeInterval = 0.12
        private var lastMotion = -Double.infinity
        private var isolatedStep = CGFloat.infinity
        private var lastReversal = -Double.infinity
        private var observation: CGRect?
        private var checkTimes = [TimeInterval]()
        private var travel = CGVector.zero
        private var recent: [(from: CGPoint, to: CGPoint, time: TimeInterval)] = []
        private var next = 0
        private(set) var measured = Limits()

        // A seam can use the immediate observation. Only confirmed bounds
        // may constrain the input-driven grid on a subsequent tick.
        var gridLimits: Limits {
            Limits(width: measured.width.confirmed, height: measured.height.confirmed)
        }

        mutating func move(from: CGPoint, to: CGPoint, at time: TimeInterval) {
            guard from != to else { return }
            let dx = to.x - from.x
            let dy = to.y - from.y
            // Travel keeps each axis's last direction for reversal detection.
            // The speed of this input must include axes that just stopped.
            isolatedStep = time - lastMotion > 1.0 / 60 ? max(abs(dx), abs(dy)) : .infinity
            lastMotion = time
            observation = nil
            if dx * travel.dx < 0 || dy * travel.dy < 0 { lastReversal = time }
            if dx * travel.dx < 0 {
                measured.width.reversed()
                witnessedWidth = nil
            }
            if dy * travel.dy < 0 {
                measured.height.reversed()
                witnessedHeight = nil
            }
            if dx != 0 { travel.dx = dx }
            if dy != 0 { travel.dy = dy }
            if recent.count < 128 {
                recent.append((from, to, time))
            } else {
                recent[next] = (from, to, time)
                next = (next + 1) % recent.count
            }
        }

        // An isolated step within the native grip tolerance often moves
        // only the pointer. Let the next regular read establish the edge.
        func fineStep(_ mapping: NativeResize) -> Bool {
            isolatedStep <= mapping.inset + 1
        }

        // Only compare reads for one unchanged input. Use the existing
        // quiet check before release can cancel the final 140 ms check.
        mutating func settledGrid(_ frame: CGRect, initial: CGRect, at time: TimeInterval) -> Bool {
            defer { observation = frame }
            return time - lastMotion >= Self.lagWindow
                || (time - lastMotion >= 0.05 && time - lastReversal >= Self.lagWindow
                    && observation == frame && frame != initial)
        }

        // The first matching compositor check can correct this display
        // interval, without promoting a possibly stale frame to a limit.
        private var witnessedWidth: CGFloat?
        private var witnessedHeight: CGFloat?

        func intermediateFrame(
            mapping: NativeResize, start: CGRect, edge: CGPoint,
            previous: CGRect?
        ) -> CGRect {
            let raw = mapping.previewFrame(start, edge: edge)
            var frame = mapping.previewFrame(start, edge: edge, measured: gridLimits)
            // Between reads, do not jump back to an old limit that the
            // measured window has already crossed. Keep the other axis live.
            func hold(
                _ requested: CGFloat, _ projected: CGFloat, _ last: CGFloat, _ witnessed: CGFloat?,
                _ direction: CGFloat
            ) -> Bool {
                // Learning a grip offset must not pull an already drawn edge back.
                return (requested == projected && (projected - last) * direction < 0)
                    || (requested - projected) * (last - projected) > 0
                    || (witnessed == last && (requested - last) * (projected - last) > 0)
            }
            if let previous {
                if hold(
                    raw.width - measured.width.offset, frame.width, previous.width, witnessedWidth,
                    measured.width.offset == 0 ? 0 : travel.dx * CGFloat(mapping.target.column.rawValue))
                {
                    frame.origin.x = previous.minX
                    frame.size.width = previous.width
                }
                if hold(
                    raw.height - measured.height.offset, frame.height, previous.height, witnessedHeight,
                    measured.height.offset == 0 ? 0 : travel.dy * CGFloat(mapping.target.row.rawValue))
                {
                    frame.origin.y = previous.minY
                    frame.size.height = previous.height
                }
            }
            return frame
        }

        // A responsive app can trail the pointer by one or two frames.
        // Follow that window, including on a turn. A fast AX call can also
        // return a much older frame, so bound each axis by recent travel.
        func gridFrame(
            _ actual: CGRect, mapping: NativeResize, start: CGRect,
            edge: CGPoint, at time: TimeInterval, previous: CGRect? = nil, checking: Bool = false
        ) -> CGRect {
            let projected = intermediateFrame(mapping: mapping, start: start, edge: edge, previous: previous)
            if projected == actual { return actual }
            var low = edge
            var high = edge
            for sample in recent where sample.time <= time && time - sample.time <= 2.0 / 60 {
                low.x = min(low.x, sample.from.x)
                low.y = min(low.y, sample.from.y)
                high.x = max(high.x, sample.from.x)
                high.y = max(high.y, sample.from.y)
            }
            // Compare the moving edges with *unclamped* input. A small
            // change at the opposite edge invalidates limit learning, but
            // must not let an old bound hide real travel on this axis.
            // A quiet read can catch real travel after a single sample. It
            // must never initiate a new projection on an unchanged axis.
            var result = checking ? previous ?? projected : projected
            func follows(
                _ band: ResizeTarget.Band, _ value: CGFloat, _ point: CGFloat,
                _ minEdge: CGFloat, _ maxEdge: CGFloat, _ prior: CGFloat?, _ prediction: CGFloat,
                _ direction: CGFloat
            ) -> Bool {
                let grip = value - CGFloat(band.rawValue) * mapping.inset
                let tolerance = mapping.inset + 1
                guard band != .middle else { return false }
                // Even an in-tolerance sample may be behind an intervening
                // high-refresh draw. A real turn changes direction immediately.
                if let prior, (value - prior) * direction < 0 { return false }
                // Keep a previously shown real edge when both the window
                // and input are still beyond a stale projected stop. This
                // also holds if the app stalls longer than the travel history.
                if value == prior, (value - prediction) * (point - grip) > 0 { return true }
                // A repeated edge can be current while the native grip
                // absorbs a few small steps. Bound both age and distance.
                if value == prior, fineStep(mapping), time - lastMotion < Self.lagWindow,
                    abs(grip - point) <= 2 * tolerance
                {
                    return true
                }
                guard grip >= minEdge - tolerance, grip <= maxEdge + tolerance else { return false }
                // Never replay a historical edge behind the last drawn frame
                // when the input is continuing away from it.
                if let prior, abs(grip - point) > tolerance, (value - prior) * (point - grip) <= 0 { return false }
                return true
            }
            let column = mapping.target.column
            let row = mapping.target.row
            if witnessedWidth == actual.width
                || follows(
                    column, column == .start ? actual.minX : actual.maxX, edge.x, low.x, high.x,
                    column == .start ? previous?.minX : previous?.maxX,
                    column == .start ? projected.minX : projected.maxX, travel.dx)
            {
                result.origin.x = actual.minX
                result.size.width = actual.width
            }
            if witnessedHeight == actual.height
                || follows(
                    row, row == .start ? actual.minY : actual.maxY, edge.y, low.y, high.y,
                    row == .start ? previous?.minY : previous?.maxY,
                    row == .start ? projected.minY : projected.maxY, travel.dy)
            {
                result.origin.y = actual.minY
                result.size.height = actual.height
            }
            return result
        }

        // At most four single-window queries per second, sharing
        // the existing in-flight AX read. No work on ordinary tracking ticks.
        mutating func shouldCheck(
            _ requested: CGRect, actual: CGRect, target: ResizeTarget,
            at time: TimeInterval
        ) -> Bool {
            let x =
                target.column != .middle
                && measured.width.needsCheck(
                    requested.width - measured.width.offset, actual: actual.width,
                    fixed: target.column == .start ? actual.maxX - requested.maxX : actual.minX - requested.minX,
                    at: time)
            let y =
                target.row != .middle
                && measured.height.needsCheck(
                    requested.height - measured.height.offset, actual: actual.height,
                    fixed: target.row == .start ? actual.maxY - requested.maxY : actual.minY - requested.minY,
                    at: time)
            guard x || y else { return false }
            checkTimes.removeAll { time - $0 >= 1 }
            guard checkTimes.count < 4 else { return false }
            if x { measured.width.candidate?.attempts += 1 }
            if y { measured.height.candidate?.attempts += 1 }
            checkTimes.append(time)
            return true
        }

        mutating func resolve(
            _ frame: CGRect, mapping: NativeResize, start: CGRect, edge: CGPoint, at time: TimeInterval,
            witness: CGRect? = nil
        ) -> (frame: CGRect, measured: Bool) {
            let raw = mapping.previewFrame(start, edge: edge)
            let column = mapping.target.column
            let row = mapping.target.row
            let fixedX = column == .start ? frame.maxX - start.maxX : frame.minX - start.minX
            let fixedY = row == .start ? frame.maxY - start.maxY : frame.minY - start.minY
            let requested = CGSize(
                width: raw.width - measured.width.offset, height: raw.height - measured.height.offset)
            let expected = mapping.previewFrame(start, edge: edge, measured: measured)
            let recent = self.recent
            let settled = time - lastMotion >= Self.confirmationDelay
            func resolveAxis(
                _ axis: ResizeTarget.Band, horizontal: Bool, fixed: CGFloat,
                actual: CGFloat, raw: CGFloat, predicted: CGFloat, limit: inout Limits.Axis
            ) -> Bool {
                guard axis != .middle, abs(fixed) <= 1 else {
                    // An external move is authoritative for this sample, but
                    // cannot disprove a limit at the original fixed edge.
                    limit.late = nil
                    limit.alignment = nil
                    limit.crossing = nil
                    limit.candidate = nil
                    limit.remembered = nil
                    return false
                }
                let other = horizontal ? frame.height - requested.height : frame.width - requested.width
                let agrees = witness.map { bounds in
                    horizontal
                        ? abs(bounds.minX - frame.minX) <= 1 && abs(bounds.maxX - frame.maxX) <= 1
                        : abs(bounds.minY - frame.minY) <= 1 && abs(bounds.maxY - frame.maxY) <= 1
                }
                let followsInput =
                    witness.map { bounds in
                        abs((horizontal ? bounds.width : bounds.height) - raw) <= 1
                    } ?? false
                limit.observe(
                    actual, requested: raw, at: time,
                    corroborated: settled || abs(other) <= 1,
                    other: horizontal ? frame.height : frame.width, agrees: agrees,
                    followsInput: followsInput)
                // A match to either the raw input or its known clamp is
                // authoritative, even if the same position was visited earlier.
                if abs(actual - raw) > 1, abs(actual - predicted) > 1 {
                    let travel = actual + limit.offset - (horizontal ? start.width : start.height)
                    let anchor = horizontal ? mapping.anchor.x : mapping.anchor.y
                    let prior = anchor + travel * CGFloat(axis.rawValue)
                    let direction = (raw - actual) * CGFloat(axis.rawValue)
                    var departure: TimeInterval?
                    var reversed = -Double.infinity
                    for sample in recent where sample.time <= time {
                        let from = horizontal ? sample.from.x : sample.from.y
                        let to = horizontal ? sample.to.x : sample.to.y
                        if (to - from) * direction < 0 { reversed = max(reversed, sample.time) }
                        if from != to, time - sample.time <= Self.lagWindow, abs(from - prior) <= 1 {
                            departure = max(departure ?? sample.time, sample.time)
                        }
                    }
                    if let departure {
                        // Repeated polls at rest may correct the drawing, but
                        // a departed input alone cannot establish a new stop.
                        limit.candidate?.historical = true
                        limit.crossing = nil
                        // Only two distinct, ordered samples beyond the limit
                        // on the same leg can overturn it. Never learn a new
                        // limit by pairing a delayed size with the current input.
                        let previous = limit.late
                        limit.late = nil
                        if departure > reversed, (actual - predicted) * (raw - actual) > 0 {
                            limit.late = (actual, departure)
                            if let previous, previous.time > reversed, previous.time < departure,
                                departure - previous.time <= Self.lagWindow,
                                (actual - previous.size) * (raw - actual) > 0
                            {
                                limit.accept(actual, requested: actual)
                            }
                        }
                        return true
                    }
                }
                let previousOffset = limit.offset
                limit.align(actual, requested: raw, inset: mapping.inset)
                limit.accept(actual, requested: previousOffset == limit.offset ? raw : actual)
                return false
            }
            witnessedWidth = nil
            witnessedHeight = nil
            let oldX = resolveAxis(
                column, horizontal: true, fixed: fixedX,
                actual: frame.width, raw: requested.width, predicted: expected.width, limit: &measured.width)
            let oldY = resolveAxis(
                row, horizontal: false, fixed: fixedY,
                actual: frame.height, raw: requested.height, predicted: expected.height, limit: &measured.height)
            if let witness, witness.matchesPlacement(frame, tolerance: 1.01) {
                if !oldX, measured.width.candidate?.witness != nil, abs(frame.height - requested.height) <= 1,
                    abs(frame.width - start.width) > 1
                {
                    witnessedWidth = frame.width
                }
                if !oldY, measured.height.candidate?.witness != nil, abs(frame.width - requested.width) <= 1,
                    abs(frame.height - start.height) > 1
                {
                    witnessedHeight = frame.height
                }
            }
            guard oldX || oldY else { return (frame, true) }
            let prediction = mapping.previewFrame(start, edge: edge, measured: measured)
            var display = frame
            if oldX {
                display.origin.x = prediction.minX
                display.size.width = prediction.width
            }
            if oldY {
                display.origin.y = prediction.minY
                display.size.height = prediction.height
            }
            return (display, false)
        }
    }

    // The extra display tick must never advance the AX clock. Derive the
    // tick number from elapsed time. Never catch up by polling twice in a row.
    struct GridCadence {
        let interval: TimeInterval
        let highRefresh: Bool
        private var origin: TimeInterval?
        private var nextSampleTick = 0
        private(set) var lastFrame: CGRect?

        init(grid: Bool, refreshRate: Int) {
            interval = grid ? 1.0 / 60 : 1.0 / 30
            highRefresh = grid && refreshRate >= 120
        }

        var tickInterval: TimeInterval { highRefresh ? interval / 2 : interval }

        mutating func shouldSample(at now: TimeInterval) -> Bool {
            guard highRefresh else { return true }
            let first = origin ?? now
            origin = first
            let tick = Int(((now - first) / tickInterval).rounded())
            guard tick >= nextSampleTick else { return false }
            nextSampleTick = tick + 2
            return true
        }

        mutating func changed(_ frame: CGRect) -> Bool {
            guard frame != lastFrame else { return false }
            lastFrame = frame
            return true
        }
    }

    // Only one AX read after the edge stops. A pending read must never delay
    // new input or overwrite a newer preview, even after a direction reversal.
    struct FramePreview {
        enum Step { case follow, check, idle }
        private var edge: CGPoint?
        private var needsCheck = false

        mutating func advance(to point: CGPoint, canCheck: Bool) -> Step {
            if edge != point {
                edge = point
                needsCheck = true
                return .follow
            }
            guard needsCheck, canCheck else { return .idle }
            needsCheck = false
            return .check
        }

        func accepts(_ sample: CGPoint, current: CGPoint?) -> Bool {
            !needsCheck && sample == edge && sample == current
        }
    }

    struct Pointer {
        let physical: CGPoint
        let edge: CGPoint

        // A newer mouse movement takes priority over a queued correction.
        func restorePoint(at current: CGPoint) -> CGPoint? {
            guard physical != edge, hypot(current.x - edge.x, current.y - edge.y) <= 2 else { return nil }
            return physical
        }
    }

    // The event tap must return the translated drag before AppKit moves the
    // cursor panel. Only the visual position can be superseded, never input.
    @MainActor
    final class PointerPreview {
        private var pending: CGPoint?

        func enqueue(_ point: CGPoint, draw: @escaping @MainActor (CGPoint) -> Void) {
            let scheduled = pending != nil
            pending = point
            guard !scheduled else { return }
            // Owned by one gesture. Ending it discards any outstanding draw.
            DispatchQueue.main.async { [weak self] in
                guard let self, let latest = self.pending else { return }
                self.pending = nil
                draw(latest)
            }
        }
    }

    @discardableResult
    func redirect(_ event: CGEvent, stripping modifiers: CGEventFlags = .maskControl) -> Pointer {
        let physical = event.location
        event.flags.subtract(modifiers)
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        if event.type == .leftMouseDown {
            event.location = anchor
            event.setIntegerValueField(.mouseEventDeltaX, value: 0)
            event.setIntegerValueField(.mouseEventDeltaY, value: 0)
            event.setDoubleValueField(.mouseEventPressure, value: 1)
        } else {
            event.location = translate(physical)
            if target.column == .middle { event.setIntegerValueField(.mouseEventDeltaX, value: 0) }
            if target.row == .middle { event.setIntegerValueField(.mouseEventDeltaY, value: 0) }
        }
        return Pointer(physical: physical, edge: event.location)
    }
}
