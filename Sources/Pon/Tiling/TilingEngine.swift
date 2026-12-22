import AppKit
import PonLayout

@MainActor
final class TilingEngine {
    /// Ordinary clicks have already reached their app. Reading AX here on the
    /// main run loop would still hold up unrelated key taps in a slow app.
    private static let lookup = DispatchQueue(label: "Pon.passive-hit", qos: .userInitiated)
    @MainActor private final class Press {
        var point: CGPoint?
        var trail = DragTrail()
        var eventTime: TimeInterval = 0
        var release: (point: CGPoint, time: TimeInterval)?
        var task: DispatchWorkItem?
        private(set) var began: CFTimeInterval?

        func startLookup() {
            guard began == nil, let task else { return }
            began = CACurrentMediaTime()
            TilingEngine.lookup.async(execute: task)
        }
    }
    private var pending: Press?

    private final class Move {
        let window: Window
        let start: CGRect
        let press: CGPoint
        var swap: WindowSwap?
        var checks: [Task<Void, Never>]?
        var ready: [WindowSwap.Invitation] = []
        struct Offer: Equatable {
            let count: Int
            let hovered: WindowTarget?
            let armed: Bool
            let compact: CGRect?
        }
        var drawn: Offer?
        var unavailable = Set<WindowTarget>()
        let controlled: Bool
        private var surfaces: [WindowSwap.Surface]?
        private var pressStack: WindowSwap.Stack?

        // Reuse the press snapshot for smart fill and undo when available.
        @MainActor
        func snapshot() -> [WindowSwap.Surface] {
            if let surfaces { return surfaces }
            let visible = WindowTarget.visible(including: SettingsAccess.current)
            surfaces = visible
            return visible
        }

        var neighbors: [CGRect]?
        var confirmed = false
        var trail = DragTrail()
        var measuring: Task<Void, Never>?
        var screen: NSScreen?
        var tilingArea = CGRect.zero
        var shelf: DragShelf?
        var dwell: Timer?
        var landing = DragDwell()
        var rawEdge = Hover()
        var deadline: TimeInterval? { landing.deadline }
        var undoStep: LayoutHistory.Step?
        var exposure: Task<Void, Never>?
        var verifiedHelper: WindowTarget?
        var checked = Set<WindowTarget>()
        var point: CGPoint
        var bypass = false
        var hover = Hover()
        var exchange: WindowSwap.Surface? { landing.exchangePreview(in: ready) }
        var candidate: WindowSwap.Surface? { landing.armed ? exchange : nil }

        @MainActor
        init(
            _ window: Window, _ frame: CGRect, _ press: CGPoint, controlled: Bool,
            atPress: WindowSwap.Stack? = nil, nativeSnapshot: [WindowSwap.Surface]? = nil
        ) {
            self.window = window
            self.start = frame
            self.press = press
            self.point = press
            self.controlled = controlled
            surfaces = nativeSnapshot ?? atPress?.windows
            pressStack = atPress
        }

        @MainActor func confirm(options: Preferences) {
            confirmed = true
            // Keep the original order for offers even if the new frontmost
            // window now covers a destination. Undo uses the resolved surfaces.
            if options.swap, let pressStack {
                swap = WindowSwap(window, frame: start, down: press, atPress: pressStack, options: options)
            }
            pressStack = nil
        }
    }

    let placement: Placement
    let hud = HUD()
    let companion = Companion()
    let divider: Divider
    private let settings: Settings
    private var options: Preferences { settings.options }
    private var move: Move?
    private weak var pendingUndo: Move?
    private var retry: DispatchWorkItem?
    private var releaseRecheck: Timer?
    private var localTracking: Timer?
    var onControlSwapPreview: (() -> Void)?
    #if DEBUG || PON_LAB
        var activeShelf: DragShelf? { move?.shelf }
    #endif
    var moving: Bool { move?.confirmed == true }
    var hidesDragGrid: Bool { move?.hover.previewsEdge == true || move?.exchange != nil }
    var previewing: Bool { hidesDragGrid || move?.hover.expanded == true }

