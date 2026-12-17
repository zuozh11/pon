import AppKit

@MainActor
final class MissionController {
    static let marker: Int64 = 0x5749_534C
    enum Phase { case pending, switching, opening, navigating, closing, confirming }
    @MainActor
    private final class Run {
        var gesture: SwitchGesture
        var phase: Phase = .pending
        var checked = false
        var display: CGDirectDisplayID = 0
        var area = CGRect.zero
        var lastConfirmed: WindowTarget?
        var resumeAnchor: WindowTarget?
        var source: WindowTarget?
        var certain = false
        var recent: [WindowTarget] = []
        var target: WindowTarget?
        var opened: CFTimeInterval?
        var landing: CFTimeInterval = 0
        var settleDeadline: CFTimeInterval?
        var badgesAfter: CFTimeInterval?
        var closing: CFTimeInterval?
        var engine: pid_t?
        var retried = false
        var originalPoint = CGPoint.zero
        var moved = false
        var mouse = false
        var manual = false
        var lastHover: CGPoint?
        var hoverRefresh: CFTimeInterval?
        var previous: [MissionTile] = []
        var ordered: [WindowTarget] = []
        var base = 0
        var firstStep: Int
        var resumeDirection: Int?
        var selectionChanged = false
        var focusAfterExit = false
        var focusDeadline: CFTimeInterval = 0
        var checkAt: CFTimeInterval = 0
        var focusRetry = false
        var needsPair = false
        var activationTarget: WindowTarget?
        var endMessage: String?

        init(gesture: SwitchGesture) {
            self.gesture = gesture
            firstStep = gesture.initial
        }
    }

    private let settings: Settings
    private let placement: Placement
    private var options: Preferences { settings.options }
    let focus = FocusTracker()
    let actions: OverviewActions
    private let hud = OverviewHUD()
    private var runs: [Run] = []
    private var active: Run? { runs.first }
    var switching: Bool { !runs.isEmpty }
    var navigating: Bool { active?.phase == .navigating }
    private(set) var showing = false
    private var worker: Timer?
    private var tickPending = false
    private var cleanup: Timer?
    var began: (() -> Void)?
    var visibilityChanged: (() -> Void)?

    init(_ settings: Settings, placement: Placement) {
        self.settings = settings
        self.placement = placement
        actions = OverviewActions(settings)
        placement.recents = { [weak self] in self?.focus.history ?? [] }
    }

    func start() { focus.start() }

    func stop() {
        if let run = active, let open = run.opened, run.phase != .confirming, AXIsProcessTrusted() {
            // A request can precede the AX overview. Own that one request through
            // teardown, without a second toggle when the overview already closed.
            var seen = run.engine != nil
            var sent = run.closing != nil
            let until = open + options.openTimeout
            let deadline = max(CACurrentMediaTime(), until) + options.closeTimeout
            cleanup?.invalidate()
            cleanup = MainLoop.timer(0.03, repeats: true) { [weak self] timer in
                guard let self, AXIsProcessTrusted() else {
                    timer.invalidate()
                    self?.cleanup = nil
                    return
                }
                let now = CACurrentMediaTime()
                if OverviewSnapshot.isPresent() {
                    seen = true
                    if !sent {
                        SystemWindow.toggleOverview()
                        sent = true
                    }
                } else if seen || now >= until {
                    self.restorePointer(run)
                    if run.certain && self.settings.trusted && !SystemWindow.secureInput {
                        run.source?.focusFromOverview()
                    }
                    timer.invalidate()
                    self.cleanup = nil
                    return
                }
                if now >= deadline {
                    timer.invalidate()
                    self.cleanup = nil
                }
            }
        } else if let active {
            restorePointer(active)
        }
        runs.removeAll()
        worker?.invalidate()
        worker = nil
        clearVisuals()
        focus.stop()
        actions.stop()
    }

