import AppKit

@MainActor
final class TilingEngine {
    /// Ordinary clicks have already reached their app. Reading AX here on the
    /// main run loop would still hold up unrelated key taps in a slow app.
    private static let lookup = DispatchQueue(label: "Pull.passive-hit", qos: .userInitiated)
    @MainActor private final class Press {
        var point: CGPoint?
        var release: CGPoint?
        var task: DispatchWorkItem?
    }
    private var pending: Press?

    private final class Move {
        let window: Window
        let start: CGRect
        let press: CGPoint
        let swap: WindowSwap?
        let controlled: Bool
        var confirmed = false
        var screen: NSScreen?
        var quick: Island? {
            didSet {
                if quick == nil {
                    favorites = []
                    favorite = nil
                }
            }
        }
        var favorites: [SavedLayout.Match] = []
        var favorite: SavedLayout.Match?
        var point: CGPoint
        var bypass = false
        var hover = Hover()
        var exchange: WindowSwap.Surface?
        var partners = PartnerCycle()

        @MainActor
        init(
            _ window: Window, _ frame: CGRect, _ press: CGPoint, controlled: Bool, options: Preferences,
            atPress: [WindowSwap.Surface]? = nil
        ) {
            self.window = window
            self.start = frame
            self.press = press
            self.point = press
            self.controlled = controlled
            swap =
                options.swap
                ? WindowSwap(window, frame: frame, down: press, gap: options.spacing, atPress: atPress) : nil
        }
    }

    let placement: Placement
    let hud = HUD()
    let companion = Companion()
    private let partner = PartnerPreview()
    let divider = Divider()
    private let settings: Settings
    private var options: Preferences { settings.options }
    private var move: Move?
    private var retry: DispatchWorkItem?
    private var releaseRecheck: Timer?
    var moving: Bool { move?.confirmed == true }
    var previewing: Bool { move?.hover.tile != nil || move?.exchange != nil || move?.hover.expanded == true }

