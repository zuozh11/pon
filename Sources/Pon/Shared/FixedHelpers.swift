import AppKit
import PonLayout
import os

extension WindowTarget {
    /// On the input thread use only already verified roles and warm cold pairs
    /// off-thread. A worker taking a one-off snapshot can verify them inline.
    static func withoutFixedHelpers(_ stack: [WindowStack.Surface]) -> [WindowStack.Surface] {
        FixedHelpers.inspect(stack).windows
    }
}

struct FixedHelpers {
    struct Pair: Hashable, Sendable {
        struct Control: Equatable, Sendable {
            let target: WindowTarget
            let frame: CGRect
        }
        let front: WindowTarget
        let back: WindowTarget
        let frame: CGRect
        let controls: [Control]

        func hash(into hasher: inout Hasher) {
            hasher.combine(front)
            hasher.combine(back)
        }

        // Geometry proposes identities only. Stop at the first unrelated
        // surface, even when a matching standard window exists farther down.
        static func candidate(in stack: [WindowStack.Surface], at index: Int) -> Self? {
            guard stack.indices.contains(index) else { return nil }
            let a = stack[index]
            guard a.target.pid > 0, a.target.number != 0, a.frame.isUsable else { return nil }
            var controls: [Control] = []
            for b in stack[(index + 1)...] {
                guard b.target.pid == a.target.pid, b.target.number != 0, b.target != a.target else { return nil }
                if b.frame == a.frame {
                    return Self(front: a.target, back: b.target, frame: a.frame, controls: controls)
                }
                guard min(b.frame.width, b.frame.height) < 64, a.frame.insetBy(dx: 0.5, dy: 0.5).contains(b.frame)
                else { return nil }
                controls.append(Control(target: b.target, frame: b.frame))
            }
            return nil
        }

        static func candidate(_ front: WindowTarget, in stack: [WindowStack.Surface]) -> Self? {
            stack.firstIndex { $0.target == front }.flatMap { candidate(in: stack, at: $0) }
        }

        func accepts(_ point: CGPoint) -> Bool {
            frame.contains(point) && !controls.contains { $0.frame.contains(point) }
        }

        func sameMembers(as other: Self) -> Bool {
            front == other.front && back == other.back && controls.map(\.target) == other.controls.map(\.target)
        }

        // An unlisted helper needs a successful AX lookup. Only an entirely
        // identified application window list and two independent, positive
        // window hits can establish a compositor-only surface.
        func permits(
            listed: Set<WindowTarget>?, fixed: (WindowTarget) -> Bool,
            hit: (CGPoint) -> WindowTarget?
        ) -> Bool {
            guard let listed, listed.contains(back),
                controls.allSatisfy({ listed.contains($0.target) && fixed($0.target) })
            else { return false }
            if listed.contains(front) { return fixed(front) }
            let probes = [
                frame.center,
                CGPoint(x: frame.midX, y: frame.minY + min(22, frame.height * 0.2)),
                CGPoint(x: frame.maxX - min(24, frame.width * 0.2), y: frame.midY),
            ]
            var confirmed = 0
            for point in probes where !controls.contains(where: { $0.frame.contains(point) }) {
                guard hit(point) == back else { return false }
                confirmed += 1
                if confirmed == 2 { return true }
            }
            return false
        }

        // A title-bar drag can already have moved by the first AX reply.
        // Only refresh the geometry of the original, still ordered group.
        func verifyMoving() -> Bool {
            guard let current = Pair.candidate(front, in: WindowTarget.visible()),
                sameMembers(as: current)
            else { return false }
            return current.verify()
        }

        // Once selected, only the original helper, controls and owner matter.
        func selectedLayers(in windows: [WindowStack.Surface]) -> Pair? {
            let members = Set([front, back] + controls.map(\.target))
            guard let current = Pair.candidate(front, in: windows.filter { members.contains($0.target) }),
                sameMembers(as: current)
            else { return nil }
            return current
        }

        func verify(window: Window, at released: CGRect) -> Bool {
            guard let current = selectedLayers(in: WindowTarget.visible()),
                current.frame == released
            else { return false }
            return current.verify(window: window)
        }