    init(_ settings: Settings) {
        self.settings = settings
        placement = Placement(settings)
        divider = Divider(placement: placement)
        companion.dismiss = { [weak self] in self?.interrupt() }
        companion.requestPreviewSetup = { [weak settings] in settings?.beginSetup?(.previews) }
        divider.began = { [weak self] in
            self?.pendingUndo = nil
            self?.divider.hints.cancelLanding()
            self?.placement.advance()
            self?.companion.close()
        }
        placement.didLand = { [weak self] target, frame, token in
            guard let self, self.settings.running else { return }
            self.divider.hints.landed(target, at: frame, token: token) { [weak self] in
                self?.companion.reservedSlots ?? []
            }
        }
        sync()
    }

    // A passive movement notification can reach the main run loop before the
    // earlier mouse-up in the AppKit monitor. Give the queued release priority.
    // Every new press cancels this timer, including during the async AX lookup.
    func health() {
        guard releaseRecheck == nil, move?.controlled != true,
            move != nil || pending != nil, pending?.release == nil,
            !CGEventSource.buttonState(.combinedSessionState, button: .left)
        else { return }
        releaseRecheck = MainLoop.timer(0.055) { [weak self] _ in
            self?.releaseRecheck = nil
            guard let self, self.move?.controlled != true,
                self.pending?.release == nil, self.move != nil || self.pending != nil,
                !CGEventSource.buttonState(.combinedSessionState, button: .left)
            else { return }
            self.cancelMove()
        }
    }

    func sync() {
        if !options.divider || !options.motion { divider.hints.cancelLanding() }
        companion.options = options
        hud.options = options
    }

    @discardableResult
    func escape() -> Bool {
        if divider.cancelHandleDrag() { return true }
        pendingUndo = nil
        divider.hints.cancelLanding()
        let captured = moving || companion.active
        divider.hints.stop()
        if captured || placement.correcting || pending != nil { interrupt() }
        // After the picker is gone, also let the foreground app see Escape.
        return captured
    }

    func interrupt(immediate: Bool = false, pressing: Bool = false) {
        pendingUndo = nil
        divider.hide()
        placement.advance(settle: !immediate, pressing: pressing)
        companion.close()
        cancelMove()
        if immediate { hud.clear() }
    }

    private func cancelMove() {
        pending?.task?.cancel()
        pending = nil
        localTracking?.invalidate()
        localTracking = nil
        releaseRecheck?.invalidate()
        releaseRecheck = nil
        move?.dwell?.invalidate()
        move?.exposure?.cancel()
        move?.measuring?.cancel()
        move?.checks?.forEach { $0.cancel() }
        move = nil
        retry?.cancel()
        retry = nil
        hud.hide()
    }

