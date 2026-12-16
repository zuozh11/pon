import Cocoa

// AX uses a top-left origin on the primary display.
func flip(_ r: CGRect) -> CGRect {
    CGRect(
        x: r.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - r.maxY, width: r.width,
        height: r.height)
}
final class PickerView: NSView {
    var tint: NSColor = .controlAccentColor {
        didSet { if tint != oldValue { needsDisplay = true } }
    }

    var sampleMode = false
    var animated = true
    var favorites: [SavedLayout.Match] = []
    var chosen: UUID?
    #if DEBUG || ISLE_LAB
        var sampleTime: CFTimeInterval?
        private var animationTime: CFTimeInterval { sampleTime ?? CACurrentMediaTime() }
    #else
        private var animationTime: CFTimeInterval { CACurrentMediaTime() }
    #endif
    private var clock: Timer?
    private var began: CFTimeInterval = -1
    private var previous: Int?
    private var departed: CFTimeInterval = -1
    private var arrival: CFTimeInterval = -1
    private var arc: FlightArc?
    private var trailEnds: CFTimeInterval = 0
    private var playing: Bool { animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var model: Island? {
        didSet {
            if model == nil {
                stopFlight()
                favorites = []
                chosen = nil
            } else if oldValue == nil || model?.nearby != oldValue?.nearby || model?.screen != oldValue?.screen {
                beginPresentation()
            }
        }
    }
    var selection: Int? {
        didSet {
            guard oldValue != selection else { return }
            transition(from: oldValue)
        }
    }
    func beginPresentation() {
        stopFlight()
        if playing {
            began = animationTime
            refresh(until: began + 0.39)
        }
        needsDisplay = true
    }
    func stopFlight() {
        clock?.invalidate()
        clock = nil
        began = -1
        previous = nil
        departed = -1
        arrival = -1
        trailEnds = 0
        arc = nil
    }
    private func refresh(until deadline: CFTimeInterval) {
        #if DEBUG || ISLE_LAB
            if sampleTime != nil { return }
        #endif
        trailEnds = max(trailEnds, deadline)
        guard clock == nil else { return }
        let frequency = min(120, max(60, window?.screen?.maximumFramesPerSecond ?? 60))
        clock = MainLoop.timer(1.0 / Double(frequency), repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            self.needsDisplay = true
            if CACurrentMediaTime() >= self.trailEnds || self.window?.isVisible != true {
                timer.invalidate()
                self.clock = nil
            }
        }
    }
    private func transition(from old: Int?) {
        needsDisplay = true
        guard playing, let cells = model?.cells else {
            stopFlight()
            return
        }
        let now = animationTime
        if let old {
            previous = old
            departed = now
        }
        guard let selection, cells.indices.contains(selection) else {
            refresh(until: now + 0.14)
            return
        }
        let end = cells[selection].rect.center
        if let previous, now - departed < 0.13, cells.indices.contains(previous), previous != selection {
            let state = arc?.sample(now)
            arc = FlightArc(
                start: state?.point ?? cells[previous].rect.center, velocity: state?.velocity ?? .zero,
                end: end, at: now)
            arrival = now + (arc?.duration ?? 0)
        } else {
            arc = nil
            arrival = now + 0.03
        }
        refresh(until: arrival + 0.34)
    }

    private func drawHighlight(time: CFTimeInterval) {
        guard arrival > 0, let selection, let cells = model?.cells, cells.indices.contains(selection),
            let context = NSGraphicsContext.current?.cgContext
        else { return }
        let elapsed = time - arrival
        let center = cells[selection].rect.center
        context.saveGState()
        defer { context.restoreGState() }
        if let arc, elapsed < 0.025 {
            let amount = min(1, max(0, (time - arc.began) / arc.duration))
            let brightness = min(1, min(amount * 6, (1 - amount) * 5 + 0.22))
            if brightness > 0 {
                let color = tint.blended(withFraction: 0.43, of: .white) ?? tint
                context.setShadow(offset: .zero, blur: 5, color: tint.withAlphaComponent(0.8).cgColor)
                let head = arc.sample(time)
                // A tapered ribbon follows the last 20 ms of the same curve.
                // Drawing it once avoids additive shadows from overlapping dots.
                var a: [CGPoint] = []
                var b: [CGPoint] = []
                for i in 0...12 {
                    let t = CGFloat(i) / 12
                    let sample = arc.sample(time - t * 0.020)
                    let length = max(0.01, hypot(sample.velocity.x, sample.velocity.y))
                    let radius = 5.0 * pow(1 - t, 1.1)
                    let dx = radius * sample.velocity.y / length
                    let dy = -radius * sample.velocity.x / length
                    a.append(CGPoint(x: sample.point.x + dx, y: sample.point.y + dy))
                    b.append(CGPoint(x: sample.point.x - dx, y: sample.point.y - dy))
                }
                let shape = CGMutablePath()
                shape.addLines(between: a + b.reversed())
                shape.closeSubpath()
                context.addPath(shape)
                context.setFillColor(color.withAlphaComponent(brightness * 0.86).cgColor)
                context.fillPath()
                context.setFillColor(
                    (color.blended(withFraction: 0.21, of: .white) ?? color)
                        .withAlphaComponent(brightness).cgColor)
                context.fillEllipse(in: CGRect(x: head.point.x - 5.5, y: head.point.y - 5.5, width: 11, height: 11))
                context.setShadow(offset: .zero, blur: 0, color: nil)
                context.setFillColor(NSColor.white.withAlphaComponent(brightness * 0.90).cgColor)
                context.fillEllipse(
                    in: CGRect(x: head.point.x - 2.2, y: head.point.y - 2.2, width: 4.4, height: 4.4))
            }
        }
        if elapsed >= -0.01 && elapsed < 0.31 {
            let t = max(0, elapsed / 0.31)
            // A short, irregular dusting of light instead of a spinner-like ring.
            let alpha = (1 - t) * (1 - t)
            let radius = 3 + 43 * (1 - pow(1 - t, 2))
            let mist = tint.blended(withFraction: 0.74, of: .white) ?? .white
            context.setShadow(offset: .zero, blur: 0, color: nil)
            for i in 0..<28 {
                let phase = CGFloat((i * 11 + 3) % 29) / 29
                let angle = CGFloat(i) * 2.39996323
                let r = radius * (0.47 + 0.57 * phase)
                let dot = (1.28 - 0.72 * t) * (0.58 + 0.58 * phase)
                let x = center.x + cos(angle) * r
                let y = center.y + sin(angle) * r
                let light = i.isMultiple(of: 3) ? mist : NSColor.white
                context.setFillColor(light.withAlphaComponent(alpha * (0.4 + phase * 0.5)).cgColor)
                context.fillEllipse(in: .init(x: x - dot, y: y - dot, width: dot * 2, height: dot * 2))
            }
        }
    }
    override var isFlipped: Bool { true }
    var visualSize: CGSize? {
        didSet {
            guard let visualSize, visualSize != oldValue else { return }
            if !wantsLayer { wantsLayer = true }
            guard let layer else { return }
            let expanded = visualSize.width > 210 && model != nil
            let scale = expanded ? visualSize.width / 660 : 1
            let dx: CGFloat = (expanded ? 33 : 6) * scale
            let dy: CGFloat = expanded && model?.nearby != nil ? 16 * visualSize.height / (model?.height ?? 158) : 0
            let tail: CGFloat = expanded ? 14 * visualSize.height / (model?.height ?? 158) : 2
            let rect = CGRect(
                x: (bounds.width - visualSize.width) * 0.5 + dx, y: dy,
                width: max(1, visualSize.width - 2 * dx), height: max(1, visualSize.height - dy - tail))
            let radius = min(expanded ? 21 : 9, rect.height / 2)
            // An explicit small silhouette lets Core Animation reuse its shadow.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.shadowPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.32
            layer.shadowRadius = 8
            layer.shadowOffset = .zero
            CATransaction.commit()
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        let bounds = CGRect(origin: .zero, size: visualSize ?? self.bounds.size)
        if let visualSize {
            let offset = NSAffineTransform()
            offset.translateX(by: (self.bounds.width - visualSize.width) / 2, yBy: 0)
            offset.concat()
        }
        let big = model != nil && (sampleMode || bounds.width > 210)
        if big {
            let transform = NSAffineTransform()
            if sampleMode {
                transform.scaleX(by: bounds.width / 594, yBy: bounds.height / 128)
                transform.translateX(by: -33, yBy: -16)
            } else {
                transform.scaleX(by: bounds.width / 660, yBy: bounds.height / (model?.height ?? 158))
            }
            transform.concat()
        }
        let inset: CGFloat = big ? 33 : 6
        let left = inset
        let right = (big ? 660 : bounds.width) - inset
        let bottom = big ? (model?.height ?? 158) - 14 : max(1, bounds.height - 2)
        let radius: CGFloat = big ? 18 : min(9, bottom / 2)
        let path = NSBezierPath()
        path.move(to: .init(x: left - 14, y: 0))
        path.curve(
            to: .init(x: left, y: 14), controlPoint1: .init(x: left - 3, y: 0),
            controlPoint2: .init(x: left, y: 3))
        path.line(to: .init(x: left, y: bottom - radius))
        path.curve(
            to: .init(x: left + radius, y: bottom), controlPoint1: .init(x: left, y: bottom - 3),
            controlPoint2: .init(x: left + 3, y: bottom))
        path.line(to: .init(x: right - radius, y: bottom))
        path.curve(
            to: .init(x: right, y: bottom - radius), controlPoint1: .init(x: right - 3, y: bottom),
            controlPoint2: .init(x: right, y: bottom - 3))
        path.line(to: .init(x: right, y: 14))
        path.curve(
            to: .init(x: right + 14, y: 0), controlPoint1: .init(x: right, y: 3),
            controlPoint2: .init(x: right + 3, y: 0))
        path.close()
        if model?.nearby != nil && big {
            path.removeAllPoints()
            path.appendRoundedRect(
                CGRect(x: left, y: 16, width: right - left, height: bottom - 16), xRadius: 24, yRadius: 24)
        }
        NSGraphicsContext.saveGraphicsState()
        #if DEBUG || ISLE_LAB
            if !sampleMode && visualSize == nil {
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
                shadow.shadowBlurRadius = 12
                shadow.set()
            }
        #endif
        NSColor(white: model?.nearby != nil ? 0.075 : 0.0, alpha: 1).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        guard big, let model else { return }
        let cells = model.cells
        let now = animationTime
        let warm = tint.blended(withFraction: 0.3, of: .white) ?? tint
        for group in Island.layouts.indices {
            let groupRect = CGRect(
                x: 47 + 144 * CGFloat(group), y: model.gridHeight - 126, width: 134, height: 98)
            NSGraphicsContext.saveGraphicsState()
            let elapsed = now - began - (sampleMode ? 0 : 0.066) - Double(group) * 0.022
            let entry = began < 0 ? 1 : min(1, max(0, elapsed / 0.20))
            if entry < 1 {
                let transform = NSAffineTransform()
                transform.translateX(by: 0, yBy: 8 * pow(1 - entry, 2))
                transform.concat()
                NSGraphicsContext.current?.cgContext.setAlpha(1 - pow(1 - entry, 3))
            }
            let plate = NSBezierPath(roundedRect: groupRect, xRadius: 10, yRadius: 10)
            let lit = selection.map { groupRect.contains(cells[$0].rect.origin) } ?? false
            NSColor(white: lit ? 0.19 : 0.105, alpha: 1).setFill()
            plate.fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: groupRect.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8).addClip()
            for (i, cell) in cells.enumerated() where groupRect.contains(cell.rect.origin) {
                let active = selection == i
                let arrive = arrival > 0 ? min(1, max(0, (now - arrival + 0.055) / 0.12)) : 1
                let left = previous == i && !active ? 0.52 * max(0, 1 - (now - departed) / 0.072) : 0
                let intensity = active ? 0.54 + 0.46 * arrive : left
                let bump = active ? 0.62 * sin(.pi * arrive) : 0
                let rect = cell.rect.insetBy(dx: 0.95 - bump, dy: 0.95 - bump)
                let shape = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
                let light: CGFloat = active ? 0.47 : (lit ? 0.34 : 0.27)
                let dark: CGFloat = active ? 0.29 : (lit ? 0.205 : 0.16)
                let base = NSColor(white: light, alpha: 1)
                let bottom = NSColor(white: dark, alpha: 1)
                let start = intensity > 0 ? base.blended(withFraction: intensity, of: warm) ?? warm : base
                let end = intensity > 0 ? bottom.blended(withFraction: intensity, of: tint) ?? tint : bottom
                NSGradient(starting: start, ending: end)?.draw(in: shape, angle: 81)
                NSColor.white.withAlphaComponent(active ? 0.44 : 0.08).setStroke()
                shape.lineWidth = 1
                shape.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.withAlphaComponent(lit ? 0.38 : 0.26).setStroke()
            plate.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        drawHighlight(time: now)
        drawFavorites(model)
    }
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
            if frame != rect { setFrame(rect, display: true) }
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
        case appear, expand, fold, disappear, release, grow, slide, fade, drop
        var values: [Double] {
            switch self {
            case .appear: return [0, 0.23, 0.68, 1.01, 1.09, 1.07, 1.04, 1.01, 1]
            case .expand:
                return [0, 0.13, 0.5, 0.84, 1.01, 1.075, 1.075, 1.04, 1.012, 1, 0.995, 0.996, 1]
            case .fold: return [0, 0.03, 0.26, 0.58, 0.8, 0.93, 0.99, 1.01, 1.01, 1.006, 1]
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
            spring = nil
            alphaValue = opacity
            displayFrame(dest)
            if opacity == 0 { orderOut(nil) }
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
                if opacity == 0 { self.orderOut(nil) }
                if let view = self.contentView as? PickerView, dest.width < 400 {
                    view.model = nil
                    view.needsDisplay = true
                }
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
            picker ? (rect.width > 400 ? .expand : (fresh ? .appear : .fold)) : (fresh ? .grow : .slide)
        target = rect
        animate(kind, to: dest, opacity: 1)
    }
    func clear() {
        target = nil
        spring = nil
        motion?.invalidate()
        motion = nil
        alphaValue = 0
        orderOut(nil)
    }
    func hide(released: Bool = false) {
        guard target != nil else { return }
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
@MainActor
final class HUD {
    let picker = PickerView()
    var options = Preferences() {
        didSet {
            picker.tint = options.tint.color
            picker.animated = options.animate
            preview.animateChanges = options.animate
            island.animateChanges = options.animate
            preview.contentView?.layer?.borderColor = options.tint.color.withAlphaComponent(0.6).cgColor
            preview.contentView?.layer?.backgroundColor = options.tint.color.withAlphaComponent(0.14).cgColor
        }
    }
    private let swapIcon = ExchangeBadge()
    private let scene = FavoritePreview()
    lazy var island = Overlay(picker, level: NSWindow.Level.statusBar.rawValue + 2)
    lazy var preview: Overlay = {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = nil
        v.wantsLayer = true
        v.layer?.cornerRadius = 19
        v.layer?.masksToBounds = true
        v.layer?.borderWidth = 1.5
        v.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        v.addSubview(swapIcon)
        NSLayoutConstraint.activate([
            swapIcon.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            swapIcon.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        return Overlay(v, level: NSWindow.Level.floating.rawValue)
    }()
    func draw(
        _ h: Hover, _ m: Island, area: CGRect, cursor: CGPoint, source: WindowTarget?, swap: WindowSwap.Surface?,
        favorites: [SavedLayout.Match], selected: SavedLayout.Match?
    ) {
        if picker.chosen != selected?.id || picker.favorites.count != favorites.count
            || picker.favorites.first?.id != favorites.first?.id
        {
            picker.favorites = favorites
            picker.chosen = selected?.id
            picker.needsDisplay = true
        }
        scene.show(selected, area: area, options: options)
        if h.hidden {
            island.hide()
        } else {
            if picker.model?.nearby != m.nearby { island.clear() }
            let changed = picker.selection != h.index || (h.expanded && picker.model?.screen != m.screen)
            if h.expanded { picker.model = m } else if island.displayedFrame.width < 400 { picker.model = nil }
            picker.selection = h.index
            if changed { picker.needsDisplay = true }
            let w: CGFloat = m.notch ? 210 : 196
            island.show(
                h.expanded
                    ? m.frame
                    : CGRect(x: m.screen.midX - w / 2, y: m.screen.minY, width: w, height: m.notch ? 38 : 30))
        }
        if let source, let swap {
            swapIcon.show(source: source, target: swap.target, animated: options.motion)
        } else {
            swapIcon.clear()
        }
        if let rect = swap?.frame ?? h.tile?.frame(area, gap: options.spacing) {
            preview.show(rect, from: cursor)
        } else {
            preview.hide()
        }
    }
    private func clearShelf() {
        scene.hide()
        if island.alphaValue == 0 { picker.model = nil }
    }
    func clear() {
        island.clear()
        clearShelf()
        swapIcon.clear()
        preview.clear()
        picker.model = nil
        picker.selection = nil
    }
    func hide(released: Bool = false) {
        island.hide(released: released)
        clearShelf()
        swapIcon.clear()
        preview.hide(released: released)
    }
}
