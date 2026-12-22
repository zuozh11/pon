import Cocoa
import PonLayout

// AX uses a top-left origin on the primary display.
func flip(_ r: CGRect) -> CGRect {
    CGRect(
        x: r.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - r.maxY, width: r.width,
        height: r.height)
}

final class Overlay: NSPanel {
    var animateChanges = true
    var target: CGRect?
    private var motion: Timer?
    // Leave room for the full 7.5% expansion overshoot plus the shadow.
    static let islandCanvas = CGSize(width: 900, height: 226)
    private var islandFrame: CGRect?
    private var landingCanvas: CGRect?
    var displayedFrame: CGRect { islandFrame ?? frame }

    // Scale the island inside a stable click-through surface. Bounds changes
    // on every display tick allocate new WindowServer backing surfaces.
    private func displayFrame(_ rect: CGRect) {
        guard let view = contentView as? PickerView else {
            if frame != rect { setFrame(rect, display: false) }
            return
        }
        let size = Self.islandCanvas
        let canvas = CGRect(
            x: rect.midX - size.width / 2, y: rect.maxY - size.height,
            width: size.width, height: size.height)
        if frame != canvas { setFrame(canvas, display: false) }
        if islandFrame != rect {
            islandFrame = rect
            view.visualSize = rect.size
            view.needsDisplay = true
        }
    }
    init(_ view: NSView, level: Int) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        self.level = NSWindow.Level(rawValue: level)
        contentView = view
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
    // Normalized keyframes from WindowServer observations, sampled at 50 ms.
    enum Transition: Equatable {
        case appear, expand, fold, disappear, release, fade, drop
        var values: [Double] {
            switch self {
            case .appear: return [0, 0.23, 0.68, 1.01, 1.09, 1.07, 1.04, 1.01, 1]
            case .expand:
                return [0, 0.13, 0.5, 0.84, 1.01, 1.075, 1.075, 1.04, 1.012, 1, 0.995, 0.996, 1]
            case .fold: return [0, 0.03, 0.26, 0.58, 0.8, 0.93, 0.99, 1.01, 1.01, 1.006, 1]
            case .disappear: return [0, 0.14, 0.43, 0.67, 0.82, 0.91, 0.95, 0.97, 0.99, 1]
            case .release: return [0, 0, 0, 0.06, 0.35, 0.63, 0.76, 0.89, 0.95, 0.98, 1]
            case .fade: return [0, 0.12, 0.64, 0.86, 0.97, 1]
            case .drop: return [0, 0.12, 0.75, 1]
            }
        }
        static func at(_ curve: [Double], _ t: Double) -> CGFloat {
            let i = Int(t)
            guard i < curve.count - 1 else { return 1 }
            return curve[i] + (curve[i + 1] - curve[i]) * (t - Double(i))
        }
        var opacity: [Double] {
            switch self {
            case .appear: return [0, 0.25, 0.45, 0.61, 0.73, 0.83, 0.90, 0.95, 0.98, 0.99, 1]
            case .disappear: return [0, 0.25, 0.55, 0.75, 0.88, 0.96, 0.99, 1]
            case .release: return [0, 0, 0, 0.17, 0.48, 0.71, 0.81, 0.94, 0.98, 1]
            default: return values
            }
        }
    }
    private func animate(_ kind: Transition, to dest: CGRect, opacity: CGFloat) {
        motion?.invalidate()
        let start = displayedFrame
        let initial = alphaValue
        let begin = CACurrentMediaTime()
        let size = kind.values
        let alpha = kind.opacity
        let reduced = !animateChanges || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduced {
            alphaValue = opacity
            displayFrame(dest)
            if opacity == 0 { finishHiding() } else if kind == .fold { (contentView as? PickerView)?.model = nil }
            motion = nil
            return
        }
        let frequency = min(120, max(60, screen?.maximumFramesPerSecond ?? 60))
        let timer = MainLoop.timer(1.0 / Double(frequency), repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let elapsed = CACurrentMediaTime() - begin
            let t: Double
            if kind == .drop {
                t = elapsed / SnapMotion.duration * Double(size.count - 1)
            } else {
                t = max(0, elapsed * 20 + (kind == .release ? -0.85 : 0.32))
            }
            let f = Transition.at(size, t)
            let g = min(1, f)
            let width = start.width + (dest.width - start.width) * f
            let height = start.height + (dest.height - start.height) * g
            let x = start.midX + (dest.midX - start.midX) * g
            let y = start.maxY + (dest.maxY - start.maxY) * g
            self.alphaValue = initial + (opacity - initial) * Transition.at(alpha, t)
            self.displayFrame(CGRect(x: x - width / 2, y: y - height, width: width, height: height))
            if t >= Double(max(size.count, alpha.count) - 1) {
                timer.invalidate()
                self.motion = nil
                if opacity == 0 {
                    self.finishHiding()
                } else if kind == .fold {
                    (self.contentView as? PickerView)?.model = nil
                }
            }
        }
        motion = timer
    }
    // Small overlays keep a fixed WindowServer surface. Re-entry cancels
    // the old dismissal and picks up the currently visible opacity.
    func pop(_ rect: CGRect, offset: CGPoint = .zero) {
        guard target != rect else { return }
        let layer = contentView?.layer
        let interrupted = isVisible && displayedFrame == flip(rect)
        let visible = interrupted ? layer?.presentation() : nil
        let opacity = visible?.opacity ?? 0
        motion?.invalidate()
        motion = nil
        target = rect
        displayFrame(flip(rect))
        alphaValue = 1
        layer?.removeAnimation(forKey: "visibility")
        layer?.removeAnimation(forKey: "pop")
        if let layer, animateChanges, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.mass = 1
            spring.stiffness = 540
            spring.damping = 35
            let dx = offset.x + (0.5 - layer.anchorPoint.x) * layer.bounds.width * 0.015
            let dy = offset.y + (0.5 - layer.anchorPoint.y) * layer.bounds.height * 0.015
            let start = CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), 0.985, 0.985, 1)
            spring.fromValue = NSValue(caTransform3D: visible?.transform ?? start)
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.initialVelocity = interrupted ? 0 : 48
            spring.duration = 0.34
            layer.add(spring, forKey: "pop")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = opacity
            fade.toValue = 1
            fade.duration = 0.09
            layer.add(fade, forKey: "visibility")
        }
        if !isVisible { orderFrontRegardless() }
    }

    func dismissPop(exchange: Bool = false) {
        guard target != nil else { return }
        guard let layer = contentView?.layer, animateChanges,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else { return clear() }
        target = nil
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = exchange ? 0.12 : 0.085
        if exchange { fade.timingFunction = CAMediaTimingFunction(name: .easeOut) }
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: exchange ? "exchange" : "visibility")
        motion?.invalidate()
        motion = MainLoop.timer(fade.duration) { [weak self] timer in
            guard let self, self.motion === timer, self.target == nil else { return }
            self.clear()
        }
    }

    // Keep one backing surface for the whole screen visit. A neutral gap
    // between tiles can interrupt the fade without reallocating the panel.
    func showLanding(_ rect: CGRect, in area: CGRect, from cursor: CGPoint) {
        guard target != rect || landingCanvas != area, let surface = contentView as? LandingSurface else { return }
        motion?.invalidate()
        motion = nil
        let continuing = landingCanvas == area && isVisible
        if landingCanvas != area {
            surface.resetLanding()
            let canvas = flip(area)
            if frame != canvas { setFrame(canvas, display: false) }
            landingCanvas = area
        }
        target = rect
        let animated = animateChanges && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        surface.land(rect, in: area, from: cursor, continuing: continuing, animated: animated)
        if alphaValue != 1 { alphaValue = 1 }
        if !isVisible { orderFrontRegardless() }
    }

    // Both exchange slots are known at entry. Size each backing surface
    // once, then fade its layer without two simultaneous resize springs.
    func showExchange(_ rect: CGRect) {
        guard target != rect || landingCanvas != nil else { return }
        let layer = contentView?.layer
        let start = isVisible ? Float(alphaValue) * (layer?.presentation()?.opacity ?? 1) : 0
        if landingCanvas != nil {
            (contentView as? LandingSurface)?.resetLanding()
            landingCanvas = nil
        }
        layer?.removeAnimation(forKey: "exchange")
        motion?.invalidate()
        motion = nil
        target = rect
        displayFrame(flip(rect))
        alphaValue = 1
        if start < 1, animateChanges, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = start
            fade.toValue = 1
            fade.duration = 0.12
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "exchange")
        }
        if !isVisible { orderFrontRegardless() }
    }

    func showIsland(_ rect: CGRect) {
        guard target != rect else { return }
        let dest = flip(rect)
        let fresh = target == nil && (!isVisible || alphaValue < 0.02) || abs(displayedFrame.midX - dest.midX) > 1
        if fresh {
            displayFrame(CGRect(x: dest.midX - 60, y: dest.maxY - 2, width: 120, height: 2))
            alphaValue = 0
            orderFrontRegardless()
        }
        let kind: Transition = rect.width > 210 ? .expand : (fresh ? .appear : .fold)
        target = rect
        animate(kind, to: dest, opacity: 1)
    }
    func clear() {
        target = nil
        motion?.invalidate()
        motion = nil
        alphaValue = 0
        finishHiding()
    }
    private func finishHiding() {
        orderOut(nil)
        if landingCanvas != nil { (contentView as? LandingSurface)?.resetLanding() }
        (contentView as? PickerView)?.model = nil
    }
    func hide(released: Bool = false) {
        guard target != nil else { return }
        if alphaValue == 0 { return clear() }
        if landingCanvas == nil, contentView is LandingSurface { return dismissPop(exchange: true) }
        target = nil
        if landingCanvas != nil, let surface = contentView as? LandingSurface {
            guard animateChanges, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return clear() }
            let kind: Transition = released ? .drop : .fade
            let duration = released ? SnapMotion.duration : Double(kind.opacity.count - 1) / 20
            surface.fadeLanding(kind.opacity, duration: duration)
            motion?.invalidate()
            motion = MainLoop.timer(duration) { [weak self] timer in
                guard let self, self.motion === timer, self.target == nil else { return }
                self.clear()
            }
        } else if contentView is PickerView {
            animate(
                released ? .release : .disappear,
                to: CGRect(x: displayedFrame.midX - 60, y: displayedFrame.maxY - 2, width: 120, height: 2),
                opacity: 0)
        } else {
            animate(released ? .drop : .fade, to: frame, opacity: 0)
        }
    }
}
/// Only the destination outline and a translucent tint move during a snap.
/// Leave the actual windows legible under the moving outline.
final class LandingSurface: NSView {
    private let fill = CAGradientLayer()
    private let rim = CALayer()
    private var landing: PreviewSpring?
    var tint = NSColor.controlAccentColor {
        didSet { if oldValue != tint { needsDisplay = true } }
    }

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        fill.cornerRadius = 19
        fill.cornerCurve = .continuous
        fill.startPoint = .init(x: 0.15, y: 1)
        fill.endPoint = .init(x: 0.85, y: 0)
        fill.locations = [0, 0.55, 1]
        rim.cornerRadius = 17
        rim.cornerCurve = .continuous
        rim.borderWidth = 0.8
        rim.borderColor = NSColor.white.withAlphaComponent(0.37).cgColor
        layer?.addSublayer(fill)
        layer?.addSublayer(rim)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // Coordinates in the layer tree are unflipped, local to the panel.
    // Sample the same analytical spring, including its velocity on reversal.
    // Core Animation interpolates the samples at the display's cadence.
    func land(
        _ rect: CGRect, in area: CGRect, from cursor: CGPoint, continuing: Bool,
        animated: Bool, at now: CFTimeInterval = CACurrentMediaTime()
    ) {
        let destination = CGRect(
            x: rect.minX - area.minX, y: area.maxY - rect.maxY,
            width: rect.width, height: rect.height)
        let anchor = CGRect(x: cursor.x - area.minX - 1, y: area.maxY - cursor.y - 1, width: 2, height: 2)
        let previous = continuing ? landing?.sample(now) : nil
        let motion = PreviewSpring(
            from: previous?.rect ?? anchor, to: destination, at: now,
            velocity: previous?.velocity ?? .init())
        landing = motion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let alpha = continuing ? layer?.presentation()?.opacity ?? 1 : 0
        layer?.removeAnimation(forKey: "exchange")
        layer?.removeAnimation(forKey: "landingFade")
        place(destination)
        guard animated else {
            stopMotion()
            return
        }
        let count = Int(ceil(PreviewSpring.duration * 120))
        let frames = (0...count).map {
            motion.sample(now + PreviewSpring.duration * Double($0) / Double(count)).rect
        }
        func track(_ key: String, _ values: [Any], on layer: CALayer) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.duration = PreviewSpring.duration
            animation.calculationMode = .linear
            animation.beginTime = layer.convertTime(now, from: nil)
            layer.add(animation, forKey: key)
        }
        let centers = frames.map { NSValue(point: $0.center) }
        track("position", centers, on: fill)
        track("position", centers, on: rim)
        track("bounds.size", frames.map { NSValue(size: $0.size) }, on: fill)
        track(
            "bounds.size",
            frames.map {
                NSValue(size: CGSize(width: max(0, $0.width - 3.6), height: max(0, $0.height - 3.6)))
            }, on: rim)
        if alpha < 1 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = alpha
            fade.toValue = 1
            fade.duration = 0.095
            layer?.add(fade, forKey: "landingFade")
        }
    }

    func fadeLanding(_ curve: [Double], duration: TimeInterval) {
        let alpha = Double(layer?.presentation()?.opacity ?? 1)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = curve.map { alpha * (1 - $0) }
        fade.duration = duration
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer?.add(fade, forKey: "landingFade")
    }

    private func stopMotion() {
        for item in [fill, rim] {
            item.removeAnimation(forKey: "position")
            item.removeAnimation(forKey: "bounds.size")
        }
    }

    func resetLanding() {
        landing = nil
        stopMotion()
        layer?.removeAnimation(forKey: "landingFade")
        needsDisplay = true
    }

    private func place(_ rect: CGRect) {
        fill.frame = rect
        rim.isHidden = min(rect.width, rect.height) < 40
        if !rim.isHidden { rim.frame = rect.insetBy(dx: 1.8, dy: 1.8) }
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        place(landing?.to ?? bounds)
        fill.borderWidth = contrast ? 2.5 : 1.65
        fill.borderColor = tint.withAlphaComponent(contrast ? 1 : 0.82).cgColor
        let yellow = tint == Tint.pon.color
        let levels: [CGFloat] = yellow ? [0.16, 0.065, 0.14] : [0.24, 0.125, 0.205]
        fill.colors = levels.map { tint.withAlphaComponent($0).cgColor }
        rim.borderColor =
            (yellow ? NSColor.black.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.37)).cgColor
    }
}

