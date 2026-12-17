import Cocoa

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
    private var spring: PreviewSpring?
    private var islandFrame: CGRect?
    var displayedFrame: CGRect { islandFrame ?? frame }

    // Scale the island inside a stable click-through surface. Bounds changes
    // on every display tick allocate new WindowServer backing surfaces.
    private func displayFrame(_ rect: CGRect) {
        guard let view = contentView as? PickerView else {
            if frame != rect { setFrame(rect, display: false) }
            return
        }
        let canvas = CGRect(x: (rect.midX - 360).rounded(), y: (rect.maxY - 226).rounded(), width: 720, height: 226)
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
        case expand, disappear, release, grow, slide, fade, drop
        var values: [Double] {
            switch self {
            case .expand: return [0, 0.72, 0.96, 1]
            case .disappear: return [0, 0.14, 0.43, 0.67, 0.82, 0.91, 0.95, 0.97, 0.99, 1]
            case .release: return [0, 0, 0, 0.06, 0.35, 0.63, 0.76, 0.89, 0.95, 0.98, 1]
            case .grow: return [0, 0.33, 0.78, 0.94, 0.997, 1]
            case .slide: return [0, 0.17, 0.67, 0.91, 0.995, 1]
            case .fade: return [0, 0.12, 0.64, 0.86, 0.97, 1]
            case .drop: return [0, 0.12, 0.75, 1]
            }
        }
        var opacity: [Double] {
            switch self {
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
            spring = nil
            alphaValue = opacity
            displayFrame(dest)
            if opacity == 0 { finishHiding() }
            motion = nil
            return
        }
        let previous = spring?.sample(begin)
        spring =
            kind == .slide || kind == .grow
            ? PreviewSpring(
                from: previous?.rect ?? start, to: dest, at: begin, velocity: previous?.velocity ?? .init())
            : nil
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
            func at(_ curve: [Double]) -> CGFloat {
                let i = Int(t)
                if i >= curve.count - 1 { return 1 }
                return curve[i] + (curve[i + 1] - curve[i]) * (t - Double(i))
            }
            let f = at(size)
            let g = min(1, f)
            let width = start.width + (dest.width - start.width) * f
            let height = start.height + (dest.height - start.height) * g
            let x = start.midX + (dest.midX - start.midX) * g
            let y = start.maxY + (dest.maxY - start.maxY) * g
            let rect =
                self.spring?.sample(begin + elapsed).rect
                ?? CGRect(x: x - width / 2, y: y - height, width: width, height: height)
            let fade = self.spring == nil ? at(alpha) : min(1, elapsed / 0.095)
            self.alphaValue = initial + (opacity - initial) * fade
            self.displayFrame(rect)
            if self.spring == nil ? t >= Double(max(size.count, alpha.count) - 1) : elapsed >= 0.28 {
                timer.invalidate()
                self.motion = nil
                self.spring = nil
                if opacity == 0 { self.finishHiding() }
            }
        }
        motion = timer
    }
    func show(_ rect: CGRect, from cursor: CGPoint? = nil) {
        guard target != rect else { return }
        let dest = flip(rect)
        let picker = contentView is PickerView
        let fresh =
            target == nil && (!isVisible || alphaValue < 0.02)
            || (picker && abs(displayedFrame.midX - dest.midX) > 1)
        if fresh {
            let anchor =
                cursor.map { flip(CGRect(origin: $0, size: .zero)).origin }
                ?? CGPoint(x: dest.midX, y: dest.maxY)
            let w: CGFloat = picker ? 120 : 2
            displayFrame(CGRect(x: anchor.x - w / 2, y: anchor.y - 2, width: w, height: 2))
            alphaValue = 0
            orderFrontRegardless()
        }
        let kind: Transition =
            picker ? .expand : (fresh ? .grow : .slide)
        target = rect
        animate(kind, to: dest, opacity: 1)
    }
    func clear() {
        target = nil
        spring = nil
        motion?.invalidate()
        motion = nil
        alphaValue = 0
        finishHiding()
    }
    private func finishHiding() {
        orderOut(nil)
        (contentView as? PickerView)?.model = nil
    }
    func hide(released: Bool = false) {
        guard target != nil else { return }
        if alphaValue == 0 { return clear() }
        target = nil
        if contentView is PickerView {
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

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        fill.frame = bounds
        fill.borderWidth = contrast ? 2.5 : 1.65
        fill.borderColor = tint.withAlphaComponent(contrast ? 1 : 0.82).cgColor
        let yellow = tint == Tint.pull.color
        let levels: [CGFloat] = yellow ? [0.16, 0.065, 0.14] : [0.24, 0.125, 0.205]
        fill.colors = levels.map { tint.withAlphaComponent($0).cgColor }
        rim.borderColor = (yellow ? NSColor.black.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.37)).cgColor
        rim.isHidden = min(bounds.width, bounds.height) < 40
        if !rim.isHidden { rim.frame = bounds.insetBy(dx: 1.8, dy: 1.8) }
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
            (originPreview.contentView as? LandingSurface)?.tint = options.tint.color
            island.animateChanges = options.animate
            (preview.contentView as? LandingSurface)?.tint = options.tint.color
        }
    }
    private let originPreview = Overlay(LandingSurface(frame: .zero), level: NSWindow.Level.floating.rawValue)
    private let swapIcon = ExchangeBadge()
    private let scene = FavoritePreview()
    lazy var island = Overlay(picker, level: NSWindow.Level.statusBar.rawValue + 2)
    lazy var preview: Overlay = {
        let v = LandingSurface(frame: .zero)
        v.tint = options.tint.color
        v.addSubview(swapIcon)
        NSLayoutConstraint.activate([
            swapIcon.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            swapIcon.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        return Overlay(v, level: NSWindow.Level.floating.rawValue)
    }()
    func draw(
        _ h: Hover, _ m: Island, area: CGRect, cursor: CGPoint, source: WindowSwap.Surface?, swap: WindowSwap.Surface?,
        favorites: [SavedLayout.Match], selected: SavedLayout.Match?
    ) {
        // A local hover exit can reverse its fade. A new drag or display
        // must never inherit a still-visible panel from the previous one.
        if activeArea != area {
            if activeArea != nil { scene.hide() }
            activeArea = area
            if preview.isVisible { preview.clear() }
            if originPreview.isVisible { originPreview.clear() }
            if island.isVisible { island.clear() }
        }
        if h.expanded, let current = picker.model, current.nearby != m.nearby { island.clear() }
        if picker.chosen != selected?.id || picker.favorites.count != favorites.count
            || picker.favorites.first?.id != favorites.first?.id
        {
            picker.favorites = favorites
            picker.chosen = selected?.id
            picker.needsDisplay = true
        }
        scene.show(selected, area: area, options: options)
        if !h.expanded {
            island.hide()
        } else {
            let changed = picker.selection != h.index || picker.model?.screen != m.screen
            picker.model = m
            picker.selection = h.index
            if changed { picker.needsDisplay = true }
            island.show(m.frame)
        }
        if let source, let swap {
            originPreview.show(source.frame, from: source.frame.center)
            swapIcon.show(source: source.target, target: swap.target, animated: options.motion)
        } else {
            originPreview.hide()
            swapIcon.clear()
        }
        if let rect = swap?.frame ?? h.fitted ?? h.tile?.frame(area, gap: options.spacing) {
            preview.show(rect, from: cursor)
        } else {
            preview.hide()
        }
    }
    func clear() {
        activeArea = nil
        island.clear()
        scene.hide()
        swapIcon.clear()
        originPreview.clear()
        preview.clear()
    }
    func hide(released: Bool = false) {
        activeArea = nil
        island.hide(released: released)
        scene.hide()
        swapIcon.clear()
        originPreview.hide(released: released)
        preview.hide(released: released)
    }
}
