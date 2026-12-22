import ApplicationServices
import Foundation
import os

/// One serial lane for hit testing and writes. A new press sees the previous
/// release on the same window, even when the two arrive in the same run-loop turn.
final class AXFrameApplier: @unchecked Sendable {
    static let queue = DispatchQueue(label: "Pon.ax", qos: .userInteractive)
    private let input = OSAllocatedUnfairLock(
        initialState: (point: CGPoint?.none, scheduled: false, cancelled: false))
    private var cancelled: Bool { input.withLock { $0.cancelled } }
    private let released = DispatchSemaphore(value: 0)

    let target: ResizeTarget
    let window: AXUIElement?
    let local: WindowTarget?
    let id: WindowTarget?
    var frame: CGRect? { local.flatMap(SettingsAccess.frame) ?? window?.frame }
    var placementWindow: Window? {
        if let local { return Window(settings: local) }
        return window.flatMap(Window.init(element:))
    }

    init(settings: WindowTarget, frame: CGRect, at point: CGPoint, displays: [DragDisplay], center: CGFloat) {
        local = settings
        id = settings
        window = nil
        owner = settings.pid
        initial = frame
        actual = frame
        press = point
        self.displays = displays
        target = ResizeTarget.from(point: point, frame: frame, center: center)
        geometry = DragGeometry(target: target, frame: frame, press: point, displays: displays)
    }

    @MainActor func updateSettings(_ point: CGPoint) -> CGRect? {
        guard let local, !cancelled, SettingsAccess.frame(local) == actual else { return nil }
        let next = geometry.destination(at: point, actual: actual)
        let size = SettingsAccess.clamped(next.size)
        let rect = target == .move ? next : target.anchored(size: size, in: geometry.start)
        if rect != actual { SettingsAccess.apply(rect, to: local) }
        guard let live = SettingsAccess.frame(local) else { return nil }
        actual = live
        return live
    }
    let initial: CGRect
    let press: CGPoint
    let displays: [DragDisplay]
    let owner: pid_t
    private let rightGripClear = OSAllocatedUnfairLock(initialState: false)
    var allowsNativeGrip: Bool {
        target != ResizeTarget(column: .end, row: .middle) || rightGripClear.withLock { $0 }
    }

    // Mutable geometry and AX references are only used on queue.
    private var geometry: DragGeometry
    private var actual: CGRect
    private var rejectedAnchor: CGPoint?
    private var nextUpdate = DispatchTime.now()