        func verify(
            window: Window? = nil, press: CGPoint? = nil, deadline: DispatchTime = .now() + .milliseconds(190)
        ) -> Bool {
            guard SystemWindow.supportsNumbers, front.pid != getpid(), DispatchTime.now() < deadline else {
                return false
            }
            let app = SystemWindow.application(front.pid)
            guard let list = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return false }
            var elements: [WindowTarget: AXUIElement] = [:]
            var complete = true
            for item in list {
                guard DispatchTime.now() < deadline else { return false }
                AXUIElementSetMessagingTimeout(item, 0.05)
                guard let id = WindowTarget(item), id.pid == front.pid, elements[id] == nil else {
                    complete = false
                    continue
                }
                elements[id] = item
            }
            guard complete || elements[front] != nil, let standard = elements[back],
                attribute(standard, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                let resolved = window ?? Window(element: standard), resolved.target == back,
                CFEqual(resolved.element, standard)
            else { return false }
            if elements[front] == nil {
                guard resolved.frame == frame, front.presentedFrame == frame, back.presentedFrame == frame else {
                    return false
                }
            }
            func hit(_ point: CGPoint) -> WindowTarget? {
                var element: AXUIElement?
                guard DispatchTime.now() < deadline,
                    AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element) == .success,
                    let element
                else { return nil }
                AXUIElementSetMessagingTimeout(element, 0.05)
                let owner =
                    element.element(kAXWindowAttribute) ?? element.element(kAXTopLevelUIElementAttribute) ?? element
                guard CFEqual(owner, standard) else { return nil }
                return WindowTarget(owner)
            }
            if elements[front] == nil, let press, hit(press) != back { return false }
            let allowed = permits(
                listed: Set(elements.keys),
                fixed: { id in
                    guard DispatchTime.now() < deadline, let item = elements[id],
                        attribute(item, kAXSubroleAttribute) as? String == kAXUnknownSubrole
                    else { return false }
                    var writable = DarwinBoolean(false)
                    return AXUIElementIsAttributeSettable(item, kAXSizeAttribute as CFString, &writable) == .success
                        && !writable.boolValue
                }, hit: hit)
            return allowed && DispatchTime.now() < deadline
        }
    }

    let windows: [WindowStack.Surface]
    let aliases: [WindowTarget: WindowTarget]
    let pending: Set<WindowTarget>

    init(_ stack: [WindowStack.Surface], verify: (Pair) -> Bool?) {
        var aliases: [WindowTarget: WindowTarget] = [:]
        var pending = Set<WindowTarget>()
        for index in stack.indices {
            guard let pair = Pair.candidate(in: stack, at: index) else { continue }
            switch verify(pair) {
            case true:
                aliases[pair.front] = pair.back
                for control in pair.controls { aliases[control.target] = pair.back }
            case nil: pending.insert(pair.front)
            default: break
            }
        }
        self.aliases = aliases
        self.pending = pending
        windows = aliases.isEmpty ? stack : stack.filter { aliases[$0.target] == nil }
    }

    // Cache role proofs only. Always check live adjacency, owner, IDs and
    // equality of the complete frames, even on a warm Mission Control tick.
    private struct Proof: Sendable {
        let fixed: Bool?
        let expires: TimeInterval
    }
    private static let cache = OSAllocatedUnfairLock(initialState: [Pair: Proof]())

    static func inspect(_ stack: [WindowStack.Surface]) -> Self {
        let now = CACurrentMediaTime()
        let main = Thread.isMainThread
        return Self(stack) { pair in
            let proof = cache.withLock { entries -> Proof? in
                if let prior = entries[pair], prior.expires > now { return prior }
                if entries.count >= 128 { entries = entries.filter { $0.value.expires > now } }
                entries[pair] = Proof(fixed: nil, expires: now + 1)
                return nil
            }
            if let result = proof?.fixed { return result }
            if !main { return resolve(pair) }
            if proof == nil {
                DispatchQueue.global(qos: .userInitiated).async { _ = resolve(pair) }
            }
            return nil
        }
    }

    private static func resolve(_ pair: Pair) -> Bool {
        let result = pair.verify()
        let proof = Proof(fixed: result, expires: CACurrentMediaTime() + (result ? 5 : 1))
        cache.withLock { $0[pair] = proof }
        return result
    }
}
