import AppKit
import ApplicationServices
import Foundation
import PonLayout
import os

protocol LinkedWindow {
    var frame: CGRect? { get }
    var rollbackFrame: CGRect? { get }
    func setSize(_ size: CGSize)
    func setPosition(_ point: CGPoint)
}

extension LinkedWindow {
    var rollbackFrame: CGRect? { nil }
}

extension Window: LinkedWindow {
    var rollbackFrame: CGRect? {
        // Check both the original AX handle and WindowServer's single-window
        // description against the captured owner and window number.
        guard let target, identity == target else { return nil }
        return target.presentedFrame
    }
}

// A click and a release coordinate alone must never start a resize.
struct LinkedHandleDrag {
    let start: SplitSeam
    let press: CGPoint
    private(set) var latest: CGPoint?
    var moved: Bool { latest != nil }

    mutating func move(to point: CGPoint) -> SplitSeam? {
        let delta = start.coordinate(point) - start.coordinate(press)
        guard moved || abs(delta) >= 3 else { return nil }
        latest = point
        return start.moved(by: delta)
    }
}

// The handle previews locally. Only release queues a single group change.
final class LinkedResize: @unchecked Sendable {
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Pon", category: "LinkedResize")
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    typealias Recorder = @MainActor @Sendable ([WindowTarget], [CGRect], [CGRect]) -> Void
    private let record: Recorder?
    private let pressed: LinkedParticipants
    private var targets: [WindowTarget]
    private let start: SplitSeam
    @MainActor private var accepted: SplitSeam?

    // Let the ordinary clamp/rollback algorithm negotiate with external
    // windows on its own lane. Only the accepted local frame reaches AppKit.
    final class SettingsParticipant: LinkedWindow {
        private var bounds: CGRect
        init(_ frame: CGRect) { bounds = frame }
        var frame: CGRect? { bounds }
        var rollbackFrame: CGRect? { bounds }
        func setSize(_ size: CGSize) {
            bounds.size = SettingsAccess.clamped(size)
        }
        func setPosition(_ point: CGPoint) { bounds.origin = point }
    }

    init(seam: SplitSeam, pressed: LinkedParticipants, record: Recorder?) {
        self.pressed = pressed
        self.record = record
        self.targets = pressed.targets
        start = seam
    }

    func commit(_ next: SplitSeam, motion: Bool) {
        let deadline = DispatchTime.now() + .milliseconds(360)
        AXFrameApplier.queue.async { [self] in
            guard next != start else { return }
            guard
                let group = pressed.resolve(
                    lookup: { target, frame -> Window? in
                        guard !cancelled.withLock({ $0 }), let window = target.resolve(at: frame),
                            window.target == target
                        else { return nil }
                        return window
                    },
                    overlay: { front, window in
                        guard let pair = pressed.pairs[front], pair.verify(window: window, deadline: deadline)
                        else { return false }
                        guard let live = front.presentedFrame, live.matchesPlacement(pair.frame, tolerance: 2)
                        else { return false }
                        return pair.back.presentedFrame == live
                    }), !cancelled.withLock({ $0 })
            else {
                if !cancelled.withLock({ $0 }) {
                    if DispatchTime.now() >= deadline {
                        Self.log.notice("Window verification timed out")
                    } else {
                        Self.log.notice("Window identity, frame or helper verification failed")
                    }
                }
                return
            }
            // Both undo and the post-write presentation check use the actual AX owners.
            targets = group.targets
            let peers = Participants(windows: group.windows)
            let observed = peers.read { [start] i, window in
                let frame = window.frame
                return frame?.matchesPlacement(start.frames[i], tolerance: 2) == true ? frame : window.frame
            }
            guard let measured = start.measured(observed) else { return }
            let proposed = measured.moved(by: next.position - start.position)
            let local = targets.firstIndex { $0.pid == SettingsAccess.pid }
            var participants: [any LinkedWindow] = group.windows
            if let local { participants[local] = SettingsParticipant(measured.frames[local]) }
            let restore = Set(targets.map(\.pid)).compactMap(AXUIElement.suspendEnhancedUI)
            var stage = "Participant changed before resize"
            let result = Self.applyResize(participants, from: measured, motion: motion) {
                let live = WindowTarget.visible(including: local.map { targets[$0] })
                guard pressed.recheck(live, resolved: targets) else { return nil }
                if let local, group.windows[local].frame != measured.frames[local] { return nil }
                stage = "Write or readback failed"
                return cancelled.withLock { $0 ? nil : proposed }
            }
            for restoreUI in restore { restoreUI() }
            if result == nil, !cancelled.withLock({ $0 }) {
                Self.log.notice("\(stage, privacy: .public)")
            } else if result == measured {
                Self.log.notice("Shrink unchanged after retries")
            }
            guard let result, result != measured else { return }
            DispatchQueue.main.async { [self, targets, start = measured] in
                if let local {
                    let id = targets[local]
                    let before = start.frames[local]
                    let after = result.frames[local]
                    let owned = !cancelled.withLock({ $0 }) && SettingsAccess.frame(id) == before
                    if owned { SettingsAccess.apply(after, to: id) }
                    guard owned, SettingsAccess.frame(id) == after else {
                        // A close, sheet or intervening move invalidated the
                        // local half. Never undo another owner's later edits.
                        AXFrameApplier.queue.async { [start] in
                            for i in targets.indices where i != local {
                                let peer = peers.windows[i]
                                guard peer.frame == result.frames[i], peer.rollbackFrame == result.frames[i],
                                    let window = peer as? Window, window.identity == targets[i]
                                else { continue }
                                window.apply(start.frames[i])
                            }
                        }
                        return
                    }
                }
                accepted = result
                record?(targets, start.frames, result.frames)
            }
        }
    }

