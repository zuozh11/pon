import AppKit
@preconcurrency import CoreGraphics

/// Keep observation of normal drags passive. The mouse filter is physically
/// disabled except for a modified drag or a verified overview close button.
@MainActor
final class EventHub {
    let settings: Settings
    let tiling: TilingEngine
    let drag: ControlDrag
    let mission: MissionController
    private let smartFocus = SmartFocus()
    private var keyboard: CFMachPort?
    private var mouse: CFMachPort?
    private var passive: Any?
    private var localPress: Any?
    private var movement: CFMachPort?
    private var fallbackMovement: Any?
    private var swallowed = Set<UInt16>()
    private var isStarted = false
    private var lastOptions: Preferences?
    private var dragChordDown = false

    init(settings: Settings) {
        self.settings = settings
        tiling = TilingEngine(settings)
        drag = ControlDrag(settings: settings, tiling: tiling)
        mission = MissionController(settings, placement: tiling.placement)
        drag.refreshTap = { [weak self] in self?.refreshMouse() }
        drag.pointerRestored = { [weak self] point in self?.smartFocus.input.cancel(at: point) }
        tiling.placement.didExchange = { [weak self] point in self?.smartFocus.exchanged(at: point) }
        mission.actions.changed = { [weak self] in self?.refreshMouse() }
        tiling.divider.trackingChanged = { [weak self] in self?.refreshMovement() }
        mission.began = { [weak self] in
            self?.smartFocus.input.cancel(at: MainLoop.pointer)
            self?.tiling.interrupt(immediate: true)
            self?.refreshMovement(entering: true)
        }
        mission.visibilityChanged = { [weak self] in
            guard let self else { return }
            self.smartFocus.input.cancel(at: MainLoop.pointer)
            if self.mission.showing { self.tiling.interrupt(immediate: true) }
            self.refreshMouse()
            self.refreshMovement()
        }
    }

    private func install(_ types: [CGEventType], passive: Bool = false, callback: CGEventTapCallBack) -> CFMachPort?
    {
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: passive ? .tailAppendEventTap : .headInsertEventTap,
                options: passive ? .listenOnly : .defaultTap, eventsOfInterest: mask, callback: callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        else { return nil }
        if !isStarted { CGEvent.tapEnable(tap: tap, enable: false) }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return tap
    }

    private func invalidate(_ tap: inout CFMachPort?) {
        if let existing = tap { CFMachPortInvalidate(existing) }
        tap = nil
    }

