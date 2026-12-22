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

// The active band is fixed to the exposed seam, never to the moving grip.
struct GripSpan {
    let lower: CGFloat
    let length: CGFloat

    var inset: CGFloat { length * 0.30 }

    func center(at position: CGFloat, fixed: Bool = false) -> CGFloat? {
        guard length > 0, position >= lower + inset, position <= lower + length - inset else { return nil }
        let middle = lower + length / 2
        let travel = fixed ? 0 : length * 0.12
        return min(max(position, middle - travel), middle + travel)
    }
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

    // macOS can hold a flush edge for about 33 pt of continued pointer
    // travel into its neighbor. Never hold when reversing or moving along it.
    func holdsFlushEdge(
        of source: WindowTarget, since anchor: CGPoint, from last: CGPoint, to point: CGPoint,
        tolerance: CGFloat = 0
    ) -> Bool {
        guard let index = targets.firstIndex(of: source), seam.contactGap(at: index) <= tolerance else { return false }
        let sign: CGFloat = index < seam.split ? 1 : -1
        let step = sign * (seam.coordinate(point) - seam.coordinate(last))
        let distance = sign * (seam.coordinate(point) - seam.coordinate(anchor))
        let lateral = seam.vertical ? point.y - anchor.y : point.x - anchor.x
        return step > 0 && distance <= 38 && abs(lateral) <= 2
    }

    var hitPadding: CGFloat = 14
    var widerRegion: CGRect = .null
    private(set) var widerCovers: [CGRect] = []
    var previewOnly = false

    func contains(_ point: CGPoint) -> Bool {
        region.contains(point) || (widerRegion.contains(point) && !widerCovers.contains { $0.contains(point) })
    }

    // Use the two real openings instead of a rectangular hit area over
    // the shorter gap's window. Convert to the unflipped panel coordinates.
    var staggeredAreas: (CGRect, CGRect, CGPath?)? {
        guard targets.count == 3 else { return nil }
        let frame = hoverFrame
        func local(_ area: CGRect) -> CGRect {
            let clipped = area.intersection(frame)
            guard !clipped.isEmpty else { return .zero }
            return CGRect(x: clipped.minX - frame.minX, y: frame.maxY - clipped.maxY,
                          width: clipped.width, height: clipped.height)
        }
        let wider = local(widerRegion)
        var mask: CGPath?
        // Mask only the visible part of the panel. A distant cover should
        // neither disable the junction nor require a masking layer.
        for cover in widerCovers {
            let cut = local(cover).intersection(wider)
            guard !cut.isEmpty else { continue }
            let path = mask ?? CGPath(rect: CGRect(origin: .zero, size: wider.size), transform: nil)
            mask = path.subtracting(CGPath(rect: cut.offsetBy(dx: -wider.minX, dy: -wider.minY), transform: nil))
        }
        return (local(region), wider, mask)
    }

    var panelFrame: CGRect {
        // When there is no empty gap, only the visible five-point bar should catch clicks.
        let extra = min(hitPadding, seam.gap == 0 ? 2 : max(0, (28 - seam.gap) / 2))
        return region.insetBy(dx: seam.vertical ? -extra : 0, dy: seam.vertical ? 0 : -extra)
    }

    private var gripSpan: GripSpan {
        seam.vertical ? GripSpan(lower: region.minY, length: region.height)
                      : GripSpan(lower: region.minX, length: region.width)
    }

    var hoverFrame: CGRect {
        let frame = targets.count == 3 ? region.union(widerRegion) : panelFrame
        return seam.vertical
            ? frame.insetBy(dx: 0, dy: gripSpan.inset)
            : frame.insetBy(dx: gripSpan.inset, dy: 0)
    }

    func hoverHandle(at point: CGPoint) -> CGRect? {
        guard targets.count != 3 || contains(point) else { return nil }
        let position = seam.vertical ? point.y : point.x
        guard let center = gripSpan.center(at: position, fixed: targets.count == 3) else { return nil }
        let anchor = seam.vertical ? CGPoint(x: point.x, y: center) : CGPoint(x: center, y: point.y)
        return seam.handle(at: anchor, in: region)
    }