    init?(window: AXWindow, at point: CGPoint, displays: [DragDisplay], center: CGFloat) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window.element, &pid) == .success, pid != getpid() else { return nil }
        local = nil
        id = SystemWindow.number(of: window.element).map { WindowTarget(pid: pid, number: $0) }
        self.owner = pid
        self.initial = window.frame
        self.press = point
        self.displays = displays
        let zone = ResizeTarget.from(point: point, frame: window.frame, center: center)
        if zone == .move {
            target = .move
        } else {
            // AXWindow already verified that the standard window is movable.
            var resizable = DarwinBoolean(false)
            guard
                AXUIElementIsAttributeSettable(window.element, kAXSizeAttribute as CFString, &resizable) == .success
            else { return nil }
            target = resizable.boolValue ? zone : .move
        }
        self.window = window.element
        AXUIElementSetMessagingTimeout(window.element, 0.08)
        actual = window.frame
        geometry = DragGeometry(target: target, frame: window.frame, press: point, displays: displays)
    }

    static func begin(
        at point: CGPoint, displays: [DragDisplay], center: CGFloat = 0.25,
        locate: @escaping @Sendable (CGPoint, DispatchTime) -> AXWindow? = {
            AXWindow.locate($0, deadline: $1)
        },
        onTimeout: () -> Void
    ) -> AXFrameApplier? {
        let deadline = DispatchTime.now() + .milliseconds(35)
        let result = OSAllocatedUnfairLock<AXFrameApplier?>(initialState: nil)
        let work = DispatchWorkItem {
            guard let window = locate(point, deadline), DispatchTime.now() < deadline,
                let drag = AXFrameApplier(window: window, at: point, displays: displays, center: center)
            else { return }
            result.withLock { $0 = drag }
            guard drag.target == ResizeTarget(column: .end, row: .middle),
                let mapping = NativeResize(
                    target: drag.target, frame: drag.initial, press: point,
                    displays: displays.map(\.workArea))
            else { return }
            // Optional hit testing never extends the press wait. Use the
            // native rim only if it is clear before the first drag.
            let until = min(deadline, DispatchTime.now() + .milliseconds(6))
            queue.async {
                guard let element = drag.window,
                    AXWindow.clearRightGrip(on: element, at: mapping.anchor, deadline: until),
                    DispatchTime.now() < until
                else { return }
                drag.rightGripClear.withLock { $0 = true }
            }
        }
        queue.async(execute: work)
        // A hung app must not hold up the event stream. Late lookups never write.
        guard work.wait(timeout: deadline) == .success else {
            work.cancel()
            onTimeout()
            return nil
        }
        return result.withLock { $0 }
    }

    /// Restore the free-floating size on the same serial lane as the first move.
    func unsnap(to rect: CGRect) {
        guard target == .move else { return }
        if let local {
            guard !cancelled, SettingsAccess.frame(local) == actual else { return }
            SettingsAccess.apply(rect, to: local)
            actual = SettingsAccess.frame(local) ?? initial
            geometry = DragGeometry(target: target, frame: actual, press: press, displays: displays)
            return
        }
        Self.queue.async {
            guard !self.cancelled, let window = self.placementWindow,
                AXIsProcessTrusted(), !self.cancelled
            else { return }
            window.withImmediateFrameChanges {
                if !self.cancelled { window.setSize(rect.size) }
                if !self.cancelled { window.setPosition(rect.origin) }
                if !self.cancelled { window.setSize(rect.size) }
            }
            self.actual = window.frame ?? self.initial
            self.geometry = DragGeometry(
                target: self.target, frame: self.actual, press: self.press, displays: self.displays)
        }
    }

    /// The snap must be the last write, even when an AX move is already in flight.
    func endForPlacement(_ completion: @escaping @MainActor @Sendable () -> Void) {
        cancel()
        Self.afterUpdates(completion)
    }

    static func afterUpdates(_ completion: @escaping @MainActor @Sendable () -> Void) {
        queue.async { DispatchQueue.main.async { completion() } }
    }

    func enqueue(
        _ point: CGPoint, final: Bool = false,
        feedback: @escaping @MainActor @Sendable (AXFrameApplier, CGRect) -> Void
    ) {
        let schedule = input.withLock { latest in
            guard !latest.cancelled else { return false }
            // An identical mouse-up must not replay a refused or externally
            // adjusted move. Keep the point until superseded or cancelled.
            if target == .move && latest.point == point { return false }
            latest.point = point
            defer { latest.scheduled = true }
            return !latest.scheduled
        }
        if final { released.signal() }
        guard schedule else { return }
        Self.queue.async {
            // Apply the first sample immediately. Merge high-rate input between
            // frames, waking early on release so a re-grab never waits for a timer.
            if self.nextUpdate > .now() { _ = self.released.wait(timeout: self.nextUpdate) }
            let point = self.input.withLock { latest in
                latest.scheduled = false
                return latest.point
            }
            guard let point else { return }
            self.nextUpdate = .now() + .milliseconds(8)
            guard let frame = self.apply(point) else { return }
            DispatchQueue.main.async { feedback(self, frame) }
        }
    }

    func cancel() {
        input.withLock {
            $0.point = nil
            $0.cancelled = true
        }
        released.signal()
    }

    static func finishPendingUpdates() {
        queue.sync {}
    }

    private func apply(_ point: CGPoint) -> CGRect? {
        guard let window, !cancelled else { return nil }
        let previous = geometry.requested.size
        let next = geometry.destination(at: point, actual: actual)
        guard next != actual else { return actual }
        let result = window.withImmediateFrameChanges {
            target == .move ? move(to: next.origin, sample: point) : resize(to: next, from: previous)
        }
        guard let frame = result else { return nil }
        actual = frame
        return frame
    }

    private func move(to origin: CGPoint, sample: CGPoint) -> CGRect? {
        // Commit each sampled frame even when input arrives faster than AX.
        // Only the retry needs to match the newest sample.
        guard let window, origin != actual.origin, input.withLock({ $0.point != nil }) else { return actual }
        let start = DispatchTime.now()
        let deadline = start + .milliseconds(35)
        let placed = window.setPosition(origin)
        guard placed == actual, .now() < deadline else { return placed }
        // A delayed write can still arrive after mouse-up. Wait from the time
        // of the request, waking immediately if the gesture was cancelled.
        let check = start + .milliseconds(14)
        while released.wait(timeout: check) == .success {
            guard let latest = input.withLock({ $0.point }) else { return nil }
            if latest != sample {
                // Give a distinct release priority. When returning to the
                // starting position, first check whether the old write landed.
                var preview = geometry
                let end = preview.destination(at: latest, actual: actual).origin
                if end != actual.origin && end != origin {
                    nextUpdate = .now()
                    return placed
                }
            }
        }
        let observed = window.frame
        // A single flick may have no further samples. Only retry an unchanged
        // window, while this is still the latest request in the same gesture.
        guard observed == actual, .now() < deadline,
            input.withLock({ $0.point == sample })
        else { return observed }
        return window.setPosition(origin)
    }

    private func resize(to next: CGRect, from previous: CGSize) -> CGRect? {
        guard let window else { return nil }
        // Some apps acknowledge a write before applying it on their next frame.
        // A stale size also gives a reversal the wrong starting point.
        func settled(_ result: CGRect?, from before: CGRect) -> CGRect? {
            guard result == before else { return result }
            Thread.sleep(forTimeInterval: 1.0 / 60)
            return window.frame
        }

        // Skip the extra read while pushing past a known limit. A reversal
        // crosses the accepted edge and must be checked again.
        func crosses(_ edge: CGFloat, from old: CGFloat, to new: CGFloat) -> Bool {
            new != edge && (old - edge) * (new - edge) <= 0
        }
        guard !cancelled else { return nil }
        var result = next.size == actual.size ? actual : window.setSize(next.size)
        if crosses(actual.width, from: previous.width, to: next.width)
            || crosses(actual.height, from: previous.height, to: next.height)
        {
            result = settled(result, from: actual)
        }
        guard !cancelled, let resized = result else { return nil }
        let origin = target.anchored(size: resized.size, in: geometry.start).origin
        guard origin != resized.origin else {
            rejectedAnchor = nil
            return resized
        }
        // Keep resizing if the app pins its origin. Retry positioning when the
        // pointer reverses or the app allows the origin to move again.
        if let blocked = rejectedAnchor, resized.origin == actual.origin,
            (blocked.x - resized.minX) * (origin.x - blocked.x) >= 0,
            (blocked.y - resized.minY) * (origin.y - blocked.y) >= 0
        {
            rejectedAnchor = origin
            return resized
        }
        rejectedAnchor = nil

        // Retry a missed position write once. Never undo an external adjustment.
        let placed = settled(window.setPosition(origin), from: resized)
        guard !cancelled, placed == resized else { return placed }
        let retry = window.setPosition(origin)
        guard !cancelled, retry == resized else { return retry }
        rejectedAnchor = origin
        return resized
    }
}