    init(_ settings: Settings) {
        self.settings = settings
        placement = Placement(settings)
        companion.dismiss = { [weak self] in self?.interrupt() }
        companion.requestPreviewSetup = { [weak settings] in settings?.beginSetup?(.previews) }
        divider.began = { [weak self] in
            self?.placement.advance()
            self?.companion.close()
        }
        divider.ended = { [weak self] windows, start, end in
            guard let self else { return }
            for i in windows.indices {
                let wasTiled = self.placement.slot(windows[i], at: start[i]) != nil
                self.placement.record(
                    windows[i], before: start[i], after: end[i],
                    title: L10n.text("app.history.linked"), mark: wasTiled)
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
        divider.options = options
        companion.options = options
        hud.options = options
    }

    @discardableResult
    func escape() -> Bool {
        let captured = moving || companion.active
        if captured || placement.correcting || pending != nil { interrupt() }
        // After the picker is gone, also let the foreground app see Escape.
        return captured
    }

    func interrupt(immediate: Bool = false) {
        divider.hide()
        placement.advance(settle: !immediate)
        companion.close()
        cancelMove()
        if immediate { hud.clear() }
    }

    private func cancelMove() {
        pending?.task?.cancel()
        pending = nil
        releaseRecheck?.invalidate()
        releaseRecheck = nil
        partner.hide()
        move = nil
        retry?.cancel()
        retry = nil
        hud.hide()
    }

    private func observePress(at point: CGPoint) {
        // Freeze identity and stacking order at mouse down. AX delivery may
        // trail a fast title-bar drag by several compositor frames.
        let surfaces = WindowTarget.visible()
        guard let front = surfaces.first(where: { $0.frame.contains(point) }),
            !options.excludes(front.target.pid)
        else { return }
        let press = Press()
        pending = press
        let began = CACurrentMediaTime()
        let work = DispatchWorkItem { @Sendable [weak self, weak press] in
            // The AX element is only read on this queue until delivery to main.
            let atPoint = Window(point)
            nonisolated(unsafe) let hit: Window?
            if let atPoint, atPoint.pid == front.target.pid,
                atPoint.target.map({ $0 == front.target }) ?? true
            {
                hit = atPoint
            } else if let current = front.target.currentFrame, current.size == front.frame.size,
                current.origin != front.frame.origin, !current.contains(point)
            {
                hit = front.target.axElement().flatMap { Window(element: $0) }
            } else {
                hit = nil
            }
            let accepted = hit?.frame?.size == front.frame.size
            DispatchQueue.main.async { [weak self, weak press] in
                guard let self, let press, self.pending === press else { return }
                self.pending = nil
                guard self.settings.running, self.options.tileDrag, !self.settings.secure,
                    CACurrentMediaTime() - began < 0.18,
                    accepted, let window = hit, !self.options.excludes(window.pid)
                else { return }
                let drag = Move(
                    window, front.frame, point, controlled: false, options: self.options, atPress: surfaces)
                self.move = drag
                if let latest = press.point { self.follow(drag, point: latest, released: false) }
                if let release = press.release, self.move === drag {
                    self.follow(drag, point: release, released: true)
                }
            }
        }
        press.task = work
        Self.lookup.async(execute: work)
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
        if event.modifierFlags.contains(.control) {
            divider.hide()
            cancelMove()
            return
        }
        guard let point = event.cgEvent?.location else { return }
        if event.type == .leftMouseDown {
            interrupt()
            if options.tileDrag { observePress(at: point) }
            return
        }
        guard event.type == .leftMouseDragged || event.type == .leftMouseUp else { return }
        if let pending {
            if event.type == .leftMouseDragged {
                pending.point = point
            } else if pending.point == nil {
                cancelMove()
            } else {
                pending.release = point
            }
            return
        }
        guard let drag = move else { return }
        follow(drag, point: point, released: event.type == .leftMouseUp)
    }

    private func follow(_ drag: Move, point: CGPoint, released: Bool) {
        if released {
            if !drag.confirmed, drag.point != drag.press,
                drag.window.followsPointer(from: drag.start, down: drag.press, to: point)
            {
                confirm(drag, at: point)
            }
            if drag.confirmed { update(drag, point: point) }
            _ = finish(drag)
            return
        }
        drag.point = point
        if !drag.confirmed {
            guard let f = drag.window.frame, f.size == drag.start.size else { return cancelMove() }
            if hypot(f.minX - drag.start.minX, f.minY - drag.start.minY) <= 2 {
                guard hypot(point.x - drag.press.x, point.y - drag.press.y) > 2, retry == nil else { return }
                let item = DispatchWorkItem { [weak self, weak drag] in
                    guard let self, let drag, self.move === drag else { return }
                    self.retry = nil
                    guard !drag.confirmed, NSEvent.pressedMouseButtons & 1 != 0,
                        drag.window.followsPointer(from: drag.start, down: drag.press, to: drag.point)
                    else { return }
                    self.confirm(drag, at: drag.point)
                    self.update(drag, point: drag.point)
                }
                retry = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.028, execute: item)
                return
            }
            confirm(drag, at: point)
        }
        update(drag, point: point)
    }

    private func confirm(_ drag: Move, at p: CGPoint) {
        drag.confirmed = true
        if options.restoreOnDrag, let slot = placement.slot(drag.window, at: drag.start) {
            let rect = drag.start.restored(size: slot.original.size, press: drag.press, location: p, titleBar: true)
            drag.window.apply(rect)
        }
    }

    func beginControl(_ driver: AXFrameApplier) {
        interrupt()
        guard driver.target == .move, let window = Window(element: driver.window) else { return }
        let drag = Move(window, driver.initial, driver.press, controlled: true, options: options)
        drag.confirmed = true
        move = drag
        if options.controlSnap, options.restoreOnDrag, let slot = placement.slot(window, at: drag.start) {
            driver.unsnap(
                to: drag.start.restored(
                    size: slot.original.size, press: drag.press,
                    location: drag.press, titleBar: false))
        }
    }

    func control(at point: CGPoint, bypass: Bool) {
        guard let drag = move, drag.controlled else { return }
        drag.bypass = bypass
        update(drag, point: point)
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
                !self.options.excludes(driver.owner), AXIsProcessTrusted()
            else { return }
            if driver.target == .move && driver.window.frame?.size == driver.initial.size {
                let placed = driver.window.withImmediateFrameChanges {
                    driver.window.setPosition(driver.initial.origin)
                }
                #if DEBUG || ISLE_LAB
                    Trace.note("restore \(driver.initial.origin) AX=\(String(describing: placed?.origin))")
                #else
                    _ = placed
                #endif
            } else if let window = Window(element: driver.window) {
                window.apply(driver.initial)
            }
        }
    }

    func flags(_ flags: CGEventFlags) {
        if flags.contains(.maskControl) {
            if !divider.controlled { divider.hide() }
            if pending != nil || move?.controlled == false { cancelMove() }
        }
        if let drag = move, drag.controlled, drag.bypass != flags.contains(.maskAlternate) {
            control(at: drag.point, bypass: flags.contains(.maskAlternate))
        }
    }

    func choosePartner(reverse: Bool) -> Bool {
        guard let drag = move, drag.confirmed, drag.controlled, !drag.bypass, options.partnerTab,
            options.controlSnap, let tile = drag.hover.tile?.partner, !drag.hover.expanded,
            let screen = drag.screen, let source = drag.window.target
        else { return false }
        let visible = WindowTarget.visible().filter {
            $0.target != source && !options.excludes($0.target.pid) && $0.frame.width > 100 && $0.frame.height > 70
                && $0.target.owner?.activationPolicy == .regular
                && NSScreen.owning($0.frame)?.displayID == screen.displayID
        }.map(\.target)
        guard let target = drag.partners.step(visible: visible, recents: placement.recents(), reverse: reverse)
        else {
            partner.hide()
            return false
        }
        partner.show(
            target, in: tile.frame(flip(screen.visibleFrame), gap: options.spacing),
            cycle: drag.partners, options: options)
        return true
    }

