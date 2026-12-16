import Cocoa

// The panel covers the handle at rest and stays stationary during a drag.
private final class Grip: NSView {
    weak var divider: Divider?
    var vertical = true { didSet { if vertical != oldValue { needsDisplay = true } } }
    private let bar = CALayer()
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        bar.cornerRadius = 2.5
        bar.borderWidth = 0.5
        bar.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
        bar.shadowColor = NSColor.black.cgColor
        bar.shadowOpacity = 0.24
        bar.shadowRadius = 4
        bar.shadowOffset = .zero
        layer?.addSublayer(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    private var length: CGFloat = 50
    private var stretch: Timer?
    var dragCenter: CGPoint? {
        didSet {
            if (oldValue == nil) != (dragCenter == nil) { transition(to: dragCenter == nil ? 50 : 62) }
            needsDisplay = true
        }
    }

    private func transition(to destination: CGFloat) {
        stretch?.invalidate()
        stretch = nil
        guard divider?.options.motion == true, window?.isVisible == true else {
            length = destination
            return
        }
        let initial = length
        let start = CACurrentMediaTime()
        stretch = MainLoop.timer(1.0 / 80, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let t = min(1, (CACurrentMediaTime() - start) / 0.135)
            self.length = destination + (initial - destination) * pow(1 - t, 3)
            self.needsDisplay = true
            if t >= 1 {
                timer.invalidate()
                self.stretch = nil
            }
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    var resizeCursor: NSCursor {
        if #available(macOS 15, *) { return vertical ? .columnResize : .rowResize }
        return vertical ? .resizeLeftRight : .resizeUpDown
    }
    var gapCursor: NSCursor {
        if #available(macOS 15, *) {
            return .frameResize(position: vertical ? .right : .bottom, directions: .all)
        }
        return resizeCursor
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: resizeCursor) }
    override func mouseEntered(with event: NSEvent) {
        resizeCursor.set()
        if dragCenter == nil { transition(to: 54) }
    }
    override func mouseExited(with event: NSEvent) {
        if dragCenter == nil { transition(to: 50) }
    }
    override func mouseMoved(with event: NSEvent) { resizeCursor.set() }
    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let pressed = dragCenter != nil
        // Leave a barely nontransparent tracking surface during the drag so
        // the app underneath won't reset the cursor. Only the small bar moves.
        layer?.backgroundColor = pressed ? NSColor.black.withAlphaComponent(1.0 / 255).cgColor : nil
        let center = dragCenter ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let size = vertical ? CGSize(width: 5, height: length) : CGSize(width: length, height: 5)
        bar.frame = CGRect(
            x: center.x - size.width / 2, y: center.y - size.height / 2,
            width: size.width, height: size.height)
        bar.backgroundColor = NSColor(white: (pressed ? 250.0 : 241.0) / 255, alpha: 1).cgColor
        if bar.shadowPath?.boundingBoxOfPath.size != size {
            bar.shadowPath = CGPath(roundedRect: bar.bounds, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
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
private struct VisibleSplit: Equatable {
    var seam: SplitSeam
    let targets: [WindowTarget]

    static func at(_ point: CGPoint, keeping old: VisibleSplit?, options: Preferences) -> VisibleSplit? {
        guard let screen = NSScreen.screens.first(where: { flip($0.frame).contains(point) })
        else { return nil }
        let windows = WindowTarget.visible()
        // The grip overlaps the windows slightly. Recheck the gap under its center.
        var probe = point
        if let handle = old?.seam.handle, handle.contains(point) {
            probe = CGPoint(x: handle.midX, y: handle.midY)
        }
        guard
            let split = SplitSeam.locate(
                at: probe, in: windows.map { $0.frame }, on: flip(screen.frame), spacing: options.spacing),
            !split.indices.contains(where: { options.excludes(windows[$0].target.pid) })
        else { return nil }
        return VisibleSplit(seam: split.seam, targets: split.indices.map { windows[$0].target })
    }
}

// A nonactivating NSPanel cannot normally update the background app's cursor.
// Limit this optional WindowServer property to our own connection while the
// handle is visible. If unavailable, keep AppKit cursor rects and never take focus.
private func setBackgroundCursor(_ enabled: Bool) {
    typealias Connection = @convention(c) () -> Int32
    typealias Property = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    let process = UnsafeMutableRawPointer(bitPattern: -2)
    guard let main = dlsym(process, "CGSMainConnectionID"),
        let set = dlsym(process, "CGSSetConnectionProperty")
    else { return }
    let id = unsafeBitCast(main, to: Connection.self)()
    _ = unsafeBitCast(set, to: Property.self)(
        id, id, "SetsCursorInBackground" as CFString, enabled ? kCFBooleanTrue : kCFBooleanFalse)
}

@MainActor
final class Divider {
    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
    private let grip = Grip()
    private var visible: VisibleSplit?
    private var drag: (windows: [Window], start: SplitSeam, down: CGFloat)?
    private var timer: Timer?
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
    private func update() {
        timer = nil
        guard drag == nil else { return }
        guard NSEvent.pressedMouseButtons == 0, !NSEvent.modifierFlags.contains(.control),
            let split = VisibleSplit.at(pointer, keeping: visible, options: options)
        else {
            hide()
            return
        }
        if visible != split {
            if visible == nil { setBackgroundCursor(true) }
            visible = split
            grip.vertical = split.seam.vertical
            panel.setFrame(flip(split.seam.handle), display: true)
            panel.invalidateCursorRects(for: grip)
            panel.orderFrontRegardless()
        }
        (split.seam.handle.contains(pointer) ? grip.resizeCursor : grip.gapCursor).set()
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
        finishTracking()
        timer?.invalidate()
        timer = nil
        if panel.isVisible { panel.orderOut(nil) }
        if visible != nil && !controlled { setBackgroundCursor(false) }
        controlled = false
        controlledIndex = nil
        queuedPoint = nil
        grip.dragCenter = nil
        visible = nil
        drag = nil
        tracking = false
    }
    fileprivate func begin(at p: CGPoint) {
        guard let v = visible, v.seam.handle.contains(p), VisibleSplit.at(p, keeping: v, options: options) == v,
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
        panel.setFrame(flip(seam.dragTrack), display: false)
        drawGrip(seam)
        grip.resizeCursor.set()
        // A lost mouse-up must not leave the larger tracking surface on screen.
        timer = MainLoop.timer(0.14, repeats: true) { [weak self] _ in
            if NSEvent.pressedMouseButtons & 1 == 0 { self?.hide() }
        }
    }
    private func drawGrip(_ seam: SplitSeam) {
        let handle = flip(seam.handle)
        grip.dragCenter = CGPoint(x: handle.midX - panel.frame.minX, y: handle.midY - panel.frame.minY)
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
        if let visible {
            panel.setFrame(flip(visible.seam.handle), display: true)
        }
        finishTracking()
        grip.dragCenter = nil
        moved()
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
        guard let split = VisibleSplit.at(probe, keeping: nil, options: options),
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
                if let i = self.controlledIndex, let seam = self.visible?.seam { show(seam.frames[i]) }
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
