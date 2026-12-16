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
        if options.hasOverview || options.companions || options.hotkeys[Action.pair.rawValue] != nil {
            mission.start()
        } else {
            mission.stop()
        }
        if passive == nil {
            passive = NSEvent.addGlobalMonitorForEvents(matching: [
                .leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved,
            ]) {
                [weak self] event in self?.observe(event)
            }
        }
        ensureTaps()
        lastControl = DragGesture.controlOnly(CGEventSource.flagsState(.combinedSessionState))
        refreshMouse()
    }

    private func ensureTaps() {
        let options = settings.options
        let needed =
            options.controlDrag || options.tileDrag || options.divider || options.hasOverview
            || !options.hotkeys.isEmpty
        if needed && keyboard == nil {
            keyboard = install([.keyDown, .keyUp, .flagsChanged], callback: keyboardCallback)
        } else if !needed {
            invalidate(&keyboard)
        }
        if options.controlDrag || options.closeControls {
            if mouse == nil {
                mouse = install(
                    [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown],
                    callback: mouseCallback)
            }
        } else {
            invalidate(&mouse)
        }
        if settings.keysReady != (keyboard != nil) { settings.keysReady = keyboard != nil }
        if settings.mouseReady != (mouse != nil) { settings.mouseReady = mouse != nil }
    }

    func stop() {
        guard isStarted else { return }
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
        if let keyboard, !CFMachPortIsValid(keyboard) { self.keyboard = nil }
        if let mouse, !CFMachPortIsValid(mouse) { self.mouse = nil }
        if keyboard == nil || mouse == nil { ensureTaps() }
        let secure = SystemWindow.secureInput
        if secure != settings.secure {
            settings.secure = secure
            if secure {
                drag.end()
                mission.cancelAll()
                tiling.interrupt(immediate: true)
            }
        }
        if let keyboard, !CGEvent.tapIsEnabled(tap: keyboard) {
            CGEvent.tapEnable(tap: keyboard, enable: true)
            mission.released(Self.recoveredFlags(), now: CACurrentMediaTime())
        }
        if !drag.active {
            lastControl = DragGesture.controlOnly(CGEventSource.flagsState(.combinedSessionState))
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
        defer { refreshMouse() }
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