    func health() {
        guard cleanup == nil else { return }
        if SystemWindow.secureInput {
            if switching { cancelAll() }
            return
        }
        if !switching && !showing {
            focus.health()
            if options.appIcons || options.closeControls {
                if let snapshot = OverviewSnapshot.read() {
                    display(snapshot, run: nil)
                    schedule()
                }
            }
        }
    }

    func cancelAll() {
        guard let run = active else { return }
        runs = [run]
        run.gesture.cancel()
        wake()
    }

    /// The flags event is aggregate: releasing one of two held Command keys
    /// cannot commit a selection. A real Tab-up also covers a lost flags event.
    func released(_ flags: CGEventFlags, now: CFTimeInterval) {
        guard !flags.contains(.maskCommand), let tail = runs.last, !tail.gesture.released else { return }
        tail.gesture.release(at: now)
        wake()
    }

    func key(_ code: UInt16, flags: CGEventFlags, repeated: Bool, now: CFTimeInterval) -> Bool {
        if actions.shortcut(
            code, flags: flags, repeated: repeated,
            knownVisible: showing || active?.phase == .opening)
        {
            return true
        }
        guard options.commandTab, cleanup == nil else { return false }
        let accepts = SwitchGesture.accepts(flags)
        let reverse = flags.contains(.maskShift) || code == options.reverseKeyCode
        if let tail = runs.last, !tail.gesture.cancelled, !tail.gesture.released {
            if code == 53 {
                tail.gesture.cancel()
                wake()
                return true
            }
            if accepts && (code == 48 || code == options.reverseKeyCode) {
                if !repeated {
                    tail.gesture.navigate(reverse: reverse)
                    tail.selectionChanged = true
                    if tail.mouse {
                        tail.mouse = false
                        if let display = NSScreen.at(MainLoop.pointer) {
                            tail.display = display.displayID
                            tail.area = flip(display.visibleFrame)
                        }
                        tail.ordered = []
                        tail.previous = []
                        tail.resumeAnchor = nil
                        tail.resumeDirection = reverse ? -1 : 1
                        tail.firstStep = tail.gesture.steps
                        tail.target = nil
                        tail.lastHover = nil
                        tail.manual = false
                        tail.moved = false
                        tail.originalPoint = MainLoop.pointer
                    }
                    wake()
                }
                return true
            }
            if options.arrowPair, let direction = SwitchGesture.arrow(code, flags: flags) {
                if !repeated {
                    tail.gesture.pair(direction)
                    wake()
                }
                return true
            }
            if tail.phase == .pending && !tail.gesture.isLong(now) {
                tail.gesture.cancel()
                wake()
            }
            return false
        }
        guard accepts && code == 48, !repeated, SystemWindow.supportsNumbers else { return false }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            pid != getpid(), options.excludes(pid)
        {
            return false
        }
        if runs.count >= 12 { return true }
        if runs.isEmpty { began?() }
        runs.append(Run(gesture: SwitchGesture(at: now, delay: options.holdDelay, reverse: reverse)))
        schedule()
        wake()
        return true
    }

    func moved(_ event: CGEvent) {
        guard let run = active, run.phase == .opening || run.phase == .navigating,
            !run.gesture.released, event.getIntegerValueField(.eventSourceUserData) != Self.marker,
            abs(event.getIntegerValueField(.mouseEventDeltaX)) + abs(event.getIntegerValueField(.mouseEventDeltaY))
                > 0
        else { return }
        let point = event.location
        if let p = run.lastHover, abs(point.x - p.x) + abs(point.y - p.y) <= 3 { return }
        run.manual = true
        run.mouse = true
        run.lastHover = nil
        run.hoverRefresh = nil
        if let screen = NSScreen.at(point), screen.displayID != run.display {
            run.display = screen.displayID
            run.area = flip(screen.visibleFrame)
        }
    }

    private func wake() {
        guard !tickPending else { return }
        tickPending = true
        DispatchQueue.main.async { [weak self] in
            self?.tickPending = false
            self?.tick()
        }
    }

