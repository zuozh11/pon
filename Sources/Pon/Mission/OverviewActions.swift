import AppKit

/// Closing also works after entering the system overview with a trackpad
/// gesture. Navigation may choose a nearby tile; a close must never do that.
@MainActor
final class OverviewActions {
    private let settings: Settings
    private(set) var cross: OverviewItem?
    private var pressed: OverviewItem?
    private var pending: DispatchWorkItem?
    private(set) var recent: OverviewSnapshot?
    var needsMouseTap: Bool { cross != nil || pressed != nil }
    private enum Operation { case close, quit, minimize }
    var minimized: ((OverviewItem) -> Void)?
    private var stableDisplay: CGDirectDisplayID?
    var changed: (() -> Void)?

    init(_ settings: Settings) { self.settings = settings }

    func cancelRequest() {
        pending?.cancel()
        pending = nil
    }

    func clear() {
        cancelRequest()
        recent = nil
        stableDisplay = nil
        cross = nil
        // Keep a swallowed press through the matching release when the
        // thumbnail closes or the system overview exits underneath it.
        changed?()
    }

    func stop() {
        pressed = nil
        clear()
    }

    func update(_ snapshot: OverviewSnapshot) {
        stableDisplay = nil
        if let recent, let display = NSScreen.at(MainLoop.pointer)?.displayID, snapshot.process == recent.process,
            MissionGeometry.stable(recent.settledTiles(on: display), snapshot.settledTiles(on: display))
        {
            stableDisplay = display
        }
        recent = snapshot
        let old = needsMouseTap
        let target =
            settings.options.closeControls && !SystemWindow.secureInput
            ? snapshot.cross(at: MainLoop.pointer, previous: cross) : nil
        if let target, !snapshot.helpers.pending.contains(target.target),
            target.target.allowsOverview(settings.options, settings: SettingsWindow.visibleTarget),
            min(target.frame.width, target.frame.height) >= 18
        {
            cross = target
        } else {
            cross = nil
        }
        if old != needsMouseTap { changed?() }
    }

    func mouse(_ type: CGEventType, at p: CGPoint) -> Bool {
        if type == .leftMouseUp, let down = pressed {
            pressed = nil
            if down.matches(cross), down.containsCross(p) { request(down, operation: .close, click: true) }
            changed?()
            return true
        }
        guard type == .leftMouseDown else { return false }
        pressed = nil
        guard let cross, cross.containsCross(p), settings.options.closeControls,
            !SystemWindow.secureInput, let snapshot = recent,
            cross.matches(snapshot.cross(at: p, previous: cross)),
            stillPointedAt(cross, click: true)
        else { return false }
        pressed = cross
        return true
    }

