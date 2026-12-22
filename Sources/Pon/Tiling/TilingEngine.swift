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

    let placement: Placement
    let hud = HUD()
    let companion = Companion()
    let divider: Divider
    private let settings: Settings
    private var options: Preferences { settings.options }
    private var move: WindowDrag?
    private weak var pendingUndo: WindowDrag?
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
        move?.cancel()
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
            guard SettingsAccess.accepts(point, target: front.target), let window = Window(settings: front.target)
            else { return }
            divider.hints.prepareNative(at: point, in: stack)
            if options.tileDrag {
                move = WindowDrag(
                    window, front.frame, point, controlled: false,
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
            let snapshot =
                source == front.target
                ? stack
                : stack.filter { row in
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
                        live.size == front.frame.size, !live.matchesPlacement(front.frame)
                    {
                        found = front.target.resolve(at: live)
                    }
                } else {
                    found = front.target.resolve(at: front.frame)
                }
            }
            nonisolated(unsafe) let hit = found
            let observed = hit?.frame
            let accepted =
                observed?.size == front.frame.size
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
                let drag = WindowDrag(
                    window, front.frame, point, controlled: false,
                    atPress: (stack, floating, clipped), nativeSnapshot: snapshot)
                self.move = drag
                drag.trail = press.trail
                if let latest = press.point {
                    if let observed,
                        drag.trail.matches(
                            observed, from: front.frame, down: point, latest: latest,
                            visibleTop: nil, at: CACurrentMediaTime())
                    {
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
        if event.modifierFlags.contains(.control)
            || options.matchesDrag(CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)))
        {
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

    private func follow(_ drag: WindowDrag, point: CGPoint, released: Bool, at time: TimeInterval) {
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
            drag.measuring = PlacementLookup.run(
                frame: { start },
                read: { _ -> (CGRect, Bool)? in
                    guard let frame = tracked.frame else { return nil }
                    let resized = frame.size != start.size && tracked.target?.presentedFrame?.size == frame.size
                    return (frame, resized)
                },
                completion: { [weak self, weak drag] reading in
                    guard let self, let drag, self.move === drag, !drag.confirmed else { return }
                    drag.measuring = nil
                    guard let (frame, resized) = reading else { return }
                    self.divider.hints.noteNativeMotion(drag.window.target, frame: frame)
                    if resized { return self.cancelMove() }
                    guard frame.size == start.size, hypot(frame.minX - start.minX, frame.minY - start.minY) > 2
                    else { return }
                    self.confirm(drag, at: drag.point)
                    self.update(drag, point: drag.point)
                })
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

    private func confirm(_ drag: WindowDrag, at p: CGPoint) {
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
        let drag = WindowDrag(window, driver.initial, driver.press, controlled: true, atPress: atPress)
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
            WindowSwap.neighbor(of: helper, in: drag.snapshot()) == target
        else { return }
        drag.verifiedHelper = helper
        if !drag.bypass, drag.screen != nil { update(drag, point: drag.point) }
    }

    func control(at point: CGPoint, bypass: Bool, released: Bool = false, time: TimeInterval = CACurrentMediaTime())
    {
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

    private func prepareUndo(_ drag: WindowDrag) {
        guard options.quickIsland else { return }
        if let step = placement.history.last, step.canUndo(in: drag.snapshot(), excluding: options.excludes) {
            drag.undoStep = step
        }
    }

    private func checkExposure(_ drag: WindowDrag) {
        guard drag.offers.exposure == nil, let swap = drag.offers.swap, !swap.covered.isEmpty else { return }
        let target = swap.source.target
        let screens =
            NSScreen.screensHaveSeparateSpaces && NSScreen.screens.count > 1
            ? NSScreen.screens.map {
                FocusStack.Screen(flip($0.frame), top: flip($0.visibleFrame).minY, id: $0.displayID)
            }
            : []
        drag.offers.exposure = Task { @MainActor [weak self, weak drag] in
            // One single-window observation per burst of motion. A stationary
            // pointer gets one final check for a trailing compositor update.
            var sampled: CGPoint?
            defer {
                if let self, let drag, self.move === drag {
                    drag.offers.exposure = nil
                    if !drag.bypass, sampled != drag.point { self.checkExposure(drag) }
                }
            }
            for delay in [40, 65] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, let drag, self.move === drag else { return }
                sampled = drag.point
                let frame = await Task.detached(priority: .userInitiated) { () -> CGRect? in
                    guard let frame = target.presentedFrame else { return nil }
                    return FocusStack.Screen.visible(frame, separate: screens) {
                        FocusDisplay.owner(of: target.number)
                    }
                }.value
                guard !Task.isCancelled, self.move === drag else { return }
                if let frame, drag.offers.reveal(afterMovingSourceTo: frame) {
                    if !drag.bypass, drag.screen != nil {
                        self.update(drag, point: drag.point)
                    }
                }
                if sampled != drag.point || drag.offers.swap?.covered.isEmpty == true { return }
            }
        }
    }

    private func scheduleDwell(_ drag: WindowDrag) {
        drag.dwell?.invalidate()
        drag.dwell = nil
        guard let deadline = drag.deadline else { return }
        drag.dwell = MainLoop.timer(max(0, deadline - CACurrentMediaTime())) { [weak self, weak drag] timer in
            guard let self, let drag, self.move === drag, drag.dwell === timer,
                self.settings.running, !self.settings.secure, self.options.tileDrag,
                !drag.bypass, drag.deadline == deadline,
                drag.controlled || NSEvent.pressedMouseButtons & 1 != 0
            else { return }
            drag.dwell = nil
            self.update(drag, point: drag.point)
            if drag.controlled, drag.hover.previewsEdge { self.onControlSwapPreview?() }
        }
    }

    private func update(
        _ drag: WindowDrag, point: CGPoint, released: Bool = false, at now: TimeInterval = CACurrentMediaTime()
    ) {
        drag.point = point
        guard !drag.bypass, options.tileDrag, let screen = NSScreen.at(point) else {
            drag.enter(nil, options: options)
            hud.hide()
            return
        }
        drag.enter(screen, options: options, released: released)
        if !released { checkExposure(drag) }
        let oldDeadline = drag.deadline
        guard drag.updatePreview(in: flip(screen.frame), at: now, released: released, options: options) else {
            return
        }
        if oldDeadline != drag.deadline || (drag.dwell == nil && drag.deadline != nil) { scheduleDwell(drag) }
        if !released, options.swap, drag.preview.allowsSwap {
            drag.offers.verify(controlled: drag.controlled, helper: drag.verifiedHelper) {
                [weak self, weak drag] group in
                guard let self, let drag, self.move === drag, !drag.bypass,
                    drag.preview.allowsSwap, drag.screen != nil
                else { return }
                if group.contains(where: { $0.zone.swapContains(drag.point) }) {
                    self.update(drag, point: drag.point)
                } else {
                    self.draw(drag)
                }
            }
        }
        draw(drag)
    }

    private func draw(_ drag: WindowDrag) {
        let offer = options.swap && drag.preview.allowsSwap
        let exchange = offer ? drag.exchange : nil
        // Plain movement inside the same screen doesn't change a swap
        // preview. Edge and island selection keep their normal pointer updates.
        let state =
            offer
            ? SwapOffers.Offer(
                count: drag.offers.ready.count, hovered: exchange?.target,
                armed: exchange != nil && drag.preview.landing.armed, compact: drag.shelf?.compact) : nil
        if let state, drag.offers.drawn == state { return }
        if drag.controlled, exchange != nil, drag.offers.drawn?.hovered == nil { onControlSwapPreview?() }
        drag.offers.drawn = state
        hud.showInvitations(
            offer ? drag.offers.ready : [], source: drag.offers.swap?.source.target,
            over: state?.hovered, armed: state?.armed == true)
        hud.draw(
            drag.hover, area: drag.tilingArea, cursor: drag.point,
            source: drag.offers.swap?.source, swap: exchange, shelf: drag.shelf)
    }

    @discardableResult
    private func finish(_ drag: WindowDrag, driver: AXFrameApplier? = nil) -> Bool {
        defer { cancelMove() }
        guard let drop = drag.drop(options: options) else { return false }
        divider.hints.stop()
        hud.hide(released: true)
        let ticket = placement.token
        if case .undo = drop { pendingUndo = drag }
        let apply: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.placement.token == ticket, self.settings.running else { return }
            switch drop {
            case .undo(let step):
                guard self.pendingUndo === drag else { return }
                self.pendingUndo = nil
                self.placement.undoDrag(step, window: drag.window, start: drag.start)
            case .tile(let frame, let slots, let screen):
                self.place(drag, at: frame, slots: slots, screen: screen)
            case .exchange(let swap, let hit):
                self.placement.exchange(drag.window, swap: swap, hit: hit, controlled: drag.controlled)
            }
        }
        if let driver { driver.endForPlacement(apply) } else { apply() }
        return true
    }

    private func place(_ drag: WindowDrag, at frame: CGRect, slots: [CGRect], screen: CGRect) {
        let assist = !slots.isEmpty
        let accepted = placement.place(
            drag.window, at: frame, original: drag.start,
            title: assist ? L10n.text("app.history.fill") : L10n.text("app.history.snap"), tileDrag: true
        ) { [weak self, window = drag.window] actual in
            guard let self, assist else { return }
            guard let actual else { return self.companion.close() }
            let adjacent = slots.count == 1 && actual == frame ? (window, actual) : nil
            self.companion.show(afterPlacingAt: actual, planned: frame) {
                [weak self] other, target, before, slot, done in
                self?.placement.placeSelection(
                    other, target: target, original: before, at: slot,
                    beside: adjacent, completion: done)
            }
        }
        if accepted && assist {
            companion.recents = placement.recents()
            companion.prepare(slots, excluding: drag.window, screen: screen)
        }
    }
}
