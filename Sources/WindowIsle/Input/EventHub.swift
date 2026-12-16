import AppKit
@preconcurrency import CoreGraphics

/// Keep observation of normal drags passive. The mouse filter is physically
/// disabled except for a Control gesture or a verified overview close button.
@MainActor
final class EventHub {
    let settings: Settings
    let tiling: TilingEngine
    let drag: ControlDrag
    let mission: MissionController
    private var keyboard: CFMachPort?
    private var mouse: CFMachPort?
    private var passive: Any?
    private var swallowed = Set<UInt16>()
    private var isStarted = false
    private var lastOptions: Preferences?
    private var lastControl = false

    init(settings: Settings) {
        self.settings = settings
        tiling = TilingEngine(settings)
        drag = ControlDrag(settings: settings, tiling: tiling)
        mission = MissionController(settings, placement: tiling.placement)
        drag.refreshTap = { [weak self] in self?.refreshMouse() }
        mission.actions.changed = { [weak self] in self?.refreshMouse() }
        mission.began = { [weak self] in self?.tiling.interrupt(immediate: true) }
        mission.visibilityChanged = { [weak self] in
            guard let self else { return }
            if self.mission.showing { self.tiling.interrupt(immediate: true) }
            self.refreshMouse()
        }
    }

    private func install(_ types: [CGEventType], callback: CGEventTapCallBack) -> CFMachPort? {
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: callback,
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
        if isStarted, lastOptions == options { return }
        if isStarted {
            if lastOptions?.controlDrag != options.controlDrag || lastOptions?.ignored != options.ignored {
                drag.end()
            }
            if lastOptions?.tileDrag != options.tileDrag || lastOptions?.island != options.island
                || lastOptions?.companions != options.companions || lastOptions?.ignored != options.ignored
                || lastOptions?.controlSnap != options.controlSnap || lastOptions?.gap != options.gap
            {
                tiling.interrupt(immediate: true)
            }
            if lastOptions?.divider != options.divider { tiling.divider.hide() }
            if lastOptions?.commandTab != options.commandTab || lastOptions?.hasOverview != options.hasOverview
                || lastOptions?.ignored != options.ignored
            {
                mission.stop()
            }
        }
        isStarted = true
        lastOptions = options
        tiling.sync()
        // The status menu's Pair action and saved layouts need window recency
        // even when both Mission Control and the companion picker are disabled.
        mission.start()
        if passive == nil {
            passive = NSEvent.addGlobalMonitorForEvents(matching: [
                .leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved,
            ]) {
                [weak self] event in self?.observe(event)
            }
        }
        ensureTaps()
        if let keyboard, !CGEvent.tapIsEnabled(tap: keyboard) { CGEvent.tapEnable(tap: keyboard, enable: true) }
        lastControl = DragGesture.controlOnly(CGEventSource.flagsState(.combinedSessionState))
        refreshMouse()
    }

    func prepareTakeover() -> Bool {
        #if DEBUG || ISLE_LAB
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
        if settings.keysReady != (keyboard != nil) { settings.keysReady = keyboard != nil }
        if settings.mouseReady != (mouse != nil) { settings.mouseReady = mouse != nil }
    }

    func stop() {
        guard isStarted || keyboard != nil || mouse != nil else { return }
        isStarted = false
        drag.end()
        if let passive { NSEvent.removeMonitor(passive) }
        passive = nil
        invalidate(&keyboard)
        invalidate(&mouse)
        tiling.interrupt(immediate: true)
        mission.stop()
        lastControl = false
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
        if keyboardLost { self.keyboard = nil }
        if let mouse, !CFMachPortIsValid(mouse) { self.mouse = nil }
        if keyboard == nil || mouse == nil { ensureTaps() }
        let secure = SystemWindow.secureInput
        let securityChanged = secure != settings.secure
        if securityChanged {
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
            lastControl = DragGesture.controlOnly(flags)
        }
        refreshMouse()
        tiling.health()
        mission.health()
    }

