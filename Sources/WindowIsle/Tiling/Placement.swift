import AppKit

/// A gesture and its optional companion selections share a token. Every new
/// press invalidates unfinished animation frames and late placement corrections.
@MainActor
final class Placement {
    let settings: Settings
    private(set) var token = 0
    private var soloSlots: [WindowTarget: CGRect] = [:]
    private(set) var history = LayoutHistory()
    var notify: (String) -> Void = { _ in }
    var recents: () -> [WindowTarget] = { [] }
    private var options: Preferences { settings.options }

    init(_ settings: Settings) { self.settings = settings }

    private struct Flight {
        let window: Window
        let before: CGRect
        let dest: CGRect
        let title: String
        let mark: Bool
        var last: CGRect?
    }
    private var flights: [WindowTarget: Flight] = [:]
    private var corrections = Set<WindowTarget>()
    var correcting: Bool { !corrections.isEmpty }

    func advance(settle: Bool = true) {
        // A second click during the short animation must not leave a half-sized
        // window. Only finish frames which we still own, before the new press.
        let previous = flights
        flights.removeAll()
        if !previous.isEmpty && settings.running && AXIsProcessTrusted() {
            for (target, flight) in previous {
                guard let last = flight.last, WindowTarget(flight.window.element) == target,
                    flight.window.frame == last
                else {
                    continue
                }
                if settle {
                    flight.window.apply(flight.dest)
                    if flight.window.frame?.matchesPlacement(flight.dest) != true {
                        flight.window.apply(flight.before)
                        continue
                    }
                }
                if let current = flight.window.frame {
                    record(
                        flight.window, before: flight.before, after: current, title: flight.title,
                        mark: flight.mark && settle)
                }
            }
        }
        corrections.removeAll(keepingCapacity: true)
        token &+= 1
    }

    func record(_ window: Window, before: CGRect, after: CGRect, title: String, mark: Bool = true) {
        guard let target = window.target else { return }
        history.record(target, before: before, after: after, token: token, title: title, mark: mark)
        if settings.undoTitle != history.last?.title { settings.undoTitle = history.last?.title }
    }

    func slot(_ window: Window, at frame: CGRect) -> LayoutHistory.Slot? {
        window.target.flatMap { history.saved(for: $0, at: frame) }
    }