    private func observePress(at point: CGPoint) {
        // Freeze identity and stacking order at mouse down. AX delivery may
        // trail a fast title-bar drag by several compositor frames.
        let (stack, floating, clipped) = WindowSwap.stack(at: point)
        placement.resolvePress(at: point, in: stack)
        let surfaces = stack.filter {
            !$0.frame.contains(point) || (clipped[$0.target] ?? $0.frame).contains(point)
        }
        if let front = surfaces.first(where: { $0.frame.contains(point) }), front.target.pid == SettingsAccess.pid {
            guard SettingsAccess.accepts(point, target: front.target), let window = Window(settings: front.target) else { return }
            divider.hints.prepareNative(at: point, in: stack)
            if options.tileDrag {
                move = Move(window, front.frame, point, controlled: false,
                            atPress: (stack, floating, clipped), nativeSnapshot: stack)
            }
            trackSettings(window, from: front.frame)
            return
        }
        divider.hints.prepareNative(at: point, in: stack)
        guard options.tileDrag, let front = surfaces.first(where: { $0.frame.contains(point) }),
            !options.excludes(front.target)
        else { return }
        let press = Press()
        pending = press
        let work = DispatchWorkItem { @Sendable [weak self, weak press] in
            // The AX element is only read on this queue until delivery to main.
            guard press != nil else { return }
            let atPoint = Window(point, in: front.target.pid)
            var found: Window?
            let candidate = atPoint?.target ?? front.target
            let helper = candidate == front.target ? nil : FixedHelpers.Pair.candidate(front.target, in: stack)
            let matched = atPoint.flatMap { _ in
                front.target.pressSnapshot(candidate, at: point, in: surfaces) {
                    guard let helper, helper.back == candidate else { return false }
                    return helper.verifyMoving()
                }
            }
            let source = matched == nil ? front.target : candidate
            let snapshot = source == front.target ? stack : stack.filter { row in
                row.target != front.target && helper?.controls.contains { $0.target == row.target } != true
            }
            if let atPoint, atPoint.pid == front.target.pid, matched != nil {
                found = atPoint
            } else if atPoint == nil || front.target.presentedFrame?.contains(point) == false {
                // A missed AX hit can precede the first movement. Only resolve
                // the captured owner and window number, never a new hit.
                if SystemWindow.supportsNumbers {
                    found = front.target.axElement().flatMap { Window(element: $0) }
                    // If the first lookup timed out while tracking began, allow
                    // one recovery only for the original, actually moving ID.
                    if found == nil, press != nil, let live = front.target.presentedFrame,
                        live.size == front.frame.size, !live.matchesPlacement(front.frame) {
                        found = front.target.resolve(at: live)
                    }
                } else {
                    found = front.target.resolve(at: front.frame)
                }
            }
            nonisolated(unsafe) let hit = found
            let observed = hit?.frame
            let accepted = observed?.size == front.frame.size
                || (hit?.target == source && source.presentedFrame?.size == front.frame.size)
            DispatchQueue.main.async { [weak self, weak press] in
                guard let self, let press, self.pending === press, let began = press.began else { return }
                self.pending = nil
                if self.options.divider, press.release == nil {
                    if let hit {
                        self.divider.hints.trackNative(source, window: hit, in: snapshot)
                        self.divider.hints.noteNativeMotion(source, frame: observed)
                    }
                    if let latest = press.point { self.divider.hints.start(at: latest) }
                }
                guard self.settings.running, self.options.tileDrag, !self.settings.secure,
                    press.release == nil || CACurrentMediaTime() - began < 0.18,
                    accepted, let window = hit, window.allowed(by: self.options)
                else { return }
                let drag = Move(
                    window, front.frame, point, controlled: false,
                    atPress: (stack, floating, clipped), nativeSnapshot: snapshot)
                self.move = drag
                drag.trail = press.trail
                if let latest = press.point {
                    if let observed, drag.trail.matches(observed, from: front.frame, down: point, latest: latest,
                                                         visibleTop: nil, at: CACurrentMediaTime()) {
                        self.confirm(drag, at: latest)
                    }
                    self.follow(drag, point: latest, released: false, at: press.eventTime)
                }
                if let release = press.release, self.move === drag {
                    self.follow(drag, point: release.point, released: true, at: release.time)
                }
            }
        }
        press.task = work
        // Preserve down-time AX hits when a helper masks the real recipient
        // or IDs are unavailable. A normal click needs no remote lookup.
        if !SystemWindow.supportsNumbers || FixedHelpers.Pair.candidate(front.target, in: stack) != nil {
            press.startLookup()
        }
    }