    private func refreshMouse() {
        guard let mouse else { return }
        let filter =
            isStarted && settings.running && !settings.secure
            && (drag.active || mission.actions.needsMouseTap
                || (lastControl && settings.options.controlDrag && !mission.showing && !mission.switching))
        if CGEvent.tapIsEnabled(tap: mouse) != filter { CGEvent.tapEnable(tap: mouse, enable: filter) }
    }

    private func observe(_ event: NSEvent) {
        guard isStarted && settings.running && !settings.secure else { return }
        if mission.showing || mission.switching {
            if event.type == .mouseMoved, let cg = event.cgEvent { mission.moved(cg) }
            return
        }
        if !drag.active { tiling.ordinary(event) }
    }

    fileprivate func routeMouse(_ type: CGEventType, event: CGEvent, post: (CGEvent) -> Void) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            drag.end()
            mission.actions.stop()
            refreshMouse()
            return true
        }
        guard settings.running && !settings.secure else { return true }
        // While dragging, route the three gesture keys on this same Mach port.
        // Separate run-loop sources can deliver mouse-up before a preceding Esc,
        // Tab or Space when both events arrive within one display frame. Only
        // consumed chords stop here. Other keys continue to the keyboard tap.
        if type == .keyDown || type == .keyUp {
            guard drag.active else { return true }
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 48, 49, 53: return routeKey(type, event: event)
            default: return true
            }
        }
        defer { refreshMouse() }
        #if DEBUG || ISLE_LAB
            if type == .leftMouseUp || type == .leftMouseDown {
                Trace.event(type == .leftMouseUp ? "up" : "down", event)
            }
        #endif
        if type == .leftMouseDown && !drag.active { lastControl = DragGesture.controlOnly(event.flags) }
        if mission.actions.mouse(type, at: event.location) { return false }
        guard !mission.showing && !mission.switching else { return true }
        return drag.handle(type, event, post: post)
    }

    fileprivate func routeKey(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let keyboard { CGEvent.tapEnable(tap: keyboard, enable: true) }
            let flags = Self.recoveredFlags()
            mission.released(flags, now: CACurrentMediaTime())
            lastControl = DragGesture.controlOnly(flags)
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
            lastControl = DragGesture.controlOnly(flags)
            mission.released(flags, now: now)
            tiling.flags(flags)
            refreshMouse()
            return true
        }
        guard type == .keyDown, settings.recording == nil, !SystemWindow.secureInput else { return true }
        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        #if DEBUG || ISLE_LAB
            if code == 53 { Trace.event("escape active=\(drag.active) repeating=\(repeating)", event) }
        #endif
        if repeating && swallowed.contains(code) { return false }
        let taken = consume(code, flags: flags, repeated: repeating, now: now)
        if taken { swallowed.insert(code) }
        return !taken
    }

    private func consume(_ code: UInt16, flags: CGEventFlags, repeated: Bool, now: CFTimeInterval) -> Bool {
        if drag.active {
            if code == 53 { return drag.escape() }
            if code == 48, !repeated, flags.intersection([.maskCommand, .maskAlternate]).isEmpty {
                return tiling.choosePartner(reverse: flags.contains(.maskShift))
            }
            if code == 49, !repeated, flags.intersection([.maskCommand, .maskAlternate]).isEmpty,
                tiling.toggleNearby()
            {
                drag.updateFeedback()
                return true
            }
            return false
        }
        if code == 53, tiling.escape() { return true }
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
        guard let command = settings.options.hotkeys.first(where: { $0.value == candidate }),
            let action = Action(rawValue: command.key),
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            !settings.options.excludes(pid)
        else { return false }
        if !repeated {
            let token = tiling.placement.token
            AXFrameApplier.afterUpdates { [weak self] in
                guard let self, self.settings.running, self.tiling.placement.token == token, !self.mission.showing,
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                else { return }
                self.tiling.interrupt()
                self.tiling.placement.perform(action)
            }
        }
        return true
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
