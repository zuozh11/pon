import AppKit

final class PickerView: NSView {
    var tint: NSColor = .controlAccentColor {
        didSet { if tint != oldValue { needsDisplay = true } }
    }

    var sampleMode = false
    var animated = true
    var favorites: [SavedLayout.Match] = [] {
        didSet {
            shelfDirty = true
            needsDisplay = true
        }
    }
    var chosen: UUID? {
        didSet {
            if oldValue != chosen {
                shelfDirty = true
                needsDisplay = true
            }
        }
    }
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
            // A hidden settings window can stop receiving updates mid-reveal.
            // Always leave a complete grid for the next time it is displayed.
            if self.sampleMode && self.window?.isVisible != true {
                self.stopFlight()
            } else if CACurrentMediaTime() >= self.trailEnds || self.window?.isVisible != true {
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

    // Animate a retained layer tree, with the same point grid as hit testing.
    // During presentation only transforms change. No per-frame island bitmaps.
    var visualSize: CGSize? { didSet { if oldValue != visualSize { needsDisplay = true } } }
    private let scene = CALayer()
    private let stage = CALayer()
    private let backdrop = CAShapeLayer()
    private let layouts = CALayer()
    private let groups = Island.layouts.map { _ in CALayer() }
    private let slots = Island.layouts.flatMap { $0 }.map { _ in CAGradientLayer() }
    private let shelf = CALayer()
    private var shelfDirty = true
    private let flight = CAShapeLayer()
    private let head = CALayer()
    private let glint = CALayer()
    private let ripple = CALayer()
    private let dust = (0..<28).map { _ in CALayer() }
    private var plateSize = CGSize.zero
    private var attached = false
    private var expanded = false
    private var previousNotch: Bool?
    private var lastTint: NSColor?
    private var lastSelection: Int?
    private var lastDeparture: Int?

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(scene)
        stage.anchorPoint = .zero
        scene.addSublayer(stage)
        stage.addSublayer(backdrop)
        stage.addSublayer(layouts)
        backdrop.shadowColor = NSColor.black.cgColor
        backdrop.shadowOffset = .zero
        backdrop.shadowRadius = 8
        backdrop.contentsScale = 2
        var cursor = 0
        for (index, group) in groups.enumerated() {
            group.cornerRadius = 10
            group.masksToBounds = true
            group.borderWidth = 1
            layouts.addSublayer(group)
            for _ in Island.layouts[index] {
                let tile = slots[cursor]
                cursor += 1
                tile.startPoint = .init(x: 0.42, y: 0)
                tile.endPoint = .init(x: 0.58, y: 1)
                tile.cornerRadius = 6
                tile.borderWidth = 0.9
                group.addSublayer(tile)
            }
        }
        layouts.addSublayer(shelf)
        flight.contentsScale = 2
        flight.shadowRadius = 3
        flight.shadowOffset = .zero
        flight.shadowOpacity = 0.58
        layouts.addSublayer(flight)
        head.bounds = .init(x: 0, y: 0, width: 11, height: 11)
        head.cornerRadius = 5.5
        head.shadowRadius = 3.5
        head.shadowOffset = .zero
        head.shadowOpacity = 0.76
        head.shadowPath = CGPath(ellipseIn: head.bounds, transform: nil)
        glint.frame = .init(x: 3.3, y: 3.3, width: 4.4, height: 4.4)
        glint.cornerRadius = 2.2
        glint.backgroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        head.addSublayer(glint)
        layouts.addSublayer(head)
        for dot in dust { ripple.addSublayer(dot) }
        layouts.addSublayer(ripple)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let time = animationTime
        let size = visualSize ?? bounds.size
        let big = model != nil && (sampleMode || size.width > 210)
        let nativeSize = big ? CGSize(width: 660, height: model?.height ?? 158) : size
        let sx = size.width / (sampleMode ? 594 : nativeSize.width)
        let sy = size.height / (sampleMode ? 128 : nativeSize.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        scene.frame = bounds
        scene.masksToBounds = sampleMode
        stage.bounds = CGRect(origin: .zero, size: nativeSize)
        stage.position = CGPoint(
            x: sampleMode ? -33 * sx : (bounds.width - size.width) / 2,
            y: sampleMode ? -16 * sy : 0)
        stage.setAffineTransform(.init(scaleX: sx, y: sy))
        let top = model?.nearby == nil
        if nativeSize != plateSize || attached != top || expanded != big {
            plateSize = nativeSize
            attached = top
            expanded = big
            updatePlate()
        }
        layouts.isHidden = !big
        guard big, let model else {
            if model == nil { shelf.contents = nil }
            return
        }
        layouts.frame = stage.bounds
        let changed = lastTint != tint || previousNotch != model.notch
        if changed { shelfDirty = true }
        updateGroups(model, time: time, force: changed)
        updateLight(model, time: time)
        if shelfDirty {
            shelfDirty = false
            updateShelf(model)
        }
        previousNotch = model.notch
        lastTint = tint
    }

    private func updatePlate() {
        let left: CGFloat = expanded ? 33 : 6
        let right = plateSize.width - left
        let bottom = max(1, plateSize.height - (expanded ? 14 : 2))
        let radius: CGFloat = expanded ? 18 : min(9, bottom / 2)
        let path = CGMutablePath()
        if expanded && !attached {
            path.addRoundedRect(
                in: CGRect(x: left, y: 16, width: right - left, height: bottom - 16),
                cornerWidth: 24, cornerHeight: 24)
        } else {
            let lip = min(bottom / 2, 14)
            path.move(to: .init(x: left - lip, y: 0))
            path.addCurve(
                to: .init(x: left, y: lip), control1: .init(x: left - 3, y: 0), control2: .init(x: left, y: 3))
            path.addLine(to: .init(x: left, y: bottom - radius))
            path.addCurve(
                to: .init(x: left + radius, y: bottom), control1: .init(x: left, y: bottom - 3),
                control2: .init(x: left + 3, y: bottom))
            path.addLine(to: .init(x: right - radius, y: bottom))
            path.addCurve(
                to: .init(x: right, y: bottom - radius), control1: .init(x: right - 3, y: bottom),
                control2: .init(x: right, y: bottom - 3))
            path.addLine(to: .init(x: right, y: lip))
            path.addCurve(
                to: .init(x: right + lip, y: 0), control1: .init(x: right, y: 3),
                control2: .init(x: right + 3, y: 0))
            path.closeSubpath()
        }
        backdrop.frame = stage.bounds
        backdrop.path = path
        backdrop.fillColor = NSColor(white: attached ? 0 : 0.075, alpha: 1).cgColor
        backdrop.shadowPath = path
        backdrop.shadowOpacity = sampleMode ? 0 : 0.32
    }

    private func updateGroups(_ model: Island, time: Double, force: Bool) {
        let cells = model.cells
        let warm = tint.blended(withFraction: 0.30, of: .white) ?? tint
        var index = 0
        let fading = previous.flatMap { time - departed < 0.072 ? $0 : nil }
        let relight = force || selection != lastSelection || lastDeparture != fading
        for (g, group) in groups.enumerated() {
            let rect = CGRect(x: 47 + 144 * CGFloat(g), y: model.gridHeight - 126, width: 134, height: 98)
            let elapsed = time - began - (sampleMode ? 0 : 0.066) - Double(g) * 0.022
            let t = began < 0 ? 1 : min(1, max(0, elapsed / 0.2))
            group.frame = rect.offsetBy(dx: 0, dy: 8 * pow(1 - t, 2))
            group.opacity = Float(1 - pow(1 - t, 3))
            let range = index..<(index + Island.layouts[g].count)
            let lit = selection.map { range.contains($0) } ?? false
            if relight {
                group.backgroundColor = NSColor(white: lit ? 0.19 : 0.105, alpha: 1).cgColor
                group.borderColor = NSColor.white.withAlphaComponent(lit ? 0.38 : 0.26).cgColor
            }
            for i in range {
                let active = selection == i
                guard relight || active || fading == i else { continue }
                let tile = slots[i]
                let arrive = arrival > 0 ? min(1, max(0, (time - arrival + 0.055) / 0.12)) : 1
                let intensity =
                    active ? 0.54 + 0.46 * arrive : (fading == i ? 0.52 * max(0, 1 - (time - departed) / 0.072) : 0)
                let pad = active ? 1.05 - 0.62 * sin(.pi * arrive) : 1.05
                let relative = cells[i].rect.offsetBy(dx: -rect.minX, dy: -rect.minY)
                tile.frame = relative.insetBy(dx: pad, dy: pad).intersection(group.bounds.insetBy(dx: 2, dy: 2))
                let base = NSColor(white: active ? 0.47 : (lit ? 0.34 : 0.27), alpha: 1)
                let bottom = NSColor(white: active ? 0.29 : (lit ? 0.205 : 0.16), alpha: 1)
                let start = intensity > 0 ? base.blended(withFraction: intensity, of: warm) ?? warm : base
                let end = intensity > 0 ? bottom.blended(withFraction: intensity, of: tint) ?? tint : bottom
                tile.colors = [start.cgColor, end.cgColor]
                tile.borderColor = NSColor.white.withAlphaComponent(active ? 0.44 : 0.08).cgColor
            }
            index = range.upperBound
        }
        lastSelection = selection
        lastDeparture = fading
    }
    private func updateLight(_ model: Island, time: Double) {
        let elapsed = time - arrival
        let selected = arrival > 0 && selection.map(model.cells.indices.contains) == true
        flight.isHidden = !selected || arc == nil || elapsed >= 0.025
        head.isHidden = flight.isHidden
        ripple.isHidden = !selected || elapsed < -0.01 || elapsed >= 0.31
        if !flight.isHidden, let arc {
            let t = min(1, max(0, (time - arc.began) / arc.duration))
            let light = Float(min(1, min(t * 6, (1 - t) * 5 + 0.22)))
            let color = tint.blended(withFraction: 0.43, of: .white) ?? tint
            let path = arc.ribbon(at: time)
            flight.frame = layouts.bounds
            flight.path = path
            flight.fillColor = color.cgColor
            flight.opacity = light * 0.86
            flight.shadowPath = path
            flight.shadowColor = tint.cgColor
            head.position = arc.sample(time).point
            head.backgroundColor = (color.blended(withFraction: 0.21, of: .white) ?? color).cgColor
            head.shadowColor = tint.cgColor
            head.opacity = light
        }
        if !ripple.isHidden, let selection {
            let center = model.cells[selection].rect.center
            let t = max(0, elapsed / 0.31)
            let radius = 3 + 43 * (1 - pow(1 - t, 2))
            let mist = tint.blended(withFraction: 0.74, of: .white) ?? .white
            ripple.frame = layouts.bounds
            for (i, dot) in dust.enumerated() {
                let phase = CGFloat((i * 11 + 3) % 29) / 29
                let angle = CGFloat(i) * 2.39996323
                let r = radius * (0.47 + 0.57 * phase)
                let size = (1.28 - 0.72 * t) * (0.58 + 0.58 * phase)
                dot.position = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                dot.bounds = CGRect(x: 0, y: 0, width: 2 * size, height: 2 * size)
                dot.cornerRadius = size
                dot.opacity = Float((1 - t) * (1 - t) * (0.4 + phase * 0.5))
                dot.backgroundColor = (i.isMultiple(of: 3) ? mist : NSColor.white).cgColor
            }
        }
    }

    /// Shelf labels are static between choices. Render at native scale only
    /// when the set or the selected favorite changes, never during a spring.
    private func updateShelf(_ model: Island) {
        guard model.shelfCount > 0, !favorites.isEmpty else {
            shelf.contents = nil
            return
        }
        let box = CGRect(x: 44, y: model.gridHeight - 18, width: 572, height: 52)
        guard
            let context = CGContext(
                data: nil, width: Int(box.width) * 2, height: Int(box.height) * 2, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        context.translateBy(x: -box.minX * 2, y: box.maxY * 2)
        context.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        drawFavorites(model)
        NSGraphicsContext.restoreGraphicsState()
        shelf.frame = box
        shelf.contentsScale = 2
        shelf.contents = context.makeImage()
    }

    #if DEBUG || ISLE_LAB
        func renderExample(in context: CGContext) {
            updateLayer()
            scene.render(in: context)
        }
    #endif
}

extension FlightArc {
    /// A tapered trail follows exactly the last 20 milliseconds of motion.
    fileprivate func ribbon(at time: Double) -> CGPath {
        var a: [CGPoint] = []
        var b: [CGPoint] = []
        for i in 0...12 {
            let t = CGFloat(i) / 12
            let state = sample(time - t * 0.020)
            let length = max(0.01, hypot(state.velocity.x, state.velocity.y))
            let radius = 5 * pow(1 - t, 1.1)
            let dx = radius * state.velocity.y / length
            let dy = -radius * state.velocity.x / length
            a.append(.init(x: state.point.x + dx, y: state.point.y + dy))
            b.append(.init(x: state.point.x - dx, y: state.point.y - dy))
        }
        let path = CGMutablePath()
        path.addLines(between: a + b.reversed())
        path.closeSubpath()
        return path
    }
}
