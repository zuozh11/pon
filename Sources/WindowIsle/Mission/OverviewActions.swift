import AppKit

/// Closing is independent of the switcher. It also works after a trackpad
/// gesture. Navigation may choose a nearby tile; a close must never do that.
@MainActor
final class OverviewActions {
    private let settings: Settings
    private(set) var cross: OverviewItem?
    private var pressed: OverviewItem?
    private var pending: DispatchWorkItem?
    var needsMouseTap: Bool { cross != nil || pressed != nil }
    var changed: (() -> Void)?

    init(_ settings: Settings) { self.settings = settings }

    func clear() {
        pending?.cancel()
        pending = nil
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
        let old = needsMouseTap
        let target =
            settings.options.closeControls && !SystemWindow.secureInput
            ? snapshot.cross(at: MainLoop.pointer, previous: cross) : nil
        if let target, !settings.options.excludes(target.target.pid),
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
            if down.matches(cross), down.containsCross(p) { request(down, quit: false, click: true) }
            changed?()
            return true
        }
        guard type == .leftMouseDown else { return false }
        pressed = nil
        guard let cross, cross.containsCross(p), settings.options.closeControls,
            !SystemWindow.secureInput, let snapshot = OverviewSnapshot.read(),
            cross.matches(snapshot.cross(at: p, previous: cross))
        else { return false }
        pressed = cross
        return true
    }

    func shortcut(_ code: UInt16, flags: CGEventFlags, repeated: Bool, knownVisible: Bool) -> Bool {
        guard code == 13 || code == 12, SwitchGesture.accepts(flags), !flags.contains(.maskShift),
            settings.options.hasOverview
        else { return false }
        guard let snapshot = OverviewSnapshot.read() else { return knownVisible }
        // Absorb the chord over blank space instead of forwarding it to an
        // unrelated application behind the system overview.
        let enabled = code == 13 ? settings.options.closeControls : settings.options.quitShortcut
        if enabled, !repeated, let item = snapshot.hovered(MainLoop.pointer, exact: true) {
            request(item, quit: code == 12, click: false)
        }
        return true
    }

    private func request(_ item: OverviewItem, quit: Bool, click: Bool) {
        guard pending == nil, !settings.options.excludes(item.target.pid) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            guard self.settings.running, AXIsProcessTrusted(), !SystemWindow.secureInput,
                let window = item.target.axElement(), WindowTarget(window) == item.target,
                let application = item.target.owner, application.activationPolicy == .regular,
                !application.isTerminated, !self.settings.options.excludes(item.target.pid)
            else { return }
            let button = quit ? nil : window.element(kAXCloseButtonAttribute)
            let point = MainLoop.pointer
            guard !click || item.containsCross(point), let fresh = OverviewSnapshot.read() else { return }
            let checked = click ? fresh.cross(at: point, previous: item) : fresh.hovered(point, exact: true)
            guard item.matches(checked), !SystemWindow.secureInput else { return }
            if quit {
                if self.settings.options.quitShortcut { application.terminate() }
            } else if self.settings.options.closeControls, let button,
                attribute(button, "AXEnabled") as? Bool != false
            {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
            }
        }
        pending = work
        DispatchQueue.main.async(execute: work)
    }
}
