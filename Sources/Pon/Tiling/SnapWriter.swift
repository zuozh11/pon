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
        _ goal: WindowDestination,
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
            func reject() {
                stop()
                progress.withLock {
                    $0.invalid = true
                    $0.last = nil
                }
                DispatchQueue.main.async { finished(nil) }
            }
            if let point, expected.contains(point) || prior.delayed?.contains(point) == true {
                return reject()
            }
            guard !prior.invalid, window.ownsSnap(target) else { return reject() }
            // Capture the AX side of a released drag before preparing the app.
            // Allow a lagging source to converge only to one of the two initial
            // samples. Resumed clicks and menu actions keep their exact anchor.
            var release: CGRect?
            if drop, prior.last == nil, let ax = window.frame, ax != expected {
                guard ax.size == expected.size, window.rollbackFrame == expected else { return reject() }
                release = ax
            }
            var before: CGRect?
            var submitted = false
            window.withImmediateFrameChanges {
                guard !cancelled else { return }
                // Preparing immediate changes itself can block on the app.
                // A stale read directly after a write can catch up one step later.
                guard let live = window.frame else { return reject() }
                if live != expected && live != prior.delayed {
                    guard live == release, window.rollbackFrame == live else { return reject() }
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
                let resize = live.size != rect.size
                let move = live.origin != rect.origin
                // Move before expanding toward the top/left so the old origin
                // cannot constrain the requested size. Shrink before moving out.
                let moveFirst = rect.width >= live.width && rect.height >= live.height
                if resize && !moveFirst { window.setSize(rect.size) }
                if move && !cancelled { window.setPosition(rect.origin) }
                // A mixed resize can be clipped by the old bottom/right
                // edge. Finish the growing axis after moving into free space.
                let clipped =
                    (rect.height > live.height && live.minY + rect.height > goal.area.maxY)
                    || (rect.width > live.width && live.minX + rect.width > goal.area.maxX)
                if resize && (moveFirst || (move && clipped)) && !cancelled { window.setSize(rect.size) }
                submitted = !cancelled
            }
            guard let before else { return }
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
            let aligned = goal.align(window, observed: observed, from: before) {
                !cancelled && window.ownsSnap(target)
            }
            let actual = aligned.flatMap { frame in
                frame.origin == before.origin || frame.origin == rect.origin || goal.accepts(frame) ? frame : nil
            }
            progress.withLock { [submitted] state in
                state.last = actual
                state.delayed = actual == before && submitted ? rect : nil
                state.invalid = actual == nil
            }
            guard !cancelled else { return }
            if actual == nil { stop() }
            DispatchQueue.main.async { finished(actual) }
        }
    }
}