    // AppKit tracks a title-bar move inside a nested event loop, which can
    // consume the drag and up. Follow only a real change of this window.
    private func trackSettings(_ window: Window, from initial: CGRect) {
        var previous = initial
        localTracking = MainLoop.timer(1.0 / 60, repeats: true) { [weak self] timer in
            guard let self, self.localTracking === timer else { return timer.invalidate() }
            guard let frame = window.frame, self.settings.running, !self.settings.secure else {
                self.divider.hints.stop()
                return self.cancelMove()
            }
            let released = NSEvent.pressedMouseButtons & 1 == 0
            if released {
                timer.invalidate()
                self.localTracking = nil
                self.placement.endHold(click: frame == initial)
                self.divider.hints.finish()
            }
            let point = MainLoop.pointer
            if previous != frame {
                previous = frame
                self.divider.hints.noteNativeMotion(window.target, frame: frame)
                if !released { self.divider.hints.start(at: point) }
            }
            guard let drag = self.move, !drag.controlled else { return }
            guard frame.size == initial.size || drag.confirmed else {
                self.move = nil
                return
            }
            if !drag.confirmed, hypot(frame.minX - initial.minX, frame.minY - initial.minY) > 2 {
                self.confirm(drag, at: point)
            }
            if drag.confirmed && (released || drag.point != point) {
                drag.point = point
                self.update(drag, point: point, released: released)
            }
            if released { _ = self.finish(drag) }
        }
    }

    func pointerMoved() {
        guard settings.running, move?.controlled != true else { return }
        if move != nil || pending != nil { return health() }
        if options.divider && !companion.active { divider.moved() }
    }

