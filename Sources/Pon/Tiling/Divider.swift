import AppKit
import PonLayout

// Capture the gap alongside the grip, leaving the approach zone click-through.
private final class Grip: NSView {
    weak var divider: Divider?
    var vertical = true { didSet { if vertical != oldValue { needsDisplay = true } } }
    private let hitArea = CALayer()
    var hitFrame: CGRect? { didSet { if hitFrame != oldValue { needsDisplay = true } } }
    func clip(to split: VisibleSplit) {
        layer?.mask = split.staggeredMask.map { path in
            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.path = path
            return mask
        }
    }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // Fully transparent pixels in a borderless panel let clicks through.
        hitArea.backgroundColor = NSColor.black.withAlphaComponent(1.0 / 255).cgColor
        layer?.addSublayer(hitArea)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    private static let cursorSeed = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSCurrentCursorSeed")
        .map { unsafeBitCast($0, to: (@convention(c) () -> UInt32).self) }
    private var cursor = GripCursor()

    var cursorUnchanged: Bool {
        cursor.matches(Self.cursorSeed?())
    }

    func releaseCursor(restore: Bool = true) {
        guard restore else {
            cursor = GripCursor()
            return
        }
        cursor.release(
            read: { Self.cursorSeed?() }, current: { NSCursor.current === self.resizeCursor },
            restore: { NSCursor.arrow.set() })
    }

    func ensureCursor(recheck: Bool = false) {
        cursor.ensure(
            vertical: vertical, now: CACurrentMediaTime(), recheck: recheck, read: { Self.cursorSeed?() },
            current: { NSCursor.current === self.resizeCursor }, install: { self.resizeCursor.set() })
    }

    private var resizeCursor: NSCursor {
        if #available(macOS 15, *) { return vertical ? .columnResize : .rowResize }
        return vertical ? .resizeLeftRight : .resizeUpDown
    }
    override func resetCursorRects() {
        // During hover cursorUpdate checks the active gap.
        if pressed { addCursorRect(bounds, cursor: resizeCursor) }
    }
    override func cursorUpdate(with event: NSEvent) {
        if divider?.renewHoverCursor() != true { super.cursorUpdate(with: event) }
    }
    override func mouseEntered(with event: NSEvent) {
        divider?.followPointer(entering: true)
    }
    override func mouseExited(with event: NSEvent) {
        divider?.leaveHover()
    }
    override func mouseMoved(with event: NSEvent) {
        divider?.followPointer()
    }
    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Leave a barely nontransparent tracking surface during the drag so
        // the app underneath won't reset the cursor. Only the small bar moves.
        layer?.backgroundColor = pressed ? NSColor.black.withAlphaComponent(1.0 / 255).cgColor : nil
        hitArea.isHidden = pressed || hitFrame == nil
        if let hitFrame { hitArea.frame = hitFrame }
    }

    // Use the event's original screen coordinates. NSEvent.mouseLocation may
    // already be in a different window by the time AppKit dispatches mouseUp.
    private func position(_ event: NSEvent) -> CGPoint {
        if let point = event.cgEvent?.location { return point }
        let local = event.locationInWindow
        let point = event.window?.convertPoint(toScreen: local) ?? local
        return CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }
    override func mouseDown(with event: NSEvent) { divider?.begin(at: position(event)) }
    override func mouseDragged(with event: NSEvent) { divider?.resize(at: position(event)) }
    override func mouseUp(with event: NSEvent) { divider?.end(at: position(event)) }
}

// WindowServer can briefly return a prior frame or omit one peer.
enum LinkedPresentation: Equatable {
    case missing, moving, aligned

    func confirmed(after previous: Self?) -> Bool {
        self != .moving && previous == self
    }
}

