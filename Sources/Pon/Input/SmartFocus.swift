import AppKit
import ColorSync
import PonLayout

// Public CG window rows include the complete frame but no managed display.
// Resolve this read-only query optionally, only for ambiguous normal windows.
enum FocusDisplay {
    private typealias Connection = @convention(c) () -> Int32
    private typealias CopyDisplay = @convention(c) (Int32, CGWindowID) -> Unmanaged<CFString>?
    private static let connection = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSMainConnectionID")
        .map { unsafeBitCast($0, to: Connection.self) }
    private static let copyDisplay = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "SLSCopyManagedDisplayForWindow"
    )
    .map { unsafeBitCast($0, to: CopyDisplay.self) }

    static func owner(of number: CGWindowID) -> CGDirectDisplayID? {
        guard number != 0, let connection, let copyDisplay,
            let name = copyDisplay(connection(), number)?.takeRetainedValue(),
            CFGetTypeID(name) == CFStringGetTypeID(), UUID(uuidString: name as String) != nil,
            let uuid = CFUUIDCreateFromString(nil, name)
        else { return nil }
        let id = CGDisplayGetDisplayIDFromUUID(uuid)
        guard id != 0, let actual = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
            CFEqual(uuid, actual)
        else { return nil }
        return id
    }
}

struct FocusStack: Sendable {
    struct Surface: Sendable {
        let target: WindowTarget
        let frame: CGRect
        var level = 0
        var visible: CGRect? = nil
        var area: CGRect { visible ?? frame }
    }

    struct Screen: Sendable {
        let bounds: CGRect
        let content: CGRect
        let id: CGDirectDisplayID

        init(_ bounds: CGRect, top: CGFloat, id: CGDirectDisplayID = 0) {
            self.id = id
            self.bounds = bounds
            // Exclude only the reserved menu strip, not the Dock or side margins.
            content = bounds.divided(atDistance: max(0, top - bounds.minY), from: .minYEdge).remainder
        }

        static func visible(
            _ frame: CGRect, separate: [Screen],
            managed: () -> CGDirectDisplayID? = { nil }
        ) -> CGRect {
            guard !separate.isEmpty else { return frame }
            let candidates = separate.filter { $0.bounds.intersects(frame) }
            guard let first = candidates.first else { return .null }
            if candidates.count == 1 { return frame.intersection(first.content) }
            // While dragging a title bar across displays the smaller piece
            // can be the only one on screen. Recheck on each live read.
            if let id = managed(), let owner = candidates.first(where: { $0.id == id }) {
                return frame.intersection(owner.content)
            }
            let fallback = candidates.max {
                let a = $0.bounds.intersection(frame)
                let b = $1.bounds.intersection(frame)
                return a.width * a.height < b.width * b.height
            }
            return frame.intersection((fallback ?? first).content)
        }
    }

    static let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
    let windows: [Surface]
    var display: CGRect = .infinite
    var verifiedControls: [WindowTarget: WindowTarget] = [:]

    func hit(_ point: CGPoint) -> WindowTarget? {
        windows.first { $0.area.contains(point) }?.target
    }

    func recheckOrigin(destination: CGPoint, latest: CGPoint, crossing: CGPoint?) -> CGPoint? {
        let current = hit(latest)
        if current != hit(destination) { return destination }
        // A lookup started inside the same window can return no entry even
        // though the pointer has since left and crossed back.
        guard let crossing, current != nil, hit(crossing) != current else { return nil }
        return crossing
    }

    // Never search through a rejected hit. Even excluded windows block siblings.
    func entry(
        from previous: CGPoint, to point: CGPoint,
        isPassivePanel: (WindowTarget) -> Bool = Self.isPassivePanel
    ) -> WindowTarget? {
        guard let index = windows.firstIndex(where: { $0.area.contains(point) }) else { return nil }
        let window = windows[index]
        // For shared Spaces the same window may span multiple displays.
        // Check occlusion only on the display that received this movement.
        let exposed = window.area.intersection(display)
        guard window.level == 0, exposed.contains(point), !window.area.contains(previous),
            !windows[..<index].contains(where: {
                verifiedControls[$0.target] != window.target && !$0.area.intersection(exposed).isEmpty
            }),
            !windows.contains(where: { $0.level == Self.menuLevel && !isPassivePanel($0.target) })
        else { return nil }
        return window.target
    }

