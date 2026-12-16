import CoreGraphics
import Foundation

/// A hold belongs to Command. Releasing Tab or holding it down for key repeat
/// must not switch early. A second chord may arrive while the previous one exits.
struct SwitchGesture: Equatable {
    let start: TimeInterval
    let delay: TimeInterval
    let initial: Int
    private(set) var steps: Int
    private(set) var releasedAt: TimeInterval?
    private(set) var cancelled = false
    private(set) var pair: Direction?
    var released: Bool { releasedAt != nil }
    var offset: Int { steps - initial }

    init(at time: TimeInterval, delay: TimeInterval, reverse: Bool) {
        start = time
        self.delay = delay
        initial = reverse ? -1 : 1
        steps = initial
    }

    func isLong(_ now: TimeInterval) -> Bool {
        (releasedAt ?? now) >= start + delay
    }

    mutating func release(at time: TimeInterval) {
        if !released { releasedAt = time }
    }
    mutating func cancel() { cancelled = true }
    mutating func navigate(reverse: Bool) {
        if !released && !cancelled { steps += reverse ? -1 : 1 }
    }
    mutating func pair(_ direction: Direction) {
        if !released && !cancelled { pair = pair == direction ? nil : direction }
    }

    static func index(base: Int, offset: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return ((base + offset) % count + count) % count
    }

    static func arrow(_ code: UInt16, flags: CGEventFlags) -> Direction? {
        guard flags.contains(.maskCommand), flags.intersection([.maskAlternate, .maskControl]).isEmpty else {
            return nil
        }
        return Direction(rawValue: code)
    }

    static func accepts(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskCommand)
            && flags.intersection([.maskAlternate, .maskControl, .maskSecondaryFn]).isEmpty
    }
}

struct WindowRecents {
    private(set) var history: [WindowTarget] = []

    mutating func remember(_ target: WindowTarget?) {
        guard let target, target.number != 0, target.pid > 0, target != history.first else { return }
        history.removeAll { $0 == target }
        history.insert(target, at: 0)
        if history.count > 128 { history.removeLast() }
    }

    func ordered(_ visible: [WindowTarget], excluding source: WindowTarget?) -> [WindowTarget] {
        let allowed = Set(visible)
        var seen = Set<WindowTarget>()
        return (history + visible).filter { item in
            item != source && allowed.contains(item) && seen.insert(item).inserted
        }
    }
}

extension SwitchGesture {
    static func recoveredFlags(session: CGEventFlags, hardware: CGEventFlags) -> CGEventFlags {
        session.union(hardware.intersection(.maskCommand))
    }
}