@MainActor
final class Divider {
    private let interactive = LiveGrip()
    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
    var gripPanel: NSPanel { panel }
    private let grip = Grip()
    private var visible: VisibleSplit?
    private var drag: LinkedResize?
    private var pendingHover: LinkedResize?
    private var guide: SeamGuide?
    private var retiring: SeamGuide?
    private var handleDrag: LinkedHandleDrag?
    private var timer: Timer?
    private var nextProbe: CFTimeInterval = 0
    private var hoverHandle: CGRect?
    private var cursorSession: Timer? { willSet { cursorSession?.invalidate() } }
    private var footprint: GripFootprint?
    private let placement: Placement
    private var options: Preferences { placement.settings.options }
    private(set) lazy var hints = DividerHints(placement: placement) { [weak self] in
        (self?.drag != nil, self?.visible)
    }
    var trackingChanged: (() -> Void)?
    private(set) var tracking = false {
        didSet { if oldValue != tracking { trackingChanged?() } }
    }
    var began: (() -> Void)?

    init(placement: Placement) {
        self.placement = placement
        grip.divider = self
        panel.ignoresMouseEvents = true
        interactive.hoverInkChanged = { [weak self] ink in
            guard let self, let split = self.visible, self.drag == nil else { return }
            self.footprint = ink?.spanning(split.region.union(split.widerRegion), vertical: split.seam.vertical)
            self.grip.hitFrame = self.footprint?.local(to: flip(self.panel.frame))
            self.syncGrip(at: MainLoop.pointer)
        }
        panel.contentView = grip
        panel.acceptsMouseMovedEvents = true
        grip.addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                owner: grip, userInfo: nil))
        // AppKit does not support cursorUpdate on an activeAlways area.
        // Background hovers still use the mouse-enter and seed checks.
        grip.addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.activeInActiveApp, .inVisibleRect, .cursorUpdate],
                owner: grip, userInfo: nil))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
    }
    func moved() {
        guard drag == nil, pendingHover == nil else { return }
        if visible != nil { return follow(MainLoop.pointer) }
        if timer == nil {
            tracking = true
            // Probe immediately after idle, throttle only repeated misses while moving.
            let delay = max(0, nextProbe - CACurrentMediaTime())
            timer = MainLoop.timer(delay) { [weak self] _ in
                guard let self else { return }
                self.nextProbe = CACurrentMediaTime() + 1.0 / 30
                self.update()
            }
        }
        // A landing only brings the scheduled probe forward. Recheck the
        // current stack outside the event tap before making any ink clickable.
        if let timer, timer.fireDate.timeIntervalSinceNow > 0, hints.shouldProbe(at: MainLoop.pointer) {
            timer.fireDate = .distantPast
        }
    }

    // Resolve a press on the native edge against its adjacent opening, while
    // keeping the actual mouse-down position for the drag delta.
    private func probe(_ point: CGPoint) -> CGPoint {
        guard let split = visible, footprint?.contains(point) == true, !split.contains(point) else { return point }
        if split.targets.count == 3 {
            guard !split.widerCovers.contains(where: { $0.contains(point) }),
                split.paddedOpening(split.region).contains(point)
                    || (!split.widerRegion.isNull && split.paddedOpening(split.widerRegion).contains(point))
            else { return point }
        }
        return split.seam.vertical
            ? CGPoint(x: split.region.midX, y: point.y)
            : CGPoint(x: point.x, y: split.region.midY)
    }

    fileprivate func leaveHover() {
        guard drag == nil, let split = visible else { return }
        let point = MainLoop.pointer
        guard split.revealsGrip(at: point), split.hoverHandle(at: point) != nil else { return hideInteractive() }
        syncGrip(at: point)
    }

    private func syncGrip(at point: CGPoint, recheck: Bool = false) {
        guard drag == nil, let split = visible else { return }
        let onBar =
            footprint?.canStart(at: point, buttonsDown: NSEvent.pressedMouseButtons != 0) == true
            && split.hoverFrame.contains(point) && split.contains(probe(point))
        // Arm a straight seam before crossing it. The panel is already clipped
        // to the hit width. Staggered openings still need the exact pointer.
        let center =
            split.seam.vertical
            ? CGPoint(x: split.region.midX, y: point.y)
            : CGPoint(x: point.x, y: split.region.midY)
        let armed =
            onBar
            || (split.targets.count == 2 && split.hoverFrame.contains(center)
                && footprint?.canStart(at: center, buttonsDown: NSEvent.pressedMouseButtons != 0) == true)
        if panel.ignoresMouseEvents == armed { panel.ignoresMouseEvents = !armed }
        if onBar {
            guard panel.isVisible else { return }
            grip.ensureCursor(recheck: recheck || cursorSession == nil)
            if cursorSession == nil { trackHoverCursor() }
        } else {
            cursorSession = nil
            grip.releaseCursor()
        }
    }

    @discardableResult
    fileprivate func renewHoverCursor() -> Bool {
        guard options.divider, drag == nil, pendingHover == nil, panel.isVisible,
            let split = visible, NSEvent.pressedMouseButtons == 0
        else { return false }
        let point = MainLoop.pointer
        guard !panel.ignoresMouseEvents, footprint?.contains(point) == true,
            split.contains(probe(point)), split.hoverHandle(at: point) != nil
        else { return false }
        grip.ensureCursor(recheck: true)
        return true
    }

    // Queued tracking events can straddle both edges of the bar.
    // Only clicks and drags need historical event coordinates.
    fileprivate func followPointer(entering: Bool = false) {
        follow(MainLoop.pointer, entering: entering)
    }

    private func follow(_ point: CGPoint, entering: Bool = false) {
        guard drag == nil, let split = visible else { return }
        guard NSEvent.pressedMouseButtons == 0, split.revealsGrip(at: point),
            let handle = split.hoverHandle(at: point)
        else {
            return hideInteractive()
        }
        showHover(handle, in: split)
        syncGrip(at: point, recheck: entering)
    }

    private func showHover(_ handle: CGRect, in split: VisibleSplit) {
        hints.yieldToHandle(split)
        guard hoverHandle != handle else { return }
        hoverHandle = handle
        let center =
            split.seam.vertical
            ? CGPoint(x: split.region.midX, y: handle.midY)
            : CGPoint(x: handle.midX, y: split.region.midY)
        interactive.show(
            .hover, vertical: split.seam.vertical, frame: split.panelFrame, at: center, animated: options.motion)
    }

    private func update(resuming expected: VisibleSplit? = nil) {
        timer = nil
        guard drag == nil else { return }
        let point = MainLoop.pointer
        guard options.divider, SystemWindow.presentationDelay == 0, NSEvent.pressedMouseButtons == 0,
            !options.matchesDrag(CGEventFlags(rawValue: UInt64(NSEvent.modifierFlags.rawValue))),
            let split = VisibleSplit.at(probe(point), options: options),
            expected == nil || split == expected,
            let handle = split.hoverHandle(at: point)
        else {
            hideInteractive()
            return
        }
        let entering = !panel.isVisible
        let transition = visible != split || grip.pressed || entering || expected != nil
        if expected != nil { hoverHandle = nil }
        if visible != split || grip.pressed {
            if visible == nil { setBackgroundCursor(true) }
            cursorSession = nil
            visible = split
            hoverHandle = nil
            grip.vertical = split.seam.vertical
            panel.setFrame(flip(split.hoverFrame), display: false)
            grip.clip(to: split)
            grip.pressed = false
            panel.invalidateCursorRects(for: grip)
        }
        showHover(handle, in: split)
        if !panel.isVisible { panel.orderFrontRegardless() }
        syncGrip(at: point, recheck: transition)
        tracking = false  // passive mouse moves keep following across click-through space
        timer = MainLoop.timer(0.14, repeats: false) { [weak self] _ in
            self?.update()
        }
    }

    // WindowServer can restore the arrow after the initial entry or a later
    // move across the native resize edge. Only renew a changed cursor.
    private func trackHoverCursor() {
        cursorSession = MainLoop.timer(1.0 / 120, repeats: true) { [weak self] timer in
            guard let self, self.cursorSession === timer else { return timer.invalidate() }
            if !self.grip.cursorUnchanged && !self.renewHoverCursor() { self.cursorSession = nil }
        }
    }

    func hide() {
        hints.cancelLanding()
        hints.stop()
        hideInteractive()
    }

    private func stopRetiring() {
        retiring?.hide()
        retiring = nil
    }

    private func retire(_ previous: SeamGuide?) {
        stopRetiring()
        guard let previous else { return }
        guard options.motion else { return previous.hide() }
        retiring = previous
        previous.fadeOut()
    }

    func hideInteractive() {
        cursorSession = nil
        stopRetiring()
        pendingHover?.cancelPending()
        guide?.hide()
        guide = nil
        handleDrag = nil
        pendingHover = nil
        interactive.hide(animated: options.motion)
        timer?.invalidate()
        timer = nil
        if panel.isVisible { panel.orderOut(nil) }
        grip.releaseCursor(restore: drag == nil)
        if visible != nil { setBackgroundCursor(false) }
        grip.pressed = false
        panel.ignoresMouseEvents = true
        footprint = nil
        grip.hitFrame = nil
        hoverHandle = nil
        visible = nil
        drag = nil
        tracking = false
    }
    fileprivate func begin(at p: CGPoint) {
        // A fade tick can see the button down before AppKit delivers
        // mouseDown. Click-through governs future hits, not this delivered
        // press. Recheck the exposed opening at the delivered event location.
        guard drag == nil, let v = visible, footprint?.contains(p) == true,
            v.hoverFrame.contains(p), v.contains(probe(p)), let handle = hoverHandle
        else { return }
        cursorSession = nil
        stopRetiring()
        // AppKit delivered the press in the grip band. A change elsewhere
        // along the seam must not invalidate these same windows.
        guard options.divider, !v.targets.contains(where: { options.excludes($0) }),
            !options.matchesDrag(CGEventFlags(rawValue: UInt64(NSEvent.modifierFlags.rawValue))),
            AXIsProcessTrusted()
        else { return hide() }
        let windows = WindowTarget.visible(including: SettingsWindow.visibleTarget)
        let pressed = LinkedParticipants(v, in: windows)
        guard pressed.recheck(windows, resolved: v.targets) else { return hide() }
        let seam = v.seam
        timer?.invalidate()
        timer = nil
        panel.ignoresMouseEvents = false
        guide?.hide()
        guide = nil
        handleDrag = LinkedHandleDrag(start: seam, press: p)
        began?()
        let session = LinkedResize(
            seam: seam, pressed: pressed,
            record: placement.linkedRecorder())
        drag = session
        tracking = true
        // Keep the existing hover hit region for a click. AppKit continues
        // delivering drags to the pressed view even outside its bounds.
        if grip.pressed {
            grip.pressed = false
            panel.setFrame(flip(v.hoverFrame), display: false)
        }
        let center =
            seam.vertical
            ? CGPoint(x: v.region.midX, y: handle.midY)
            : CGPoint(x: handle.midX, y: v.region.midY)
        interactive.show(
            .pressed, vertical: seam.vertical, frame: v.panelFrame, at: center, animated: options.motion)
        grip.ensureCursor(recheck: true)
        // A lost mouse-up must not leave the larger tracking surface on screen.
        timer = MainLoop.timer(0.14, repeats: true) { [weak self, weak session] timer in
            guard let self, self.timer === timer, let session, self.drag === session else { return }
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return self.grip.ensureCursor() }
            // The button state may change before AppKit delivers mouseUp.
            // Only cancel if the same press is still awaiting release.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self, weak session] in
                guard let self, let session, self.drag === session,
                    NSEvent.pressedMouseButtons & 1 == 0,
                    !CGEventSource.buttonState(.hidSystemState, button: .left)
                else { return }
                self.hide()
            }
        }
    }
    private func drawGrip(_ seam: SplitSeam) {
        let frame = flip(panel.frame)
        let center =
            seam.vertical
            ? CGPoint(x: seam.strip.midX, y: frame.midY)
            : CGPoint(x: frame.midX, y: seam.strip.midY)
        interactive.show(.pressed, vertical: seam.vertical, frame: frame, at: center, animated: options.motion)
    }
    fileprivate func resize(at point: CGPoint) {
        guard drag != nil, let seam = handleDrag?.move(to: point) else { return }
        grip.ensureCursor()
        guard let visible else { return }
        let first = guide == nil
        if first {
            guard let handle = hoverHandle else { return }
            grip.layer?.mask = nil
            grip.pressed = true
            panel.setFrame(flip(visible.seam.dragTrack(for: handle)), display: false)
            guide = SeamGuide(split: visible, animated: options.motion)
        }
        guide?.show(seam)
        drawGrip(seam)
        if first && !options.motion { guide?.prepareHandoff(grip: panel) }
    }
    func cancelHandleDrag() -> Bool {
        guard handleDrag != nil else { return false }
        let previous = guide
        guide = nil
        hideInteractive()
        retire(previous)
        return true
    }

    fileprivate func end(at point: CGPoint) {
        guard let drag else { return }
        guard handleDrag?.moved == true, let split = visible,
            let seam = handleDrag?.move(to: point), seam != split.seam
        else {
            // A click or a drag back to the starting seam has no AX work.
            // Revalidate while we still own the panel and its cursor.
            let previous = guide
            guide = nil
            timer?.invalidate()
            timer = nil
            self.drag = nil
            handleDrag = nil
            if let visible { update(resuming: visible) } else { hideInteractive() }
            retire(previous)
            return
        }
        let held = guide
        held?.show(seam)
        held?.presentHandoff(grip: panel)
        guide = nil
        // Only the release reaches AX. Keep the original limit checks,
        // rollback and grouped undo for the actual accepted frames.
        drag.commit(seam, motion: options.motion)
        hideInteractive()
        pendingHover = drag
        guide = held
        if held != nil {
            let timeout = 0.5 + (options.motion ? SystemWindow.presentationDuration : 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak drag] in
                guard let self, let drag, self.pendingHover === drag else { return }
                drag.cancelPending()
                self.resumeHover()
            }
        }
        drag.afterLanding { [weak self, weak drag] targets, accepted in
            guard let self, let drag, self.pendingHover === drag else { return }
            guard let guide = self.guide, let accepted else { return self.resumeHover() }
            // A new app minimum can only be learned during the real write.
            if accepted != seam { guide.show(accepted) }
            let delay = SystemWindow.presentationDelay
            if delay > 0 { guide.hide() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak drag] in
                guard let drag else { return }
                self?.waitForPresentation(drag, targets: targets, frames: accepted.frames)
            }
        }
    }

    private func waitForPresentation(
        _ drag: LinkedResize, targets: [WindowTarget], frames: [CGRect],
        previous: LinkedPresentation? = nil
    ) {
        guard pendingHover === drag else { return }
        let live = WindowStack.visibleFrames(Set(targets), local: SettingsWindow.visibleTarget)
        let sample: LinkedPresentation
        if live.count != targets.count {
            sample = .missing
        } else {
            sample = zip(targets, frames).allSatisfy { live[$0] == $1 } ? .aligned : .moving
        }
        if sample.confirmed(after: previous) {
            return resumeHover(presented: sample == .aligned)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self, weak drag] in
            guard let self, let drag, self.pendingHover === drag else { return }
            self.waitForPresentation(drag, targets: targets, frames: frames, previous: sample)
        }
    }

    private func resumeHover(presented: Bool = false) {
        let previous = guide
        guide = nil
        pendingHover = nil
        if !presented { previous?.hide() }
        if drag == nil, timer == nil { update() }
        if presented { retire(previous) }
    }
}
