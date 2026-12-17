import AppKit

struct FocusStack: Sendable {
    struct Surface: Sendable {
        let target: WindowTarget
        let frame: CGRect
        var level = 0
    }

    static let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
    let windows: [Surface]

    func hit(_ point: CGPoint) -> WindowTarget? {
        windows.first { $0.frame.contains(point) }?.target
    }

    // Never search through a rejected hit. Even excluded windows block siblings.
    func entry(from previous: CGPoint, to point: CGPoint) -> WindowTarget? {
        guard let index = windows.firstIndex(where: { $0.frame.contains(point) }) else { return nil }
        let window = windows[index]
        guard window.level == 0, !window.frame.contains(previous),
            !windows.contains(where: { $0.level == Self.menuLevel }),
            !windows[..<index].contains(where: { !$0.frame.intersection(window.frame).isEmpty })
        else { return nil }
        return window.target
    }

    // The moving system cursor can appear in the live stack and cover its
    // own destination. Exclude it before hit testing and occlusion checks.
    static func accepts(level: Int) -> Bool {
        level >= 0 && level != Int(CGWindowLevelForKey(.cursorWindow))
    }

    static func read(ignoring overlays: Set<CGWindowID>) -> Self {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
            as? [[String: Any]] ?? []
        return Self(windows: rows.compactMap { row in
            guard let level = row["kCGWindowLayer"] as? Int, accepts(level: level),
                let pid = row["kCGWindowOwnerPID"] as? pid_t,
                let number = row["kCGWindowNumber"] as? CGWindowID, !overlays.contains(number),
                (row["kCGWindowAlpha"] as? NSNumber)?.doubleValue != 0,
                let bounds = row["kCGWindowBounds"],
                let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary), frame.isUsable
            else { return nil }
            return Surface(target: WindowTarget(pid: pid, number: number), frame: frame, level: level)
        })
    }
}

// Only timestamps and pointer geometry survive an event. A click, gesture or
// keyboard switch invalidates the async result even if the pointer returns.
struct FocusInput {
    private var lastKey = -Double.infinity
    private var typingUntil = -Double.infinity
    private(set) var point = CGPoint.zero
    private(set) var generation = 0

    mutating func cancel(at position: CGPoint) {
        generation &+= 1
        point = position
    }

    mutating func key(at now: Double, typingKey: Bool) {
        if typingKey {
            if now - lastKey < 0.4 { typingUntil = now + 0.5 }
            lastKey = now
        }
        if !typingKey || now < typingUntil { generation &+= 1 }
    }

    mutating func move(to destination: CGPoint, at now: Double, blocked: Bool) -> CGPoint? {
        if blocked {
            cancel(at: destination)
            return nil
        }
        let previous = point
        point = destination
        return now >= typingUntil && previous != destination ? previous : nil
    }
}

@MainActor
final class SmartFocus {
    var input = FocusInput()
    private var hint: Int64 = 0
    private var stack = FocusStack(windows: [])
    private var refreshed = -Double.infinity
    private var pending: Int?

    func move(_ event: CGEvent, in hub: EventHub, blocked: Bool) {
        let oldHint = hint
        hint = event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
        let now = CACurrentMediaTime()
        guard let previous = input.move(to: event.location, at: now, blocked: blocked),
            pending != input.generation,
            hint != oldHint || now - refreshed > 0.25 || stack.hit(previous) != stack.hit(input.point)
        else { return }
        check(from: previous, in: hub)
    }

    // One lookup in flight. Coalesce packets without waiting for the pointer to stop.
    private func check(from previous: CGPoint, in hub: EventHub) {
        pending = input.generation
        let token = input.generation
        let destination = input.point
        Task { [weak hub] in
            defer { if pending == token { pending = nil } }
            guard let hub, token == input.generation, hub.canSmartFocus else { return }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let settings = SettingsWindow.visibleTarget
            let overlays = Set(NSApp.windows.compactMap { window -> CGWindowID? in
                guard window.isVisible, window.ignoresMouseEvents || window === hub.tiling.divider.gripPanel else { return nil }
                return CGWindowID(exactly: window.windowNumber)
            })
            let result = await Self.lookup(from: previous, to: destination, ignoring: overlays,
                                           settings: settings, options: hub.settings.options)
            guard token == input.generation, hub.canSmartFocus else { return }
            stack = result.stack
            refreshed = CACurrentMediaTime()
            if stack.hit(input.point) != stack.hit(destination) {
                input.cancel(at: input.point)
                check(from: destination, in: hub)
                return
            }
            guard let target = result.target, stack.hit(MainLoop.pointer) == target,
                target.allowsOverview(hub.settings.options, settings: SettingsWindow.visibleTarget),
                NSWorkspace.shared.frontmostApplication?.processIdentifier == front, AXIsProcessTrusted()
            else { return }
            if let element = result.element {
                target.focus(element)
            } else if SettingsWindow.focusedTarget != target {
                target.focusFromOverview()
            }
        }
    }

    private nonisolated static func lookup(
        from previous: CGPoint, to destination: CGPoint, ignoring overlays: Set<CGWindowID>,
        settings: WindowTarget?, options: Preferences
    ) async -> Lookup {
        let snapshot = FocusStack.read(ignoring: overlays)
        guard let target = snapshot.entry(from: previous, to: destination),
            target.allowsOverview(options, settings: settings)
        else { return Lookup(stack: snapshot) }

        var element: AXUIElement?
        if target != settings {
            guard let window = target.axElement(),
                attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
            else { return Lookup(stack: snapshot) }
            if target.owner?.isActive == true, SystemWindow.frontmost(target.owner) == target {
                return Lookup(stack: snapshot)
            }
            element = window
        }
        guard !OverviewSnapshot.isPresent() else { return Lookup(stack: snapshot) }
        let live = FocusStack.read(ignoring: overlays)
        guard live.entry(from: previous, to: destination) == target else { return Lookup(stack: live) }
        return Lookup(stack: live, target: target, element: element)
    }

    // The worker relinquishes the AX handle before the main actor uses it.
    private struct Lookup: @unchecked Sendable {
        let stack: FocusStack
        var target: WindowTarget?
        var element: AXUIElement?
    }
}
