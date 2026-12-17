import Cocoa

// The interactive panel only covers the active part of the gap. A separate
// click-through panel draws the entire bar, even at the ends of a short gap.
private final class Grip: NSView {
    weak var divider: Divider?
    var vertical = true { didSet { if vertical != oldValue { needsDisplay = true } } }
    private let hitArea = CALayer()
    private let gap = CALayer()
    var hoverCenter: CGPoint? { didSet { if hoverCenter != oldValue { needsDisplay = true } } }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // Fully transparent pixels in a borderless panel let clicks through.
        for area in [gap, hitArea] {
            area.backgroundColor = NSColor.black.withAlphaComponent(1.0 / 255).cgColor
            layer?.addSublayer(area)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    var resizeCursor: NSCursor {
        if #available(macOS 15, *) { return vertical ? .columnResize : .rowResize }
        return vertical ? .resizeLeftRight : .resizeUpDown
    }
    var gapWidth: CGFloat = 0 { didSet { if gapWidth != oldValue { needsDisplay = true } } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: resizeCursor) }
    override func mouseEntered(with event: NSEvent) {
        resizeCursor.set()
        divider?.follow(position(event))
    }
    override func mouseExited(with event: NSEvent) {
        divider?.leaveHover()
    }
    override func mouseMoved(with event: NSEvent) {
        resizeCursor.set()
        divider?.follow(position(event))
    }
    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Leave a barely nontransparent tracking surface during the drag so
        // the app underneath won't reset the cursor. Only the small bar moves.
        layer?.backgroundColor = pressed ? NSColor.black.withAlphaComponent(1.0 / 255).cgColor : nil
        gap.isHidden = pressed
        hitArea.isHidden = pressed
        if !pressed, let center = hoverCenter {
            gap.frame = vertical
                ? CGRect(x: bounds.midX - gapWidth / 2, y: 0, width: gapWidth, height: bounds.height)
                : CGRect(x: 0, y: bounds.midY - gapWidth / 2, width: bounds.width, height: gapWidth)
            hitArea.frame = vertical
                ? CGRect(x: 0, y: center.y - 42, width: bounds.width, height: 84)
                : CGRect(x: center.x - 42, y: 0, width: 84, height: bounds.height)
        }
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

@MainActor
struct VisibleSplit: Equatable {
    var seam: SplitSeam
    let targets: [WindowTarget]
    let region: CGRect

    // Linked resizing moves the seam across the original exposed segment.
    var hintCenter: CGPoint {
        seam.vertical
            ? CGPoint(x: seam.strip.midX, y: region.midY)
            : CGPoint(x: region.midX, y: seam.strip.midY)
    }

    var hitPadding: CGFloat = 14

    var panelFrame: CGRect {
        let extra = min(hitPadding, max(0, (28 - seam.gap) / 2))
        return region.insetBy(dx: seam.vertical ? -extra : 0, dy: seam.vertical ? 0 : -extra)
    }

    // The middle 30% follows the pointer. Another 10% at either end
    // keeps the grip reachable without expanding the clickable panel further.
    var hoverFrame: CGRect {
        seam.vertical
            ? panelFrame.insetBy(dx: 0, dy: region.height / 4)
            : panelFrame.insetBy(dx: region.width / 4, dy: 0)
    }

    func hoverHandle(at point: CGPoint) -> CGRect? {
        let middle = seam.vertical ? region.midY : region.midX
        let span = seam.vertical ? region.height : region.width
        let position = seam.vertical ? point.y : point.x
        let active = hoverFrame
        let range = seam.vertical ? active.minY...active.maxY : active.minX...active.maxX
        guard range.contains(position) else { return nil }
        let halfTravel = span * 0.15
        let center = min(max(position, middle - halfTravel), middle + halfTravel)
        let anchor = seam.vertical ? CGPoint(x: point.x, y: center) : CGPoint(x: center, y: point.y)
        return seam.handle(at: anchor, in: region)
    }

