import AppKit
import PonLayout

final class PickerView: NSView {
    var shelf: DragShelf? {
        didSet {
            guard oldValue != shelf else { return }
            actionsDirty = true
            needsDisplay = true
        }
    }
    private let actions = IslandUndo()
    private var actionsDirty = true
    var sampleMode = false
    var animated = true
    #if DEBUG || PON_LAB
        var sampleTime: CFTimeInterval?
        private var animationTime: CFTimeInterval { sampleTime ?? CACurrentMediaTime() }
    #else
        private var animationTime: CFTimeInterval { CACurrentMediaTime() }
    #endif
    private var clock: Timer?
    private let stagger = 0.022
    private var lead: Double { sampleMode ? 0 : 0.066 }
    private let revealDuration = 0.2
    private let rippleDuration = 0.31
    private let fadeDuration = 0.072
    private var revealEnd: Double { began + lead + Double(groups.count - 1) * stagger + revealDuration }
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
                selection = nil
                stopFlight()
                needsDisplay = true
            } else if model != oldValue {
                beginPresentation()
            }
        }
    }
    var selection: Int? {
        didSet {
            guard model != nil, oldValue != selection else { return }
            transition(from: oldValue)
        }
    }
    func beginPresentation() {
        stopFlight()
        if playing {
            began = animationTime
            refresh(until: revealEnd)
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
        #if DEBUG || PON_LAB
            if sampleTime != nil { return }
        #endif
        // Retargeting replaces the previous flight, but the grid may still be opening.
        trailEnds = max(revealEnd, deadline)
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
            refresh(until: now + fadeDuration)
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
        refresh(until: arrival + rippleDuration)
    }

    // Animate a retained layer tree, with the same point grid as hit testing.
    // During presentation only transforms change. No per-frame island bitmaps.
    var visualSize: CGSize? { didSet { if oldValue != visualSize { needsDisplay = true } } }
    private final class ShelfInk: NSView {
        override var isFlipped: Bool { true }
    }
    private let scene = CALayer()
    private let stage = CALayer()
    private let glass = PanelMaterial.background(radius: 28, legacy: .hudWindow)
    private let handle = CALayer()
    private let divider = CALayer()
    private let selectedBar = CALayer()
    private let layouts = CALayer()
    private let groups = Island.layouts.map { _ in CALayer() }
    private let slots = Island.layouts.flatMap { $0 }.map { _ in CAGradientLayer() }
    private let flight = CAShapeLayer()
    private let head = CALayer()
    private let glint = CALayer()
    private let ripple = CALayer()
    private let dust = (0..<28).map { _ in CALayer() }
    private var plateSize = CGSize.zero
    private var lastSelection: Int?
    private var lastDeparture: Int?

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Glass and the drawings are siblings. The fixed canvas stays click-through
        // while the shelf expands below the menu bar.
        glass.appearance = NSAppearance(named: .darkAqua)
        if #available(macOS 26, *), let effect = glass as? NSGlassEffectView {
            effect.tintColor = NSColor(white: 0.12, alpha: 0.28)
        }
        addSubview(glass)
        let ink = ShelfInk(frame: bounds)
        ink.autoresizingMask = [.width, .height]
        ink.wantsLayer = true
        ink.layer?.addSublayer(scene)
        addSubview(ink)
        stage.anchorPoint = .zero
        scene.addSublayer(stage)
        stage.addSublayer(handle)
        stage.addSublayer(divider)
        stage.addSublayer(layouts)
        stage.addSublayer(actions.layer)
        handle.cornerRadius = 1.75
        handle.backgroundColor = NSColor.white.withAlphaComponent(0.82).cgColor
        divider.backgroundColor = NSColor.white.withAlphaComponent(0.24).cgColor
        selectedBar.cornerRadius = 1.5
        selectedBar.backgroundColor = NSColor.black.withAlphaComponent(0.54).cgColor
        var cursor = 0
        for (index, group) in groups.enumerated() {
            group.cornerRadius = 16
            group.cornerCurve = .continuous
            group.masksToBounds = true
            group.borderWidth = 1
            layouts.addSublayer(group)
            for _ in Island.layouts[index] {
                let tile = slots[cursor]
                cursor += 1
                tile.startPoint = .init(x: 0.42, y: 0)
                tile.endPoint = .init(x: 0.58, y: 1)
                tile.cornerRadius = 11
                tile.cornerCurve = .continuous
                group.addSublayer(tile)
            }
        }
        layouts.addSublayer(selectedBar)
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
        let nativeSize = big ? model.map { CGSize(width: $0.width, height: $0.height) } ?? size : size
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
        let changed = nativeSize != plateSize
        plateSize = nativeSize
        let plate: CGRect
        if big, let first = model?.cells.first?.rect {
            let trailing = shelf?.localUndo.maxX ?? (model?.cells.last?.rect.maxX ?? first.maxX)
            plate = CGRect(
                x: first.minX - 16, y: first.minY - 14, width: trailing - first.minX + 32,
                height: first.height + 28)
            if let shelf, let end = model?.cells.last?.rect {
                divider.frame = CGRect(
                    x: (end.maxX + shelf.localUndo.minX) / 2, y: plate.midY - 27,
                    width: 1, height: 54)
            }
        } else {
            let depth = min(10, size.height)
            plate = CGRect(x: 0, y: size.height - depth, width: size.width, height: depth)
            handle.frame = CGRect(x: plate.midX - 22, y: plate.midY - 1.75, width: 44, height: 3.5)
        }
        handle.isHidden = big
        divider.isHidden = !big || shelf == nil
        let region = plate.applying(stage.affineTransform()).offsetBy(dx: stage.position.x, dy: stage.position.y)
        if glass.frame != region {
            glass.frame = region
            let radius = min(28 * sx, region.height / 2)
            if #available(macOS 26, *), let effect = glass as? NSGlassEffectView {
                effect.cornerRadius = radius
            } else {
                glass.layer?.cornerRadius = radius
            }
        }
        layouts.isHidden = !big
        actions.layer.isHidden = !big || shelf == nil
        guard big, let model else { return }
        layouts.frame = stage.bounds
        if let shelf, changed || actionsDirty {
            actions.update(shelf, scale: window?.backingScaleFactor ?? 2)
            actionsDirty = false
        }
        actions.layer.opacity = began < 0 ? 1 : Float(min(1, max(0, (time - began - lead) / revealDuration)))
        updateGroups(model, time: time, force: changed)
        updateLight(model, time: time)
    }

    private func updateGroups(_ model: Island, time: Double, force: Bool) {
        let cells = model.cells
        let warm = NSColor.ponYellow.blended(withFraction: 0.30, of: .white) ?? NSColor.ponYellow
        var index = 0
        let fading = previous.flatMap { time - departed < fadeDuration ? $0 : nil }
        let fade = max(0, 1 - (time - departed) / fadeDuration)
        let relight = force || selection != lastSelection || lastDeparture != fading
        selectedBar.isHidden = selection == nil
        for (g, group) in groups.enumerated() {
            let range = index..<(index + Island.layouts[g].count)
            let rect = cells[index].rect.union(cells[range.upperBound - 1].rect)
            let elapsed = time - began - lead - Double(g) * stagger
            let t = began < 0 ? 1 : min(1, max(0, elapsed / revealDuration))
            group.frame = rect.offsetBy(dx: 0, dy: 8 * pow(1 - t, 2))
            group.opacity = Float(1 - pow(1 - t, 3))
            let lit = selection.map { range.contains($0) } ?? false
            if relight {
                group.backgroundColor = NSColor.black.withAlphaComponent(lit ? 0.40 : 0.22).cgColor
                group.borderColor = NSColor.white.withAlphaComponent(lit ? 0.54 : 0.20).cgColor
            }
            for i in range {
                let active = selection == i
                guard relight || active || fading == i else { continue }
                let tile = slots[i]
                let arrive = arrival > 0 ? min(1, max(0, (time - arrival + 0.055) / 0.12)) : 1
                let intensity =
                    active ? 0.72 + 0.28 * arrive : (fading == i ? 0.20 * fade : 0)
                let pad = active ? 1.6 - 0.75 * sin(.pi * arrive) : 2
                let relative = cells[i].rect.offsetBy(dx: -rect.minX, dy: -rect.minY)
                tile.frame = relative.insetBy(dx: pad, dy: pad).intersection(group.bounds.insetBy(dx: 4, dy: 4))
                if active {
                    let cell = tile.frame.offsetBy(dx: group.frame.minX, dy: group.frame.minY)
                    selectedBar.frame = CGRect(x: cell.midX - 8, y: cell.minY + 6, width: 16, height: 3)
                    selectedBar.opacity = group.opacity
                }
                let base = NSColor.white.withAlphaComponent(lit ? 0.38 : 0.28)
                let bottom = NSColor.white.withAlphaComponent(lit ? 0.20 : 0.12)
                let start = intensity > 0 ? base.blended(withFraction: intensity, of: warm) ?? warm : base
                let end =
                    intensity > 0
                    ? bottom.blended(withFraction: intensity, of: NSColor.ponYellow) ?? NSColor.ponYellow : bottom
                tile.colors = [start.cgColor, end.cgColor]
                tile.borderWidth = active ? 1 : 0.65
                tile.borderColor = NSColor.white.withAlphaComponent(active ? 0.76 : 0.24).cgColor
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
        ripple.isHidden = !selected || elapsed < -0.01 || elapsed >= rippleDuration
        if !flight.isHidden, let arc {
            let t = min(1, max(0, (time - arc.began) / arc.duration))
            let light = Float(min(1, min(t * 6, (1 - t) * 5 + 0.22)))
            let color = NSColor.ponYellow.blended(withFraction: 0.43, of: .white) ?? NSColor.ponYellow
            let path = arc.ribbon(at: time)
            flight.frame = layouts.bounds
            flight.path = path
            flight.fillColor = color.cgColor
            flight.opacity = light * 0.86
            flight.shadowPath = path
            flight.shadowColor = NSColor.ponYellow.cgColor
            head.position = arc.sample(time).point
            head.backgroundColor = (color.blended(withFraction: 0.21, of: .white) ?? color).cgColor
            head.shadowColor = NSColor.ponYellow.cgColor
            head.opacity = light
        }
        if !ripple.isHidden, let selection {
            let center = model.cells[selection].rect.center
            let t = max(0, elapsed / rippleDuration)
            let radius = 3 + 43 * (1 - pow(1 - t, 2))
            let mist = NSColor.ponYellow.blended(withFraction: 0.74, of: .white) ?? .white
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

    #if DEBUG || PON_LAB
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
