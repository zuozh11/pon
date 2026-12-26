import CoreGraphics
import Foundation

/// A hold belongs to Command. Releasing Tab or holding it down for key repeat
/// must not switch early. A second chord may arrive while the previous one exits.
struct SwitchGesture: Equatable {
    // F3 and trackpad gestures have no held Command key. Only Return commits.
    let external: Bool
    let start: TimeInterval
    let delay: TimeInterval
    let initial: Int
    private(set) var steps: Int
    private(set) var releasedAt: TimeInterval?
    private(set) var cancelled = false
    var released: Bool { releasedAt != nil }
    var offset: Int { steps - initial }

    init(at time: TimeInterval, delay: TimeInterval, reverse: Bool, external: Bool = false) {
        self.external = external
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
    mutating func releaseCommand(_ flags: CGEventFlags, at time: TimeInterval) -> Bool {
        guard !external, !released, !flags.contains(.maskCommand) else { return false }
        release(at: time)
        return true
    }

    mutating func cancel() { cancelled = true }
    mutating func navigate(reverse: Bool) {
        if !released && !cancelled { steps += reverse ? -1 : 1 }
    }
    enum Input: Equatable {
        case navigate(reverse: Bool)
        case move(Direction)
        case confirm
    }

    func input(_ code: UInt16, flags: CGEventFlags, reverseKey: UInt16) -> Input? {
        guard !cancelled, !released else { return nil }
        // Hardware arrows commonly carry both NumericPad and SecondaryFn.
        if let direction = Direction(rawValue: code),
            flags.intersection([.maskCommand, .maskControl, .maskShift, .maskAlternate])
                == (external ? [] : .maskCommand)
        {
            return .move(direction)
        }
        let plain = external && flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        if (code == 48 || code == reverseKey)
            && (Self.accepts(flags) || (plain && !flags.contains(.maskSecondaryFn)))
        {
            return .navigate(reverse: code == reverseKey || flags.contains(.maskShift))
        }
        if plain && !flags.contains(.maskShift) && (code == 36 || code == 76) { return .confirm }
        return nil
    }

    static func index(base: Int, offset: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return ((base + offset) % count + count) % count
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

    mutating func normalize(_ aliases: [WindowTarget: WindowTarget]) {
        guard !aliases.isEmpty else { return }
        var seen = Set<WindowTarget>()
        history = history.map { aliases[$0] ?? $0 }.filter { seen.insert($0).inserted }
    }

    // WindowServer returns front to back. Bounds exclude shadows and adjacent
    // windows can share an edge without obscuring one another.
    static func prioritized(
        _ recent: [WindowTarget], stack: [(target: WindowTarget, frame: CGRect)], screen: CGRect,
        smartQuickSwitch: Bool
    ) -> [WindowTarget] {
        guard smartQuickSwitch else { return recent }
        var covered = Set<WindowTarget>()
        var front: [CGRect] = []
        for (target, frame) in stack {
            let rect = frame.intersection(screen)
            guard !rect.isEmpty else { continue }
            if front.contains(where: { !$0.intersection(rect).isEmpty }) {
                covered.insert(target)
            }
            front.append(rect)
        }
        return recent.filter { covered.contains($0) } + recent.filter { !covered.contains($0) }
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

struct ScreenHistory {
    struct Entry: Equatable {
        let current: WindowTarget
        let hasHistory: Bool
        let recent: [WindowTarget]
    }

    private var screens: [CGDirectDisplayID: WindowRecents] = [:]

    mutating func normalize(_ aliases: [WindowTarget: WindowTarget]) {
        guard !aliases.isEmpty else { return }
        for id in screens.keys { screens[id]?.normalize(aliases) }
    }

    mutating func remember(_ target: WindowTarget, on display: CGDirectDisplayID) {
        for id in screens.keys where id != display { screens[id]?.forget(target) }
        screens[display, default: WindowRecents()].remember(target)
    }

    mutating func entries(
        candidates: [CGDirectDisplayID: [WindowTarget]], stack: [(target: WindowTarget, frame: CGRect)],
        displays: [CGDirectDisplayID: CGRect], smartQuickSwitch: Bool
    ) -> [CGDirectDisplayID: Entry] {
        screens = screens.filter { displays[$0.key] != nil }
        var result: [CGDirectDisplayID: Entry] = [:]
        for (id, windows) in candidates {
            guard let frame = displays[id] else { continue }
            // A moved window joins the fallback stack until actually focused here.
            for other in screens.keys where other != id {
                for window in windows { screens[other]?.forget(window) }
            }
            let history = screens[id] ?? WindowRecents()
            let ordered = history.ordered(windows, excluding: nil)
            guard let current = ordered.first else { continue }
            result[id] = Entry(
                current: current, hasHistory: history.history.contains(current),
                recent: WindowRecents.prioritized(
                    Array(ordered.dropFirst()), stack: stack, screen: frame, smartQuickSwitch: smartQuickSwitch))
        }
        return result
    }
}

extension WindowRecents {
    fileprivate mutating func forget(_ target: WindowTarget) {
        history.removeAll { $0 == target }
    }
}