    @discardableResult
    func toggleNearby() -> Bool {
        guard let drag = move, drag.controlled, drag.confirmed, !drag.bypass, options.controlSnap,
            options.island, options.quickIsland, let screen = NSScreen.at(drag.point)
        else { return false }
        if drag.quick == nil {
            if let source = drag.window.target, options.favoriteShelf, !settings.library.layouts.isEmpty {
                drag.favorites = settings.library.suggestions(
                    for: source, on: screen.displayID,
                    options: options, recents: placement.recents())
            }
            drag.quick = Island.near(drag.point, in: flip(screen.visibleFrame), favorites: drag.favorites.count)
        } else {
            drag.quick = nil
        }
        drag.hover = Hover()
        update(drag, point: drag.point)
        return true
    }

    private func update(_ drag: Move, point: CGPoint) {
        let old = drag.hover.tile
        let oldScreen = drag.screen?.displayID
        drag.point = point
        guard !drag.bypass, !drag.controlled || options.controlSnap, options.tileDrag,
            let screen = NSScreen.at(point)
        else {
            drag.hover = Hover()
            drag.screen = nil
            drag.quick = nil
            drag.exchange = nil
            drag.partners = PartnerCycle()
            partner.hide()
            hud.hide()
            return
        }
        if drag.screen?.displayID != screen.displayID {
            drag.hover = Hover()
            drag.quick = nil
            drag.screen = screen
        }
        if let quick = drag.quick, !quick.frame.insetBy(dx: -10, dy: -10).contains(point) {
            drag.quick = nil
            drag.hover = Hover()
        }
        let model = drag.quick ?? Island(screen: flip(screen.frame), notch: screen.safeAreaInsets.top > 0)
        drag.hover.update(
            point, model, edge: options.edge, picker: options.island,
            threshold: CGFloat(options.sensitivity.rawValue))
        drag.favorite = model.favorite(at: point).flatMap {
            drag.favorites.indices.contains($0) ? drag.favorites[$0] : nil
        }
        if old != drag.hover.tile || drag.hover.expanded || oldScreen != screen.displayID {
            drag.partners = PartnerCycle()
            partner.hide()
        }
        drag.exchange = nil
        if drag.hover.allowsSwap, let hit = drag.swap?.destination(at: point), !options.excludes(hit.target.pid) {
            drag.exchange = hit
        }
        hud.draw(
            drag.hover, model, area: flip(screen.visibleFrame), cursor: point, source: drag.swap?.source.target,
            swap: drag.exchange, favorites: drag.favorites, selected: drag.favorite)
    }

    @discardableResult
    private func finish(_ drag: Move, driver: AXFrameApplier? = nil) -> Bool {
        defer { cancelMove() }
        guard drag.confirmed, let screen = drag.screen, !drag.bypass,
            drag.hover.tile != nil || drag.exchange != nil || drag.favorite != nil
        else { return false }
        hud.hide(released: true)
        let ticket = placement.token
        let apply: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.placement.token == ticket, self.settings.running else { return }
            if let favorite = drag.favorite {
                self.placement.drop(favorite, source: drag.window, original: drag.start, on: screen.displayID)
            } else if let tile = drag.hover.tile {
                let area = flip(screen.visibleFrame)
                let dest = tile.frame(area, gap: self.options.spacing)
                if let candidate = drag.partners.current, let other = tile.partner {
                    self.placement.dropPair(
                        drag.window, from: drag.start, at: dest, partner: candidate,
                        slot: other.frame(area, gap: self.options.spacing), screen: screen)
                    return
                }
                let slots = drag.hover.remaining.map { $0.frame(area, gap: self.options.spacing) }
                let assist = self.options.companions && !slots.isEmpty
                let accepted = self.placement.place(
                    drag.window, at: dest, original: drag.start,
                    title: assist ? L10n.text("app.history.fill") : L10n.text("app.history.snap")
                ) { [weak self] ok in
                    guard let self, assist else { return }
                    guard ok else { return self.companion.close() }
                    self.companion.show(afterPlacingAt: dest) { [weak self] other, target, before, slot, done in
                        self?.placement.placeSelection(
                            other, target: target, original: before, at: slot, completion: done)
                    }
                }
                if accepted && assist {
                    self.companion.recents = self.placement.recents()
                    self.companion.prepare(slots, excluding: drag.window, screen: flip(screen.frame))
                }
            } else if let swap = drag.swap, let hit = drag.exchange {
                self.placement.exchange(drag.window, swap: swap, hit: hit, at: drag.point)
            }
        }
        if let driver { driver.endForPlacement(apply) } else { apply() }
        return true
    }
}