    func cancelPending() {
        cancelled.withLock { $0 = true }
    }

    func afterLanding(_ done: @escaping @MainActor @Sendable ([WindowTarget], SplitSeam?) -> Void) {
        AXFrameApplier.queue.async { [self] in
            DispatchQueue.main.async { [self, targets] in done(targets, accepted) }
        }
    }

    // Each phase joins before the next one starts. Each distinct AX window
    // belongs to exactly one iteration, even for two rows in the same app.
    private struct Participants: @unchecked Sendable {
        let windows: [any LinkedWindow]

        // A separate barrier between size and position exposes the
        // temporary far edge until the slowest sibling completes.
        func write(from frames: [CGRect], to seam: SplitSeam, shrinking: Range<Int>) {
            DispatchQueue.concurrentPerform(iterations: windows.count) { offset in
                let i = offset == 0 ? 0 : windows.count - offset
                let window = windows[i]
                let from = frames[i]
                let to = seam.frames[i]
                let sizeFirst = shrinking.contains(i)
                if sizeFirst && from.size != to.size { window.setSize(to.size) }
                if from.origin != to.origin { window.setPosition(to.origin) }
                if !sizeFirst && from.size != to.size { window.setSize(to.size) }
            }
        }

        func read(_ action: @Sendable (Int, any LinkedWindow) -> CGRect?) -> [CGRect?] {
            let results = OSAllocatedUnfairLock(initialState: [CGRect?](repeating: nil, count: windows.count))
            DispatchQueue.concurrentPerform(iterations: windows.count) { i in
                let frame = action(i, windows[i])
                results.withLock { $0[i] = frame }
            }
            return results.withLock { $0 }
        }
    }

