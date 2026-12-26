import AppKit
import PonLayout
import os

// External drops and single-window layout commands share the AX queue. It orders
// each step with the next control hit test. No sleeping between steps on it.
extension Window {
    fileprivate func ownsSnap(_ target: WindowTarget) -> Bool {
        target.pid != getpid() && AXIsProcessTrusted() && identity == target
    }
}

final class SnapWriter: @unchecked Sendable {
    private let window: Window
    private let target: WindowTarget
    private let start: CGRect
    private let drop: Bool
    private var retried = false  // AX queue only
    // Each interrupted attempt stays cancelled. All attempts for one drop
    // observe the same accepted geometry, even before a queued retry starts.
    private struct Progress {
        var invalid = false
        var last: CGRect?
        var delayed: CGRect?
    }
    private let progress: OSAllocatedUnfairLock<Progress>
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private var cancelled: Bool { stopped.withLock { $0 } }
    var last: CGRect? { progress.withLock { $0.last } }

    init(_ window: Window, target: WindowTarget, start: CGRect, drop: Bool = false) {
        self.window = window
        self.target = target
        self.start = start
        self.drop = drop
        progress = OSAllocatedUnfairLock(initialState: Progress())
    }

    init(continuing previous: SnapWriter) {
        window = previous.window
        target = previous.target
        start = previous.start
        drop = false
        progress = previous.progress
    }

    func stop() {
        stopped.withLock { $0 = true }
    }

    func enqueue(
        _ goal: WindowDestination, motion: Bool = false, sameScreenDrop: Bool = false,
        missAt point: CGPoint? = nil, finished: @escaping @MainActor @Sendable (CGRect?) -> Void
    ) {
        let rect = goal.rect
        AXFrameApplier.queue.async { [self] in
            guard !cancelled else { return }
            // A click can arrive while the old setter is in flight. Sample
            // its result here, behind that setter, never on the input thread.
            let prior = progress.withLock { $0 }
            let expected = prior.last ?? start
            // A missing hit is not proof of a different window. The AX queue
            // rechecks the source after any in-flight write, without blocking down.
            if let point, expected.contains(point) || prior.delayed?.contains(point) == true {
                return reject(finished)
            }
            guard !prior.invalid else { return reject(finished) }
            guard window.ownsSnap(target) else { return recoverDrop(goal, finished) }
            // Capture the AX side of a released drag before preparing the app.
            // Allow a lagging source to converge only to one of the two initial
            // samples. Resumed clicks and menu actions keep their exact anchor.
            var release: CGRect?
            if drop, !retried, prior.last == nil, let ax = window.frame, ax != expected {
                guard ax.size == expected.size, window.rollbackFrame == expected else { return reject(finished) }
                release = ax
            }
            var before: CGRect?
            var resizeDeadline: DispatchTime?
            var submitted = false
            window.withImmediateFrameChanges {
                guard !cancelled else { return }
                // Preparing immediate changes itself can block on the app.
                // A stale read directly after a write can catch up one step later.
                guard let live = window.frame else { return recoverDrop(goal, finished) }
                if retried {
                    guard live == start, target.currentFrame == start, NSEvent.pressedMouseButtons == 0 else {
                        return reject(finished)
                    }
                } else if live != expected && live != prior.delayed {
                    guard live == release, window.rollbackFrame == live else { return reject(finished) }
                }
                guard !cancelled else { return }
                if live == rect {
                    progress.withLock {
                        $0.last = live
                        $0.delayed = nil
                    }
                    DispatchQueue.main.async { finished(live) }
                    return
                }
                before = live
                guard let write = SnapMotion.Write(window, from: live, to: rect, in: goal.area) else {
                    return reject(finished)
                }
                let animated = motion && SystemWindow.beginPlacement { !cancelled }
                if animated && sameScreenDrop && live.origin != rect.origin && live.size != rect.size {
                    guard !cancelled else { return }
                    window.setPosition(rect.origin)
                    resizeDeadline = .now() + .milliseconds(46)
                    // A press can interrupt the gap between attributes. A resumed
                    // click must recognize either side of this position write.
                    let pending = CGRect(origin: rect.origin, size: live.size)
                    progress.withLock { $0.delayed = pending }
                } else {
                    write.send(animated: animated) { !cancelled }
                    submitted = !cancelled
                }
            }
            guard let before else { return }
            if let resizeDeadline {
                resizeWhenMoving(goal, from: before, until: resizeDeadline, finished: finished)
            } else {
                settle(goal, from: before, submitted: submitted, finished: finished)
            }
        }
    }