    func configure() {
        let options = settings.options
        guard settings.running else { return stop() }
        if isStarted, var previous = lastOptions {
            guard previous != options else { return }
            previous.appearance = options.appearance
            previous.showMenuBarIcon = options.showMenuBarIcon
            if previous == options {
                lastOptions = options
                tiling.sync()
                return
            }
        }
        if isStarted {
            if lastOptions?.controlDrag != options.controlDrag
                || lastOptions?.dragModifiers != options.dragModifiers
                || lastOptions?.ignored != options.ignored
            {
                drag.end()
            }
            if lastOptions?.tileDrag != options.tileDrag || lastOptions?.quickIsland != options.quickIsland
                || lastOptions?.companions != options.companions || lastOptions?.ignored != options.ignored
                || lastOptions?.gap != options.gap || lastOptions?.margin != options.margin
            {
                tiling.interrupt(immediate: true)
            }
            if lastOptions?.divider != options.divider { tiling.divider.hide() }
            if lastOptions?.hasOverview != options.hasOverview
                || lastOptions?.missionPairing != options.missionPairing
                || lastOptions?.ignored != options.ignored
            {
                mission.stop()
            }
        }
        isStarted = true
        smartFocus.input.cancel(at: MainLoop.pointer)
        lastOptions = options
        tiling.sync()
        // The status menu's Pair action needs window recency
        // even when both Mission Control and the companion picker are disabled.
        mission.start()
        if passive == nil {
            // Global monitors never receive the app's own title bar presses.
            localPress = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                if let target = SettingsWindow.layoutTarget, let window = SettingsWindow.window(for: target),
                    event.window === window, let point = event.cgEvent?.location,
                    !PracticeArea.contains(point, in: window)
                {
                    self?.observe(event)
                }
                return event
            }
            passive = NSEvent.addGlobalMonitorForEvents(matching: [
                .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            ]) {
                [weak self] event in self?.observe(event)
            }
        }
        ensureTaps()
        configureMovement()
        if let keyboard, !CGEvent.tapIsEnabled(tap: keyboard) { CGEvent.tapEnable(tap: keyboard, enable: true) }
        dragChordDown = settings.options.matchesDrag(CGEventSource.flagsState(.combinedSessionState))
        refreshMouse()
    }

    func prepareTakeover() -> Bool {
        #if DEBUG || PON_LAB
            if CommandLine.arguments.contains("--simulate-no-taps") { return false }
        #endif
        guard !isStarted && AXIsProcessTrusted() else { return false }
        ensureTaps()
        for tap in [keyboard, mouse].compactMap({ $0 }) { CGEvent.tapEnable(tap: tap, enable: false) }
        return (!settings.options.requiresKeyboard || keyboard != nil)
            && (!settings.options.requiresMouse || mouse != nil)
    }

    private func ensureTaps() {
        let options = settings.options
        let needed = options.requiresKeyboard
        if needed && keyboard == nil {
            keyboard = install([.keyDown, .keyUp, .flagsChanged], callback: keyboardCallback)
        } else if !needed {
            invalidate(&keyboard)
        }
        if options.requiresMouse {
            if mouse == nil {
                mouse = install(
                    [
                        .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .keyDown,
                        .keyUp,
                    ],
                    callback: mouseCallback)
            }
        } else {
            invalidate(&mouse)
        }
        settings.supportEvents.listenerReady(
            (!needed || keyboard != nil) && (!options.requiresMouse || mouse != nil))
        if settings.keysReady != (keyboard != nil) { settings.keysReady = keyboard != nil }
        if settings.mouseReady != (mouse != nil) { settings.mouseReady = mouse != nil }
    }

    func stop() {
        guard isStarted || keyboard != nil || mouse != nil else { return }
        isStarted = false
        drag.end()
        if let passive { NSEvent.removeMonitor(passive) }
        passive = nil
        if let localPress { NSEvent.removeMonitor(localPress) }
        localPress = nil
        smartFocus.input.cancel(at: MainLoop.pointer)
        stopMovement()
        invalidate(&keyboard)
        invalidate(&mouse)
        tiling.interrupt(immediate: true)
        mission.stop()
        dragChordDown = false
        swallowed.removeAll()
        settings.keysReady = false
        settings.mouseReady = false
        lastOptions = nil
    }

    private static func recoveredFlags() -> CGEventFlags {
        let session = CGEventSource.flagsState(.combinedSessionState)
        let hardware = CGEventSource.flagsState(.hidSystemState)
        return SwitchGesture.recoveredFlags(session: session, hardware: hardware)
    }

    func health() {
        guard settings.running, isStarted else { return }
        let keyboardLost = keyboard.map { !CFMachPortIsValid($0) } ?? true
        if keyboardLost {
            if keyboard != nil { settings.supportEvents.listenerReady(false) }
            self.keyboard = nil
        }
        if let mouse, !CFMachPortIsValid(mouse) {
            settings.supportEvents.listenerReady(false)
            self.mouse = nil
        }
        if keyboard == nil || mouse == nil { ensureTaps() }
        let secure = SystemWindow.secureInput
        let securityChanged = secure != settings.secure
        if securityChanged {
            smartFocus.input.cancel(at: MainLoop.pointer)
            settings.secure = secure
            if secure {
                drag.end()
                mission.cancelAll()
                tiling.interrupt(immediate: true)
            }
        }
        // A healthy flagsChanged stream is authoritative. A polled snapshot
        // can be older than the event we just handled (notably with remappers).
        if let keyboard, keyboardLost || securityChanged || !CGEvent.tapIsEnabled(tap: keyboard) {
            CGEvent.tapEnable(tap: keyboard, enable: true)
            let flags = Self.recoveredFlags()
            mission.released(flags, now: CACurrentMediaTime())
            dragChordDown = settings.options.matchesDrag(flags)
        }
        refreshMouse()
        tiling.health()
        // Leave explicit overview notifications and shortcuts live. Only skip
        // the idle AX scan while the system is tracking a redirected resize.
        if !drag.resizingNatively || secure || mission.showing || mission.switching {
            // Keep native entry detection alive but don't enumerate the desktop mid-drag.
            mission.health(sampleDesktop: !drag.active && !tiling.moving && NSEvent.pressedMouseButtons == 0)
        }
        if let movement, !CFMachPortIsValid(movement) {
            self.movement = nil
            configureMovement()
        } else {
            refreshMovement()
        }
    }

    private func refreshMouse() {
        guard let mouse else { return }
        let filter =
            isStarted && settings.running && !settings.secure
            && (drag.active || mission.actions.needsMouseTap || mission.watchingPair
                || (dragChordDown && settings.options.controlDrag && !mission.showing && !mission.switching))
        if CGEvent.tapIsEnabled(tap: mouse) != filter { CGEvent.tapEnable(tap: mouse, enable: filter) }
    }

    private func observe(_ event: NSEvent) {
        guard isStarted && settings.running && !settings.secure,
            !mission.showing && !mission.switching && !drag.active
        else { return }
        tiling.ordinary(event)
    }

    // Smart Focus watches crossings continuously. With only the divider
    // enabled, re-arm the passive tap after its existing 75 ms probe.
    private func configureMovement() {
        guard settings.options.smartFocus || settings.options.divider || settings.options.hasOverview
        else { return stopMovement() }
        if movement == nil, fallbackMovement == nil {
            if CGPreflightListenEventAccess() || (settings.options.smartFocus && settings.keysReady) {
                movement = install(
                    [
                        .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                        .leftMouseUp, .rightMouseUp, .otherMouseUp,
                    ], passive: true, callback: movementCallback)
            }
            if movement == nil {
                // Preserve the existing passive path without asking for any access.
                fallbackMovement = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                    if let cg = event.cgEvent { self?.observeMovement(.mouseMoved, event: cg) }
                }
            }
        }
        refreshMovement()
    }

    private func stopMovement() {
        invalidate(&movement)
        if let fallbackMovement { NSEvent.removeMonitor(fallbackMovement) }
        fallbackMovement = nil
    }

    private func refreshMovement(entering: Bool = false) {
        guard let movement else { return }
        let watching = settings.options.smartFocus || (settings.options.divider && !tiling.divider.tracking)
        let listen =
            isStarted && settings.running && !settings.secure
            && (entering || mission.switching
                || (!mission.showing && watching))
        if CGEvent.tapIsEnabled(tap: movement) != listen { CGEvent.tapEnable(tap: movement, enable: listen) }
    }

    var canSmartFocus: Bool {
        isStarted && settings.running && settings.options.smartFocus && settings.keysReady
            && !settings.secure && !SystemWindow.secureInput && settings.recording == nil
            && !mission.showing && !mission.switching && !drag.active && !tiling.moving
            && !tiling.companion.active && NSEvent.pressedMouseButtons == 0
            && NSApp.modalWindow == nil && RunLoop.current.currentMode != .eventTracking
            && !FocusInput.blocksFocus(CGEventSource.flagsState(.combinedSessionState), options: settings.options)
    }

    fileprivate func observeMovement(_ type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if type == .tapDisabledByTimeout { settings.supportEvents.record(.listenerTimeout) }
            return refreshMovement()
        }
        guard type == .mouseMoved else {
            smartFocus.input.cancel(at: event.location)
            return
        }
        guard isStarted && settings.running && !settings.secure else { return }
        if settings.options.smartFocus {
            // The filtering tap can miss a modifier release. Use this move's
            // flags for entry and recheck live flags before committing focus.
            let blocked =
                mission.switching || mission.showing || drag.active || NSEvent.pressedMouseButtons != 0
                || FocusInput.blocksFocus(event.flags, options: settings.options)
            smartFocus.move(event, in: self, blocked: blocked)
        }
        if mission.switching {
            mission.moved(event)
        } else if !mission.showing && !drag.active {
            tiling.pointerMoved()
        }
    }

    fileprivate func routeMouse(_ type: CGEventType, event: CGEvent, post: (CGEvent) -> Void) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if type == .tapDisabledByTimeout { settings.supportEvents.record(.listenerTimeout) }
            drag.end()
            mission.cancelPair()
            mission.actions.stop()
            refreshMouse()
            return true
        }
        guard settings.running && !settings.secure else { return true }
        if let pass = drag.nativeRelease.route(type, event) { return pass }
        // While dragging, route the gesture keys on this same Mach port.
        // Separate run-loop sources can deliver mouse-up before a preceding Esc
        // when both events arrive within one display frame. Only
        // consumed chords stop here. Other keys continue to the keyboard tap.
        if type == .keyDown || type == .keyUp {
            if type == .keyDown { mission.cancelPair() }
            guard drag.active else { return true }
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 53: return routeKey(type, event: event)
            default: return true
            }
        }
        // An active drag keeps this tap enabled. Recheck if a chord change
        // returned the buffered press to its app, or on release.
        defer { if type != .leftMouseDragged || !drag.active { refreshMouse() } }
        #if DEBUG || PON_LAB
            if type == .leftMouseUp || type == .leftMouseDown {
                Trace.event(type == .leftMouseUp ? "up" : "down", event)
            }
        #endif
        if type == .leftMouseDown && !drag.active { dragChordDown = settings.options.matchesDrag(event.flags) }
        if mission.actions.mouse(type, at: event.location) {
            mission.cancelPair()
            return false
        }
        if mission.watchingPair { mission.pairMouse(type, event: event) }
        guard !mission.showing && !mission.switching else { return true }
        return Self.routeDrag(type, event: event, focus: smartFocus) {
            drag.handle(type, event, post: post)
        }
    }

    static func routeDrag(_ type: CGEventType, event: CGEvent, focus: SmartFocus, handle: () -> Bool) -> Bool {
        let pass = handle()
        // The passive tap cannot see a consumed press or release. In
        // particular, the first free move can already cross into another
        // window. Start that crossing at the physical release point.
        if !pass, type == .leftMouseDown || type == .leftMouseUp {
            focus.input.cancel(at: event.location)
        }
        return pass
    }

    fileprivate func routeKey(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if type == .tapDisabledByTimeout { settings.supportEvents.record(.listenerTimeout) }
            if let keyboard { CGEvent.tapEnable(tap: keyboard, enable: true) }
            let flags = Self.recoveredFlags()
            mission.released(flags, now: CACurrentMediaTime())
            dragChordDown = settings.options.matchesDrag(flags)
            refreshMouse()
            return true
        }
        let flags = event.flags
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let now = CACurrentMediaTime()
        if type == .keyUp, swallowed.remove(code) != nil {
            if code == 48 { mission.released(flags, now: now) }
            return false
        }
        guard isStarted && settings.running else { return true }
        if type == .flagsChanged {
            // Mission Control can reset flags while dismissing a native drag.
            // Only a new modifier chord interrupts the pending placement.
            if mission.watchingPair,
                !flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
            {
                mission.cancelPair()
            }
            dragChordDown = settings.options.matchesDrag(flags)
            if dragChordDown || !flags.intersection([.maskCommand, .maskControl]).isEmpty {
                smartFocus.input.cancel(at: event.location)
            }
            mission.released(flags, now: now)
            tiling.flags(flags)
            refreshMouse()
            return true
        }
        guard type == .keyDown, settings.recording == nil, !SystemWindow.secureInput else { return true }
        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        #if DEBUG || PON_LAB
            if code == 53 { Trace.event("escape active=\(drag.active) repeating=\(repeating)", event) }
        #endif
        if repeating && swallowed.contains(code) { return false }
        let taken = consume(code, flags: flags, repeated: repeating, now: now)
        if settings.options.smartFocus {
            smartFocus.input.key(
                at: now,
                typingKey: !taken && code < 54 && code != 48
                    && code != 53 && flags.intersection([.maskCommand, .maskControl]).isEmpty)
        }
        if taken { swallowed.insert(code) }
        return !taken
    }

    private func consume(_ code: UInt16, flags: CGEventFlags, repeated: Bool, now: CFTimeInterval) -> Bool {
        if drag.active {
            if code == 53 { return drag.escape() }
            return false
        }
        if code == 53 {
            commandSequence &+= 1
            if tiling.escape() { return true }
        }
        if tiling.companion.visible, flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty,
            tiling.companion.handle(code: code, shift: flags.contains(.maskShift))
        {
            return true
        }
        if mission.key(code, flags: flags, repeated: repeated, now: now) { return true }
        guard !mission.switching, !mission.showing, !tiling.moving, !settings.options.hotkeys.isEmpty else {
            return false
        }
        let candidate = Shortcut(code: code, flags: flags)
        guard let command = settings.options.activeHotkeys.first(where: { $0.value == candidate }),
            let action = Action(rawValue: command.key),
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            !settings.options.excludes(pid)
                || (pid == SettingsAccess.pid && SettingsWindow.focusedTarget?.isSettings == true)
        else { return false }
        if !repeated {
            let local = pid == SettingsAccess.pid ? SettingsWindow.focusedTarget : nil
            enqueue(action, on: local, focusedPID: pid)
        }
        return true
    }

    // Later commands supersede earlier ones still waiting on the AX queue.
    // A new gesture independently invalidates the placement token.
    private var commandSequence = 0
    func enqueue(_ action: Action, on target: WindowTarget?, focusedPID: pid_t? = nil) {
        commandSequence &+= 1
        let ticket = commandSequence
        let token = tiling.placement.token
        AXFrameApplier.afterUpdates { [weak self] in
            guard let self, self.commandSequence == ticket, self.tiling.placement.token == token,
                self.settings.running, !self.settings.secure, !self.mission.showing, !self.mission.switching
            else { return }
            if let focusedPID {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == focusedPID,
                    target == nil || (target == SettingsWindow.focusedTarget && target?.isSettings == true)
                else { return }
            }
            self.tiling.interrupt()
            self.tiling.placement.perform(action, on: target)
        }
    }
}

private func keyboardCallback(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
    _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    let hub = Unmanaged<EventHub>.fromOpaque(context).takeUnretainedValue()
    let pass = MainActor.assumeIsolated { hub.routeKey(type, event: event) }
    return pass ? Unmanaged.passUnretained(event) : nil
}

private func mouseCallback(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
    _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    let hub = Unmanaged<EventHub>.fromOpaque(context).takeUnretainedValue()
    nonisolated(unsafe) let liveProxy = proxy
    let pass = MainActor.assumeIsolated {
        hub.routeMouse(type, event: event) { $0.tapPostEvent(liveProxy) }
    }
    return pass ? Unmanaged.passUnretained(event) : nil
}

private func movementCallback(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let context {
        let hub = Unmanaged<EventHub>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { hub.observeMovement(type, event: event) }
    }
    return Unmanaged.passUnretained(event)
}