    static func applyResize(
        _ windows: [any LinkedWindow], from seam: SplitSeam, motion: Bool = false, latest: () -> SplitSeam?
    ) -> SplitSeam? {
        let peers = Participants(windows: windows)
        guard let next = latest() else { return nil }
        if next == seam { return seam }
        // Once the first write goes out, finish this group before cancellation.
        let growFirst = next.position > seam.position
        let first = 0..<seam.split
        let second = seam.split..<windows.count
        let shrinking = growFirst ? second : first
        // A stale read can make both the reported and adjusted sizes equal
        // the original. Retain what was actually sent independently.
        var sent = seam.frames
        for i in shrinking { sent[i].size = next.frames[i].size }
        var requested = seam.frames
        // Retry only contradictory old frames. The other windows are
        // already verified and a genuinely new position must be left alone.
        func readBack(_ i: Int, from old: CGRect, to target: CGRect) -> CGRect? {
            var live = windows[i].frame
            let deadline = DispatchTime.now() + .milliseconds(2)
            for _ in 0..<4 {
                // A paired write can temporarily expose just one attribute.
                guard let value = live, value != target, old != target,
                    value.origin == old.origin || value.origin == target.origin,
                    value.size == old.size || value.size == target.size,
                    DispatchTime.now() < deadline
                else { break }
                live = windows[i].frame
            }
            return live
        }
        func rollback(_ target: [CGRect]) -> SplitSeam? {
            for i in windows.indices where sent[i] != seam.frames[i] || target[i] != seam.frames[i] {
                let original = seam.frames[i]
                func owned(_ rect: CGRect) -> Bool {
                    [original.origin, sent[i].origin, target[i].origin].contains(rect.origin)
                        && [original.size, sent[i].size, requested[i].size, target[i].size].contains(rect.size)
                }
                func readOwned() -> (ax: CGRect, presented: CGRect)? {
                    guard let ax = windows[i].frame, owned(ax),
                        let presented = windows[i].rollbackFrame, owned(presented)
                    else { return nil }
                    return (ax, presented)
                }
                // Either source may lag. Never let one stale original mask
                // an accepted write, or ignore a change outside this gesture.
                guard var pair = readOwned() else { continue }
                if pair.ax != pair.presented {
                    guard let checked = readOwned() else { continue }
                    pair = checked
                }
                for _ in 0..<2 {
                    if pair.ax == original && pair.presented == original { break }
                    let move = pair.ax.origin != original.origin || pair.presented.origin != original.origin
                    let resize = pair.ax.size != original.size || pair.presented.size != original.size
                    let grow = seam.length(pair.presented) < seam.length(original)
                    if resize && !grow { windows[i].setSize(original.size) }
                    if move { windows[i].setPosition(original.origin) }
                    if resize && grow {
                        if move {
                            // One source may still show the pre-move origin.
                            // Retry the move only on a confirmed refusal.
                            guard var checked = readOwned() else { break }
                            if checked.ax.origin != checked.presented.origin {
                                guard let fresh = readOwned(), fresh.ax.origin == fresh.presented.origin else {
                                    break
                                }
                                checked = fresh
                            }
                            if checked.presented.origin != original.origin {
                                guard checked.ax == checked.presented else { break }
                                pair = checked
                                continue
                            }
                        }
                        windows[i].setSize(original.size)
                    }
                    // Retry only if both sources still confirm the same
                    // outstanding change. Stop immediately on external edits.
                    guard let checked = readOwned(), checked.ax == checked.presented else { break }
                    pair = checked
                }
            }
            return nil
        }

        // Probe the shrinking windows once per release, including reversals.
        // Only the shrink probe is known before we learn the app minima.
        // Subsequent corrections belong to this same release.
        let probes =
            motion
            ? shrinking.compactMap { i -> SnapMotion.Write? in
                guard let window = windows[i] as? Window else { return nil }
                return SnapMotion.Write(window, from: seam.frames[i], to: sent[i], in: seam.frames[i])
            } : []
        let submitted = SnapMotion.submit(probes) { latest() == next }
        if !submitted && !probes.isEmpty && latest() != next { return nil }
        var excess: CGFloat = 0
        let sizes = peers.read { i, window in
            guard shrinking.contains(i), next.frames[i].size != seam.frames[i].size else { return seam.frames[i] }
            if !submitted || !(window is Window) { window.setSize(next.frames[i].size) }
            let read = window.frame
            guard read == seam.frames[i] || read == nil else { return read }
            let second = window.frame
            return second == seam.frames[i] ? window.frame : second
        }
        for i in shrinking {
            requested[i].size = sizes[i]?.size ?? next.frames[i].size
            excess = max(excess, seam.length(requested[i]) - seam.length(next.frames[i]))
        }
        guard shrinking.allSatisfy({ sizes[$0]?.origin == seam.frames[$0].origin }) else {
            return rollback(requested)
        }
        let actual = seam.adjusted(next, forExcess: excess, growingFirst: growFirst)
        let accepted = requested
        peers.write(from: accepted, to: actual, shrinking: shrinking)
        let after = peers.read { i, window in
            let frame = actual.frames[i]
            let resize = accepted[i].size != frame.size
            let observed = window.frame
            // A refusal and a delayed shrink can report the same old size.
            // Leave the agreed size as the last command in that ambiguous case.
            if shrinking.contains(i), frame == seam.frames[i], !resize,
                frame.size != next.frames[i].size, observed == frame
            {
                window.setSize(frame.size)
                return window.frame
            }
            return observed
        }
        for i in windows.indices where after[i] != actual.frames[i] {
            let target = actual.frames[i]
            guard readBack(i, from: seam.frames[i], to: target) == target else {
                return rollback(actual.frames)
            }
        }
        return actual
    }
}