    // Yield the AX queue between samples so a new grab can run immediately.
    private func resizeWhenMoving(
        _ goal: WindowDestination, from before: CGRect, until deadline: DispatchTime,
        finished: @escaping @MainActor @Sendable (CGRect?) -> Void
    ) {
        guard !cancelled else { return }
        let rect = goal.rect
        guard let visible = target.currentFrame, visible.size == start.size else { return reject(finished) }
        if visible.origin == start.origin && DispatchTime.now() < deadline {
            AXFrameApplier.queue.asyncAfter(deadline: min(deadline, .now() + .milliseconds(2))) { [self] in
                resizeWhenMoving(goal, from: before, until: deadline, finished: finished)
            }
            return
        }
        // Presentation can be between endpoints. AX should already have the
        // requested position, or still be at the source if the move was refused.
        let path = CGRect(origin: start.origin, size: .zero)
            .union(CGRect(origin: rect.origin, size: .zero)).insetBy(dx: -2, dy: -2)
        guard path.contains(visible.origin), !cancelled else { return reject(finished) }
        var accepted = false
        window.withImmediateFrameChanges {
            guard !cancelled, window.ownsSnap(target), let live = window.frame,
                live == before
                    || live.origin == rect.origin && (live.size == before.size || live.size == rect.size),
                !cancelled
            else { return }
            if live.size != rect.size { window.setSize(rect.size) }
            accepted = true
        }
        guard accepted else { return recoverDrop(goal, finished) }
        settle(goal, from: before, submitted: true, finished: finished)
    }

    // A busy app may miss the AX timeout or ignore both writes while ending
    // its drag. Retry once without replaying the Dock notification, only if
    // both sources still agree on the exact release frame.
    private func recoverDrop(
        _ goal: WindowDestination, _ finished: @escaping @MainActor @Sendable (CGRect?) -> Void
    ) {
        guard drop, !retried, !cancelled else { return reject(finished) }
        retried = true
        AXFrameApplier.queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [self] in
            guard !cancelled else { return }
            enqueue(goal, finished: finished)
        }
    }

    private func reject(_ finished: @escaping @MainActor @Sendable (CGRect?) -> Void) {
        guard !cancelled else { return }
        stop()
        progress.withLock {
            $0.invalid = true
            $0.last = nil
        }
        DispatchQueue.main.async { finished(nil) }
    }

    private func settle(
        _ goal: WindowDestination, from before: CGRect, submitted: Bool,
        finished: @escaping @MainActor @Sendable (CGRect?) -> Void
    ) {
        let rect = goal.rect
        // A different origin may be a native move during a slow AX call.
        // Never use that observation as permission to settle a later frame.
        var observed = window.frame
        if !cancelled, observed?.matchesPlacement(rect) != true {
            // A constrained app may accept only one attribute, or AX may
            // still return the pre-write frame. Never repair an external move.
            if observed == before || observed == nil { observed = window.frame }
            if observed == before || observed == nil, window.rollbackFrame == rect { observed = rect }
            if let live = observed, live != before, !live.matchesPlacement(rect),
                window.ownsSnap(target), window.rollbackFrame == live, !cancelled
            {
                if live.origin == rect.origin && live.size == before.size {
                    window.setSize(rect.size)
                    observed = window.frame
                } else if live.size == rect.size && live.origin == before.origin {
                    window.setPosition(rect.origin)
                    observed = window.frame
                }
            }
        }
        if drop, submitted, before == start, observed == nil || observed == start, !retried {
            return recoverDrop(goal, finished)
        }
        let aligned = goal.align(window, observed: observed, from: before) {
            !cancelled && window.ownsSnap(target)
        }
        let actual = aligned.flatMap { frame in
            frame.origin == before.origin || frame.origin == rect.origin || goal.accepts(frame) ? frame : nil
        }
        progress.withLock { state in
            state.last = actual
            state.delayed = actual == before && submitted ? rect : nil
            state.invalid = actual == nil
        }
        guard !cancelled else { return }
        if actual == nil { stop() }
        DispatchQueue.main.async { finished(actual) }
    }
}
