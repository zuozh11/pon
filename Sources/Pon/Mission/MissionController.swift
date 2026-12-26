import AppKit

@MainActor
final class MissionController {
    static let marker: Int64 = 0x5749_534C
    private let settings: Settings
    private var options: Preferences { settings.options }
    private let placement: Placement
    private var pairing = MissionPairing()
    private struct Pause {
        let started: CFTimeInterval
        let display: CGDirectDisplayID
        let removed: WindowTarget?
        var resumeAt: CGPoint?
        var tiles: [MissionTile] = []
    }
    private var pause: Pause?

    var watchingPair: Bool {
        pause == nil && options.missionPairing && active?.gesture.external == true
            && (showing || pairing.drop != nil)
    }

    func cancelPair() { pairing = MissionPairing() }

    func pairMouse(_ type: CGEventType, event: CGEvent) {
        guard active?.phase == .navigating, let snapshot = actions.recent,
            event.flags.intersection([.maskControl, .maskCommand, .maskAlternate, .maskShift]).isEmpty
        else { return cancelPair() }
        pairing.mouse(type, at: event.location, snapshot: snapshot, placement: placement)
        if pairing.drop != nil { wake() }
    }

    let focus = FocusTracker()
    let actions: OverviewActions
    private let hud = OverviewHUD()
    private var runs: [MissionSession] = []
    private var active: MissionSession? { runs.first }
    var switching: Bool { !runs.isEmpty }
    var navigating: Bool { active?.phase == .navigating }
    private(set) var showing = false
    private var worker: Timer?
    private var tickPending = false
    private var cleanup: Timer?
    var began: (() -> Void)?
    var visibilityChanged: (() -> Void)?

    private let stageManagerEnabled: () -> Bool

    init(
        _ settings: Settings, placement: Placement,
        stageManagerEnabled: @escaping () -> Bool = { DesktopSettings.stageManagerEnabled }
    ) {
        self.stageManagerEnabled = stageManagerEnabled
        self.settings = settings
        self.placement = placement
        actions = OverviewActions(settings)
        actions.minimized = { [weak self] item in
            self?.pauseOverview(at: CACurrentMediaTime(), minimizing: item)
        }
        placement.recents = { [weak self] in self?.focus.history ?? [] }
    }

    private var overviewObservers: [AXObserver] = []
    private var desktopFocus: WindowTarget?
    private var desktopValidUntil: CFTimeInterval = 0
    private var returningUntil: CFTimeInterval = 0
    private var desktopStack: [(target: WindowTarget, frame: CGRect)] = []
    enum EntrySignal {
        case childCount, expose, display
        func protectsShortcut(retrying: Bool) -> Bool { self == .expose && retrying }
    }
    private var entrySignal: EntrySignal?
    private var entryRetry: Timer?
    private var entryProbe: Timer?
    private var managerProbe: (pid: pid_t, root: AXUIElement)?
    private var overviewPID: pid_t?