    static func at(_ point: CGPoint, options: Preferences) -> VisibleSplit? {
        guard let screen = NSScreen.screens.first(where: { flip($0.frame).contains(point) })
        else { return nil }
        let windows = WindowTarget.visible(including: SettingsWindow.visibleTarget)
        return at(point, windows: windows, screen: flip(screen.frame), options: options)
    }

    // Preserve stack indices for clipping, but never let Settings become a
    // resize target or invalidate an exposed segment by covering its midpoint.
    private static func candidateFrames(_ windows: [WindowSwap.Surface]) -> [CGRect] {
        let ownPID = getpid()
        return windows.map { $0.target.pid == ownPID ? .zero : $0.frame }
    }

    static func live(
        for index: Int, windows: [WindowSwap.Surface], screen: CGRect, options: Preferences
    ) -> VisibleSplit? {
        let ownPID = getpid()
        for other in windows where other.target.pid != ownPID {
            guard let point = SplitSeam.probe(for: windows[index].frame, beside: other.frame, spacing: options.spacing),
                let split = at(point, windows: windows, screen: screen, options: options),
                split.targets.contains(windows[index].target)
            else { continue }
            return split
        }
        return nil
    }

    static func at(
        _ point: CGPoint, windows: [WindowSwap.Surface], screen: CGRect, options: Preferences
    ) -> VisibleSplit? {
        guard
            let split = SplitSeam.locate(
                at: point, in: candidateFrames(windows), on: screen, spacing: options.spacing),
            !split.indices.contains(where: { options.excludes(windows[$0].target.pid) })
        else { return nil }
        let covers = windows.indices.prefix(upTo: split.indices.max() ?? 0)
            .filter { !split.indices.contains($0) }.map { windows[$0].frame }
        guard let region = split.seam.exposedStrip(at: point, covers: covers) else { return nil }
        var result = VisibleSplit(seam: split.seam, targets: split.indices.map { windows[$0].target }, region: region)
        // Keep the bar centered while narrowing the extra hit area beside a cover.
        for cover in covers where result.panelFrame.intersects(cover) {
            result.hitPadding = split.seam.vertical
                ? max(region.minX - cover.maxX, cover.minX - region.maxX)
                : max(region.minY - cover.maxY, cover.minY - region.maxY)
        }
        return result
    }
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
    private var transition: Timer?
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
        let center = split.hintCenter
        let frame = CGRect(x: center.x - 35, y: center.y - 35, width: 70, height: 70)
        show(pressed ? .pressed : .preview, vertical: split.seam.vertical, frame: frame, at: center, animated: animated)
    }