    @discardableResult
    func place(
        _ window: Window, at dest: CGRect, original: CGRect, title: String, mark: Bool = true,
        deferFailure: Bool = false,
        then done: @escaping (Bool) -> Void = { _ in }
    ) -> Bool {
        guard dest.isUsable, !options.excludes(window.pid) else {
            done(false)
            return false
        }
        // A directly held AX window is sufficient for a single placement. If
        // WindowServer identity is unavailable, skip history and interpolation.
        let target = window.target
        if let target {
            flights[target] = Flight(window: window, before: original, dest: dest, title: title, mark: mark)
        }
        let ticket = token
        let begin = DispatchTime.now()
        let start = window.frame ?? original
        let frames: [Double] = target == nil || start == dest || !options.motion ? [1] : SnapMotion.steps
        for (i, t) in frames.enumerated() {
            let deadline = begin + Double(i) * SnapMotion.interval
            DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                guard let self, self.token == ticket else { return }
                if t == 1, let target { self.flights[target] = nil }
                if t < 1 && DispatchTime.now() >= deadline + SnapMotion.interval { return }
                guard self.settings.running && AXIsProcessTrusted() else {
                    if t == 1 { done(false) }
                    return
                }
                func tween(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * t).rounded() }
                if start != dest {
                    let rect = CGRect(
                        x: tween(start.minX, dest.minX), y: tween(start.minY, dest.minY),
                        width: tween(start.width, dest.width), height: tween(start.height, dest.height))
                    window.apply(rect)
                    if t < 1, let target { self.flights[target]?.last = window.frame }
                }
                guard t == 1 else { return }
                guard let actual = window.frame, actual.matchesPlacement(dest) else {
                    if deferFailure { return done(false) }
                    // An app may accept a partial size. Do not strand it near an edge.
                    if window.frame != original { window.apply(original) }
                    self.notify("窗口尺寸受限，已尝试还原")
                    done(false)
                    return
                }
                self.record(window, before: original, after: actual, title: title, mark: mark)
                done(true)
            }
        }
        return true
    }

    func placeSelection(
        _ window: Window, target: WindowTarget, original: CGRect, at dest: CGRect,
        completion: @escaping (Bool) -> Void
    ) {
        let ticket = token
        var reported = false
        corrections.insert(target)
        let accepted = place(window, at: dest, original: original, title: "分屏补位", deferFailure: true) { success in
            if success {
                reported = true
                completion(true)
            }
        }
        guard accepted else {
            corrections.remove(target)
            completion(false)
            return
        }
        // Activation may restore the app's old frame. A new gesture supersedes
        // this transaction, including delayed corrections for a failed first try.
        for delay in [0.23, 0.48] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.token == ticket, self.corrections.contains(target) else { return }
                if delay == 0.48 { self.corrections.remove(target) }
                guard self.settings.running, !self.options.excludes(target.pid), AXIsProcessTrusted() else {
                    self.corrections.remove(target)
                    if !reported {
                        reported = true
                        completion(false)
                    }
                    return
                }
                var success = false
                if NSEvent.pressedMouseButtons == 0, let visible = target.currentFrame,
                    let frame = window.frame, visible.matchesPlacement(frame),
                    WindowTarget(window.element) == target
                {
                    if !frame.matchesPlacement(dest) { window.apply(dest) }
                    if let current = window.frame, current.matchesPlacement(dest) {
                        if !reported { self.record(window, before: original, after: current, title: "分屏补位") }
                        success = true
                    } else if delay == 0.48 {
                        window.apply(original)
                        self.history.retract(target, token: ticket)
                        self.settings.undoTitle = self.history.last?.title
                        self.notify("窗口放不进这个位置")
                    }
                }
                if !reported && (success || delay == 0.48) {
                    reported = true
                    completion(success)
                }
            }
        }
    }

    @discardableResult
    func applyTogether(_ changes: [(window: Window, before: CGRect, after: CGRect)]) -> Bool {
        guard !changes.isEmpty, settings.running, AXIsProcessTrusted(),
            changes.allSatisfy({ !options.excludes($0.window.pid) && $0.after.isUsable })
        else { return false }
        for (i, change) in changes.enumerated() {
            change.window.apply(change.after)
            if change.window.frame?.matchesPlacement(change.after, tolerance: 2) != true {
                for item in changes.prefix(i + 1).reversed() where item.window.frame != item.before {
                    item.window.apply(item.before)
                }
                notify("有窗口放不下，已尝试还原")
                return false
            }
        }
        guard changes.allSatisfy({ $0.window.frame?.matchesPlacement($0.after, tolerance: 2) == true }) else {
            for item in changes.reversed() where item.window.frame != item.before { item.window.apply(item.before) }
            notify("窗口位置发生变化，已尝试还原")
            return false
        }
        return true
    }

    func exchange(_ window: Window, swap: WindowSwap, hit: WindowSwap.Surface, at p: CGPoint) {
        guard let other = swap.resolve(hit, at: p), !CFEqual(window.element, other.element),
            !options.excludes(hit.target.pid)
        else { return }
        let first = swap.source.frame
        guard applyTogether([(window, first, hit.frame), (other, hit.frame, first)]) else { return }
        record(window, before: first, after: hit.frame, title: "交换窗口")
        record(other, before: hit.frame, after: first, title: "交换窗口")
    }

    @discardableResult
    func pair(
        source: WindowTarget, selected: WindowTarget, direction: Direction,
        displayID: CGDirectDisplayID? = nil, workingArea: CGRect? = nil
    ) -> Bool {
        guard source != selected, !options.excludes(source.pid), !options.excludes(selected.pid),
            let f1 = source.currentFrame, let f2 = selected.currentFrame,
            let screen = NSScreen.owning(f2), NSScreen.owning(f1)?.displayID == screen.displayID,
            displayID == nil || screen.displayID == displayID,
            let a = source.resolve(at: f1), let b = selected.resolve(at: f2)
        else {
            notify("请在同一块屏幕选两扇可缩放的窗口")
            return false
        }
        advance()
        let area = workingArea ?? flip(screen.visibleFrame)
        let first = direction.tiles.source.frame(area, gap: options.spacing)
        let second = direction.tiles.selected.frame(area, gap: options.spacing)
        guard applyTogether([(a, f1, first), (b, f2, second)]) else { return false }
        record(a, before: f1, after: first, title: "两窗并排")
        record(b, before: f2, after: second, title: "两窗并排")
        AXUIElementPerformAction(a.element, kAXRaiseAction as CFString)
        selected.focus(b.element)
        return true
    }

    func dropPair(
        _ source: Window, from before: CGRect, at dest: CGRect,
        partner: WindowTarget, slot: CGRect, screen: NSScreen
    ) {
        guard !options.excludes(partner.pid), let frame = partner.currentFrame,
            NSScreen.owning(frame)?.displayID == screen.displayID,
            let other = partner.resolve(at: frame), source.target != partner
        else {
            source.apply(before)
            notify("搭档窗口已变化，已取消并排")
            return
        }
        guard applyTogether([(source, before, dest), (other, frame, slot)]) else { return }
        record(source, before: before, after: dest, title: "拖窗配对")
        record(other, before: frame, after: slot, title: "拖窗配对")
        AXUIElementPerformAction(other.element, kAXRaiseAction as CFString)
        AXUIElementPerformAction(source.element, kAXRaiseAction as CFString)
    }

    func undo() {
        guard let step = history.last else { return notify("还没有可撤销的布局") }
        advance()
        let visible = WindowTarget.visible()
        var changes: [(window: Window, before: CGRect, after: CGRect)] = []
        for item in step.changes.reversed() {
            guard let current = visible.first(where: { $0.target == item.target }),
                current.frame.matchesPlacement(item.after, tolerance: 2),
                !options.excludes(item.target.pid), NSScreen.owning(item.before) != nil,
                let window = item.target.resolve(at: current.frame)
            else {
                history.pop(restored: false)
                settings.undoTitle = history.last?.title
                notify("窗口已变化，跳过这次撤销")
                return
            }
            changes.append((window, current.frame, item.before))
        }
        guard applyTogether(changes) else { return }
        history.pop(restored: true)
        settings.undoTitle = history.last?.title
        notify("已撤销「\(step.title)」")
    }

    func perform(_ action: Action, on explicit: WindowTarget? = nil) {
        guard settings.running else { return notify(settings.status) }
        if action == .undo { return undo() }
        guard let target = explicit ?? SystemWindow.frontmost(), !options.excludes(target.pid),
            let old = target.currentFrame, let w = target.resolve(at: old),
            let screen = NSScreen.owning(old)
        else { return notify("请先选中一扇可缩放的窗口") }
        advance()
        let area = flip(screen.visibleFrame)
        let dest: CGRect
        if let tile = action.tile {
            dest = tile.frame(area, gap: options.spacing)
        } else {
            switch action {
            case .solo:
                let full = Tile.full.frame(area, gap: options.spacing)
                if old.matchesPlacement(full) {
                    guard
                        let saved = soloSlots.removeValue(forKey: target)
                            ?? history.saved(for: target, at: old)?.original
                    else { return notify("没有可还原的分屏位置") }
                    dest = NSScreen.owning(saved) == nil ? saved.centered(in: area) : saved
                } else {
                    if soloSlots.count >= 64 { soloSlots.removeAll(keepingCapacity: true) }
                    soloSlots[target] = old
                    dest = full
                }
            case .center: dest = old.centered(in: area)
            case .restore:
                guard let slot = history.saved(for: target, at: old) else { return notify("没有这扇窗口的原始位置") }
                dest = NSScreen.owning(slot.original) == nil ? slot.original.centered(in: area) : slot.original
            case .nextDisplay:
                let displays = NSScreen.screens
                guard displays.count > 1, let i = displays.firstIndex(of: screen) else { return notify("只连接了一块屏幕") }
                dest = old.transferred(
                    from: area, to: flip(displays[(i + 1) % displays.count].visibleFrame),
                    gap: options.spacing)
            case .pair:
                let visible = WindowTarget.visible().filter {
                    $0.target != target && !options.excludes($0.target.pid) && NSScreen.owning($0.frame) == screen
                        && $0.target.owner?.activationPolicy == .regular
                }
                let recent = recents().first { candidate in visible.contains { $0.target == candidate } }
                guard let other = recent ?? visible.first?.target else { return notify("这块屏幕没有其他可用窗口") }
                pair(source: other, selected: target, direction: .left)
                return
            default: return
            }
        }
        place(w, at: dest, original: old, title: action.title, mark: action != .restore)
    }
}