    private func schedule() {
        if worker == nil {
            worker = MainLoop.timer(0.03, repeats: true) { [weak self] _ in self?.tick() }
        }
    }

    private func tick() {
        guard settings.running else { return }
        let now = CACurrentMediaTime()
        guard let run = active else {
            if showing, let snapshot = OverviewSnapshot.read(), !SystemWindow.secureInput {
                display(snapshot, run: nil)
            } else {
                clearVisuals()
                worker?.invalidate()
                worker = nil
            }
            return
        }
        if SystemWindow.secureInput { run.gesture.cancel() }
        if run.gesture.cancelled && run.phase != .closing {
            if run.phase == .confirming || run.opened == nil { return finish(L10n.text("app.mission.canceled")) }
            if OverviewSnapshot.isPresent() {
                run.target = nil
                return close(run, at: now, cancel: true)
            }
            // AX can appear after Esc; don't leave a late overview stranded.
            if run.engine == nil && now - (run.opened ?? now) < options.openTimeout { return }
            return finish(L10n.text("app.mission.canceled"))
        }
        switch run.phase {
        case .pending:
            let ready = run.gesture.released || run.gesture.isLong(now) || run.gesture.pair != nil
            if !run.checked || ready {
                run.checked = true
                if OverviewSnapshot.isPresent() {
                    run.opened = now
                    return close(run, at: now, cancel: false)
                }
            }
            if ready { begin(run, now: now) }
        case .switching: quickSwitch(run, now: now)
        case .opening, .navigating: overview(run, now: now)
        case .closing: waitForExit(run, now: now)
        case .confirming: confirmFocus(run, now: now)
        }
    }

    private func begin(_ run: Run, now: CFTimeInterval) {
        run.originalPoint = MainLoop.pointer
        guard let display = NSScreen.at(run.originalPoint) else { return finish(L10n.text("app.mission.pointer")) }
        run.display = display.displayID
        run.area = flip(display.visibleFrame)
        let local = SettingsWindow.visibleTarget
        let surfaces = WindowTarget.visible(including: local)
        let candidates = surfaces.filter {
            $0.target.allowsOverview(options, settings: local)
                && ($0.target == local || $0.target.owner?.activationPolicy == .regular)
                && NSScreen.owning($0.frame)?.displayID == run.display && min($0.frame.width, $0.frame.height) >= 20
        }.map(\.target)
        let info = focus.freeze(surfaces.map(\.target))
        run.source = info.source
        run.certain = info.certain
        run.recent = info.recent.filter { candidates.contains($0) }
        if !run.gesture.isLong(now) && run.gesture.pair == nil {
            if run.gesture.offset != 0, let source = run.source, candidates.contains(source) {
                run.recent.append(source)
            }
            guard !run.recent.isEmpty else { return finish(L10n.text("app.mission.noOther")) }
            run.phase = .switching
            run.focusDeadline = now + 0.2
            quickSwitch(run, now: now)
        } else {
            run.opened = now
            run.landing = now + 0.35
            run.phase = .opening
            SystemWindow.toggleOverview()
        }
    }

    private func quickSwitch(_ run: Run, now: CFTimeInterval) {
        while let index = SwitchGesture.index(base: 0, offset: run.gesture.offset, count: run.recent.count) {
            guard CACurrentMediaTime() < run.focusDeadline else {
                return finish(L10n.text("app.mission.unavailable"))
            }
            let target = run.recent[index]
            guard let frame = target.switchFrame, NSScreen.owning(frame)?.displayID == run.display else {
                return finish(L10n.text("app.mission.moved"))
            }
            if target.pid == getpid() {
                target.focusFromOverview()
            } else {
                guard let element = target.axElement(), let role = attribute(element, kAXSubroleAttribute) as? String,
                    !role.isEmpty
                else { return }
                if role != kAXStandardWindowSubrole {
                    run.recent.remove(at: index)
                    continue
                }
                target.focus(element)
            }
            run.target = target
            startConfirming(run, target: target, now: now)
            return
        }
        finish(L10n.text("app.mission.noOther"))
    }

