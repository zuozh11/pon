import Cocoa
import os

// The system can replace a background panel's cursor without changing
// NSCursor.current in Pull. Check the cursor seed, never the cursor image.
struct GripCursor {
    private var vertical: Bool?
    private var seed: UInt32?
    private var nextCheck: TimeInterval = 0

    mutating func release(read: () -> UInt32?, current: () -> Bool, restore: () -> Void) {
        defer { self = GripCursor() }
        guard vertical != nil else { return }
        if let seed, let live = read() {
            if seed == live { restore() }
        } else if current() { restore() }
    }

    mutating func ensure(
        vertical: Bool, now: TimeInterval, recheck: Bool = false,
        read: () -> UInt32?, current: () -> Bool, install: () -> Void
    ) {
        if self.vertical == vertical {
            guard recheck || now >= nextCheck else { return }
            nextCheck = now + 1.0 / 120
            if let seed, let live = read() {
                if seed == live { return }
            } else if current() { return }
        }
        install()
        self.vertical = vertical
        seed = read()
        nextCheck = now + 1.0 / 120
    }
}

// Hovering a seam and grabbing the rendered capsule are different actions.
struct GripFootprint: Equatable {
    let frame: CGRect

    func canStart(at point: CGPoint, buttonsDown: Bool) -> Bool {
        !buttonsDown && contains(point)
    }

    func contains(_ p: CGPoint) -> Bool {
        guard frame.contains(p) else { return false }
        let r = min(frame.width, frame.height) / 2
        let dx = max(0, frame.minX + r - p.x, p.x - (frame.maxX - r))
        let dy = max(0, frame.minY + r - p.y, p.y - (frame.maxY - r))
        return dx * dx + dy * dy <= r * r
    }

    func local(to canvas: CGRect) -> CGRect {
        CGRect(x: frame.minX - canvas.minX, y: canvas.maxY - frame.maxY,
               width: frame.width, height: frame.height)
    }
}

// Only the visible ink gets a hit layer. Blank pixels must pass mouseDown
// to the underlying application before AppKit chooses the event recipient.
private final class Grip: NSView {
    weak var divider: Divider?
    var vertical = true { didSet { if vertical != oldValue { needsDisplay = true } } }
    private let hitArea = CALayer()
    var ink: CGRect? { didSet { if ink != oldValue { needsDisplay = true } } }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // Fully transparent pixels in a borderless panel let clicks through.
        hitArea.backgroundColor = NSColor.black.withAlphaComponent(1.0 / 255).cgColor
        hitArea.cornerRadius = 2.5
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