@MainActor
final class HUD {
    let picker = PickerView()
    private var activeArea: CGRect?

    var options = Preferences() {
        didSet {
            picker.tint = options.tint.color
            picker.animated = options.animate
            preview.animateChanges = options.animate
            originPreview.animateChanges = options.animate
            island.animateChanges = options.animate
            (preview.contentView as? LandingSurface)?.tint = options.tint.color
        }
    }
    private let originPreview: Overlay = {
        let view = LandingSurface(frame: .zero)
        view.tint = NSColor(srgbRed: 0.39, green: 0.55, blue: 0.70, alpha: 1)
        return Overlay(view, level: NSWindow.Level.floating.rawValue)
    }()
    private var invitations: [WindowTarget: Overlay] = [:]
    private var icons: [pid_t: CGImage] = [:]
    private var highlighted: WindowTarget?
    private var visibleCount = 0

    private func icon(_ target: WindowTarget) -> CGImage? {
        if let cached = icons[target.pid] { return cached }
        let image = target.owner?.icon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        var bounds = CGRect(x: 0, y: 0, width: 84, height: 84)
        let result = image?.cgImage(forProposedRect: &bounds, context: nil, hints: nil)
        icons[target.pid] = result
        return result
    }

    func showInvitations(
        _ boxes: [WindowSwap.Invitation], source: WindowTarget?,
        over target: WindowTarget?, armed: Bool
    ) {
        if boxes.isEmpty || source == nil {
            guard visibleCount != 0 else { return }
            if let highlighted, let badge = invitations[highlighted]?.contentView as? ExchangeBadge {
                badge.highlight(false, animated: options.motion)
            }
            for panel in invitations.values { panel.dismissPop() }
            visibleCount = 0
            highlighted = nil
            return
        }
        guard let source else { return }
        if !departing.isEmpty {
            for panel in departing { panel.clear() }
            departing.removeAll()
        }
        // Confirmed targets only append within a gesture.
        for box in boxes.dropFirst(visibleCount) {
            let key = box.item.target
            let panel: Overlay
            if let existing = invitations[key] {
                panel = existing
            } else {
                let badge = ExchangeBadge(
                    size: box.zone.swapCanvas.size, source: icon(source), destination: icon(key),
                    tint: options.tint.color)
                panel = Overlay(badge, level: NSWindow.Level.floating.rawValue + 1)
                invitations[key] = panel
            }
            panel.animateChanges = options.animate
            panel.pop(box.zone.swapCanvas)
        }
        visibleCount = boxes.count
        if highlighted != target, let highlighted {
            (invitations[highlighted]?.contentView as? ExchangeBadge)?.highlight(false, animated: options.motion)
        }
        if let target, let badge = invitations[target]?.contentView as? ExchangeBadge {
            badge.highlight(true, armed: armed, animated: options.motion)
        }
        highlighted = target
    }