    // Resolve only on entry, on the lookup worker. Keep the verified stack for
    // the final pointer check so it cannot switch back to the helper's ID.
    mutating func resolveEntry(
        from previous: CGPoint, to point: CGPoint, options: Preferences, settings: WindowTarget?,
        verifyOverlay: ((WindowTarget, WindowTarget, CGPoint) -> Bool)? = nil
    ) -> WindowTarget? {
        guard let front = entry(from: previous, to: point), front.allowsOverview(options, settings: settings)
        else { return nil }
        guard let index = windows.firstIndex(where: { $0.target == front }),
            let next = windows.dropFirst(index + 1).first(where: { $0.area.contains(point) }),
            next.level == 0, next.target.pid == front.pid
        else { return front }
        let stack = windows.map { ($0.target, $0.frame) }
        guard let pair = FixedHelpers.Pair.candidate(in: stack, at: index) else {
            // A third surface between same-frame windows remains a cover.
            return next.frame == windows[index].frame ? nil : front
        }
        guard pair.back == next.target, pair.accepts(point),
            windows[(index + 1)...(index + pair.controls.count + 1)].allSatisfy({ $0.level == 0 })
        else { return nil }
        let verified: Bool
        if let verifyOverlay {
            verified = verifyOverlay(front, next.target, point)
        } else {
            guard let window = Window(point, in: front.pid), window.target == next.target else { return front }
            verified = pair.verify(window: window)
        }
        guard verified else { return front }
        self = Self(windows: windows.filter { $0.target != front }, display: display)
        // Leave the controls in hit testing, including the final pointer
        // recheck, but do not let them obscure their own standard window.
        for control in pair.controls { verifiedControls[control.target] = pair.back }
        return entry(from: previous, to: point)
    }

    // Some background apps leave an empty helper at popup-menu level. It still
    // occludes windows, but only a menu (or an uncertain hit) blocks all displays.
    private static func isPassivePanel(_ target: WindowTarget) -> Bool {
        guard let app = target.owner, app.activationPolicy == .regular, !app.isActive,
            let panel = target.fixedHelper,
            let values = panel.attributes([kAXRoleAttribute, kAXMainAttribute, kAXFocusedAttribute]),
            values[0] as? String == kAXWindowRole, values[1] as? Bool == false, values[2] as? Bool == false
        else { return false }
        var count = 0
        return AXUIElementGetAttributeValueCount(panel, kAXChildrenAttribute as CFString, &count) == .success
            && count == 0
    }

    static func accepts(level: Int) -> Bool { WindowStack.accepts(level: level) }

    static func read(ignoring overlays: Set<CGWindowID>, display: CGRect, separate: [Screen]) -> Self {
        let windows: [Surface] = WindowStack.read(includeFloating: true) { row in
            guard !overlays.contains(row.target.number) else { return nil }
            let visible =
                row.level == 0
                ? Screen.visible(row.frame, separate: separate) {
                    FocusDisplay.owner(of: row.target.number)
                } : row.frame
            return Surface(target: row.target, frame: row.frame, level: row.level, visible: visible)
        }
        return Self(windows: windows, display: display)
    }

    // Only visit AppKit if a display-sized system layer covers this
    // destination. Keep menus and every other blocker in original order.
    func checkingSystemLayer(
        at point: CGPoint, bounds: CGRect,
        systemOwner: @escaping @MainActor @Sendable (WindowTarget) -> Bool = WindowStack.systemOwner,
        hit: @escaping @MainActor @Sendable (CGPoint) -> CGWindowID? = {
            CGWindowID(exactly: WindowStack.top(at: $0))
        }
    ) async -> Self {
        let dock = Int(CGWindowLevelForKey(.dockWindow))
        let layers: [WindowTarget.Floating] = windows.compactMap {
            guard $0.level == dock, $0.frame == bounds else { return nil }
            return .init(target: $0.target, frame: $0.frame, level: $0.level)
        }
        guard !layers.isEmpty else { return self }
        let ordinary = windows.filter { $0.level == 0 }
        let stack = ordinary.map { (target: $0.target, frame: $0.frame) }
        let clipped = Dictionary(ordinary.map { ($0.target, $0.area) }, uniquingKeysWith: { first, _ in first })
        let blocked = await MainActor.run {
            WindowStack.blockingLayers(
                layers, screens: [bounds], windows: stack, clipped: clipped,
                point: point, systemOwner: systemOwner, hit: hit)
        }
        guard blocked.isEmpty else { return self }
        let ignored = Set(layers.map(\.target))
        return Self(windows: windows.filter { !ignored.contains($0.target) }, display: display)
    }
}

// Only timestamps and pointer geometry survive an event. A click, gesture or
// keyboard switch invalidates the async result even if the pointer returns.
struct FocusInput {
    private var lastKey = -Double.infinity
    private var typingUntil = -Double.infinity
    private(set) var point = CGPoint.zero
    private(set) var generation = 0

    static func blocksFocus(_ flags: CGEventFlags, options: Preferences) -> Bool {
        options.matchesDrag(flags) || !flags.intersection([.maskCommand, .maskControl]).isEmpty
    }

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
    private var pendingCrossing: CGPoint?

    // A completed swap changes the stack without a pointer crossing. Discard
    // both the in-flight hover and any movement queued before the handoff.
    private var exchangeTime: CGEventTimestamp?

    func exchanged(at point: CGPoint, time: CGEventTimestamp = DispatchTime.now().uptimeNanoseconds) {
        input.cancel(at: point)
        refreshed = -.infinity
        pendingCrossing = nil
        exchangeTime = time
    }