    /// Ordinary mouse events are observed after delivery. No click or text
    /// selection is intercepted by this path. Movement must be verified first.
    func ordinary(_ event: NSEvent) {
        guard settings.running, move?.controlled != true else { return }
        if event.type == .mouseMoved { return pointerMoved() }
        if event.modifierFlags.contains(.control) || options.matchesDrag(CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))) {
            divider.hide()
            cancelMove()
            return
        }
        guard let point = event.cgEvent?.location else { return }
        if event.type == .leftMouseDown {
            interrupt(pressing: true)
            if options.tileDrag || options.divider { observePress(at: point) }
            return
        }
        guard event.type == .leftMouseDragged || event.type == .leftMouseUp else { return }
        placement.endHold(click: event.type == .leftMouseUp)
        if event.type == .leftMouseUp { divider.hints.finish() }
        // Do not start a desktop-wide probe while the AX hit is in flight.
        if let pending {
            if event.type == .leftMouseDragged {
                pending.point = point
                pending.eventTime = event.timestamp
                pending.trail.note(point, at: CACurrentMediaTime())
                pending.startLookup()
            } else if pending.point == nil {
                cancelMove()
            } else {
                pending.release = (point, event.timestamp)
            }
            return
        }
        if event.type == .leftMouseDragged { divider.hints.start(at: point) }
        guard let drag = move else { return }
        follow(drag, point: point, released: event.type == .leftMouseUp, at: event.timestamp)
    }

    private func follow(_ drag: Move, point: CGPoint, released: Bool, at time: TimeInterval) {
        if released {
            if !drag.confirmed, drag.point != drag.press,
                drag.window.followsPointer(from: drag.start, down: drag.press, to: point, trail: drag.trail)
            {
                confirm(drag, at: point)
            }
            if drag.confirmed { update(drag, point: point, released: true, at: time) }
            _ = finish(drag)
            return
        }
        drag.point = point
        guard !drag.confirmed else { return update(drag, point: point, at: time) }
        drag.trail.note(point, at: CACurrentMediaTime())
        guard retry == nil, hypot(point.x - drag.press.x, point.y - drag.press.y) > 2 else { return }

        // Never join a target's AX tracking loop on the main thread. A single
        // read and its compositor fallback both consume the latest pointer.
        if drag.measuring == nil {
            nonisolated(unsafe) let tracked = drag.window
            let start = drag.start
            drag.measuring = PlacementLookup.run(frame: { start }, read: { _ -> (CGRect, Bool)? in
                guard let frame = tracked.frame else { return nil }
                let resized = frame.size != start.size && tracked.target?.presentedFrame?.size == frame.size
                return (frame, resized)
            }) { [weak self, weak drag] reading in
                guard let self, let drag, self.move === drag, !drag.confirmed else { return }
                drag.measuring = nil
                guard let (frame, resized) = reading else { return }
                self.divider.hints.noteNativeMotion(drag.window.target, frame: frame)
                if resized { return self.cancelMove() }
                guard frame.size == start.size, hypot(frame.minX - start.minX, frame.minY - start.minY) > 2
                else { return }
                self.confirm(drag, at: drag.point)
                self.update(drag, point: drag.point)
            }
        }
        let item = DispatchWorkItem { [weak self, weak drag] in
            guard let self, let drag, self.move === drag else { return }
            self.retry = nil
            guard !drag.confirmed, NSEvent.pressedMouseButtons & 1 != 0,
                drag.window.followsPointer(from: drag.start, down: drag.press, to: drag.point, trail: drag.trail)
            else { return }
            self.confirm(drag, at: drag.point)
            self.update(drag, point: drag.point)
        }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.028, execute: item)
    }

    private func confirm(_ drag: Move, at p: CGPoint) {
        retry?.cancel()
        retry = nil
        drag.measuring?.cancel()
        drag.measuring = nil
        drag.confirm(options: options)
        prepareUndo(drag)
        if options.restoreOnDrag, let slot = placement.slot(drag.window, at: drag.start) {
            let rect = drag.start.restored(size: slot.original.size, press: drag.press, location: p, titleBar: true)
            drag.window.apply(rect)
        }
    }

    // Re-read the raised stack before permitting native grip redirection.
    var controlSnapshot: [WindowSwap.Surface]? { SettingsWindow.visibleTarget == nil ? move?.snapshot() : nil }

    func controlPressed(hit: WindowTarget?) {
        if localTracking != nil { cancelMove() }
        pendingUndo = nil
        divider.hints.cancelLanding()
        placement.controlPressed(hit: hit)
        if companion.active { companion.close() }
    }

    func beginControl(_ driver: AXFrameApplier, atPress: WindowSwap.Stack?) {
        interrupt()
        guard driver.target == .move, let window = driver.placementWindow else { return }
        let drag = Move(window, driver.initial, driver.press, controlled: true, atPress: atPress)
        drag.confirm(options: options)
        if atPress != nil { prepareUndo(drag) }
        move = drag
        if options.restoreOnDrag, let slot = placement.slot(window, at: drag.start) {
            driver.unsnap(
                to: drag.start.restored(
                    size: slot.original.size, press: drag.press,
                    location: drag.press, titleBar: false))
        }
    }

    func verifiedControlHelper(_ helper: WindowTarget, for target: WindowTarget) {
        guard let drag = move, drag.controlled, drag.window.target == target,
            WindowSwap.neighbor(of: helper, in: drag.snapshot()) == target else { return }
        drag.verifiedHelper = helper
        drag.neighbors = nil
        if !drag.bypass, drag.screen != nil { update(drag, point: drag.point) }
    }

    func control(at point: CGPoint, bypass: Bool, released: Bool = false, time: TimeInterval = CACurrentMediaTime()) {
        guard let drag = move, drag.controlled else { return }
        drag.bypass = bypass
        update(drag, point: point, released: released, at: time)
    }

    func finishControl(_ driver: AXFrameApplier) -> Bool {
        guard let drag = move, drag.controlled else { return false }
        return finish(drag, driver: driver)
    }

    func cancelControl(_ driver: AXFrameApplier, restore: Bool) {
        cancelMove()
        let ticket = placement.token
        guard restore else { return driver.cancel() }
        driver.endForPlacement { [weak self] in
            guard let self, self.placement.token == ticket, self.settings.running,
                driver.local?.isSettings == true || !self.options.excludes(driver.owner), AXIsProcessTrusted()
            else { return }
            if let element = driver.window, driver.target == .move && element.frame?.size == driver.initial.size {
                let placed = element.withImmediateFrameChanges {
                    element.setPosition(driver.initial.origin)
                }
                #if DEBUG || PON_LAB
                    Trace.note("restore \(driver.initial.origin) AX=\(String(describing: placed?.origin))")
                #else
                    _ = placed
                #endif
            } else if let window = driver.placementWindow {
                window.apply(driver.initial)
            }
        }
    }

    func flags(_ flags: CGEventFlags) {
        if options.matchesDrag(flags) {
            divider.hideInteractive()
            if pending != nil || move?.controlled == false {
                divider.hints.stop()
                cancelMove()
            }
        }
        let bypass = options.bypassesTiling(flags)
        if let drag = move, drag.controlled, drag.bypass != bypass {
            control(at: drag.point, bypass: bypass)
        }
    }

    private func prepareUndo(_ drag: Move) {
        guard options.quickIsland else { return }
        if let step = placement.history.last, step.canUndo(in: drag.snapshot(), excluding: options.excludes) {
            drag.undoStep = step
        }
    }

    private func checkExposure(_ drag: Move) {
        guard drag.exposure == nil, let swap = drag.swap, !swap.covered.isEmpty else { return }
        let target = swap.source.target
        let screens = NSScreen.screensHaveSeparateSpaces && NSScreen.screens.count > 1
            ? NSScreen.screens.map { FocusStack.Screen(flip($0.frame), top: flip($0.visibleFrame).minY, id: $0.displayID) }
            : []
        drag.exposure = Task { @MainActor [weak self, weak drag] in
            // One single-window observation per burst of motion. A stationary
            // pointer gets one final check for a trailing compositor update.
            var sampled: CGPoint?
            defer {
                if let self, let drag, self.move === drag {
                    drag.exposure = nil
                    if !drag.bypass, sampled != drag.point { self.checkExposure(drag) }
                }
            }
            for delay in [40, 65] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, let drag, self.move === drag else { return }
                sampled = drag.point
                let frame = await Task.detached(priority: .userInitiated) { () -> CGRect? in
                    guard let frame = target.presentedFrame else { return nil }
                    return FocusStack.Screen.visible(frame, separate: screens) { FocusDisplay.owner(of: target.number) }
                }.value
                guard !Task.isCancelled, self.move === drag else { return }
                if let frame, let revealed = drag.swap?.reveal(afterMovingSourceTo: frame), !revealed.isEmpty {
                    drag.ready += revealed.filter { drag.checked.contains($0.item.target) }
                    if !drag.bypass, drag.screen != nil {
                        self.update(drag, point: drag.point)
                    }
                }
                if sampled != drag.point || drag.swap?.covered.isEmpty == true { return }
            }
        }
    }

    private func scheduleDwell(_ drag: Move) {
        drag.dwell?.invalidate()
        drag.dwell = nil
        guard let deadline = drag.deadline else { return }
        drag.dwell = MainLoop.timer(max(0, deadline - CACurrentMediaTime())) { [weak self, weak drag] timer in
            guard let self, let drag, self.move === drag, drag.dwell === timer,
                  self.settings.running, !self.settings.secure, self.options.tileDrag,
                  !drag.bypass, drag.deadline == deadline,
                  drag.controlled || NSEvent.pressedMouseButtons & 1 != 0 else { return }
            drag.dwell = nil
            self.update(drag, point: drag.point)
            if drag.controlled, drag.hover.previewsEdge { self.onControlSwapPreview?() }
        }
    }

    private func update(_ drag: Move, point: CGPoint, released: Bool = false, at now: TimeInterval = CACurrentMediaTime()) {
        drag.point = point
        guard !drag.bypass, options.tileDrag, let screen = NSScreen.at(point) else {
            drag.dwell?.invalidate()
            drag.dwell = nil
            drag.hover = Hover()
            drag.landing = DragDwell()
            drag.rawEdge = Hover()
            drag.screen = nil
            drag.drawn = nil
            drag.shelf?.update(point, blocked: true)
            hud.hide()
            return
        }
        if drag.screen?.displayID != screen.displayID {
            // A screen crossing abandons the old island and both dwell
            // targets, even if the next event is a release.
            if options.quickIsland && !released {
                let inset = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
                drag.shelf = DragShelf(in: flip(screen.frame), topInset: inset, notch: screen.safeAreaInsets.top > 0,
                                       canUndo: drag.undoStep != nil)
            } else {
                drag.shelf = nil
            }
            drag.landing = DragDwell()
            drag.rawEdge = Hover()
            drag.dwell?.invalidate()
            drag.dwell = nil
            drag.hover = Hover()
            drag.screen = screen
            drag.tilingArea = options.tilingArea(on: screen)
            drag.drawn = nil
        }
        if !released { checkExposure(drag) }
        let destination = drag.swap?.destination(at: point)
        let hit = destination.flatMap { drag.unavailable.contains($0.target) ? nil : $0 }
        let bounds = flip(screen.frame)
        let oldDeadline = drag.deadline
        let priorShelf = drag.shelf
        drag.shelf?.update(point, blocked: !options.quickIsland, releasing: released)
        let insideIsland = drag.shelf?.visible == true
        // No change in the visible tile or Undo. The existing layer flight
        // and preview already own their destination, even on release.
        if let shelf = drag.shelf, insideIsland, priorShelf == shelf, drag.hover.expanded,
           shelf.island.index(at: point) == drag.hover.index { return }
        drag.rawEdge.updateEdge(point, screen: bounds, enabled: options.edge && !insideIsland)
        let target: DragDwell.Target?
        if let tile = drag.rawEdge.tile {
            target = .edge(tile)
        } else if !insideIsland, let hit, drag.checked.contains(hit.target), options.swap {
            target = .exchange(hit.target)
        } else {
            target = nil
        }
        drag.landing.update(target, at: now, releasing: released)
        if oldDeadline != drag.deadline || (drag.dwell == nil && drag.deadline != nil) { scheduleDwell(drag) }
        drag.hover = drag.landing.armed ? drag.rawEdge : Hover()
        if let shelf = drag.shelf, shelf.visible { drag.hover.select(point, in: shelf.island) }
        if drag.hover.previewsEdge, let tile = drag.hover.tile,
            Tile.halves.contains(tile) || Tile.quarters.contains(tile) || tile == .top || tile == .bottom
        {
            if drag.neighbors == nil {
                drag.neighbors = exposedNeighbors(for: drag)
            }
            drag.hover.fitted = tile.smartFill(
                in: drag.tilingArea, gap: options.spacing, neighbors: drag.neighbors ?? [])
        }
        let offer = options.swap && drag.hover.allowsSwap && drag.shelf?.visible != true
        if !released, offer, drag.checks == nil, let swap = drag.swap {
            if let helper = swap.helpers[swap.source.target], drag.controlled, drag.verifiedHelper != helper {
                return draw(drag)
            }
            let pairs = swap.pairs
            let owners = Dictionary(grouping: swap.invitations, by: { $0.item.target.pid })
            drag.checks = owners.values.map { group in
                SwapProbe.run(Set(group.map { $0.item.target }), probe: {
                    SwapProbe.read($0, pairs: pairs)
                }) { [weak self, weak drag] replies in
                    guard let self, let drag, self.move === drag else { return }
                    let count = drag.ready.count
                    for invitation in group {
                        let target = invitation.item.target
                        guard replies[target] != nil else { continue }
                        if let actual = drag.swap?.accepted(invitation, replies: replies) {
                            drag.checked.insert(actual.item.target)
                            if drag.swap?.covered.contains(actual.item.target) == false { drag.ready.append(actual) }
                        } else {
                            drag.unavailable.insert(target)
                        }
                    }
                    guard drag.ready.count > count, !drag.bypass, drag.hover.allowsSwap,
                        drag.shelf?.visible != true, drag.screen != nil else { return }
                    if group.contains(where: { $0.zone.swapContains(drag.point) }) {
                        self.update(drag, point: drag.point)
                    } else {
                        self.draw(drag)
                    }
                }
            }
        }
        draw(drag)
    }

    private func draw(_ drag: Move) {
        let offer = options.swap && drag.hover.allowsSwap && drag.shelf?.visible != true
        let exchange = offer ? drag.exchange : nil
        // Plain movement inside the same screen doesn't change a swap
        // preview. Edge and island selection keep their normal pointer updates.
        let state = offer ? Move.Offer(count: drag.ready.count, hovered: exchange?.target,
                                       armed: exchange != nil && drag.landing.armed, compact: drag.shelf?.compact) : nil
        if let state, drag.drawn == state { return }
        if drag.controlled, exchange != nil, drag.drawn?.hovered == nil { onControlSwapPreview?() }
        drag.drawn = state
        hud.showInvitations(offer ? drag.ready : [], source: drag.swap?.source.target,
                            over: state?.hovered, armed: state?.armed == true)
        hud.draw(drag.hover, area: drag.tilingArea, cursor: drag.point,
                 source: drag.swap?.source, swap: exchange, shelf: drag.shelf)
    }

    private func exposedNeighbors(for drag: Move) -> [CGRect] {
        guard let source = drag.window.target ?? drag.swap?.source.target else { return [] }
        return Self.exposedNeighbors(in: drag.snapshot(), source: source, helper: drag.verifiedHelper, options: options)
    }

    static func exposedNeighbors(in stack: [WindowSwap.Surface], source: WindowTarget,
                                 helper: WindowTarget?, options: Preferences) -> [CGRect] {
        let controls = helper.flatMap { FixedHelpers.Pair.candidate($0, in: stack) }?.controls ?? []
        let others = stack.filter { row in
            row.target != source && row.target != helper && !controls.contains { $0.target == row.target }
        }
        // WindowServer lists front to back. Even excluded apps obscure other windows.
        return others.indices.compactMap { i in
            let item = others[i]
            guard !others[..<i].contains(where: { $0.frame.intersects(item.frame) }),
                !options.excludes(item.target)
            else { return nil }
            return item.frame
        }
    }

    @discardableResult
    private func finish(_ drag: Move, driver: AXFrameApplier? = nil) -> Bool {
        defer { cancelMove() }
        guard drag.confirmed, let screen = drag.screen, !drag.bypass,
            drag.hover.tile != nil || drag.candidate != nil || drag.shelf?.undoSelected == true
        else { return false }
        divider.hints.stop()
        hud.hide(released: true)
        let ticket = placement.token
        if drag.shelf?.undoSelected == true { pendingUndo = drag }
        let apply: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.placement.token == ticket, self.settings.running else { return }
            if drag.shelf?.undoSelected == true {
                guard self.pendingUndo === drag, let step = drag.undoStep else { return }
                self.pendingUndo = nil
                self.placement.undoDrag(step, window: drag.window, start: drag.start)
            } else if let tile = drag.hover.tile {
                let area = drag.tilingArea
                let dest = drag.hover.fitted ?? tile.frame(area, gap: self.options.spacing)
                let slots = drag.hover.remaining.map { $0.frame(area, gap: self.options.spacing) }
                let assist = self.options.companions && !slots.isEmpty
                let accepted = self.placement.place(
                    drag.window, at: dest, original: drag.start,
                    title: assist ? L10n.text("app.history.fill") : L10n.text("app.history.snap"),
                    tileDrag: true
                ) { [weak self] actual in
                    guard let self, assist else { return }
                    guard let actual else { return self.companion.close() }
                    let adjacent = slots.count == 1 && actual == dest ? (drag.window, actual) : nil
                    self.companion.show(afterPlacingAt: actual, planned: dest) { [weak self] other, target, before, slot, done in
                        self?.placement.placeSelection(
                            other, target: target, original: before, at: slot, beside: adjacent, completion: done)
                    }
                }
                if accepted && assist {
                    self.companion.recents = self.placement.recents()
                    self.companion.prepare(slots, excluding: drag.window, screen: flip(screen.frame))
                }
            } else if let swap = drag.swap, let hit = drag.candidate {
                self.placement.exchange(drag.window, swap: swap, hit: hit, controlled: drag.controlled)
            }
        }
        if let driver { driver.endForPlacement(apply) } else { apply() }
        return true
    }
}