    func start() {
        focus.start()
        entryProbe?.invalidate()
        entryProbe = nil
        managerProbe = nil
        guard options.hasOverview else { return }
        if options.appIcons || options.missionPairing,
            let manager = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.WindowManager"
            ).first
        {
            // WindowManager may reject AXExposeShowAllWindows even when Dock
            // accepts it. Check only the child count until a display appears.
            let root = SystemWindow.application(manager.processIdentifier, timeout: 0.005)
            managerProbe = (manager.processIdentifier, root)
            var hadChildren = false
            entryProbe = MainLoop.timer(0.15, repeats: true) { [weak self] timer in
                guard let self, !manager.isTerminated else {
                    timer.invalidate()
                    self?.entryProbe = nil
                    self?.managerProbe = nil
                    return
                }
                guard !self.showing, !self.switching, self.cleanup == nil, self.settings.running else {
                    hadChildren = false
                    return
                }
                var count = 0
                guard AXUIElementGetAttributeValueCount(root, kAXChildrenAttribute as CFString, &count) == .success
                else { return }
                if count > 0 && !hadChildren { self.overviewAnnounced(.childCount) }
                hadChildren = count > 0
            }
            entryProbe?.tolerance = 0.015
        }
        guard overviewObservers.isEmpty else { return }
        // Both system owners can announce native entry. Always verify mc.display
        // before joining, and keep the normal health check for unsupported systems.
        for bundle in OverviewSnapshot.owners {
            guard
                let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?
                    .processIdentifier
            else { continue }
            var observer: AXObserver?
            guard
                AXObserverCreate(
                    pid,
                    { _, _, _, context in
                        guard let context else { return }
                        let controller = Unmanaged<MissionController>.fromOpaque(context).takeUnretainedValue()
                        MainActor.assumeIsolated { controller.overviewAnnounced(.expose) }
                    }, &observer) == .success, let observer,
                AXObserverAddNotification(
                    observer, SystemWindow.application(pid, timeout: 0.025), "AXExposeShowAllWindows" as CFString,
                    Unmanaged.passUnretained(self).toOpaque()) == .success
            else { continue }
            overviewObservers.append(observer)
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    private func overviewAnnounced(_ signal: EntrySignal) {
        guard settings.running, !switching, !showing, cleanup == nil, SystemWindow.presentationDelay == 0 else {
            return
        }
        // A child count edge alone does not identify Mission Control.
        if signal == .childCount && entryRetry?.isValid == true { return health(announced: true) }
        entrySignal = signal
        health(announced: true)
        if !switching && !showing { retryNativeEntry() }
    }

    // AX can announce before mc.display exists, or lose it for one frame
    // without another child-count edge. Never retain the old HUD or selection.
    private func retryNativeEntry() {
        entryRetry?.invalidate()
        entryRetry = Self.nativeRetries { [weak self] in
            guard let self, self.settings.running, !self.switching, !self.showing,
                self.cleanup == nil, !SystemWindow.secureInput
            else { return false }
            self.health(announced: true)
            return !self.switching && !self.showing
        }
    }

    static func nativeRetries(_ stillMissing: @escaping @MainActor () -> Bool) -> Timer {
        var remaining = 10
        let timer = MainLoop.timer(0.03, repeats: true) { timer in
            remaining -= 1
            if !stillMissing() || remaining == 0 { timer.invalidate() }
        }
        timer.fireDate = Date(timeIntervalSinceNow: 0.03)
        return timer
    }

    func stop() {
        pause = nil
        cancelPair()
        desktopStack = []
        entryProbe?.invalidate()
        entryProbe = nil
        managerProbe = nil
        entryRetry?.invalidate()
        entryRetry = nil
        for observer in overviewObservers {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        overviewObservers.removeAll()
        if let run = active, !run.gesture.external, let open = run.opened,
            run.phase != .confirming, AXIsProcessTrusted()
        {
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
                    if self.settings.trusted && !SystemWindow.secureInput {
                        run.restore?.focusFromOverview()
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
        entrySignal = nil
        runs.removeAll()
        worker?.invalidate()
        worker = nil
        clearVisuals()
        focus.stop()
        actions.stop()
    }

    func health(announced: Bool = false, sampleDesktop: Bool = true) {
        guard cleanup == nil else { return }
        if SystemWindow.secureInput {
            desktopStack = []
            if switching { cancelAll() }
            return
        }
        if !switching && !showing {
            guard SystemWindow.presentationDelay == 0 else { return }
            focus.health()
            guard options.hasOverview else { return }
            guard let snapshot = OverviewSnapshot.readNative() else {
                // Native entry can be announced before mc.display exists. Never
                // overwrite the desktop order with a transition frame on retry.
                if sampleDesktop, !announced, entryRetry?.isValid != true {
                    let stack = WindowTarget.visible(including: SettingsWindow.visibleTarget)
                    if CACurrentMediaTime() > returningUntil { placement.prunePairs(on: stack) }
                    if !stack.isEmpty {
                        let checked = FixedHelpers.inspect(stack)
                        focus.normalize(checked.aliases)
                        desktopFocus = focus.history.first
                        desktopStack = stack
                        desktopValidUntil = CACurrentMediaTime() + 1
                    }
                }
                return
            }
            // Once even a shell appeared, its disappearance can mean a real exit.
            entrySignal = .display
            // A display shell is not a usable overview. Keep probing without
            // consuming the desktop snapshot or starting an empty session.
            if !snapshot.helpers.pending.isEmpty, entryRetry?.isValid != true {
                retryNativeEntry()
                return
            }
            guard !snapshot.items.isEmpty else {
                if !announced && entryRetry?.isValid != true { retryNativeEntry() }
                return
            }
            entryRetry?.invalidate()
            entryRetry = nil
            if SystemWindow.supportsNumbers, let screen = NSScreen.at(MainLoop.pointer) {
                // Join the system overview in place. Leave the cursor and native selection alone.
                let now = CACurrentMediaTime()
                let run = MissionSession(gesture: SwitchGesture(at: now, delay: 0, reverse: false, external: true))
                run.phase = .navigating
                run.opened = now
                run.engine = snapshot.process
                run.mouse = true
                run.originalPoint = MainLoop.pointer
                captureEntry(run, screen: screen, overview: true, checked: snapshot.helpers)
                runs.append(run)
                overview(run, now: now, initial: snapshot)
            } else if !paused(snapshot, run: nil, now: CACurrentMediaTime()) {
                display(snapshot, run: nil)
            }
            schedule()
        }
    }

    func cancelAll() {
        cancelPair()
        entryRetry?.invalidate()
        entryRetry = nil
        guard let run = active else { return }
        runs = [run]
        run.gesture.cancel()
        wake()
    }

    /// The flags event is aggregate: releasing one of two held Command keys
    /// cannot commit a selection. A real Tab-up also covers a lost flags event.
    func released(_ flags: CGEventFlags, now: CFTimeInterval) {
        guard let tail = runs.last, tail.gesture.releaseCommand(flags, at: now) else { return }
        if pause != nil, tail === active, !tail.gesture.cancelled { leaveOpen(tail, at: now) }
        wake()
    }

    // A release during a zoom or reflow must not commit the underlying tile.
    private func leaveOpen(_ run: MissionSession, at now: CFTimeInterval) {
        run.gesture = SwitchGesture(at: now, delay: 0, reverse: false, external: true)
        pause?.resumeAt = nil
        visibilityChanged?()
    }

    private func pauseOverview(at now: CFTimeInterval, minimizing item: OverviewItem? = nil) {
        let run = active
        let resume = run?.mouse == false && run?.target == item?.target ? MainLoop.pointer : nil
        guard let display = item?.display ?? NSScreen.at(MainLoop.pointer)?.displayID ?? run?.display else {
            return
        }
        pause = Pause(started: now, display: display, removed: item?.target, resumeAt: resume)
        cancelPair()
        actions.clear()
        hud.clear(fadeWallpaper: false)
        guard let run else { return }
        if run.engine != nil { run.phase = .navigating }
        run.mouse = true
        run.target = nil
        run.lastConfirmed = nil
        run.lastHover = nil
        run.hoverRefresh = nil
        if let item, run.restore == item.target { run.restore = nil }
        if run.gesture.released, !run.gesture.cancelled { leaveOpen(run, at: now) }
    }

    private func paused(_ snapshot: OverviewSnapshot, run: MissionSession?, now: CFTimeInterval) -> Bool {
        guard let state = pause else { return false }
        // Allow for native key dispatch before accepting two matching frames.
        // A zoom can last indefinitely. Never expire it on a timer.
        let tiles = snapshot.settledTiles(on: state.display)
        let removed = snapshot.item(state.removed) == nil
        guard now - state.started >= 0.12, removed || now - state.started >= options.openTimeout,
            MissionGeometry.stable(state.tiles, tiles)
                || !snapshot.items.contains(where: { $0.display == state.display })
        else {
            pause?.tiles = tiles
            return true
        }
        pause = nil
        run?.phase = .navigating
        if removed, let point = state.resumeAt, let run, !run.gesture.released, !run.gesture.cancelled,
            NSEvent.pressedMouseButtons == 0, MainLoop.pointer == point,
            NSScreen.at(point)?.displayID == run.display
        {
            run.move(nil, at: point, in: snapshot, candidates: selectable(snapshot, on: run.display))
        }
        visibilityChanged?()
        return false
    }

    private func selectable(_ snapshot: OverviewSnapshot, on display: CGDirectDisplayID) -> [OverviewItem] {
        let local = SettingsWindow.visibleTarget
        return snapshot.items.filter {
            $0.display == display && !snapshot.helpers.pending.contains($0.target)
                && $0.target.allowsOverview(options, settings: local)
        }
    }

    func key(_ code: UInt16, flags: CGEventFlags, repeated: Bool, now: CFTimeInterval) -> Bool {
        guard options.hasOverview else { return false }
        if !showing && !switching && entryRetry?.isValid != true && (code == 49 || code == 46) { return false }
        let dragging = pairing.dragging || (showing && NSEvent.pressedMouseButtons != 0)
        if !dragging || code == 53 { cancelPair() }
        if code == 53 { actions.cancelRequest() }
        let known =
            showing || active?.phase == .opening
            || entrySignal?.protectsShortcut(retrying: entryRetry?.isValid == true) == true
        let modifiers = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        if code == 49, known, modifiers.isEmpty, !flags.contains(.maskSecondaryFn), !dragging {
            if !switching && !showing { health(announced: true) }
            if showing || active?.phase == .opening { pauseOverview(at: now) }
            return false
        }
        if pause != nil {
            if code == 53 {
                pause?.resumeAt = nil
                return false
            }
            if modifiers.isEmpty, [36, 76, 46].contains(code) || Direction(rawValue: code) != nil { return true }
            if modifiers == .maskCommand, [12, 13, 46].contains(code) { return true }
            return active?.gesture.input(code, flags: flags, reverseKey: options.reverseKeyCode) != nil
        }
        // Give macOS the original key down, including reverse cycling. There is no
        // safe way to give back a short press after swallowing it to time a hold.
        if code == 48, SwitchGesture.accepts(flags), stageManagerEnabled() {
            if active?.gesture.external == false { cancelAll() }
            return false
        }
        if actions.shortcut(
            code, flags: flags, repeated: repeated,
            knownVisible: known,
            closing: active?.phase == .closing, external: active?.gesture.external != false)
        {
            return true
        }
        guard cleanup == nil else { return false }
        let accepts = SwitchGesture.accepts(flags)
        let reverse = flags.contains(.maskShift)
        if let tail = runs.last, !tail.gesture.cancelled, !tail.gesture.released {
            if code == 53 {
                tail.gesture.cancel()
                wake()
                return !tail.gesture.external
            }
            let input = tail.gesture.input(code, flags: flags, reverseKey: options.reverseKeyCode)
            if tail.gesture.external, input != nil, input != .confirm, !OverviewSnapshot.isPresent() {
                return false
            }
            if case .move(let direction) = input {
                guard !dragging, tail === active, tail.phase == .navigating || tail.phase == .opening else {
                    return false
                }
                guard !repeated, let snapshot = actions.recent, snapshot.process == tail.engine else { return true }
                let point = MainLoop.pointer
                if tail.mouse, let screen = NSScreen.at(point) { tail.display = screen.displayID }
                tail.move(direction, at: point, in: snapshot, candidates: selectable(snapshot, on: tail.display))
                wake()
                return true
            }
            if case .confirm = input {
                let point = MainLoop.pointer
                guard let snapshot = OverviewSnapshot.readNative(), snapshot.process == tail.engine else {
                    return true
                }
                if let display = NSScreen.at(point)?.displayID, snapshot.enlarged(on: display) {
                    pauseOverview(at: now)
                    return true
                }
                if tail.mouse {
                    // Pin the tile under the pointer at Return, between overview ticks.
                    // Do not use the previous hover or the nearest tile in a gap.
                    guard let position = snapshot.pointer(point, in: snapshot.items), position.hit else {
                        return false
                    }
                    let item = snapshot.items[position.index]
                    guard item.display == NSScreen.at(point)?.displayID,
                        !snapshot.helpers.pending.contains(item.target),
                        item.target.allowsOverview(options, settings: SettingsWindow.visibleTarget)
                    else { return false }
                    tail.display = item.display
                    tail.target = item.target
                }
                guard tail.hasSelection else { return false }
                if !repeated {
                    tail.gesture.release(at: now)
                    wake()
                }
                return true
            }
            if case .navigate(let reverse) = input {
                if !repeated {
                    tail.navigate(reverse: reverse, at: MainLoop.pointer)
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
        if runs.isEmpty {
            entryRetry?.invalidate()
            began?()
        }
        runs.append(MissionSession(gesture: SwitchGesture(at: now, delay: options.holdDelay, reverse: reverse)))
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
        pause?.resumeAt = nil
        run.manual = true
        run.mouse = true
        run.lastHover = nil
        run.hoverRefresh = nil
        if let screen = NSScreen.at(point), screen.displayID != run.display {
            run.display = screen.displayID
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
            // Keep the full snapshot cadence at 30 ms. Between snapshots a
            // disappearing WindowManager tree can bring exit cleanup forward.
            var midpoint = false
            worker = MainLoop.timer(0.015, repeats: true) { [weak self] _ in
                guard let self else { return }
                midpoint.toggle()
                if midpoint {
                    guard let manager = self.managerProbe, self.overviewPID == manager.pid else { return }
                    var count = 0
                    guard
                        AXUIElementGetAttributeValueCount(
                            manager.root, kAXChildrenAttribute as CFString, &count
                        ) == .success, count == 0
                    else { return }
                }
                self.tick()
            }
        }
    }

    private func tick() {
        guard settings.running else { return }
        let now = CACurrentMediaTime()
        guard let run = active else {
            let native = showing && !SystemWindow.secureInput
            if native, let snapshot = OverviewSnapshot.readNative() {
                if !paused(snapshot, run: nil, now: now) { display(snapshot, run: nil) }
            } else {
                clearVisuals()
                worker?.invalidate()
                worker = nil
                if native { retryNativeEntry() }
            }
            return
        }
        // A queued switch may outlive the desktop configuration that admitted it.
        if !run.gesture.external && !run.gesture.cancelled && stageManagerEnabled() {
            runs = [run]
            run.gesture.cancel()
        }
        if SystemWindow.secureInput { run.gesture.cancel() }
        if run.gesture.external && run.gesture.cancelled {
            return finish(
                L10n.text("app.mission.canceled"), dropQueue: true, fadeWallpaper: !SystemWindow.secureInput)
        }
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
            let ready = run.gesture.released || run.gesture.isLong(now)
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

    private func captureEntry(
        _ run: MissionSession, screen display: NSScreen, overview: Bool, checked: FixedHelpers
    ) {
        run.display = display.displayID
        let local = SettingsWindow.visibleTarget
        let live = checked.windows
        run.aliases = checked.aliases
        focus.normalize(checked.aliases)
        let desktop = run.gesture.external ? WindowTarget.withoutFixedHelpers(desktopStack) : live
        // Focus can change independently of the desktop geometry. Keep the
        // original bounds across entry methods, but never reuse a stale focus order.
        let now = CACurrentMediaTime()
        let fresh = now <= desktopValidUntil && !desktopStack.isEmpty
        let sameFocus = desktopFocus == focus.history.first
        let useDesktop =
            run.gesture.external && fresh && sameFocus && desktop.count == live.count
            && desktop.allSatisfy { old in live.contains { $0.target == old.target && $0.frame == old.frame } }
        if overview {
            if !run.gesture.external {
                desktopStack = live
                desktopFocus = focus.history.first
                desktopValidUntil = now + 1
            }
            if run.gesture.external && !fresh { desktopStack = [] }
            hud.backdrop =
                options.depthStrength > 0
                ? MissionBackdrop(
                    stack: fresh || !run.gesture.external ? desktop : [], liveOrder: live.map(\.target),
                    front: run.gesture.external && !sameFocus ? focus.history.first : nil,
                    verifyFrames: now < returningUntil || (run.gesture.external && !useDesktop)) : nil
        }
        let surfaces = options.smartQuickSwitch && useDesktop ? desktop : live
        var candidates: [CGDirectDisplayID: [WindowTarget]] = [:]
        for (target, frame) in surfaces {
            guard min(frame.width, frame.height) >= 20, target.allowsOverview(options, settings: local),
                target == local || target.owner?.activationPolicy == .regular,
                let id = NSScreen.owning(frame)?.displayID
            else { continue }
            candidates[id, default: []].append(target)
        }
        let info = focus.freeze(
            surfaces, candidates: candidates, smartQuickSwitch: options.smartQuickSwitch,
            aliases: checked.aliases)
        run.restore = info.restore
        run.entries = info.entries
        run.source = info.entries[run.display]?.current
        if !run.gesture.external { run.recent = info.entries[run.display]?.recent ?? [] }
    }

    private func begin(_ run: MissionSession, now: CFTimeInterval) {
        run.originalPoint = MainLoop.pointer
        guard let display = NSScreen.at(run.originalPoint) else { return finish(L10n.text("app.mission.pointer")) }
        let overview = run.gesture.isLong(now)
        let checked = FixedHelpers.inspect(WindowTarget.visible(including: SettingsWindow.visibleTarget))
        // A cold duplicate pair can finish on the worker while normal input
        // and Esc continue. A slow app never holds up more than two ticks.
        if !checked.pending.isEmpty {
            if run.helperDeadline == nil { run.helperDeadline = now + 0.045 }
            if let deadline = run.helperDeadline, now < deadline { return }
        }
        captureEntry(run, screen: display, overview: overview, checked: checked)
        if !overview {
            if run.gesture.offset != 0, let source = run.source {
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

    private func quickSwitch(_ run: MissionSession, now: CFTimeInterval) {
        while let index = SwitchGesture.index(base: 0, offset: run.gesture.offset, count: run.recent.count) {
            guard CACurrentMediaTime() < run.focusDeadline else {
                return finish(L10n.text("app.mission.unavailable"))
            }
            let target = run.recent[index]
            var resolved: AXUIElement?
            if target.pid != getpid() {
                guard let element = target.axElement(),
                    let role = attribute(element, kAXSubroleAttribute) as? String,
                    !role.isEmpty
                else { return }
                if role != kAXStandardWindowSubrole {
                    run.recent.remove(at: index)
                    continue
                }
                resolved = element
            }
            // Resolution can block while the window moves to another display.
            guard let frame = target.switchFrame, NSScreen.owning(frame)?.displayID == run.display else {
                return finish(L10n.text("app.mission.moved"))
            }
            guard CACurrentMediaTime() < run.focusDeadline else {
                return finish(L10n.text("app.mission.unavailable"))
            }
            if let resolved { target.focus(resolved) } else { target.focusFromOverview() }
            run.target = target
            run.startConfirming(target, now: now)
            return
        }
        finish(L10n.text("app.mission.noOther"))
    }

    private func overview(_ run: MissionSession, now: CFTimeInterval, initial: OverviewSnapshot? = nil) {
        guard let opened = run.opened else { return finish(L10n.text("app.mission.notStarted")) }
        guard
            let snapshot = initial
                ?? (run.gesture.external ? OverviewSnapshot.readNative() : OverviewSnapshot.read())
        else {
            if run.engine != nil {
                finish(L10n.text("app.mission.exited"), dropQueue: true, fadeWallpaper: true)
                if run.gesture.external { retryNativeEntry() }
                return
            }
            if now - opened >= options.openTimeout {
                if run.retried {
                    settings.supportEvents.record(.overviewOpenTimeout)
                    return finish(L10n.text("app.mission.openTimeout"), dropQueue: true)
                }
                run.retried = true
                run.opened = now
                run.landing = now + 0.35
                SystemWindow.toggleOverview()
            }
            return
        }
        if let engine = run.engine, engine != snapshot.process {
            finish(L10n.text("app.mission.restarted"), dropQueue: true)
            if run.gesture.external { retryNativeEntry() }
            return
        }
        run.engine = snapshot.process
        // A late native entry or a lost Space event can miss the first guard.
        // Don't confuse a normal opening animation or native drag with a zoom.
        if pause == nil, !pairing.dragging, pairing.drop == nil, NSEvent.pressedMouseButtons == 0,
            snapshot.enlarged(on: run.display),
            actions.recent?.settledTiles(on: run.display).isEmpty == false
                || (run.gesture.external && (run.gesture.released || snapshot.sameGeometry(as: actions.recent)))
        {
            pauseOverview(at: now)
        }
        if paused(snapshot, run: run, now: now) { return }
        if let drop = pairing.drop {
            // The up event has now gone through to Mission Control. Its layout
            // can spring back, so keep the release hit and recheck identities.
            if valid(drop), snapshot.item(drop.dragged)?.display == drop.display,
                snapshot.item(drop.other)?.display == drop.display,
                let first = drop.desktopFrame(drop.other), let second = drop.desktopFrame(drop.dragged),
                NSScreen.owning(first)?.displayID == drop.display,
                NSScreen.owning(second)?.displayID == drop.display
            {
                run.pairFrames = (first, second)
                return close(run, at: now, cancel: false)
            }
            cancelPair()
        }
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
            if run.gesture.external && run.gesture.released {
                guard candidates.contains(where: { $0.target == run.target }) else {
                    return finish(L10n.text("app.mission.canceled"), dropQueue: true)
                }
            } else {
                run.point(at: MainLoop.pointer, in: snapshot, candidates: candidates)
            }
        } else {
            if let point = run.select(in: snapshot, candidates: candidates, now: now, options: options) {
                hover(point, in: run)
            }
        }
        if !run.gesture.released { run.lastConfirmed = run.target }
        if run.gesture.released {
            if !run.mouse && snapshot.item(run.target)?.display != run.display {
                return close(run, at: now, cancel: true)
            }
            if let destination = run.target {
                guard let item = snapshot.item(destination), item.display == run.display,
                    NSScreen.owning(item.live)?.displayID == run.display
                else {
                    run.endMessage = L10n.text("app.mission.moved")
                    return close(run, at: now, cancel: true)
                }
                // AppKit brings our settings forward once the system overview has exited.
                let resolved = destination.pid == getpid() ? nil : destination.axElement()
                guard destination == local || resolved != nil else {
                    run.endMessage = L10n.text("app.mission.unavailable")
                    return close(run, at: now, cancel: true)
                }
                run.focusAfterExit = true
                close(run, at: now, cancel: false)
                if let resolved { destination.focus(resolved) }
            } else {
                close(run, at: now, cancel: false)
            }
            return
        }
        display(snapshot, run: run)
    }

    private func hover(_ point: CGPoint, in run: MissionSession) {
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

    private func display(_ snapshot: OverviewSnapshot, run: MissionSession?) {
        if !showing {
            showing = true
            visibilityChanged?()
        }
        overviewPID = snapshot.process
        // Only drawing may be reused. Refresh the live AX handles and the
        // pointer hit even when every thumbnail is exactly where it was.
        let stable = snapshot.sameGeometry(as: actions.recent)
        actions.update(snapshot)
        var entries: [CGDirectDisplayID: ScreenHistory.Entry] = [:]
        var selection: WindowTarget?
        var navigation: (display: CGDirectDisplayID, external: Bool)?
        var waiting = false
        if let run, !run.gesture.released, !run.gesture.cancelled {
            let target = snapshot.item(run.target)
            // Wallpaper can follow live frames while the keyboard HUD waits for landing.
            if !run.presented, !run.mouse, !run.selectionChanged, CACurrentMediaTime() < run.landing {
                waiting = options.blueSelection && target?.landed == false
            }
            if !waiting, !snapshot.items.isEmpty { run.presented = true }
            entries = run.entries
            selection = target?.target
            if !waiting { navigation = (run.display, run.gesture.external) }
        }
        let highlight = watchingPair ? pairing.highlight(in: snapshot, placement: placement) : nil
        if pairing.dragging { selection = nil }
        hud.render(
            snapshot, sameGeometry: stable, entries: entries, selection: selection,
            navigation: navigation,
            cross: pairing.dragging ? nil : actions.cross?.target, options: options, wallpaperOnly: waiting,
            highlight: highlight)
    }

    private func clearVisuals(fadeWallpaper: Bool = false) {
        pause = nil
        hud.clear(fadeWallpaper: fadeWallpaper && options.motion)
        hud.backdrop = nil
        if showing {
            showing = false
            overviewPID = nil
            actions.clear()
            visibilityChanged?()
        }
    }

    private func close(_ run: MissionSession, at now: CFTimeInterval, cancel: Bool) {
        if cancel {
            run.gesture.cancel()
        }
        run.phase = .closing
        run.closing = now
        clearVisuals(fadeWallpaper: true)
        SystemWindow.toggleOverview()
    }

    private func valid(_ drop: MissionPairing.Drop) -> Bool {
        watchingPair && runs.count == 1 && placement.token == drop.ticket && !settings.secure
            && !SystemWindow.secureInput && NSEvent.pressedMouseButtons == 0
    }

    private func waitForExit(_ run: MissionSession, now: CFTimeInterval) {
        guard !OverviewSnapshot.isPresent() else {
            if run.awaitingPairDesktop {
                finish(L10n.text("app.mission.canceled"), dropQueue: true)
                return retryNativeEntry()
            }
            if now - (run.closing ?? now) > options.closeTimeout {
                settings.supportEvents.record(.overviewCloseTimeout)
                finish(L10n.text("app.mission.closeTimeout"), dropQueue: true)
            }
            return
        }
        if run.gesture.cancelled {
            restorePointer(run)
            if let source = run.restore, FocusTracker.frontmost() != source { source.focusFromOverview() }
            return finish(run.endMessage ?? L10n.text("app.mission.canceled"))
        }
        if let drop = pairing.drop, let expected = run.pairFrames, valid(drop) {
            // mc.display can vanish before WindowServer finishes restoring
            // both surfaces. Never treat an animation frame as an undo position.
            let live = WindowStack.visibleFrames([drop.other, drop.dragged], local: SettingsAccess.current)
            if let first = live[drop.other], let second = live[drop.dragged],
                first.matchesPlacement(expected.0, tolerance: 2), second.matchesPlacement(expected.1, tolerance: 2),
                NSScreen.owning(first)?.displayID == drop.display,
                NSScreen.owning(second)?.displayID == drop.display
            {
                placement.pair(
                    source: drop.other, selected: drop.dragged, direction: drop.side, expected: (first, second),
                    exitingOverview: true)
            } else if now - (run.closing ?? now) < options.closeTimeout {
                run.awaitingPairDesktop = true
                return
            }
        }
        guard run.focusAfterExit, let target = run.target else { return finish(L10n.text("app.mission.exited")) }
        guard let frame = target.switchFrame, NSScreen.owning(frame)?.displayID == run.display else {
            return finish(L10n.text("app.mission.moved"))
        }
        target.focusFromOverview()
        run.startConfirming(target, now: now)
    }

    private func confirmFocus(_ run: MissionSession, now: CFTimeInterval) {
        guard now >= run.checkAt, let target = run.activationTarget else { return }
        let current = FocusTracker.frontmost().map { run.aliases[$0] ?? $0 }
        if current == target { return finish(run.endMessage ?? L10n.text("app.mission.switched")) }
        if now >= run.focusDeadline {
            settings.supportEvents.record(.focusFailed)
            return finish(L10n.text("app.mission.focusFailed"))
        }
        if !run.focusRetry, let current, current.pid == target.pid || current == run.restore,
            let frame = target.switchFrame, NSScreen.owning(frame)?.displayID == run.display
        {
            run.focusRetry = true
            if run.opened == nil, target.pid == getpid(), let window = SettingsWindow.window(for: target) {
                // The browser can still own focus after our accessory app requested activation.
                window.orderFrontRegardless()
                if !NSApp.isActive { SystemWindow.activateCurrentProcessForSwitch() }
                window.makeMain()
                window.makeKeyAndOrderFront(nil)
            } else {
                target.focusFromOverview()
            }
        }
    }

    private func restorePointer(_ run: MissionSession) {
        guard run.moved, !run.manual, NSScreen.at(run.originalPoint) != nil else { return }
        CGWarpMouseCursorPosition(run.originalPoint)
        run.moved = false
    }

    private func finish(_ message: String, dropQueue: Bool = false, fadeWallpaper: Bool = false) {
        cancelPair()
        // Bridge the 300 ms native retry period and the next 500 ms desktop sample.
        // A fresh desktop sample always replaces this snapshot, including changed z-order.
        pause = nil
        if active?.opened != nil {
            returningUntil = CACurrentMediaTime() + 0.85
            desktopValidUntil = returningUntil
        }
        if dropQueue { runs.removeAll() } else if !runs.isEmpty { runs.removeFirst() }
        settings.recentAction = message
        let hadOverlay = showing
        // close() already detached its fading panels. A fast focus confirmation
        // must not cancel their animation a second time.
        if hadOverlay {
            clearVisuals(fadeWallpaper: fadeWallpaper)
        } else {
            hud.backdrop = nil
            visibilityChanged?()
        }
        focus.resume()
        if !runs.isEmpty {
            wake()
        } else {
            worker?.invalidate()
            worker = nil
        }
    }
}