    static func at(_ point: CGPoint, options: Preferences, snapshot: [WindowSwap.Surface]? = nil) -> VisibleSplit? {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { flip($0.frame).contains(point) }) else { return nil }
        let windows = snapshot ?? WindowTarget.visible(including: SettingsWindow.visibleTarget)
        return at(
            point, windows: windows, screen: flip(screen.frame), options: options,
            workArea: options.tilingArea(on: screen), otherScreens: screens.filter { $0 != screen }.map { flip($0.frame) })
    }

    // Preserve stack indices for clipping, but never let Settings become a
    // resize target or invalidate an exposed segment by covering its midpoint.
    private static func candidateFrames(_ windows: [WindowSwap.Surface]) -> [CGRect] {
        return windows.indices.map { i in
            let (target, frame) = windows[i]
            guard target.canParticipate else { return .zero }
            // Internal controls can cover a row probe without reaching
            // the seam. Keep the original stack for actual occlusion.
            if min(frame.width, frame.height) < 64,
               let behind = windows[(i + 1)...].first(where: { $0.frame.contains(frame.center) }),
               behind.target.pid == target.pid, behind.frame.insetBy(dx: 0.5, dy: 0.5).contains(frame) {
                return .zero
            }
            return frame
        }
    }

    static func live(
        for index: Int, windows: [WindowSwap.Surface], screen: CGRect, options: Preferences,
        workArea: CGRect? = nil, otherScreens: [CGRect] = [], includeApproach: Bool = false
    ) -> VisibleSplit? {
        let matches = liveAll(
            for: index, windows: windows, screen: screen, options: options,
            workArea: workArea, otherScreens: otherScreens, includeApproach: includeApproach)
        return matches.first(where: { !$0.previewOnly && $0.seam.gap <= SplitSeam.maximumGap(options.spacing) })
            ?? matches.min { $0.seam.gap < $1.seam.gap }
    }

    static func at(
        _ point: CGPoint, windows: [WindowSwap.Surface], screen: CGRect, options: Preferences,
        workArea: CGRect? = nil, otherScreens: [CGRect] = [], previewLimit: CGFloat? = nil
    ) -> VisibleSplit? {
        let frames = candidateFrames(windows)
        func match(horizontalOnly: Bool) -> VisibleSplit? {
            guard let split = SplitSeam.locate(
                at: point, in: frames, on: screen, spacing: options.spacing,
                workArea: workArea, otherScreens: otherScreens, previewLimit: previewLimit,
                horizontalOnly: horizontalOnly),
                !split.indices.contains(where: { options.excludes(windows[$0].target) })
            else { return nil }
            return exposed(split, at: point, windows: windows)
        }
        guard let first = match(horizontalOnly: false) else { return nil }
        // A flush T's horizontal grip can coincide with the inactive end
        // of the vertical pair. Keep the usual priority everywhere else.
        guard first.seam.vertical, first.targets.count == 2, windows.count >= 3,
            min(point.y - first.region.minY, first.region.maxY - point.y) <= 0.5,
            first.hoverHandle(at: point) == nil,
            let main = match(horizontalOnly: true), main.targets.count == 3,
            first.targets.allSatisfy(main.targets.contains), main.hoverHandle(at: point) != nil
        else { return first }
        return main
    }

    private static func exposed(
        _ split: (seam: SplitSeam, indices: [Int]), at point: CGPoint, windows: [WindowSwap.Surface]
    ) -> VisibleSplit? {
        let covers = windows.indices.prefix(upTo: split.indices.max() ?? 0)
            .filter { !split.indices.contains($0) }.map { windows[$0].frame }
        let seam = split.seam
        let anchor = seam.vertical ? CGPoint(x: seam.strip.midX, y: point.y)
                                   : CGPoint(x: point.x, y: seam.strip.midY)
        guard let region = seam.exposedStrip(at: anchor, covers: covers) else { return nil }
        var result = VisibleSplit(seam: split.seam, targets: split.indices.map { windows[$0].target }, region: region)
        let wider = seam.widerStrip
        if !wider.isNull {
            let span = seam.vertical
                ? CGRect(x: wider.minX, y: region.minY, width: wider.width, height: region.height)
                : CGRect(x: region.minX, y: wider.minY, width: region.width, height: wider.height)
            let opening = wider.intersection(span)
            if !opening.isEmpty {
                result.widerRegion = opening
                result.widerCovers = covers.filter { $0.intersects(opening) }
            }
        }
        guard result.contains(point) else { return nil }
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

// This stack drives a noninteractive hint only. Pressing the actual handle
// still resolves the live windows and the exposed seam again.
struct NativeHintSnapshot: Sendable {
    private let stack: [WindowSwap.Surface]
    let index: Int
    var source: WindowSwap.Surface { stack[index] }

    init?(source: WindowTarget, in stack: [WindowSwap.Surface]) {
        guard let index = stack.firstIndex(where: { $0.target == source }) else { return nil }
        self.stack = stack
        self.index = index
    }

    // Native resize handles extend beyond the visible window. An AX hit
    // inside the next window must not redirect the hint to that window.
    init?(press: CGPoint, in stack: [WindowSwap.Surface]) {
        guard let index = stack.firstIndex(where: {
            $0.frame.insetBy(dx: -8, dy: -8).contains(press)
        }) else { return nil }
        self.stack = stack
        self.index = index
    }

    func changed(_ window: WindowTarget?, frame: CGRect?) -> Bool {
        guard window == source.target, let frame, frame.isUsable else { return false }
        return !frame.matchesPlacement(source.frame, tolerance: 2)
    }

    // Do not spend the first in-range tick on prediction alone. This uses
    // only the press snapshot; the measured, exposed seam still decides.
    func entersRange(from previous: CGRect, press: CGPoint, point: CGPoint, spacing: CGFloat) -> Bool {
        let projected = source.frame.offsetBy(dx: point.x - press.x, dy: point.y - press.y)
        return stack.indices.contains { i in
            i != index && SplitSeam.probe(for: projected, beside: stack[i].frame, spacing: spacing) != nil
                && SplitSeam.probe(for: previous, beside: stack[i].frame, spacing: spacing) == nil
        }
    }

    // Visual estimate only. A new seam still requires an observed frame.
    func preview(
        from press: CGPoint, to point: CGPoint, measured: (point: CGPoint, frame: CGRect)? = nil,
        moving: Bool = false
    ) -> [WindowSwap.Surface] {
        updating(projectedFrame(from: press, to: point, measured: measured, moving: moving))
    }

    func projectedFrame(
        from press: CGPoint, to point: CGPoint, measured: (point: CGPoint, frame: CGRect)? = nil,
        moving: Bool
    ) -> CGRect {
        // Native alignment can change the distance from the pointer to the
        // window. Keep the original edge hit but rebase travel after a read.
        let start = measured?.frame ?? source.frame
        let origin = measured?.point ?? press
        let dx = point.x - origin.x, dy = point.y - origin.y
        func edge(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> ResizeTarget.Band {
            abs(value - lower) <= 8 ? .start : abs(value - upper) <= 8 ? .end : .middle
        }
        let target = ResizeTarget(column: edge(press.x, source.frame.minX, source.frame.maxX),
                                  row: edge(press.y, source.frame.minY, source.frame.maxY))
        if moving || target == .move { return start.offsetBy(dx: dx, dy: dy) }
        let size = CGSize(width: max(1, start.width + dx * CGFloat(target.column.rawValue)),
                          height: max(1, start.height + dy * CGFloat(target.row.rawValue)))
        return target.anchored(size: size, in: start)
    }

    @MainActor
    func confirmsContact(
        frame: CGRect, from press: CGPoint, request: CGPoint, latest: CGPoint, moving: Bool,
        observed: [VisibleSplit], matches: ([WindowSwap.Surface]) -> [VisibleSplit]
    ) -> Bool {
        let current = projectedFrame(from: press, to: latest, moving: moving)
        if frame == current { return true }
        guard !observed.isEmpty else { return false }
        // A handle inset or rounding can move an edge by a point or two.
        // A read stuck at the request (or moving back) is not confirmation.
        let prior = projectedFrame(from: press, to: request, moving: moving)
        func tracks(_ from: CGFloat, _ actual: CGFloat, _ to: CGFloat) -> Bool {
            abs(actual - to) <= 2 && (from == to || (actual - from) * (to - from) > 0)
        }
        guard prior != current,
              tracks(prior.minX, frame.minX, current.minX), tracks(prior.maxX, frame.maxX, current.maxX),
              tracks(prior.minY, frame.minY, current.minY), tracks(prior.maxY, frame.maxY, current.maxY)
        else { return false }
        // Reuse the same stack and visibility rules. The extra match is
        // confined to short, overlapping reads near an actual contact.
        let expected = matches(updating(current))
        return observed.count == expected.count && observed.allSatisfy { split in
            !split.previewOnly && expected.contains {
                !$0.previewOnly && SeamArrival.Pair($0) == SeamArrival.Pair(split)
            }
        }
    }

    // Quartz takes raw window IDs. Validate the one requested window before
    // substituting its visible geometry for a lagging accessibility read.
    func entryFrame(describe: (CFArray) -> CFArray? = { CGWindowListCreateDescriptionFromArray($0) }) -> CGRect? {
        let target = source.target
        var id = UnsafeRawPointer(bitPattern: UInt(target.number))
        guard id != nil, let ids = CFArrayCreate(nil, &id, 1, nil),
              let rows = describe(ids) as? [[String: Any]], rows.count == 1,
              let row = rows.first, row["kCGWindowIsOnscreen"] as? Bool == true,
              row["kCGWindowLayer"] as? Int == 0,
              let frame = target.presentedFrame(in: row), frame.size == source.frame.size
        else { return nil }
        return frame
    }

    func updating(_ frame: CGRect?) -> [WindowSwap.Surface] {
        guard let frame, frame.isUsable else { return [] }
        var windows = stack
        windows[index].frame = frame
        return windows
    }
}

// A mouse event can precede the WindowServer commit by several refreshes.
// Keep checking briefly after the last movement, including after a failed read.
struct NativeHintClock {
    enum Step { case follow, check, idle }
    private(set) var point = CGPoint.zero
    private(set) var generation = 0
    private var rendered: Int?
    var hasPendingMove: Bool { rendered != generation }
    private var travel = CGVector.zero
    private(set) var reversal = 0
    private(set) var slow = false

    enum Use { case present, anchor, evidence }

    func use(request: Self, elapsed: TimeInterval, interval: TimeInterval) -> Use {
        guard reversal == request.reversal else { return .evidence }
        if elapsed > 2 * interval {
            // Even on a consistently slow display, a second stationary check
            // must eventually correct the preview. Never do this across input.
            return generation == request.generation && request.checks >= 2 ? .present : .evidence
        }
        if generation != request.generation, elapsed >= interval || rendered != request.rendered {
            return .anchor
        }
        return .present
    }
    func contactUse(request: Self, elapsed: TimeInterval, interval: TimeInterval,
                    matchesLatest: @autoclosure () -> Bool) -> Use {
        let result = use(request: request, elapsed: elapsed, interval: interval)
        if result == .present, request.generation != generation, !matchesLatest() { return .anchor }
        return result
    }

    // Input may lead the compositor. Keep AX on the first crossing and
    // substitute at most one later slot if the same approach is unresolved.
    private var pendingEntry: Int?
    private(set) var sampledEntry = false

    mutating func sampleEntry(entering: Bool) -> Bool {
        guard entering, !slow, !sampledEntry else {
            pendingEntry = nil
            return false
        }
        defer { pendingEntry = reversal }
        sampledEntry = pendingEntry == reversal
        return sampledEntry
    }

    private var stoppedAt: TimeInterval = 0
    private var checks = 0
    private var resumeAt: TimeInterval = 0

    func canRead(at now: TimeInterval) -> Bool { now >= resumeAt }

    mutating func completed(at now: TimeInterval, elapsed: TimeInterval, interval: TimeInterval, empty: Bool) {
        // Avoid back-to-back slow calls. The pointer continues to animate.
        slow = elapsed >= interval || empty
        if empty { resumeAt = now + 0.08 }
        else if elapsed > interval / 2 { resumeAt = now + min(0.05, elapsed * 2) }
    }

    mutating func move(to current: CGPoint) {
        guard point != current else { return }
        if generation > 0 {
            let dx = current.x - point.x, dy = current.y - point.y
            if dx * travel.dx < 0 || dy * travel.dy < 0 {
                reversal &+= 1
                resumeAt = 0
            }
            if dx != 0 { travel.dx = dx }
            if dy != 0 { travel.dy = dy }
        }
        generation &+= 1
        point = current
    }

    mutating func advance(canCheck: Bool, now: TimeInterval) -> Step {
        if rendered != generation {
            rendered = generation
            stoppedAt = now
            checks = 0
            return .follow
        }
        let delays = [0.0, 0.055, 0.14]
        guard canCheck, checks < delays.count, now - stoppedAt >= delays[checks] else { return .idle }
        checks += 1
        return .check
    }
}

extension WindowTarget {
    // Only the pressed window, on a worker. AX may lag the compositor during
    // native tracking, and currentFrame would enumerate the whole desktop.
    var presentedFrame: CGRect? {
        guard number != 0,
            let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
            let row = rows.first
        else { return nil }
        return presentedFrame(in: row)
    }

    func presentedFrame(in row: [String: Any]) -> CGRect? {
        guard row["kCGWindowOwnerPID"] as? pid_t == pid,
            row["kCGWindowNumber"] as? CGWindowID == number,
            let bounds = row["kCGWindowBounds"] as? [String: Any],
            let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.isUsable
        else { return nil }
        return rect
    }
}

// AX can repeat the window position from several input events ago, even
// when the read itself completes quickly. Match it to the original grab,
// never to the pointer that happened to be current when we issued the read.
struct NativeGrabHistory {
    private var history: [(point: CGPoint, time: TimeInterval)] = []
    private var next = 0
    private var verifiedAt = -Double.infinity
    private var lastMove = -Double.infinity
    private var latest = CGPoint.zero
    // A fast AX call can repeat the same rectangle for many input events.
    // Remember which coordinates matched when it first arrived, before a
    // high-rate mouse can evict the corresponding input from the ring.
    private var reference: (point: CGPoint, x: TimeInterval, y: TimeInterval, drawn: CGPoint)?
    private var repeatsReference = false
    private var verifiedRest = false
    private var uncoupledRest: (point: CGPoint, time: TimeInterval)?
    private var alignedVertical: Bool?
    private var outward: CGFloat = 0
    private var ambiguousGrab: CGPoint?
    private var travelAt = -Double.infinity
    private var candidate: (reference: CGFloat, delta: CGFloat, time: TimeInterval)?
    private var correction = CGVector.zero
    private var lastTurn = -Double.infinity

    mutating func reset() { self = Self() }

    mutating func invalidatePreview(at now: TimeInterval) {
        travelAt = -.infinity
        lastTurn = now
    }

    private var previous: (frame: CGRect, source: WindowTarget, seams: [VisibleSplit], limit: CGFloat)?
    private(set) var flushAnchor: CGPoint?

    func adjustedPress(_ press: CGPoint) -> CGPoint {
        CGPoint(x: press.x - correction.dx, y: press.y - correction.dy)
    }

    @MainActor
    mutating func recordContact(
        _ frame: CGRect, source: WindowTarget, seams: [VisibleSplit], limit: CGFloat = SplitSeam.maximumGap(10)
    ) {
        // One sample at zero may simply be a window crossing the join.
        previous = (frame, source, seams, limit)
        // A short arm can touch the long window without completing a T.
        // It still constrains the drag, but never authorizes a shared grip.
        for seam in seams {
            guard let i = seam.targets.firstIndex(of: source), seam.seam.contactGap(at: i) <= 2 else { continue }
            if alignedVertical != seam.seam.vertical { candidate = nil }
            outward = i < seam.seam.split ? -1 : 1
            alignedVertical = seam.seam.vertical
        }
    }

    mutating func move(to point: CGPoint, now: TimeInterval) {
        // The resting point remained current until this input, even if the
        // last move was seconds ago. Retain it only after a stationary read
        // confirmed the original grab; a changed offset must be recalibrated.
        if now - lastMove >= 0.055 {
            invalidatePreview(at: now)
            repeatsReference = false
        }
        if verifiedRest {
            verifiedRest = false
            if abs(point.x - latest.x) <= 24, abs(point.y - latest.y) <= 24 {
                history[next == 0 ? history.count - 1 : next - 1].time = now
                verifiedAt = now
            } else {
                // A large first step does not authorize a large projection.
                // The previous resting frame can still arrive late.
                uncoupledRest = (latest, now)
                verifiedAt = -.infinity
            }
        }
        latest = point
        lastMove = now
        if history.count < 32 { history.append((point, now)) }
        else {
            history[next] = (point, now)
            next = (next + 1) % history.count
        }
    }

    func previewInput(at now: TimeInterval) -> CGPoint? {
        if follows(at: now) { return latest }
        guard repeatsReference, let reference, now - lastMove < 0.055 else { return nil }
        // One expired axis must neither advance nor jump back to the old
        // frame. Once both expire the measurement takes over again.
        guard now - max(reference.x, reference.y) <= 0.18 else { return nil }
        var point = reference.drawn
        if now - reference.x <= 0.18 { point.x = latest.x }
        if now - reference.y <= 0.18 { point.y = latest.y }
        return point == reference.point ? nil : point
    }

    mutating func recordPreview(_ point: CGPoint) {
        if repeatsReference { reference?.drawn = point }
    }

    func follows(at now: TimeInterval) -> Bool {
        now - max(verifiedAt, travelAt) <= 0.18 && now - lastMove < 0.055
    }

    @MainActor
    func arrivingContacts(
        _ frame: CGRect, snapshot: NativeHintSnapshot, press: CGPoint, now: TimeInterval,
        observed: [VisibleSplit], limit: CGFloat, matches: ([WindowSwap.Surface]) -> [VisibleSplit]
    ) -> [VisibleSplit] {
        // A newly measured edge can prove entry even when AX is one input
        // behind. Never promote it to the current grab or infer departure.
        guard !observed.isEmpty, previous?.frame != frame else { return [] }
        let down = adjustedPress(press)
        guard history.contains(where: {
            $0.time > lastTurn && now - $0.time < 0.055 &&
                snapshot.projectedFrame(from: down, to: $0.point, moving: true) == frame
        }) else { return [] }
        let current = snapshot.projectedFrame(from: down, to: latest, moving: true)
        let expected = matches(snapshot.updating(current))
        let prior = previous?.frame ?? snapshot.source.frame
        return observed.filter { split in
            guard !split.previewOnly, let i = split.targets.firstIndex(of: snapshot.source.target) else { return false }
            let seam = split.seam
            let sign: CGFloat = i < seam.split ? -1 : 1
            let gap = seam.contactGap(at: i)
            let progress = sign * (seam.coordinate(prior.origin) - seam.coordinate(frame.origin))
            let remaining = sign * (seam.coordinate(frame.origin) - seam.coordinate(current.origin))
            return (0...limit).contains(gap) && progress > 0 && remaining >= 0 && remaining <= gap &&
                expected.contains { !$0.previewOnly && SeamArrival.Pair($0) == SeamArrival.Pair(split) }
        }
    }

    @MainActor
    mutating func isEarlier(
        _ frame: CGRect, original: CGRect, press: CGPoint, now: TimeInterval,
        freeMove: Bool = false, allowTravel: @autoclosure () -> Bool = false
    ) -> Bool {
        // Pausing stops drawing at 55 ms. Do not promote a known old
        // contact to a fresh one until the final stationary check.
        let pause = now - lastMove
        if freeMove, repeatsReference, pause >= 0.055, pause < 0.14,
           let reference, let previous, previous.frame == frame,
           previous.seams.contains(where: { split in
               guard !split.previewOnly, let i = split.targets.firstIndex(of: previous.source) else { return false }
               let seam = split.seam
               let gap = seam.contactGap(at: i)
               let time = seam.vertical ? reference.x : reference.y
               let delta = seam.coordinate(latest) - seam.coordinate(reference.point)
               let projected = gap + (i < seam.split ? -delta : delta)
               // Both pulling apart and crossing through can leave the contact range.
               return now - time <= 0.18 && gap <= previous.limit
                   && !(0...previous.limit).contains(projected)
           }) { return true }
        travelAt = -.infinity
        repeatsReference = false
        flushAnchor = nil
        verifiedRest = false
        if !freeMove || previous?.frame != frame || now - lastMove >= 0.055 { reference = nil }
        guard frame.size == original.size, lastMove.isFinite else {
            verifiedAt = -.infinity
            return false
        }
        let down = adjustedPress(press)
        let grab = CGPoint(x: down.x + frame.minX - original.minX, y: down.y + frame.minY - original.minY)
        func matches(_ p: CGPoint) -> Bool {
            abs(p.x - grab.x) <= 1 && abs(p.y - grab.y) <= 1
        }
        if matches(latest) {
            if freeMove { reference = (grab, lastMove, lastMove, grab) }
            uncoupledRest = nil
            verifiedRest = now - lastMove >= 0.055
            verifiedAt = lastMove
            return false
        }
        guard now - lastMove < 0.14 else {
            verifiedAt = -.infinity
            return false
        }
        if let previous, previous.frame == frame, previous.seams.contains(where: {
            $0.holdsFlushEdge(of: previous.source, since: grab, from: grab, to: latest, tolerance: 1)
        }) {
            // The same real edge survived further pointer travel. Preserve
            // the true contact point, not the deeper pointer at confirmation.
            flushAnchor = grab
            verifiedAt = -.infinity
            return false
        }
        if let rest = uncoupledRest, now - rest.time <= 0.18, matches(rest.point) {
            return true
        }
        uncoupledRest = nil
        if let prior = history.first(where: { now - $0.time <= 0.18 && matches($0.point) }) {
            if freeMove, reference == nil { reference = (grab, prior.time, prior.time, grab) }
            verifiedAt = max(verifiedAt, prior.time)
            return true
        }
        if calibrate(grab, now: now, allowTravel: allowTravel) { return true }
        verifiedAt = -.infinity
        guard freeMove, now - lastMove < 0.055 else { return false }
        if reference?.point != grab {
            var x = -Double.infinity, y = -Double.infinity
            for item in history where now - item.time <= 0.18 {
                if abs(item.point.x - grab.x) <= 1 { x = max(x, item.time) }
                if abs(item.point.y - grab.y) <= 1 { y = max(y, item.time) }
            }
            reference = (grab, x, y, grab)
            return false
        }
        // Never combine two input times into an observed window. Only
        // the passive preview may move independently on the supported axes.
        repeatsReference = true
        if previewInput(at: now) != nil { return true }
        repeatsReference = false
        return false
    }

    // After a system hold the grab may change along its normal. Use the
    // unaffected coordinate as a timestamp only when it identifies a unique
    // point. Repeated copies of one stale frame cannot confirm an offset.
    private mutating func calibrate(_ grab: CGPoint, now: TimeInterval, allowTravel: () -> Bool) -> Bool {
        guard let vertical = alignedVertical else { return false }
        let reference = vertical ? grab.y : grab.x
        let normal = vertical ? grab.x : grab.y
        let offset = vertical ? correction.dx : correction.dy
        var match: (position: CGFloat, time: TimeInterval)?
        let current = vertical ? latest.x : latest.y
        let crossMoved = abs((vertical ? latest.y : latest.x) - reference) > 1
        var departing = crossMoved
        var oldest = Double.infinity
        var below = false, above = false
        var agrees = true
        for item in history where now - item.time <= 0.18 {
            let cross = vertical ? item.point.y : item.point.x
            guard abs(cross - reference) <= 1 else { continue }
            let position = vertical ? item.point.x : item.point.y
            // A long axis-aligned approach can have many equal cross
            // coordinates. Only feasible offsets can make the match ambiguous.
            let delta = normal - position
            guard abs(delta) <= 6, abs(offset + delta) <= 6 else { continue }
            // Two adjacent diagonal inputs can bracket a rounded sample.
            // They may confirm a prior unique offset only if both agree
            // with it within the same one-point measurement tolerance.
            if let prior = candidate, agrees {
                agrees = abs(prior.delta - delta) <= 1
            }
            below = below || cross < reference
            above = above || cross > reference
            oldest = min(oldest, item.time)
            if (current - position) * outward <= 0 { departing = false }
            if match != nil { ambiguousGrab = grab }
            match = (position, item.time)
        }
        guard let match else { return false }
        // Every feasible point precedes this diagonal exit. Their offsets
        // disagree, so follow only the unmodified grab. Aging out a point
        // cannot turn another copy of the same frame into a calibration.
        if ambiguousGrab == grab {
            guard oldest >= lastTurn else { return false }
            if agrees, below, above, let prior = candidate, prior.time >= lastTurn,
                now - prior.time <= 0.18, abs(prior.reference - reference) > 2 {
                confirm(prior.delta, vertical: vertical)
                verifiedAt = oldest
                return true
            }
            guard departing, allowTravel() else { return false }
            verifiedAt = -.infinity
            travelAt = oldest
            return true
        }
        let delta = normal - match.position
        if let prior = candidate, now - prior.time <= 0.18, abs(prior.delta - delta) <= 1 {
            if abs(prior.reference - reference) > 2 {
                confirm(delta, vertical: vertical)
            }
        } else {
            candidate = (reference, delta, now)
        }
        verifiedAt = max(verifiedAt, match.time)
        return true
    }

    private mutating func confirm(_ delta: CGFloat, vertical: Bool) {
        if vertical { correction.dx += delta } else { correction.dy += delta }
        alignedVertical = nil
        candidate = nil
        ambiguousGrab = nil
    }
}

/// The pointer may continue into a flush join while the window stays still.
/// Only consume travel perpendicular to that edge. Along-edge travel and the
/// other axis of a corner drag must keep updating independently.
struct NativeHintTracking {
    private struct Hold {
        let anchor: CGFloat
        let sign: CGFloat
        var confirmed: CGFloat = 0

        mutating func observe(_ position: CGFloat) {
            confirmed = max(confirmed, min(38, sign * (position - anchor)))
        }

        func advance(to current: CGFloat, from previous: inout CGFloat) -> Bool {
            let inward = sign * (current - anchor)
            // Crossing the confirmed hold in one tick must equal visiting
            // the anchor first. Only travel beyond it moves the window.
            if confirmed > 0, inward < 0 {
                previous = anchor
                return false
            }
            guard (confirmed > 0 && inward <= confirmed)
                || (sign * (current - previous) >= 0 && inward <= 38) else { return false }
            previous = current
            return true
        }
    }

    private(set) var sample: (point: CGPoint, frame: CGRect)?
    private var horizontal: Hold?
    private var vertical: Hold?
    private(set) var moving = false
    var freeMove: Bool { moving && horizontal == nil && vertical == nil }
    private var observedAt = -Double.infinity
    // Inclusive pointer bounds for retaining every measured contact. Crossing
    // either axis needs a single shared read, even with a verified grab.
    private var lower = CGPoint.zero
    private var upper = CGPoint.zero
    private var flushMin = CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity)
    private var flushMax = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
    private var previewInset = CGVector.zero

    // Only constrain the normal axis until the read tells us whether
    // macOS held or crossed the seam. A real overlap clears these bounds.
    func previewPoint(_ point: CGPoint) -> CGPoint {
        func bounded(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat, _ inset: CGFloat) -> CGFloat {
            let result = min(high, max(low, value))
            guard result != value, abs(result - value) <= 38 else { return value }
            // A single narrow-gap reading refines only an already clamped
            // drawing. Keep the physical crossing and sampling limits intact.
            return (result - value) * inset > 0 ? result + inset : result
        }
        return CGPoint(x: bounded(point.x, flushMin.x, flushMax.x, previewInset.dx),
                       y: bounded(point.y, flushMin.y, flushMax.y, previewInset.dy))
    }

    func followsGrab(_ original: CGRect, press: CGPoint, point: CGPoint, now: TimeInterval) -> Bool {
        point.x >= lower.x && point.x <= upper.x && point.y >= lower.y && point.y <= upper.y
            && point.x > flushMin.x && point.x < flushMax.x && point.y > flushMin.y && point.y < flushMax.y
            && canDrawGrab(original, press: press, point: point, now: now)
    }

    // Translate only to a received pointer position. The original grab must
    // still agree with the last real frame, including on the stationary axis.
    func canDrawGrab(_ original: CGRect, press: CGPoint, point: CGPoint, now: TimeInterval) -> Bool {
        guard freeMove, let sample,
            now - observedAt <= 0.025, original.size == sample.frame.size,
            abs(point.x - sample.point.x) <= 24, abs(point.y - sample.point.y) <= 24
        else { return false }
        return abs(sample.frame.minX - original.minX - (sample.point.x - press.x)) <= 1
            && abs(sample.frame.minY - original.minY - (sample.point.y - press.y)) <= 1
    }

    mutating func classify(start: CGRect, frame: CGRect) {
        if start.size != frame.size {
            moving = false
        } else if !start.matchesPlacement(frame, tolerance: 2) {
            // A title bar can be within the eight-point resize margin.
            moving = true
        }
    }

    // A delayed source position is not a new base for travel. It still
    // tells us where the stationary peer is, in original grab coordinates.
    @MainActor
    mutating func recordBoundary(at point: CGPoint, source: WindowTarget, seams: [VisibleSplit]) {
        guard freeMove else { return }
        previewInset = .zero
        for split in seams {
            guard let i = split.targets.firstIndex(of: source) else { continue }
            let gap = split.seam.contactGap(at: i)
            let leading = i < split.seam.split
            if split.previewOnly && gap == 1 {
                if split.seam.vertical { previewInset.dx = leading ? -gap : gap }
                else { previewInset.dy = leading ? -gap : gap }
            }
            if split.seam.vertical {
                if leading { flushMax.x = point.x + gap } else { flushMin.x = point.x - gap }
            } else {
                if leading { flushMax.y = point.y + gap } else { flushMin.y = point.y - gap }
            }
        }
    }

    @MainActor
    mutating func accept(
        _ frame: CGRect, at point: CGPoint, source: WindowTarget, seams: [VisibleSplit],
        limit: CGFloat = SplitSeam.maximumGap(10), flushAnchor: CGPoint? = nil, now: TimeInterval = CACurrentMediaTime()
    ) {
        observedAt = now
        lower = CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity)
        upper = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
        previewInset = .zero
        flushMin = lower
        flushMax = upper
        var x: Hold?
        var y: Hold?
        for split in seams {
            guard let index = split.targets.firstIndex(of: source) else { continue }
            let sign: CGFloat = index < split.seam.split ? 1 : -1
            let gap = split.seam.contactGap(at: index)
            // A held edge consumes pointer travel. The prediction boundary
            // must stay at the same anchor even if the next read is late.
            let held = gap == 0 || (gap == 1 && flushAnchor.map {
                split.holdsFlushEdge(of: source, since: $0, from: $0, to: point, tolerance: 1)
            } == true)
            if held {
                if split.seam.vertical {
                    x = horizontal?.sign == sign ? horizontal : Hold(anchor: flushAnchor?.x ?? point.x, sign: sign)
                } else {
                    y = vertical?.sign == sign ? vertical : Hold(anchor: flushAnchor?.y ?? point.y, sign: sign)
                }
            }
            if split.seam.vertical {
                let edge = held ? (x?.anchor ?? point.x) : point.x + sign * gap
                if sign > 0 { flushMax.x = edge } else { flushMin.x = edge }
            } else {
                let edge = held ? (y?.anchor ?? point.y) : point.y + sign * gap
                if sign > 0 { flushMax.y = edge } else { flushMin.y = edge }
            }
            if !split.previewOnly, gap <= limit {
                let remaining = limit - gap
                if split.seam.vertical {
                    if sign > 0 { lower.x = point.x - remaining } else { upper.x = point.x + remaining }
                } else {
                    if sign > 0 { lower.y = point.y - remaining } else { upper.y = point.y + remaining }
                }
            }
        }
        x?.observe(point.x)
        y?.observe(point.y)
        horizontal = x
        vertical = y
        sample = (point, frame)
    }

    mutating func advance(to point: CGPoint) -> Bool {
        guard var previous = sample else { return false }
        var unlocked = false
        if let hold = horizontal, !hold.advance(to: point.x, from: &previous.point.x) {
            horizontal = nil
            unlocked = true
        }
        if let hold = vertical, !hold.advance(to: point.y, from: &previous.point.y) {
            vertical = nil
            unlocked = true
        }
        sample = previous
        return unlocked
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
            self.syncGrip(at: self.pointer)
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
    private var pointer: CGPoint {
        let loc = NSEvent.mouseLocation
        return CGPoint(x: loc.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - loc.y)
    }
    func moved() {
        guard drag == nil, pendingHover == nil else { return }
        if visible != nil { return follow(pointer) }
        guard timer == nil else { return }
        tracking = true
        timer = MainLoop.timer(0.075, repeats: false) { [weak self] _ in
            self?.update()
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
        let point = pointer
        guard split.hoverFrame.contains(point) else { return hideInteractive() }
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
        let point = pointer
        guard !panel.ignoresMouseEvents, footprint?.contains(point) == true,
              split.contains(probe(point)), split.hoverHandle(at: point) != nil else { return false }
        grip.ensureCursor(recheck: true)
        return true
    }

    // Queued tracking events can straddle both edges of a 5 pt bar.
    // Only clicks and drags need historical event coordinates.
    fileprivate func followPointer(entering: Bool = false) {
        follow(pointer, entering: entering)
    }

    private func follow(_ point: CGPoint, entering: Bool = false) {
        guard drag == nil, let split = visible else { return }
        guard NSEvent.pressedMouseButtons == 0, split.contains(probe(point)),
              let handle = split.hoverHandle(at: point) else {
            return hideInteractive()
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
        let point = pointer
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
        var floating: [WindowTarget.Floating] = []
        let windows = WindowTarget.stack(including: SettingsWindow.visibleTarget) { floating.append($0) }
        guard let v = visible, v.hoverFrame.contains(p), v.contains(probe(p)),
            VisibleSplit.at(probe(p), options: options, snapshot: windows) == v,
            !options.matchesDrag(CGEventFlags(rawValue: UInt64(NSEvent.modifierFlags.rawValue))), AXIsProcessTrusted()
        else {
            hide()
            return
        }
        var pressed = v.neighbors(in: windows)
        guard let proof = GripHit.verified(floating, at: [handle.center], in: windows, pairs: pressed.pairs,
                                          hit: { GripHit.read($0, grip: panel) }) else {
            LinkedResize.log.notice("Floating hit or unknown at press")
            return hide()
        }
        let seam = v.seam
        timer?.invalidate()
        timer = nil
        // A second press can arrive before the lost mouse-up timer fires.
        drag = nil
        guide?.hide()
        guide = nil
        handleDrag = LinkedHandleDrag(start: seam, press: p)
        began?()
        pressed.required = proof.required
        let session = LinkedResize(v.targets, seam: seam, pressed: pressed,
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
        guard handleDrag?.moved == true, let split = visible, let press = handleDrag?.press,
            let handle = hoverHandle, let seam = handleDrag?.move(to: point),
            seam != split.seam, let screen = NSScreen.at(press) else {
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
        // A different app can cover the original grip or the proposed
        // landing while we drag. Recheck this exact group before writing.
        var floating: [WindowTarget.Floating] = []
        let windows = WindowTarget.stack(including: SettingsWindow.visibleTarget) { floating.append($0) }
        guard VisibleSplit.at(probe(press), windows: windows, screen: flip(screen.frame), options: options,
            workArea: options.tilingArea(on: screen),
            otherScreens: NSScreen.screens.filter { $0 != screen }.map { flip($0.frame) }) == split else {
            LinkedResize.log.notice("Original split changed")
            return hide()
        }
        guard var plan = split.landing(at: seam, handle: handle, in: windows, pressed: drag.pressed) else {
            LinkedResize.log.notice("Proposed grip blocked or participant missing")
            return hide()
        }
        guard let verified = GripHit.verified(floating, at: [plan.origin, plan.center], in: windows,
                                              pairs: plan.pairs, hit: { GripHit.read($0, grip: panel) }) else {
            LinkedResize.log.notice("Floating hit or unknown at release")
            return hide()
        }
        plan.passThrough = verified.layers
        plan.required.formUnion(verified.required)
        let held = guide
        held?.show(seam)
        held?.presentHandoff(grip: panel)
        guide = nil
        // Only the release reaches AX. Keep the original limit checks,
        // rollback and grouped undo for the actual accepted frames.
        drag.commit(seam, plan: plan)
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
        let live = OverviewHUD.exitGeometry(Set(targets), local: SettingsWindow.visibleTarget)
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
        channel.hint.celebrate(split, tint: options.tint.color, from: split)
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