    func releaseCursor(restore: Bool = true) {
        guard restore else { cursor = GripCursor(); return }
        cursor.release(read: { Self.cursorSeed?() }, current: { NSCursor.current === self.resizeCursor },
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
        // During hover cursorUpdate checks the actual rounded shape.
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
        hitArea.isHidden = pressed || ink == nil
        if let ink { hitArea.frame = ink }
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

// Independent from the interactive panel so previewing cannot change the
// cursor, steal a native edge press or start a linked resize.
@MainActor
private final class LiveGrip {
    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    enum State: CGFloat {
        case hidden = 40, preview = 50, hover = 54, pressed = 62
    }

    private static let normalColor = NSColor(white: 241.0 / 255, alpha: 1).cgColor
    private static let pressedColor = NSColor(white: 250.0 / 255, alpha: 1).cgColor
    private let bar = CALayer()
    private var state = State.hidden
    var hoverInkChanged: ((GripFootprint?) -> Void)?
    private var transition: Timer?
    private lazy var burstCanvas = PonCanvas()
    private var burst: PonCanvas?
    private var landing: Timer?
    private var destination = CGPoint.zero
    private var group: SeamArrival.Pair?
    var celebrating: Bool { burst != nil }
    private var length = State.hidden.rawValue
    private var vertical = true
    private var center = CGPoint.zero

    init() {
        let view = NSView()
        view.wantsLayer = true
        bar.cornerRadius = 2.5
        bar.borderWidth = 0.5
        bar.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
        bar.shadowColor = NSColor.black.cgColor
        bar.shadowOpacity = 0.24
        bar.shadowRadius = 4
        bar.shadowOffset = .zero
        view.layer?.addSublayer(bar)
        panel.contentView = view
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        panel.alphaValue = 0
    }

    func display(_ split: VisibleSplit?, animated: Bool, pressed: Bool = false) {
        guard let split else { return hide(animated: animated) }
        if burst?.smokeOnly == true { hide(animated: false) }
        let next = SeamArrival.Pair(split)
        destination = split.hintCenter
        let regroup = group.map {
            $0.targets.count != next.targets.count && SeamArrival.continuous($0, next)
        } ?? false
        group = next
        if animated, !pressed, regroup {
            let origin = flip(panel.frame).center
            landing?.invalidate()
            landing = nil
            if hypot(destination.x - origin.x, destination.y - origin.y) > 2 {
                let began = CACurrentMediaTime()
                // Move the existing burst/grip, never cross-fade two bars.
                landing = MainLoop.timer(1.0 / 60, repeats: true) { [weak self] timer in
                    guard let self, self.landing === timer else { return timer.invalidate() }
                    let t = min(1, (CACurrentMediaTime() - began) / 0.16)
                    let k = t * t * (3 - 2 * t)
                    let p = CGPoint(x: origin.x + (self.destination.x - origin.x) * k,
                                    y: origin.y + (self.destination.y - origin.y) * k)
                    self.panel.setFrameOrigin(flip(CGRect(x: p.x - 130, y: p.y - 130, width: 260, height: 260)).origin)
                    if t >= 1 {
                        timer.invalidate()
                        self.landing = nil
                    }
                }
                return place(origin, vertical: split.seam.vertical, pressed: pressed, animated: animated)
            }
        }
        if landing == nil { place(destination, vertical: split.seam.vertical, pressed: pressed, animated: animated) }
    }

    private func place(_ center: CGPoint, vertical: Bool, pressed: Bool, animated: Bool) {
        let frame = CGRect(x: center.x - 130, y: center.y - 130, width: 260, height: 260)
        show(pressed ? .pressed : .preview, vertical: vertical, frame: frame, at: center, animated: animated)
    }

    func show(_ next: State, vertical: Bool, frame: CGRect, at point: CGPoint, animated: Bool) {
        self.vertical = vertical
        center = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
        let screenFrame = flip(frame)
        if panel.frame.size != screenFrame.size {
            panel.setFrame(screenFrame, display: false)
        } else if panel.frame.origin != screenFrame.origin {
            panel.setFrameOrigin(screenFrame.origin)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        animate(to: next, animated: animated)
        draw()
    }

    func celebrate(_ split: VisibleSplit, tint: NSColor, from local: VisibleSplit) {
        hide(animated: false)
        display(local, animated: false)
        if local.targets != split.targets {
            display(split, animated: true)
        }
        guard let parent = panel.contentView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.isHidden = true
        let canvas = burstCanvas
        canvas.frame = parent.bounds
        parent.addSubview(canvas)
        burst = canvas
        canvas.smokeOnly = false
        canvas.display(0, vertical: vertical, tint: tint)
        canvas.displayIfNeeded()
        CATransaction.commit()
        let start = CACurrentMediaTime()
        transition = MainLoop.timer(1.0 / 60, repeats: true) { [weak self] timer in
            guard let self, self.transition === timer else { return timer.invalidate() }
            let elapsed = CACurrentMediaTime() - start
            if self.burst?.smokeOnly == true, elapsed >= PonMotion.smokeTailEnd {
                self.hide(animated: false)
            } else if elapsed < PonMotion.duration {
                self.burst?.display(elapsed, vertical: self.vertical, tint: tint)
            } else {
                timer.invalidate()
                self.transition = nil
                self.endBurst()
            }
        }
    }

    // Keep only the opening puffs for a brief pass. A cancellation uses
    // hide directly, so no timer or decoration survives a new gesture.
    func withdraw() {
        guard let burst, burst.elapsed < PonMotion.smokeTailEnd else { return hide(animated: true) }
        landing?.invalidate()
        landing = nil
        group = nil
        if !burst.smokeOnly {
            burst.smokeOnly = true
            burst.needsDisplay = true
            burst.displayIfNeeded()
        }
    }

    private func endBurst() {
        guard let burst else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        burst.removeFromSuperview()
        self.burst = nil
        bar.isHidden = false
        CATransaction.commit()
    }

    func hide(animated: Bool) {
        landing?.invalidate()
        landing = nil
        group = nil
        animate(to: .hidden, animated: animated && !celebrating)
    }

    // Reverse from the current opacity and length, including a press during fade-in.
    private func animate(to next: State, animated: Bool) {
        guard state != next || (!animated && transition != nil) else { return }
        state = next
        endBurst()
        transition?.invalidate()
        transition = nil
        let end: CGFloat = next == .hidden ? 0 : 1
        guard animated else {
            panel.alphaValue = end
            length = next.rawValue
            if next == .hidden { panel.orderOut(nil) }
            return
        }
        let initial = panel.alphaValue
        let initialLength = length
        let start = CACurrentMediaTime()
        transition = MainLoop.timer(1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let t = min(1, (CACurrentMediaTime() - start) / 0.14)
            let remaining = pow(1 - t, 3)
            self.panel.alphaValue = end + (initial - end) * remaining
            self.length = next.rawValue + (initialLength - next.rawValue) * remaining
            self.draw()
            if t >= 1 {
                timer.invalidate()
                self.transition = nil
                if next == .hidden { self.panel.orderOut(nil) }
            }
        }
    }

    private func draw() {
        let size = vertical ? CGSize(width: 5, height: length) : CGSize(width: length, height: 5)
        let frame = CGRect(
            x: center.x - size.width / 2, y: center.y - size.height / 2,
            width: size.width, height: size.height)
        if state == .hover, let hoverInkChanged {
            let canvas = flip(panel.frame)
            let ink = CGRect(x: canvas.minX + frame.minX, y: canvas.maxY - frame.maxY,
                             width: frame.width, height: frame.height)
            hoverInkChanged(panel.alphaValue > 0 && !bar.isHidden ? GripFootprint(frame: ink) : nil)
        }
        let color = state == .pressed ? Self.pressedColor : Self.normalColor
        let frameChanged = bar.frame != frame
        let colorChanged = bar.backgroundColor != color
        guard frameChanged || colorChanged else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if frameChanged { bar.frame = frame }
        if colorChanged { bar.backgroundColor = color }
        if bar.shadowPath?.boundingBoxOfPath.size != size {
            bar.shadowPath = CGPath(roundedRect: bar.bounds, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
        }
    }
}

// The four sides of a moving window can settle independently. Only the
// passive panels are per contact. Sampling and AX verification stay shared.
@MainActor
private final class ContactHint {
    let hint = LiveGrip()
    var arrival = SeamArrival(original: nil)
    var connected: VisibleSplit?
    var source: WindowTarget?

    private var withdrawal: Timer?

    func cancelWithdrawal() {
        withdrawal?.invalidate()
        withdrawal = nil
    }

    // A single missed estimate must not make a held grip flash.
    func follow(_ split: VisibleSplit?, windows: [WindowSwap.Surface], measured: Bool) {
        if let split, arrival.canShowGrip(split, connected: connected) {
            hint.display(split, animated: true)
        } else if !measured, split == nil, connected?.toleratesMiss(in: windows) == true {
            guard withdrawal == nil else { return }
            withdrawal = MainLoop.timer(0.035) { [weak self] timer in
                guard let self, self.withdrawal === timer else { return }
                self.withdrawal = nil
                self.hint.withdraw()
            }
            withdrawal?.fireDate = Date(timeIntervalSinceNow: 0.035)
        } else {
            cancelWithdrawal()
            if measured { connected = nil }
            hint.withdraw()
        }
    }

    func connect(_ split: VisibleSplit, tint: NSColor) {
        cancelWithdrawal()
        let local = source.map { split.approachPair(for: $0) } ?? split
        connected = local
        hint.celebrate(split, tint: tint, from: local)
    }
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
    private let hint = LiveGrip()
    private let interactive = LiveGrip()
    private var contacts: [SeamArrival.Edge: ContactHint] = [:]
    private var spareHints: [ContactHint] = []
    private var layout = LayoutArrival()
    private var landingCheck: Task<Void, Never>?
    private var landedHints: [SeamArrival.Pair: (channel: ContactHint, expiry: Timer)] = [:]
    private var originalsRead = false
    private var releaseTimer: Timer?
    private var departure: Task<Void, Never>?
    private var hintTracking = NativeHintTracking()
    private var grab = NativeGrabHistory()
    private var candidates: [WindowSwap.Surface] = []
    private var hintConfirmed = false
    private var sampling: Timer?
    private var nextMotionTick = -Double.infinity
    private var revision = 0
    private var reading = false
    private var nativeHint: NativeHintSnapshot?
    private var hintPress = CGPoint.zero
    private var clock = NativeHintClock()
    private var hintPoint: CGPoint { clock.point }
    private var readTrackedHint: (@Sendable () -> [WindowSwap.Surface])?

    func prepareHint(
        _ surfaces: [WindowSwap.Surface], read: @escaping @Sendable () -> [WindowSwap.Surface]
    ) {
        candidates = surfaces
        hintConfirmed = false
        readTrackedHint = read
    }

    func prepareNativeHint(at point: CGPoint, in stack: [WindowSwap.Surface]) {
        guard options.divider, let snapshot = NativeHintSnapshot(press: point, in: stack),
            !options.excludes(snapshot.source.target)
        else { return }
        hintPress = point
        nativeHint = snapshot
        // A resize can start outside the AX hit. Cache only the original
        // PID + window ID, and resolve it lazily on the sampling worker.
        let cached = OSAllocatedUnfairLock(uncheckedState: AXUIElement?.none)
        prepareHint([snapshot.source]) {
            if snapshot.source.target.pid == SettingsAccess.pid {
                return snapshot.updating(SettingsAccess.frame(snapshot.source.target))
            }
            let element = cached.withLockUnchecked { element in
                if element == nil { element = snapshot.source.target.axElement() }
                return element
            }
            return snapshot.updating(element?.frame)
        }
    }

    func trackNativeHint(_ source: WindowTarget, window: Window, in stack: [WindowSwap.Surface]) {
        guard options.divider, let prior = nativeHint, window.target == source,
            prior.source.target == source || prior.source.frame.contains(hintPress),
            let snapshot = NativeHintSnapshot(source: source, in: stack)
        else { return }
        if sampling != nil || prior.source.target != source {
            stopHint(immediate: true)
            hintConfirmed = false
        }
        nativeHint = snapshot
        // A background CGWindowList call can synchronize with the same
        // SkyLight transaction used by our main-thread overlay commit.
        // Use the verified AX handle for movement and release.
        nonisolated(unsafe) let tracked = window
        candidates = [snapshot.source]
        readTrackedHint = { snapshot.updating(tracked.frame) }
    }

    func noteNativeMotion(_ target: WindowTarget?, frame: CGRect?) {
        guard let nativeHint, let frame, nativeHint.changed(target, frame: frame) else { return }
        hintConfirmed = true
        hintTracking.classify(start: nativeHint.source.frame, frame: frame)
    }

    func startHint(at point: CGPoint) {
        if hintPoint != point {
            revision &+= 1
            // Wake the existing timer after event delivery. More input before
            // it fires replaces the point without scheduling additional work.
            let now = CACurrentMediaTime()
            if nativeHint != nil { grab.move(to: point, now: now) }
            if let sampling, !clock.hasPendingMove, let snapshot = nativeHint,
               (hintTracking.freeMove && grab.follows(at: now))
                || hintTracking.canDrawGrab(snapshot.source.frame, press: grab.adjustedPress(hintPress), point: point, now: now) {
                let delay = max(0, nextMotionTick - now)
                if sampling.fireDate.timeIntervalSinceNow > delay {
                    sampling.fireDate = Date(timeIntervalSinceNow: delay)
                }
            }
            let direction = clock.reversal
            clock.move(to: point)
            if clock.reversal != direction { grab.invalidatePreview(at: now) }
        }
        guard options.divider, let snapshot = nativeHint, sampling == nil, drag == nil,
            let tracked = readTrackedHint else { return }
        nextMotionTick = -Double.infinity
        var nextProbe = -Double.infinity
        let screen = NSScreen.screens.first { flip($0.frame).contains(point) }
        var bounds = screen.map { flip($0.frame) } ?? .infinite
        let frequency = min(120, max(60, screen?.maximumFramesPerSecond ?? 60))
        let interval = 1.0 / Double(frequency)
        sampling = MainLoop.timer(interval, repeats: true) { [weak self] timer in
            guard let self, self.sampling === timer else { return timer.invalidate() }
            guard CGEventSource.buttonState(.combinedSessionState, button: .left) else { return self.finishHint() }
            let current = self.hintPoint
            if !self.reading, !bounds.contains(current),
               let display = NSScreen.screens.first(where: { flip($0.frame).contains(current) }) {
                bounds = flip(display.frame)
                if min(120, max(60, display.maximumFramesPerSecond)) != frequency {
                    timer.invalidate()
                    self.sampling = nil
                    return self.startHint(at: current)
                }
            }
            let now = CACurrentMediaTime()
            let available = !self.reading && self.clock.canRead(at: now)
            let step = self.clock.advance(canCheck: available, now: now)
            var canPredict = false
            switch step {
            case .idle: return
            case .follow:
                self.nextMotionTick = now + interval
                if !self.hintConfirmed {
                    guard now >= nextProbe, available,
                        hypot(current.x - self.hintPress.x, current.y - self.hintPress.y) > 2 else { return }
                }
                if !available { return self.predict(snapshot) }
                let press = self.grab.adjustedPress(self.hintPress)
                canPredict = self.hintTracking.followsGrab(snapshot.source.frame, press: press, point: current, now: now)
            case .check: break
            }
            let eligible = self.hintConfirmed && self.hintTracking.freeMove && self.contacts.isEmpty
                && !self.clock.sampledEntry && self.options.motion
            let entering = (canPredict || eligible) && snapshot.entersRange(
                from: self.hintTracking.sample?.frame ?? snapshot.source.frame,
                press: self.grab.adjustedPress(self.hintPress), point: current, spacing: self.options.spacing)
            let checkEntry = self.clock.sampleEntry(entering: eligible && entering)
            if canPredict && !entering { return self.predict(snapshot) }
            nextProbe = now + 0.08
            let request = self.clock
            // Draw the crossing now. Only the asynchronous result can start
            // the separation clock; it must not move the overlay backwards.
            let predicted = step == .follow && self.hintConfirmed
                && self.hintTracking.previewPoint(current) == current && (request.slow
                || (self.hintTracking.freeMove && self.grab.previewInput(at: now) != nil)
                || self.hintTracking.canDrawGrab(snapshot.source.frame, press: self.grab.adjustedPress(self.hintPress), point: current, now: now))
            if predicted { self.predict(snapshot) }
            self.reading = true
            Task { @MainActor [weak self] in
                let windows = await Task.detached(priority: .userInitiated) {
                    checkEntry ? snapshot.updating(snapshot.entryFrame()) : tracked()
                }.value
                guard let self, self.sampling === timer else { return }
                self.reading = false
                let end = CACurrentMediaTime()
                let elapsed = end - now
                if request.reversal == self.clock.reversal {
                    // A missing description says nothing about AX availability.
                    self.clock.completed(at: end, elapsed: elapsed, interval: interval, empty: !checkEntry && windows.isEmpty)
                }
                guard !windows.isEmpty else {
                    // A later tick already predicted if this read missed its frame.
                    if !predicted, step == .follow, elapsed < interval { self.predict(snapshot) }
                    return
                }
                let frame = windows[snapshot.index].frame
                self.noteNativeMotion(snapshot.source.target, frame: frame)
                let seams = self.hintConfirmed ? self.matches(windows, at: snapshot.index) : nil
                // A newer event may already be reflected in this AX read.
                // The actual rectangle, never the projected one, drives contact.
                var use = self.clock.contactUse(
                    request: request, elapsed: elapsed, interval: interval,
                    matchesLatest: snapshot.confirmsContact(
                        frame: frame, from: self.grab.adjustedPress(self.hintPress),
                        request: request.point, latest: self.hintPoint, moving: self.hintTracking.moving,
                        observed: seams ?? [], matches: { self.matches($0, at: snapshot.index, projectHeld: false) }))
                let validRead = use != .evidence
                let free = validRead && self.hintTracking.freeMove && self.options.motion
                let limit = SplitSeam.maximumGap(self.options.spacing)
                var arrivals: [VisibleSplit] = []
                if self.hintTracking.moving, self.grab.isEarlier(
                    frame, original: snapshot.source.frame, press: self.hintPress, now: end, freeMove: free,
                    allowTravel: free && seams?.allSatisfy { split in
                        guard let i = split.targets.firstIndex(of: snapshot.source.target) else { return false }
                        return split.seam.contactGap(at: i) > limit
                    } == true
                ) {
                    if use == .present, let seams {
                        arrivals = self.grab.arrivingContacts(frame, snapshot: snapshot, press: self.hintPress,
                            now: end, observed: seams, limit: limit,
                            matches: { self.matches($0, at: snapshot.index, projectHeld: false) })
                    }
                    use = .evidence
                }
                if !validRead { self.grab.invalidatePreview(at: end) }
                // A later pointer doesn't invalidate the fact of separation.
                // One match pass drives both axes and the contact state.
                let paired = self.hintTracking.freeMove && self.grab.follows(at: end) && use != .evidence
                    ? self.hintPoint : request.point
                self.refreshHint(windows, samplePoint: paired, use: use, validRead: validRead,
                                 resolved: seams, arrivals: arrivals)
                if step == .follow, !predicted, use == .evidence, elapsed < interval,
                   !self.clock.hasPendingMove, self.grab.previewInput(at: end) != nil {
                    self.predict(snapshot)
                }
            }
        }
    }

    private func predict(_ snapshot: NativeHintSnapshot) {
        guard hintConfirmed, !options.motion || !contacts.isEmpty else { return }
        let now = CACurrentMediaTime()
        let input = hintTracking.freeMove ? grab.previewInput(at: now) : nil
        let fixedGrab = input != nil
        if !fixedGrab { _ = hintTracking.advance(to: hintPoint) }
        let point = input.map(hintTracking.previewPoint) ?? hintPoint
        if fixedGrab { grab.recordPreview(point) }
        let windows = snapshot.preview(
            from: fixedGrab ? grab.adjustedPress(hintPress) : hintPress, to: point,
            measured: fixedGrab ? nil : hintTracking.sample, moving: hintTracking.moving)
        refreshHint(windows, measured: false)
    }

    private func matches(
        _ windows: [WindowSwap.Surface], at i: Int, projectHeld: Bool = true
    ) -> [VisibleSplit] {
        let screens = NSScreen.screens
        for screen in screens where flip(screen.frame).intersects(windows[i].frame) {
            let splits = VisibleSplit.liveAll(
                for: i, windows: windows, screen: flip(screen.frame), options: options,
                workArea: options.tilingArea(on: screen), otherScreens: screens.filter { $0 != screen }.map { flip($0.frame) },
                held: projectHeld ? contacts.values.compactMap { $0.connected } : [])
            if !splits.isEmpty { return splits }
        }
        return []
    }

    private func addContact(_ split: VisibleSplit, source: WindowTarget, original: Bool) {
        let key = SeamArrival.Edge(split, source: source)
        guard contacts[key] == nil else { return }
        let channel = spareHints.popLast() ?? ContactHint()
        channel.arrival = SeamArrival(original: original ? split : nil)
        channel.source = source
        channel.connected = original ? split.approachPair(for: source) : nil
        contacts[key] = channel
    }

    func refreshHint(
        _ windows: [WindowSwap.Surface], measured: Bool = true, released: Bool = false,
        samplePoint: CGPoint? = nil, use: NativeHintClock.Use = .present, validRead: Bool = true,
        resolved: [VisibleSplit]? = nil, arrivals: [VisibleSplit] = []
    ) {
        guard !windows.isEmpty, let sourceTarget = candidates.first?.target else { return }
        revision &+= 1
        if measured, let departure {
            departure.cancel()
            self.departure = nil
            reading = false
        }
        var nearby: [VisibleSplit] = []
        for source in candidates {
            guard let i = windows.firstIndex(where: { $0.target == source.target }),
                hintConfirmed || windows[i].frame != source.frame
            else { continue }
            if !hintConfirmed {
                candidates = [source]
                hintConfirmed = true
            }
            nearby = resolved ?? matches(windows, at: i)
            if !originalsRead {
                var original = windows
                original[i].frame = source.frame
                for split in matches(original, at: i) {
                    addContact(split, source: source.target, original: true)
                }
                originalsRead = true
            }
            if measured, nativeHint != nil, validRead, !released {
                grab.recordContact(windows[i].frame, source: source.target, seams: nearby,
                                   limit: SplitSeam.maximumGap(options.spacing))
                if use == .evidence, grab.previewInput(at: CACurrentMediaTime()) != nil {
                    let down = grab.adjustedPress(hintPress)
                    let p = CGPoint(x: down.x + windows[i].frame.minX - source.frame.minX,
                                    y: down.y + windows[i].frame.minY - source.frame.minY)
                    hintTracking.recordBoundary(at: p, source: source.target, seams: nearby)
                }
            }
            if measured, nativeHint != nil, use != .evidence {
                hintTracking.classify(start: source.frame, frame: windows[i].frame)
                hintTracking.accept(windows[i].frame, at: samplePoint ?? hintPoint, source: source.target,
                                    seams: nearby, limit: SplitSeam.maximumGap(options.spacing), flushAnchor: grab.flushAnchor)
            }
            break
        }
        var byEdge: [SeamArrival.Edge: VisibleSplit] = [:]
        for split in nearby {
            let key = SeamArrival.Edge(split, source: sourceTarget)
            addContact(split, source: sourceTarget, original: false)
            byEdge[key] = split
        }
        let now = CACurrentMediaTime()
        var verify = false
        for (key, channel) in contacts {
            let near = byEdge[key]
            let limit = SplitSeam.maximumGap(options.spacing)
            let split = near.flatMap { !$0.previewOnly && $0.seam.gap <= limit ? $0 : nil }
            if use != .present {
                guard let split, arrivals.contains(where: { SeamArrival.Pair($0) == SeamArrival.Pair(split) }) else {
                    if options.motion { _ = channel.arrival.observe(split, use: use, now: now) }
                    continue
                }
            }
            if measured || near != nil || !options.motion { channel.cancelWithdrawal() }
            guard options.motion else {
                channel.hint.display(split, animated: false)
                continue
            }
            let action = channel.arrival.update(split, measured: measured, now: now)
            switch action {
            case .wait, .verify, .hide:
                if action == .verify { verify = true }
                channel.follow(split, windows: windows, measured: measured)
            case .show:
                if let split {
                    channel.connected = split.approachPair(for: sourceTarget)
                    channel.hint.display(split, animated: true)
                }
            case .celebrate:
                if let split {
                    if let placement { layout.remember(split, token: placement.token) }
                    channel.connect(split, tint: options.tint.color)
                }
            }
        }
        // The native frame loop already checks the next tick and the pause.
        if verify, nativeHint == nil { verifyDeparture() }
    }

    // One async measurement for all seams. Never enumerate windows on each side.
    private func verifyDeparture() {
        guard !reading, let read = readTrackedHint else {
            for channel in contacts.values { channel.arrival.retryDeparture() }
            return
        }
        reading = true
        let revision = self.revision
        let point = hintPoint
        departure = Task { @MainActor [weak self] in
            let frames = await Task.detached(priority: .userInitiated) { read() }.value
            guard let self, !Task.isCancelled else { return }
            self.reading = false
            self.departure = nil
            guard !frames.isEmpty else {
                for channel in self.contacts.values { channel.arrival.retryDeparture() }
                return
            }
            if self.revision != revision || self.hintPoint != point {
                // Preserve evidence of a real separation without moving any
                // decorations back to the stale position.
                self.noteSeparation(frames)
                return
            }
            self.refreshHint(frames)
        }
    }

    private func noteSeparation(_ windows: [WindowSwap.Surface]) {
        guard let target = candidates.first?.target,
              let index = windows.firstIndex(where: { $0.target == target }) else { return }
        let held = Set(matches(windows, at: index)
            .filter { !$0.previewOnly && $0.seam.gap <= SplitSeam.maximumGap(options.spacing) }
            .map { SeamArrival.Edge($0, source: target) })
        for (edge, channel) in contacts where !held.contains(edge) {
            channel.arrival.confirmDeparture()
        }
    }

    // Mouse-up can precede the application's last frame, especially for native
    // resizing. Recheck once away from the event tap. A new press, cancellation
    // or an interactive grip taking over invalidates the whole release.
    func finishHint(control: Bool = false) {
        departure?.cancel()
        departure = nil
        guard !candidates.isEmpty, options.divider, options.motion,
            control || hintConfirmed || sampling != nil
        else { return stopHint() }
        sampling?.invalidate()
        sampling = nil
        reading = false
        clock = NativeHintClock()
        grab.reset()
        releaseTimer?.invalidate()
        releaseTimer = MainLoop.timer(0.045) { [weak self] timer in
            guard let self, self.releaseTimer === timer else { return }
            guard let tracked = self.readTrackedHint else { return self.stopHint() }
            Task { @MainActor [weak self] in
                let windows = await Task.detached(priority: .userInitiated) { tracked() }.value
                guard let self, self.releaseTimer === timer else { return }
                guard self.drag == nil, self.visible == nil, self.options.divider, self.options.motion,
                    !CGEventSource.buttonState(.hidSystemState, button: .left)
                else { return self.stopHint() }
                self.refreshHint(windows, released: true)
                guard self.contacts.values.contains(where: { $0.hint.celebrating })
                else { return self.stopHint() }
                self.releaseTimer = MainLoop.timer(PonMotion.duration + 0.06) { [weak self] timer in
                    guard let self, self.releaseTimer === timer else { return }
                    self.stopHint()
                }
                self.releaseTimer?.fireDate = Date(timeIntervalSinceNow: PonMotion.duration + 0.06)
            }
        }
        releaseTimer?.fireDate = Date(timeIntervalSinceNow: 0.045)
    }

    func stopHint(immediate: Bool = false) {
        departure?.cancel()
        departure = nil
        hintTracking = NativeHintTracking()
        releaseTimer?.invalidate()
        releaseTimer = nil
        for channel in contacts.values {
            channel.cancelWithdrawal()
            channel.hint.hide(animated: !immediate && options.motion)
            if spareHints.count < 4 { spareHints.append(channel) }
        }
        contacts.removeAll()
        originalsRead = false
        sampling?.invalidate()
        sampling = nil
        reading = false
        clock = NativeHintClock()
        grab.reset()
        candidates = []
        nativeHint = nil
        readTrackedHint = nil
        hint.hide(animated: !immediate && options.motion)
    }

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
    private var hoverHandle: CGRect?
    private var cursorSession: Timer? { willSet { cursorSession?.invalidate() } }
    private var footprint: GripFootprint?
    var options = Preferences() {
        didSet {
            if !options.divider || !options.motion { cancelLanding() }
        }
    }
    var trackingChanged: (() -> Void)?
    private(set) var tracking = false {
        didSet { if oldValue != tracking { trackingChanged?() } }
    }
    var began: (() -> Void)?
    weak var placement: Placement?

    init() {
        grip.divider = self
        panel.ignoresMouseEvents = true
        interactive.hoverInkChanged = { [weak self] ink in
            guard let self, self.visible != nil, self.drag == nil else { return }
            self.footprint = ink
            self.grip.ink = ink?.local(to: flip(self.panel.frame))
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
            NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .inVisibleRect, .cursorUpdate],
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
    // A recent band is a scheduling hint only. Re-entry still goes through
    // VisibleSplit.at, and only the freshly drawn ink can catch a press.
    private var recentBand: (frame: CGRect, until: CFTimeInterval)?

    func moved(at point: CGPoint) {
        guard drag == nil, pendingHover == nil else { return }
        if visible != nil { return follow(MainLoop.pointer) }
        if timer == nil {
            tracking = true
            timer = MainLoop.timer(0.075) { [weak self] _ in self?.update() }
        }
        if let recentBand, CACurrentMediaTime() >= recentBand.until { self.recentBand = nil }
        guard recentBand?.frame.contains(point) == true
            || landedHints.values.contains(where: { $0.channel.connected?.hoverFrame.contains(point) == true })
            || contacts.values.contains(where: { $0.hint.celebrating && $0.connected?.hoverFrame.contains(point) == true })
        else { return }
        recentBand = nil
        // Advance this probe once, outside the event tap. Never postpone a
        // probe already due on this turn, even on a stream of mouse moves.
        if let timer, timer.fireDate.timeIntervalSinceNow > 0 { timer.fireDate = .distantPast }
    }

    private func leaveBand(_ split: VisibleSplit) {
        hideInteractive()
        if NSEvent.pressedMouseButtons == 0 {
            recentBand = (split.hoverFrame, CACurrentMediaTime() + 0.35)
        }
    }

    // A white bar can extend a few pixels beyond a flush seam.
    private func probe(_ point: CGPoint) -> CGPoint {
        guard let split = visible, split.targets.count != 3, footprint?.contains(point) == true,
            !split.region.contains(point)
        else { return point }
        return split.seam.vertical
            ? CGPoint(x: split.region.midX, y: point.y)
            : CGPoint(x: point.x, y: split.region.midY)
    }

    fileprivate func leaveHover() {
        guard drag == nil, let split = visible else { return }
        let point = MainLoop.pointer
        guard split.hoverFrame.contains(point) else { return leaveBand(split) }
        syncGrip(at: point)
    }

    private func syncGrip(at point: CGPoint, recheck: Bool = false) {
        guard drag == nil, let split = visible else { return }
        let onBar = footprint?.canStart(at: point, buttonsDown: NSEvent.pressedMouseButtons != 0) == true
            && split.hoverFrame.contains(point) && split.contains(probe(point))
        let changed = panel.ignoresMouseEvents == onBar
        if changed { panel.ignoresMouseEvents = !onBar }
        if onBar {
            guard panel.isVisible else { return }
            grip.ensureCursor(recheck: recheck || changed)
            if changed || cursorSession == nil { verifyEntry(split) }
        } else if changed {
            cursorSession = nil
            grip.releaseCursor()
        }
    }

    @discardableResult
    fileprivate func renewHoverCursor() -> Bool {
        guard options.divider, drag == nil, pendingHover == nil, panel.isVisible,
              let split = visible, NSEvent.pressedMouseButtons == 0 else { return false }
        let point = MainLoop.pointer
        guard !panel.ignoresMouseEvents, footprint?.contains(point) == true,
              split.contains(probe(point)), split.hoverHandle(at: point) != nil else { return false }
        grip.ensureCursor(recheck: true)
        return true
    }

    // Queued tracking events can straddle both edges of a 5 pt bar.
    // Only clicks and drags need historical event coordinates.
    fileprivate func followPointer(entering: Bool = false) {
        follow(MainLoop.pointer, entering: entering)
    }

    private func follow(_ point: CGPoint, entering: Bool = false) {
        guard drag == nil, let split = visible else { return }
        guard NSEvent.pressedMouseButtons == 0, split.contains(probe(point)),
              let handle = split.hoverHandle(at: point) else {
            return leaveBand(split)
        }
        showHover(handle, in: split)
        syncGrip(at: point, recheck: entering)
    }

    private func showHover(_ handle: CGRect, in split: VisibleSplit) {
        if !landedHints.isEmpty { retireLanding(SeamArrival.Pair(split), animated: false) }
        if !candidates.isEmpty { stopHint(immediate: true) }
        guard hoverHandle != handle else { return }
        hoverHandle = handle
        let center = split.seam.vertical
            ? CGPoint(x: split.region.midX, y: handle.midY)
            : CGPoint(x: handle.midX, y: split.region.midY)
        interactive.show(
            .hover, vertical: split.seam.vertical, frame: split.panelFrame, at: center, animated: options.motion)
    }

    private func update(resuming expected: VisibleSplit? = nil) {
        timer = nil
        guard drag == nil else { return }
        let point = MainLoop.pointer
        guard options.divider, NSEvent.pressedMouseButtons == 0, !options.matchesDrag(CGEventFlags(rawValue: UInt64(NSEvent.modifierFlags.rawValue))),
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
            grip.pressed = false
            panel.invalidateCursorRects(for: grip)
        }
        showHover(handle, in: split)
        if !panel.isVisible { panel.orderFrontRegardless() }
        syncGrip(at: point, recheck: transition)
        tracking = false // passive mouse moves keep following across click-through space
        timer = MainLoop.timer(0.14, repeats: false) { [weak self] _ in
            self?.update()
        }
    }

    // Arm on actual ink entry, which may be much later than orderFront
    // (fade-in or crossing transparent space). Never rearm on every move.
    private func verifyEntry(_ split: VisibleSplit) {
        let until = CACurrentMediaTime() + 0.14
        let hz = min(120, max(60, panel.screen?.maximumFramesPerSecond ?? 60))
        cursorSession = MainLoop.timer(1 / Double(hz), repeats: true) { [weak self] timer in
            guard let self, self.cursorSession === timer, self.visible == split,
                  self.renewHoverCursor(), CACurrentMediaTime() < until else {
                timer.invalidate()
                return
            }
        }
    }
    func hide() {
        cancelLanding()
        stopHint()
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
        recentBand = nil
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
        grip.ink = nil
        hoverHandle = nil
        visible = nil
        drag = nil
        tracking = false
    }
    fileprivate func begin(at p: CGPoint) {
        guard drag == nil, !panel.ignoresMouseEvents, footprint?.contains(p) == true,
              let handle = hoverHandle else { return }
        cursorSession = nil
        stopRetiring()
        // AppKit delivered the press on the drawn grip. A change elsewhere
        // along the seam must not invalidate these same windows.
        guard let v = visible, options.divider, !v.targets.contains(where: { options.excludes($0) }),
            !options.matchesDrag(CGEventFlags(rawValue: UInt64(NSEvent.modifierFlags.rawValue))), AXIsProcessTrusted()
        else { return hide() }
        let windows = WindowTarget.visible(including: SettingsWindow.visibleTarget)
        let pressed = LinkedParticipants(v, in: windows)
        guard pressed.recheck(windows, resolved: v.targets) else { return hide() }
        let seam = v.seam
        timer?.invalidate()
        timer = nil
        // A second press can arrive before the lost mouse-up timer fires.
        drag = nil
        guide?.hide()
        guide = nil
        handleDrag = LinkedHandleDrag(start: seam, press: p)
        began?()
        let session = LinkedResize(seam: seam, pressed: pressed,
                                   record: placement?.linkedRecorder())
        drag = session
        tracking = true
        // Keep the existing hover hit region for a click. AppKit continues
        // delivering drags to the pressed view even outside its bounds.
        if grip.pressed {
            grip.pressed = false
            panel.setFrame(flip(v.hoverFrame), display: false)
        }
        let center = seam.vertical ? CGPoint(x: v.region.midX, y: handle.midY)
                                   : CGPoint(x: handle.midX, y: v.region.midY)
        interactive.show(.pressed, vertical: seam.vertical, frame: v.panelFrame, at: center, animated: options.motion)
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
                    !CGEventSource.buttonState(.hidSystemState, button: .left) else { return }
                self.hide()
            }
        }
    }
    private func drawGrip(_ seam: SplitSeam) {
        let frame = flip(panel.frame)
        let center = seam.vertical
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
            grip.pressed = true
            panel.setFrame(flip(visible.seam.dragTrack(for: handle)), display: false)
            guide = SeamGuide(split: visible, tint: options.tint.color, animated: options.motion)
        }
        guide?.show(seam)
        drawGrip(seam)
        if first { guide?.prepareHandoff(grip: panel) }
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
            let seam = handleDrag?.move(to: point), seam != split.seam else {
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
        drag.commit(seam)
        hideInteractive()
        pendingHover = drag
        guide = held
        if held != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak drag] in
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
            self.waitForPresentation(drag, targets: targets, frames: accepted.frames)
        }
    }

    private func waitForPresentation(_ drag: LinkedResize, targets: [WindowTarget], frames: [CGRect],
                                     previous: LinkedPresentation? = nil) {
        guard pendingHover === drag else { return }
        let live = WindowStack.visibleFrames(Set(targets), local: SettingsWindow.visibleTarget)
        let sample: LinkedPresentation
        if live.count != targets.count { sample = .missing }
        else { sample = zip(targets, frames).allSatisfy { live[$0] == $1 } ? .aligned : .moving }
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

extension Divider {
    func landed(_ target: WindowTarget, at frame: CGRect, token: Int, reserved: @escaping () -> [CGRect]) {
        guard options.divider, options.motion, placement?.token == token,
            layout.landed(target, at: frame, token: token) else { return }
        landingCheck?.cancel()
        landingCheck = Task { @MainActor [weak self] in
            // Pair and exchange report both windows synchronously. Share a
            // single snapshot, retrying once only if the compositor trails AX.
            for delay in [32, 55] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, self.placement?.token == token,
                    self.placement?.settings.running == true, self.drag == nil,
                    self.options.divider, self.options.motion else { return }
                let own = SettingsWindow.visibleTarget
                let (windows, raw, layers) = await Task.detached(priority: .userInitiated) {
                    var layers: [WindowTarget.Floating] = []
                    let raw = WindowTarget.stack(including: own) { layers.append($0) }
                    return (WindowTarget.withoutFixedHelpers(raw), raw, layers)
                }.value
                guard !Task.isCancelled, self.placement?.token == token, self.placement?.settings.running == true,
                    self.options.divider, self.options.motion, self.drag == nil else { return }
                if delay == 32, !self.layout.presented(in: windows) { continue }
                let displays = NSScreen.screens.map { DragDisplay(frame: flip($0.frame), workArea: self.options.tilingArea(on: $0)) }
                let covers = WindowStack.blockingFrames(layers, windows: raw)
                let matches = self.layout.consume(token: token, windows: windows, screens: displays,
                                                  options: self.options, covers: covers, reserved: reserved())
                for split in matches { self.celebrateLanding(split) }
                self.landingCheck = nil
                return
            }
        }
    }

    private func celebrateLanding(_ split: VisibleSplit) {
        let key = SeamArrival.Pair(split)
        guard visible.map(SeamArrival.Pair.init) != key else { return }
        let channel = spareHints.popLast() ?? ContactHint()
        channel.source = nil
        channel.connect(split, tint: options.tint.color)
        // A channel can be reused for the same pair before its first expiry.
        let hold = PonMotion.duration + 0.06
        let expiry = MainLoop.timer(hold) { [weak self] timer in
            guard let self, self.landedHints[key]?.expiry === timer else { return }
            self.retireLanding(key, animated: self.options.motion)
        }
        expiry.fireDate = Date(timeIntervalSinceNow: hold)
        landedHints[key] = (channel, expiry)
    }

    private func retireLanding(_ key: SeamArrival.Pair, animated: Bool) {
        guard let (channel, expiry) = landedHints.removeValue(forKey: key) else { return }
        expiry.invalidate()
        let keep = spareHints.count < 4
        channel.connected = nil
        channel.hint.hide(animated: animated && keep)
        if keep { spareHints.append(channel) }
    }

    func cancelLanding() {
        landingCheck?.cancel()
        landingCheck = nil
        layout.cancel(placement?.token)
        for key in landedHints.keys { retireLanding(key, animated: false) }
    }
}