    private func overview(_ run: Run, now: CFTimeInterval) {
        guard let opened = run.opened else { return finish(L10n.text("app.mission.notStarted")) }
        guard let snapshot = OverviewSnapshot.read() else {
            if run.engine != nil { return finish(L10n.text("app.mission.exited"), dropQueue: true) }
            if now - opened >= options.openTimeout {
                if run.retried { return finish(L10n.text("app.mission.openTimeout"), dropQueue: true) }
                run.retried = true
                run.opened = now
                run.landing = now + 0.35
                SystemWindow.toggleOverview()
            }
            return
        }
        if let engine = run.engine, engine != snapshot.process {
            return finish(L10n.text("app.mission.restarted"), dropQueue: true)
        }
        run.engine = snapshot.process
        let local = SettingsWindow.visibleTarget
        let candidates = snapshot.items.filter {
            $0.display == run.display && $0.target.allowsOverview(options, settings: local)
        }
        if !run.mouse, run.gesture.released, let confirmed = run.lastConfirmed,
            !candidates.contains(where: { $0.target == confirmed })
        {
            run.endMessage = L10n.text("app.mission.closed")
            return close(run, at: now, cancel: true)
        }
        if candidates.isEmpty && !run.mouse {
            if run.phase == .navigating || run.target != nil {
                run.mouse = true
                run.target = nil
            } else if now - opened > options.openTimeout {
                run.endMessage = L10n.text("app.mission.noWindows")
                return close(run, at: now, cancel: true)
            } else {
                display(snapshot, run: run)
                return
            }
        }
        if run.mouse {
            if let position = snapshot.pointer(MainLoop.pointer, in: candidates), position.hit {
                run.target = candidates[position.index].target
            } else {
                run.target = nil
            }
        } else {
            select(run, snapshot: snapshot, candidates: candidates, now: now)
        }
        if !run.gesture.released { run.lastConfirmed = run.target }
        if run.gesture.released {
            if !run.mouse && snapshot.item(run.target) == nil {
                return close(run, at: now, cancel: true)
            }
            if let destination = run.target {
                // AppKit brings our settings forward once the system overview has exited.
                let resolved = destination.pid == getpid() ? nil : destination.axElement()
                guard destination == local || resolved != nil else {
                    run.endMessage = L10n.text("app.mission.unavailable")
                    return close(run, at: now, cancel: true)
                }
                run.needsPair = canPair(run, snapshot: snapshot)
                run.focusAfterExit = true
                close(run, at: now, cancel: false)
                if !run.needsPair, let resolved { destination.focus(resolved) }
            } else {
                close(run, at: now, cancel: false)
            }
            return
        }
        display(snapshot, run: run)
    }