    func acceptsMovement(at time: CGEventTimestamp) -> Bool {
        guard let exchangeTime else { return true }
        guard time > exchangeTime else { return false }
        self.exchangeTime = nil
        return true
    }

    func move(_ event: CGEvent, in hub: EventHub, blocked: Bool) {
        if exchangeTime != nil && !acceptsMovement(at: event.timestamp) { return }
        let oldHint = hint
        hint = event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
        let now = CACurrentMediaTime()
        guard let previous = input.move(to: event.location, at: now, blocked: blocked) else { return }
        if pending == input.generation {
            if hint != oldHint || stack.hit(previous) != stack.hit(input.point) {
                pendingCrossing = previous
            }
            return
        }
        guard hint != oldHint || now - refreshed > 0.25 || stack.hit(previous) != stack.hit(input.point)
        else { return }
        check(from: previous, in: hub)
    }

    // One lookup in flight. Coalesce packets without waiting for the pointer to stop.
    private func check(from previous: CGPoint, in hub: EventHub) {
        pending = input.generation
        pendingCrossing = nil
        let token = input.generation
        let destination = input.point
        Task { [weak hub] in
            defer { if pending == token { pending = nil } }
            guard let hub, token == input.generation, hub.canSmartFocus else { return }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let settings = SettingsWindow.visibleTarget
            let overlays = Set(
                NSApp.windows.compactMap { window -> CGWindowID? in
                    guard window.isVisible, window.ignoresMouseEvents || window === hub.tiling.divider.gripPanel
                    else { return nil }
                    return CGWindowID(exactly: window.windowNumber)
                })
            let screens = NSScreen.screens.map {
                FocusStack.Screen(flip($0.frame), top: flip($0.visibleFrame).minY, id: $0.displayID)
            }
            guard let screen = screens.first(where: { $0.bounds.contains(destination) }) else { return }
            let display = screen.bounds
            let separate = NSScreen.screensHaveSeparateSpaces ? screens : []
            let result = await Self.lookup(
                from: previous, to: destination, display: screen.content, bounds: display,
                separate: separate, ignoring: overlays,
                settings: settings, options: hub.settings.options)
            guard token == input.generation, hub.canSmartFocus else { return }
            stack = result.stack
            refreshed = CACurrentMediaTime()
            if let origin = stack.recheckOrigin(
                destination: destination, latest: input.point,
                crossing: result.target == nil ? pendingCrossing : nil)
            {
                input.cancel(at: input.point)
                check(from: origin, in: hub)
                return
            }
            // A single window can span both displays. A result for the
            // original display cannot authorize focus on the other one.
            if !display.contains(input.point) {
                input.cancel(at: input.point)
                check(from: previous, in: hub)
                return
            }
            let pointer = MainLoop.pointer
            guard let target = result.target, screen.content.contains(pointer), stack.hit(pointer) == target,
                target.allowsOverview(hub.settings.options, settings: SettingsWindow.visibleTarget),
                NSWorkspace.shared.frontmostApplication?.processIdentifier == front, AXIsProcessTrusted()
            else { return }
            if let element = result.element {
                target.focus(element)
            } else if let window = SettingsWindow.window(for: target) {
                focusSettings(
                    token: token, active: NSApp.isActive,
                    activate: { NSRunningApplication.current.activate(options: []) }
                ) {
                    guard SettingsWindow.window(for: target) === window, !window.isKeyWindow else { return }
                    window.makeKey()
                }
            }
        }
    }

    // Hover only targets a fully exposed window. Activation can be accepted
    // before AppKit reports isActive, so never issue a second request or retry
    // after the pointer has left. A declined request can wait for a new entry.
    func focusSettings(token: Int, active: Bool, activate: () -> Bool, makeKey: () -> Void) {
        guard token == input.generation, active || activate(), token == input.generation else { return }
        makeKey()
    }

    private nonisolated static func lookup(
        from previous: CGPoint, to destination: CGPoint, display: CGRect, bounds: CGRect,
        separate: [FocusStack.Screen], ignoring overlays: Set<CGWindowID>,
        settings: WindowTarget?, options: Preferences
    ) async -> Lookup {
        var snapshot = await FocusStack.read(ignoring: overlays, display: display, separate: separate)
            .checkingSystemLayer(at: destination, bounds: bounds)
        guard
            let target = snapshot.resolveEntry(
                from: previous, to: destination, options: options, settings: settings)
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
        var live = await FocusStack.read(ignoring: overlays, display: display, separate: separate)
            .checkingSystemLayer(at: destination, bounds: bounds)
        guard live.resolveEntry(from: previous, to: destination, options: options, settings: settings) == target
        else { return Lookup(stack: live) }
        return Lookup(stack: live, target: target, element: element)
    }

    // The worker relinquishes the AX handle before the main actor uses it.
    private struct Lookup: @unchecked Sendable {
        let stack: FocusStack
        var target: WindowTarget?
        var element: AXUIElement?
    }
}