    func show(_ next: State, vertical: Bool, frame: CGRect, at point: CGPoint, animated: Bool) {
        self.vertical = vertical
        center = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
        let screenFrame = flip(frame)
        if panel.frame != screenFrame { panel.setFrame(screenFrame, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        animate(to: next, animated: animated)
        draw()
    }

    func hide(animated: Bool) {
        animate(to: .hidden, animated: animated)
    }

    // Reverse from the current opacity and length, including a press during fade-in.
    private func animate(to next: State, animated: Bool) {
        guard state != next || (!animated && transition != nil) else { return }
        state = next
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

@MainActor
final class Divider {
    private let hint = LiveGrip()
    private let interactive = LiveGrip()
    private var candidates: [WindowSwap.Surface] = []
    private var hintConfirmed = false
    private var sampling: Timer?
    private var reading = false

    func prepareHint(_ surfaces: [WindowSwap.Surface]) {
        candidates = surfaces
        hintConfirmed = false
    }

    func startHint() {
        guard options.divider, !candidates.isEmpty, sampling == nil, drag == nil else { return }
        sampling = MainLoop.timer(1.0 / 30, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            guard CGEventSource.buttonState(.combinedSessionState, button: .left) else { return self.stopHint() }
            guard !self.reading else { return }
            self.reading = true
            Task { @MainActor [weak self] in
                let settings = SettingsWindow.visibleTarget
                let windows = await Task.detached(priority: .userInitiated) {
                    WindowTarget.visible(including: settings)
                }.value
                guard let self else { return }
                self.reading = false
                guard self.sampling === timer else { return }
                self.refreshHint(windows)
            }
        }
    }

    private func refreshHint(_ windows: [WindowSwap.Surface]) {
        for source in candidates {
            guard let i = windows.firstIndex(where: { $0.target == source.target }),
                hintConfirmed || windows[i].frame != source.frame, let screen = NSScreen.owning(windows[i].frame)
            else { continue }
            if !hintConfirmed {
                candidates = [source]
                hintConfirmed = true
            }
            let split = VisibleSplit.live(for: i, windows: windows, screen: flip(screen.frame), options: options)
            return hint.display(split, animated: options.motion)
        }
        hint.hide(animated: options.motion)
    }

    func stopHint() {
        sampling?.invalidate()
        sampling = nil
        candidates = []
        hint.hide(animated: options.motion)
    }

    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
    var gripPanel: NSPanel { panel }
    private let grip = Grip()
    private var visible: VisibleSplit?
    private var drag: (windows: [Window], start: SplitSeam, down: CGFloat)?
    private var timer: Timer?
    private var hoverHandle: CGRect?
    var options = Preferences()
    var trackingChanged: (() -> Void)?
    private(set) var tracking = false {
        didSet { if oldValue != tracking { trackingChanged?() } }
    }
    var began: (() -> Void)?
    var ended: (([Window], [CGRect], [CGRect]) -> Void)?
    private(set) var controlled = false
    private var queuedPoint: CGPoint?
    private var controlledIndex: Int?

    init() {
        grip.divider = self
        panel.contentView = grip
        panel.acceptsMouseMovedEvents = true
        grip.addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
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
    private var pointer: CGPoint {
        let loc = NSEvent.mouseLocation
        return CGPoint(x: loc.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - loc.y)
    }
    func moved() {
        guard drag == nil, timer == nil else { return }
        tracking = true
        timer = MainLoop.timer(0.075, repeats: false) { [weak self] _ in
            self?.update()
        }
    }
    // Keep the original 28-point hit width only around the visible grip.
    private func probe(_ point: CGPoint) -> CGPoint {
        guard let split = visible, let handle = hoverHandle, handle.contains(point),
            !split.region.contains(point)
        else { return point }
        return split.seam.vertical
            ? CGPoint(x: split.region.midX, y: point.y)
            : CGPoint(x: point.x, y: split.region.midY)
    }

    fileprivate func leaveHover() {
        guard drag == nil, let split = visible, !split.hoverFrame.contains(pointer) else { return }
        hideInteractive()
    }

    fileprivate func follow(_ point: CGPoint) {
        guard drag == nil, let split = visible else { return }
        guard split.region.contains(probe(point)), let handle = split.hoverHandle(at: point) else {
            return hideInteractive()
        }
        showHover(handle, in: split)
    }

    private func showHover(_ handle: CGRect, in split: VisibleSplit) {
        hoverHandle = handle
        let frame = split.hoverFrame
        grip.hoverCenter = CGPoint(x: handle.midX - frame.minX, y: frame.maxY - handle.midY)
        let center = split.seam.vertical
            ? CGPoint(x: split.region.midX, y: handle.midY)
            : CGPoint(x: handle.midX, y: split.region.midY)
        interactive.show(
            .hover, vertical: split.seam.vertical, frame: split.panelFrame, at: center, animated: options.motion)
    }

    private func update() {
        timer = nil
        guard drag == nil else { return }
        let point = pointer
        guard NSEvent.pressedMouseButtons == 0, !NSEvent.modifierFlags.contains(.control),
            let split = VisibleSplit.at(probe(point), options: options),
            let handle = split.hoverHandle(at: point)
        else {
            hideInteractive()
            return
        }
        if visible != split || grip.pressed {
            if visible == nil { setBackgroundCursor(true) }
            visible = split
            grip.vertical = split.seam.vertical
            grip.gapWidth = split.seam.gap
            panel.setFrame(flip(split.hoverFrame), display: false)
            grip.pressed = false
            panel.invalidateCursorRects(for: grip)
        }
        showHover(handle, in: split)
        if !panel.isVisible { panel.orderFrontRegardless() }
        grip.resizeCursor.set()
        timer = MainLoop.timer(0.14, repeats: false) { [weak self] _ in
            self?.update()
        }
    }
    private func finishTracking() {
        guard let drag else { return }
        self.drag = nil
        if let seam = visible?.seam, seam.frames != drag.start.frames {
            // The last geometry verified across all participants remains valid
            // even if Control interrupted a handle drag or a release was lost.
            ended?(drag.windows, drag.start.frames, seam.frames)
        }
    }
    func hide() {
        stopHint()
        hideInteractive()
    }

    func hideInteractive() {
        interactive.hide(animated: options.motion)
        finishTracking()
        timer?.invalidate()
        timer = nil
        if panel.isVisible { panel.orderOut(nil) }
        if visible != nil && !controlled { setBackgroundCursor(false) }
        controlled = false
        controlledIndex = nil
        queuedPoint = nil
        grip.pressed = false
        grip.hoverCenter = nil
        hoverHandle = nil
        visible = nil
        drag = nil
        tracking = false
    }
    fileprivate func begin(at p: CGPoint) {
        guard let v = visible, let handle = v.hoverHandle(at: p), v.region.contains(probe(p)),
            VisibleSplit.at(probe(p), options: options) == v,
            !NSEvent.modifierFlags.contains(.control), AXIsProcessTrusted()
        else {
            hide()
            return
        }
        let seam = v.seam
        var windows: [Window] = []
        for (target, frame) in zip(v.targets, seam.frames) {
            guard let window = target.resolve(at: frame), window.frame == frame else {
                hide()
                return
            }
            windows.append(window)
        }
        timer?.invalidate()
        timer = nil
        began?()
        drag = (windows, seam, seam.coordinate(p))
        // Moving the window on each AX resize hands cursor control to the
        // newly exposed app. Keep a fixed strip and only redraw the grip.
        grip.pressed = true
        panel.setFrame(flip(seam.dragTrack(for: handle)), display: false)
        drawGrip(seam)
        grip.resizeCursor.set()
        // A lost mouse-up must not leave the larger tracking surface on screen.
        timer = MainLoop.timer(0.14, repeats: true) { [weak self] _ in
            if NSEvent.pressedMouseButtons & 1 == 0 { self?.hide() }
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
        guard !controlled else { return }
        grip.resizeCursor.set()
        apply(point)
    }
    private func apply(_ point: CGPoint) {
        guard let drag, let seam = visible?.seam else { return }
        let next = drag.start.moved(by: seam.coordinate(point) - drag.down)
        if next == seam { return }
        let windows = drag.windows
        guard windows.indices.allSatisfy({ windows[$0].frame == seam.frames[$0] }) else {
            hide()
            return
        }
        func resizeAll(_ index: Int) {
            if index < windows.count {
                windows[index].withImmediateFrameChanges { resizeAll(index + 1) }
            } else {
                applyResize(windows, from: seam, to: next)
            }
        }
        resizeAll(0)
    }
    private func applyResize(_ windows: [Window], from seam: SplitSeam, to next: SplitSeam) {
        let growFirst = seam.length(next.frames[0]) > seam.length(seam.frames[0])
        let first = 0..<seam.split
        let second = seam.split..<windows.count
        let shrinking = growFirst ? second : first
        let growing = growFirst ? first : second
        func rollback() {
            for i in windows.indices where windows[i].frame != seam.frames[i] {
                windows[i].apply(seam.frames[i])
            }
            hide()
        }
        // Every shrinking window must accept the same displacement. Use the most
        // restrictive app's minimum size before moving the opposite side.
        var excess: CGFloat = 0
        for i in shrinking {
            windows[i].setSize(next.frames[i].size)
            guard let accepted = windows[i].frame else { return rollback() }
            excess = max(excess, seam.length(accepted) - seam.length(next.frames[i]))
        }
        let actual = excess > 0 ? next.moved(by: growFirst ? -excess : excess) : next
        if excess > 0 {
            for i in shrinking where windows[i].frame?.size != actual.frames[i].size {
                windows[i].setSize(actual.frames[i].size)
            }
        }
        if actual != seam {
            for i in second { windows[i].setPosition(actual.frames[i].origin) }
            for i in growing { windows[i].setSize(actual.frames[i].size) }
        }
        guard windows.indices.allSatisfy({ windows[$0].frame == actual.frames[$0] }) else {
            return rollback()
        }
        visible?.seam = actual
        if !controlled { drawGrip(actual) }
    }
    fileprivate func end(at point: CGPoint) {
        guard drag != nil else { return }
        timer?.invalidate()
        timer = nil
        resize(at: point)
        finishTracking()
        hoverHandle = nil
        update()
    }
}

extension Divider {
    /// Only borrow a shared seam when the pressed edge belongs to the verified
    /// source window. Corners and free edges always remain independent.
    func beginControl(_ driver: AXFrameApplier) -> Bool {
        guard options.linkedControlResize, let target = WindowTarget(driver.window),
            !controlled, drag == nil
        else { return false }
        let point = driver.press
        let frame = driver.initial
        let half = options.spacing / 2
        var probe = point
        let vertical: Bool
        let first: Bool
        switch (driver.target.column, driver.target.row) {
        case (.start, .middle):
            probe.x = frame.minX - half
            vertical = true
            first = false
        case (.end, .middle):
            probe.x = frame.maxX + half
            vertical = true
            first = true
        case (.middle, .start):
            probe.y = frame.minY - half
            vertical = false
            first = false
        case (.middle, .end):
            probe.y = frame.maxY + half
            vertical = false
            first = true
        default: return false
        }
        guard let split = VisibleSplit.at(probe, options: options),
            split.seam.vertical == vertical, let i = split.targets.firstIndex(of: target),
            (i < split.seam.split) == first, split.seam.frames[i] == frame
        else { return false }
        var windows: [Window] = []
        for (id, bounds) in zip(split.targets, split.seam.frames) {
            guard let w = id.resolve(at: bounds), w.frame == bounds else { return false }
            windows.append(w)
        }
        controlledIndex = i
        controlled = true
        visible = split
        drag = (windows, split.seam, split.seam.coordinate(point))
        return true
    }

    func moveControl(to point: CGPoint, finished: Bool, show: @escaping (CGRect) -> Void) {
        guard controlled else { return }
        queuedPoint = point
        if finished {
            timer?.invalidate()
            timer = nil
            apply(point)
            hide()
            return
        }
        if timer == nil {
            timer = MainLoop.timer(1.0 / 120) { [weak self] _ in
                guard let self else { return }
                self.timer = nil
                guard self.controlled, let point = self.queuedPoint else { return }
                self.apply(point)
                guard let i = self.controlledIndex, let split = self.visible else { return }
                show(split.seam.frames[i])
                if self.options.divider { self.hint.display(split, animated: self.options.motion, pressed: true) }
            }
        }
    }

    func cancelControl() {
        guard controlled else { return }
        if let drag, let seam = visible?.seam, AXIsProcessTrusted(),
            drag.windows.indices.allSatisfy({ drag.windows[$0].frame == seam.frames[$0] })
        {
            for (window, frame) in zip(drag.windows, drag.start.frames) { window.apply(frame) }
            if drag.windows.indices.allSatisfy({ drag.windows[$0].frame == drag.start.frames[$0] }) {
                self.drag = nil
            }
        }
        hide()
    }
}