    private func select(_ run: Run, snapshot: OverviewSnapshot, candidates: [OverviewItem], now: CFTimeInterval) {
        let tiles = candidates.map(\.tile)
        let ids = Set(candidates.map(\.target))
        if !run.ordered.isEmpty,
            let index = SwitchGesture.index(
                base: run.base,
                offset: run.gesture.steps - run.firstStep, count: run.ordered.count),
            !ids.contains(run.ordered[index])
        {
            // Continue with the next survivor from the old cycle after closing a window.
            run.recent = (1...run.ordered.count).map { run.ordered[(index + $0) % run.ordered.count] }
            run.firstStep = run.gesture.steps
            run.ordered = []
            run.previous = []
            run.lastHover = nil
            run.resumeAnchor = nil
            run.phase = .opening
            run.selectionChanged = false
            run.landing = now + 0.35
            run.settleDeadline = now + options.openTimeout
        }
        if run.ordered.isEmpty || run.phase == .opening {
            let lookup = Dictionary(
                candidates.map { ($0.target.number, $0) }, uniquingKeysWith: { first, _ in first })
            let ordered = MissionGeometry.ordered(tiles).compactMap { lookup[$0.id] }
            run.ordered = ordered.map(\.target)
            if let direction = run.resumeDirection, let pointer = snapshot.pointer(run.originalPoint, in: ordered) {
                run.base = pointer.index
                if pointer.hit { run.firstStep -= direction }
                run.resumeAnchor = ordered[pointer.index].target
                run.resumeDirection = nil
            } else if let anchor = run.resumeAnchor, let base = run.ordered.firstIndex(of: anchor) {
                run.base = base
            } else {
                run.base = run.recent.lazy.compactMap { run.ordered.firstIndex(of: $0) }.first ?? 0
            }
            let ready =
                MissionGeometry.stable(run.previous, tiles)
                || now >= (run.settleDeadline ?? ((run.opened ?? now) + options.openTimeout))
            run.previous = tiles
            if ready || run.phase == .navigating {
                run.phase = .navigating
                run.hoverRefresh = now + options.hoverDelay
            }
        }
        guard
            let index = SwitchGesture.index(
                base: run.base, offset: run.gesture.steps - run.firstStep,
                count: run.ordered.count)
        else {
            run.target = nil
            return
        }
        let chosen = run.ordered[index]
        run.target = chosen
        guard !run.gesture.released, let target = snapshot.item(chosen),
            run.selectionChanged || (run.phase == .navigating && arrived(run, target, in: snapshot, now: now)),
            let point = MissionGeometry.exposedPoint(for: target.tile, among: tiles)
        else { return }
        let refresh = run.hoverRefresh.map { now >= $0 } ?? false
        if let previous = run.lastHover, hypot(previous.x - point.x, previous.y - point.y) <= 2 && !refresh {
            return
        }
        if refresh { run.hoverRefresh = nil }
        if run.lastHover != point {
            CGWarpMouseCursorPosition(point)
            run.moved = true
            run.lastHover = point
        }
        if let event = CGEvent(
            mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        {
            event.flags = CGEventSource.flagsState(.combinedSessionState)
            event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            event.post(tap: .cgSessionEventTap)
        }
    }

    private func arrived(_ run: Run, _ target: OverviewItem, in snapshot: OverviewSnapshot, now: CFTimeInterval)
        -> Bool
    {
        let originReady = !run.certain || run.source == nil || snapshot.item(run.source)?.landed == true
        return now >= run.landing || (target.landed && originReady)
    }

    private func canPair(_ run: Run, snapshot: OverviewSnapshot) -> Bool {
        guard options.arrowPair, run.gesture.pair != nil, run.certain, let source = snapshot.item(run.source),
            let target = snapshot.item(run.target), source.target != target.target,
            !options.excludes(source.target.pid), !options.excludes(target.target.pid), source.display == target.display
        else { return false }
        return true
    }

    private func display(_ snapshot: OverviewSnapshot, run: Run?) {
        if !showing {
            showing = true
            visibilityChanged?()
        }
        actions.update(snapshot)
        var origin: WindowTarget?
        var selection: WindowTarget?
        var pair: Direction?
        var style = options
        if let run, !run.gesture.released, !run.gesture.cancelled {
            let time = CACurrentMediaTime()
            if run.certain, let item = snapshot.item(run.source), item.landed || time >= run.landing {
                origin = item.target
            }
            if let item = snapshot.item(run.target),
                arrived(run, item, in: snapshot, now: time) || run.selectionChanged || run.mouse
            {
                selection = item.target
            }
            // Hold the first icon pass until the origin's short fade is complete.
            if origin != nil && run.badgesAfter == nil {
                run.badgesAfter = time + (options.originGlow && options.motion ? 0.12 : 0)
            }
            if run.phase == .opening || (run.certain && time < (run.badgesAfter ?? run.landing)) {
                style.appIcons = false
            }
            if canPair(run, snapshot: snapshot) { pair = run.gesture.pair }
        }
        hud.render(
            snapshot, origin: origin, selection: selection, cross: actions.cross?.target, pair: pair,
            options: style)
    }

    private func clearVisuals() {
        if showing {
            showing = false
            hud.clear()
            actions.clear()
            visibilityChanged?()
        }
    }

    private func close(_ run: Run, at now: CFTimeInterval, cancel: Bool) {
        if cancel {
            run.gesture.cancel()
            run.needsPair = false
        }
        run.phase = .closing
        run.closing = now
        clearVisuals()
        SystemWindow.toggleOverview()
    }

    private func waitForExit(_ run: Run, now: CFTimeInterval) {
        guard !OverviewSnapshot.isPresent() else {
            if now - (run.closing ?? now) > options.closeTimeout {
                finish(L10n.text("app.mission.closeTimeout"), dropQueue: true)
            }
            return
        }
        if run.gesture.cancelled {
            restorePointer(run)
            if run.certain, let source = run.source, FocusTracker.frontmost() != source { source.focusFromOverview() }
            return finish(run.endMessage ?? L10n.text("app.mission.canceled"))
        }
        guard run.focusAfterExit, let target = run.target else { return finish(L10n.text("app.mission.exited")) }
        if run.needsPair {
            // AX may drop mc.display before the thumbnail leaves the compositor.
            guard desktopReady(run) || now - (run.closing ?? now) >= 0.8 else { return }
            if let source = run.source, let direction = run.gesture.pair {
                let ok = placement.pair(
                    source: source, selected: target, direction: direction,
                    displayID: run.display, workingArea: run.area)
                run.endMessage = ok ? L10n.text("app.mission.paired") : L10n.text("app.mission.pairFailed")
            }
        }
        target.focusFromOverview()
        startConfirming(run, target: target, now: now)
    }

    private func desktopReady(_ run: Run) -> Bool {
        guard let a = run.source, let b = run.target else { return false }
        return [a, b].allSatisfy { target in
            guard let live = target.currentFrame, let ax = target.axElement()?.frame else { return false }
            return live == ax && target.resolve(at: live) != nil
        }
    }

    private func startConfirming(_ run: Run, target: WindowTarget, now: CFTimeInterval) {
        run.phase = .confirming
        run.activationTarget = target
        run.checkAt = now + (run.source?.pid == target.pid ? 0 : 0.05)
        run.focusDeadline = now + 0.25
    }

    private func confirmFocus(_ run: Run, now: CFTimeInterval) {
        guard now >= run.checkAt, let target = run.activationTarget else { return }
        let current = FocusTracker.frontmost()
        if current == target { return finish(run.endMessage ?? L10n.text("app.mission.switched")) }
        if now >= run.focusDeadline { return finish(L10n.text("app.mission.focusFailed")) }
        if !run.focusRetry, let current, current.pid == target.pid || current == run.source,
            let frame = target.switchFrame, NSScreen.owning(frame)?.displayID == run.display
        {
            run.focusRetry = true
            target.focusFromOverview()
        }
    }

    private func restorePointer(_ run: Run) {
        guard run.moved, !run.manual, NSScreen.at(run.originalPoint) != nil else { return }
        CGWarpMouseCursorPosition(run.originalPoint)
        run.moved = false
    }

    private func finish(_ message: String, dropQueue: Bool = false) {
        if dropQueue { runs.removeAll() } else if !runs.isEmpty { runs.removeFirst() }
        settings.recentAction = message
        let hadOverlay = showing
        clearVisuals()
        if !hadOverlay { visibilityChanged?() }
        focus.resume()
        if !runs.isEmpty {
            wake()
        } else {
            worker?.invalidate()
            worker = nil
        }
    }
}