    func shortcut(
        _ code: UInt16, flags: CGEventFlags, repeated: Bool, knownVisible: Bool, closing: Bool, external: Bool
    ) -> Bool {
        let plain = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn])
            .isEmpty
        let command = SwitchGesture.accepts(flags) && !flags.contains(.maskShift)
        let operation: Operation
        switch code {
        case 13 where command: operation = .close
        case 12 where command: operation = .quit
        case 46 where command || (external && plain):
            guard knownVisible || closing || recent != nil else { return false }
            operation = .minimize
        default: return false
        }
        let enabled = settings.options.windowShortcuts && (operation != .minimize || stableDisplay != nil)
        return Self.routeShortcut(
            closing: closing, actionable: enabled && !repeated, knownVisible: knownVisible || recent != nil,
            present: OverviewSnapshot.isPresent(), snapshot: recent ?? OverviewSnapshot.read()
        ) { snapshot in
            if NSEvent.pressedMouseButtons == 0, let item = snapshot.hovered(MainLoop.pointer, exact: true),
                !snapshot.helpers.pending.contains(item.target)
            {
                request(item, operation: operation, click: false)
            }
        }
    }

    // Never forward a close to the app behind a transitioning or empty overview.
    static func routeShortcut(
        closing: Bool, actionable: Bool, knownVisible: Bool,
        present: @autoclosure () -> Bool, snapshot: @autoclosure () -> OverviewSnapshot?,
        perform: (OverviewSnapshot) -> Void
    ) -> Bool {
        if closing { return true }
        guard actionable else { return knownVisible || present() }
        guard let frame = snapshot() else { return knownVisible }
        if !frame.items.isEmpty { perform(frame) }
        return true
    }

    private func stillPointedAt(_ item: OverviewItem, click: Bool) -> Bool {
        let point = MainLoop.pointer
        guard !click || item.containsCross(point), let fresh = OverviewSnapshot.read() else { return false }
        guard recent == nil || fresh.process == recent?.process, !fresh.helpers.pending.contains(item.target) else {
            return false
        }
        let checked = click ? fresh.cross(at: point, previous: item) : fresh.hovered(point, exact: true)
        return item.matches(checked) && !SystemWindow.secureInput
    }

    private func canMinimize(_ item: OverviewItem) -> Bool {
        guard stableDisplay == item.display, NSEvent.pressedMouseButtons == 0, !SystemWindow.secureInput,
            let recent, let fresh = OverviewSnapshot.readNative(), fresh.process == recent.process,
            MissionGeometry.stable(recent.settledTiles(on: item.display), fresh.settledTiles(on: item.display)),
            !fresh.helpers.pending.contains(item.target), item.display == NSScreen.at(MainLoop.pointer)?.displayID
        else { return false }
        return item.matches(fresh.hovered(MainLoop.pointer, exact: true))
    }

    private func request(_ item: OverviewItem, operation: Operation, click: Bool) {
        let quit = operation == .quit
        guard pending == nil,
            item.target.allowsOverview(settings.options, settings: SettingsWindow.visibleTarget, quit: quit)
        else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            let options = self.settings.options
            let enabled = click ? options.closeControls : options.windowShortcuts
            guard self.settings.running, options.hasOverview, enabled, AXIsProcessTrusted(),
                !SystemWindow.secureInput,
                item.target.allowsOverview(
                    self.settings.options, settings: SettingsWindow.visibleTarget, quit: quit)
            else { return }
            if item.target.pid == getpid() {
                guard !quit, operation == .minimize || self.stillPointedAt(item, click: click),
                    let window = SettingsWindow.window(for: item.target), window.attachedSheet == nil
                else { return }
                if operation == .minimize {
                    guard window.standardWindowButton(.miniaturizeButton)?.isEnabled == true,
                        self.canMinimize(item)
                    else { return }
                    window.miniaturize(nil)
                    self.minimized?(item)
                } else if window.standardWindowButton(.closeButton)?.isEnabled == true {
                    window.performClose(nil)
                }
                return
            }
            guard let window = item.target.axElement(), WindowTarget(window) == item.target,
                let application = item.target.owner, application.activationPolicy == .regular,
                !application.isTerminated
            else { return }
            if operation == .minimize {
                var writable: DarwinBoolean = false
                let key = kAXMinimizedAttribute as CFString
                guard AXUIElementIsAttributeSettable(window, key, &writable) == .success, writable.boolValue,
                    attribute(window, kAXMinimizedAttribute) as? Bool == false,
                    let button = window.element(kAXMinimizeButtonAttribute),
                    attribute(button, kAXEnabledAttribute) as? Bool == true,
                    WindowTarget(window) == item.target, self.canMinimize(item),
                    AXUIElementSetAttributeValue(window, key, kCFBooleanTrue) == .success
                else { return }
                self.minimized?(item)
                return
            }
            let button = quit ? nil : window.element(kAXCloseButtonAttribute)
            guard self.stillPointedAt(item, click: click) else { return }
            if quit {
                application.terminate()
            } else if let button,
                attribute(button, "AXEnabled") as? Bool != false
            {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
            }
        }
        pending = work
        DispatchQueue.main.async(execute: work)
    }
}
