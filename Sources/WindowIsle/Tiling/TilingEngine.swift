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
        private var surfaces: [WindowSwap.Surface]?

        // Bottom thirds skip smart fill. With swap off, defer this snapshot until the hint dwell.
        @MainActor
        func snapshot() -> [WindowSwap.Surface] {
            if let surfaces { return surfaces }
            let visible = WindowTarget.visible()
            surfaces = visible
            return visible
        }

        var neighbors: [CGRect]?
        var confirmed = false
        var screen: NSScreen?
        var shake = WindowShake()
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
        var swapTimer: Timer?
        var candidate: WindowSwap.Surface?
        var exchange: WindowSwap.Surface? { swapTimer == nil ? candidate : nil }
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
            surfaces = atPress ?? (options.swap ? WindowTarget.visible() : nil)
            swap =
                options.swap
                ? WindowSwap(window, frame: frame, down: press, gap: options.spacing, atPress: surfaces) : nil
        }
    }

    let placement: Placement
    let hud = HUD()
    let companion = Companion()
    private let partner = PartnerPreview()
    private var hintTimer: Timer?
    private var hintAnchor = CGPoint.zero
    private var hint: PartnerHint?
    let divider = Divider()
    private let settings: Settings
    private var options: Preferences { settings.options }
    private var move: Move?
    private var retry: DispatchWorkItem?
    private var releaseRecheck: Timer?
    var onControlSwapPreview: (() -> Void)?
    var moving: Bool { move?.confirmed == true }
    var hidesDragGrid: Bool { move?.hover.previewsEdge == true || move?.exchange != nil }
    var previewing: Bool { hidesDragGrid || move?.hover.expanded == true }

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
        divider.stopHint()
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
        hideHint()
        partner.hide()
        move?.swapTimer?.invalidate()
        move = nil
        retry?.cancel()
        retry = nil
        hud.hide()
    }

    private func observePress(at point: CGPoint) {
        // Freeze identity and stacking order at mouse down. AX delivery may
        // trail a fast title-bar drag by several compositor frames.
        let surfaces = WindowTarget.visible()
        if options.divider {
            // Native edge hits can fall just outside the window bounds.
            divider.prepareHint(surfaces.filter {
                $0.frame.insetBy(dx: -8, dy: -8).contains(point) && !options.excludes($0.target.pid)
            })
        }
        guard options.tileDrag, let front = surfaces.first(where: { $0.frame.contains(point) }),
            !options.excludes(front.target.pid)
        else { return }
        let press = Press()
        pending = press
        let began = CACurrentMediaTime()
        let work = DispatchWorkItem { @Sendable [weak self, weak press] in
            // The AX element is only read on this queue until delivery to main.
            let atPoint = Window(point, in: front.target.pid)
            nonisolated(unsafe) let hit: Window?
            if let atPoint, atPoint.pid == front.target.pid,
                atPoint.target.map({ $0 == front.target }) ?? true
            {
                hit = atPoint
            } else if atPoint == nil || front.target.currentFrame?.contains(point) == false {
                // A missed AX hit can precede the first movement. Only resolve
                // the captured owner and window number, never a new hit.
                if SystemWindow.supportsNumbers {
                    hit = front.target.axElement().flatMap { Window(element: $0) }
                } else {
                    hit = front.target.resolve(at: front.frame)
                }
            } else {
                hit = nil
            }
            let accepted = hit?.frame?.size == front.frame.size
                || (hit?.target == front.target && front.target.currentFrame?.size == front.frame.size)
            DispatchQueue.main.async { [weak self, weak press] in
                guard let self, let press, self.pending === press else { return }
                self.pending = nil
                guard self.settings.running, self.options.tileDrag, !self.settings.secure,
                    press.release == nil || CACurrentMediaTime() - began < 0.18,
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
            if options.tileDrag || options.divider { observePress(at: point) }
            return
        }
        guard event.type == .leftMouseDragged || event.type == .leftMouseUp else { return }
        if event.type == .leftMouseDragged { divider.startHint() } else { divider.stopHint() }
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
        follow(drag, point: point, released: event.type == .leftMouseUp, sampleTime: event.timestamp)
    }

    private func follow(_ drag: Move, point: CGPoint, released: Bool, sampleTime: TimeInterval? = nil) {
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
            let frame = drag.window.frame
            if let frame, frame.size != drag.start.size {
                guard drag.window.target?.currentFrame?.size == drag.start.size else { return cancelMove() }
            }
            if let frame, frame.size == drag.start.size,
                hypot(frame.minX - drag.start.minX, frame.minY - drag.start.minY) > 2
            {
                confirm(drag, at: point)
            } else {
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
        }
        update(drag, point: point, sampleTime: sampleTime)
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

    func control(at point: CGPoint, bypass: Bool, sampleTime: TimeInterval? = nil) {
        guard let drag = move, drag.controlled else { return }
        drag.bypass = bypass
        update(drag, point: point, sampleTime: sampleTime)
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
        if !flags.contains(.maskControl) || flags.contains(.maskCommand) { hideHint() }
        if flags.contains(.maskControl) {
            if !divider.controlled { divider.hideInteractive() }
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
        hideHint()
        let visible = WindowTarget.visible().filter {
            canPair($0, with: source, on: screen)
        }.map(\.target)
        guard let target = drag.partners.step(visible: visible, recents: placement.recents(), reverse: reverse)
        else {
            partner.hide()
            return false
        }
        settings.finishPartnerHint()
        if drag.hover.fitted != nil {
            drag.hover.fitted = nil
            update(drag, point: drag.point)
        }
        partner.show(
            target, in: tile.frame(flip(screen.visibleFrame), gap: options.spacing),
            cycle: drag.partners, options: options)
        return true
    }

    private func canPair(_ surface: WindowSwap.Surface, with source: WindowTarget, on screen: NSScreen) -> Bool {
        surface.target != source && !options.excludes(surface.target.pid)
            && surface.frame.width > 100 && surface.frame.height > 70
            && surface.target.owner?.activationPolicy == .regular
            && NSScreen.owning(surface.frame)?.displayID == screen.displayID
    }

    private func hideHint() {
        hintTimer?.invalidate()
        hintTimer = nil
        hint?.removeFromSuperview()
        hint = nil
    }

    private func trackHint(_ drag: Move, on screen: NSScreen) {
        guard !settings.partnerHintDone, drag.controlled, drag.confirmed, drag.hover.previewsEdge,
            drag.hover.tile?.partner != nil, drag.partners.current == nil, options.partnerTab,
            options.canSnapFromCenter
        else { return }
        let point = drag.point
        if hintTimer != nil && hypot(point.x - hintAnchor.x, point.y - hintAnchor.y) <= 8 { return }
        hideHint()
        hintAnchor = point
        // After the dwell, watch only cached focus history until release or a window switch.
        hintTimer = MainLoop.timer(0.08, repeats: true) { [weak self, weak drag] timer in
            guard let self, let drag, self.move === drag, hintTimer === timer else { return timer.invalidate() }
            guard settings.running, settings.keysReady, !settings.secure, options.canSnapFromCenter,
                options.partnerTab, NSEvent.pressedMouseButtons & 1 != 0,
                NSEvent.modifierFlags.intersection([.control, .option, .command]) == .control,
                let source = drag.window.target,
                placement.recents().first == source
            else { return hideHint() }
            guard hint == nil else { return }
            guard !settings.partnerHintDone, let view = hud.preview.contentView, hud.preview.isVisible,
                view.bounds.width >= 190, view.bounds.height >= 100,
                drag.snapshot().contains(where: { canPair($0, with: source, on: screen) })
            else { return hideHint() }
            let badge = PartnerHint(width: view.bounds.width - 24)
            badge.setFrameOrigin(CGPoint(x: floor(view.bounds.midX - badge.frame.width / 2),
                                         y: floor(view.bounds.midY - badge.frame.height / 2)))
            view.addSubview(badge)
            hint = badge
            settings.finishPartnerHint()
        }
        hintTimer?.fireDate = Date(timeIntervalSinceNow: 0.55)
    }

    private func openNearby(_ drag: Move, on screen: NSScreen) {
        let anchor = CGPoint(x: drag.shake.centerX ?? drag.point.x, y: drag.point.y)
        drag.shake.reset()
        drag.hover = Hover()
        if let source = drag.window.target, options.favoriteShelf, !settings.library.layouts.isEmpty {
            drag.favorites = settings.library.suggestions(
                for: source, on: screen.displayID,
                options: options, recents: placement.recents())
        }
        drag.quick = Island.near(anchor, in: flip(screen.visibleFrame), favorites: drag.favorites.count)
    }

    private func update(_ drag: Move, point: CGPoint, sampleTime: TimeInterval? = nil) {
        let old = drag.hover.tile
        let oldScreen = drag.screen?.displayID
        drag.point = point
        guard !drag.bypass, !drag.controlled || options.controlSnap, options.tileDrag,
            let screen = NSScreen.at(point)
        else {
            drag.hover = Hover()
            drag.screen = nil
            drag.shake.reset()
            drag.quick = nil
            trackSwap(nil, for: drag)
            hideHint()
            drag.partners = PartnerCycle()
            partner.hide()
            hud.hide()
            return
        }
        if drag.screen?.displayID != screen.displayID {
            drag.hover = Hover()
            drag.quick = nil
            drag.screen = screen
            drag.shake.reset()
        }
        if options.quickIsland, drag.quick == nil, let sampleTime, drag.confirmed,
            drag.shake.observe(point, at: sampleTime, screenWidth: screen.frame.width)
        {
            openNearby(drag, on: screen)
        }
        let threshold = CGFloat(options.sensitivity.rawValue)
        let bounds = flip(screen.frame)
        if let quick = drag.quick,
            !quick.retains(point) || (options.edge && !bounds.insetBy(dx: threshold, dy: threshold).contains(point))
        {
            drag.quick = nil
            drag.hover = Hover()
        }
        let model = drag.quick ?? Island(screen: bounds)
        drag.hover.update(point, model, edge: options.edge, threshold: threshold)
        drag.favorite = model.favorite(at: point).flatMap {
            drag.favorites.indices.contains($0) ? drag.favorites[$0] : nil
        }
        if old != drag.hover.tile || drag.hover.expanded || oldScreen != screen.displayID {
            hideHint()
            drag.partners = PartnerCycle()
            partner.hide()
        }
        if drag.hover.previewsEdge, let tile = drag.hover.tile, drag.partners.current == nil,
            Tile.halves.contains(tile) || Tile.quarters.contains(tile) || tile == .top || tile == .bottom
        {
            if drag.neighbors == nil {
                drag.neighbors = exposedNeighbors(for: drag)
            }
            drag.hover.fitted = tile.smartFill(
                in: flip(screen.visibleFrame), gap: options.spacing, neighbors: drag.neighbors ?? [])
        }
        let hit = options.swap && drag.hover.allowsSwap && drag.quick == nil
            ? drag.swap?.destination(at: point) : nil
        trackSwap(hit.flatMap { options.excludes($0.target.pid) ? nil : $0 }, for: drag)
        hud.draw(
            drag.hover, model, area: flip(screen.visibleFrame), cursor: point, source: drag.swap?.source,
            swap: drag.exchange, favorites: drag.favorites, selected: drag.favorite)
        trackHint(drag, on: screen)
    }

    private func exposedNeighbors(for drag: Move) -> [CGRect] {
        guard let source = drag.window.target ?? drag.swap?.source.target else { return [] }
        let others = drag.snapshot().filter { $0.target != source }
        // WindowServer lists front to back. Even excluded apps obscure other windows.
        return others.indices.compactMap { i in
            let item = others[i]
            guard !others[..<i].contains(where: { $0.frame.intersects(item.frame) }),
                !options.excludes(item.target.pid)
            else { return nil }
            return item.frame
        }
    }

    private func trackSwap(_ hit: WindowSwap.Surface?, for drag: Move) {
        guard hit?.target != drag.candidate?.target else { return }
        drag.swapTimer?.invalidate()
        drag.swapTimer = nil
        drag.candidate = hit
        guard hit != nil else { return }
        drag.swapTimer = MainLoop.timer(0.3) { [weak self, weak drag] timer in
            guard let self, let drag, self.move === drag, drag.swapTimer === timer else { return }
            drag.swapTimer = nil
            self.update(drag, point: drag.point)
            if drag.controlled, drag.exchange != nil { self.onControlSwapPreview?() }
        }
    }

    @discardableResult
    private func finish(_ drag: Move, driver: AXFrameApplier? = nil) -> Bool {
        defer { cancelMove() }
        guard drag.confirmed, let screen = drag.screen, !drag.bypass,
            drag.hover.tile != nil || drag.favorite != nil || (drag.exchange != nil && hud.preview.alphaValue > 0)
        else { return false }
        hud.hide(released: true)
        let ticket = placement.token
        let apply: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.placement.token == ticket, self.settings.running else { return }
            if let favorite = drag.favorite {
                self.placement.drop(favorite, source: drag.window, original: drag.start, on: screen.displayID)
            } else if let tile = drag.hover.tile {
                let area = flip(screen.visibleFrame)
                let dest = drag.hover.fitted ?? tile.frame(area, gap: self.options.spacing)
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
                    title: assist ? L10n.text("app.history.fill") : L10n.text("app.history.snap"),
                    tileDrag: true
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