    private var departing: [Overlay] = []

    private func clearInvitations(fading: Bool = false) {
        if !fading || !invitations.isEmpty {
            for prior in departing { prior.clear() }
            departing.removeAll()
        }
        if fading && options.motion, let first = invitations.values.first {
            departing = Array(invitations.values)
            for panel in departing { panel.dismissPop() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak first] in
                guard let self, let first, self.departing.first === first else { return }
                self.departing.removeAll()
            }
        } else {
            for panel in invitations.values { panel.clear() }
        }
        highlighted = nil
        visibleCount = 0
        invitations.removeAll()
        icons.removeAll()
    }

    lazy var island = Overlay(picker, level: NSWindow.Level.statusBar.rawValue + 2)
    lazy var preview: Overlay = {
        let v = LandingSurface(frame: .zero)
        v.tint = options.tint.color
        return Overlay(v, level: NSWindow.Level.floating.rawValue)
    }()
    func draw(
        _ h: Hover, area: CGRect, cursor: CGPoint, source: WindowSwap.Surface?, swap: WindowSwap.Surface?,
        shelf: DragShelf? = nil
    ) {
        // A local hover exit can reverse its fade. A new drag or display
        // must never inherit a still-visible panel from the previous one.
        if activeArea != area {
            activeArea = area
            if preview.isVisible { preview.clear() }
            if originPreview.isVisible { originPreview.clear() }
            if island.isVisible { island.clear() }
        }
        if let shelf {
            let opening = shelf.visible && picker.shelf?.visible != true
            picker.shelf = shelf
            if shelf.visible {
                if picker.model == nil {
                    picker.model = shelf.island
                } else if opening && island.displayedFrame.width <= 210 {
                    picker.beginPresentation()
                }
            }
            picker.selection = h.index
            island.showIsland(shelf.visible ? shelf.frame : shelf.compact)
        } else {
            island.hide()
        }
        if let source, let swap {
            originPreview.showExchange(source.frame)
            preview.showExchange(swap.frame)
            return
        }
        originPreview.hide()
        if let rect = h.fitted ?? h.tile?.frame(area, gap: options.spacing) {
            preview.showLanding(rect, in: shelf?.island.screen ?? area, from: cursor)
        } else {
            preview.hide()
        }
    }
    func clear() {
        activeArea = nil
        picker.shelf = nil
        clearInvitations()
        island.clear()
        originPreview.clear()
        preview.clear()
    }
    func hide(released: Bool = false) {
        activeArea = nil
        clearInvitations(fading: true)
        island.hide(released: released)
        originPreview.hide(released: released)
        preview.hide(released: released)
    }
}
