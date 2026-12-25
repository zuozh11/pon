import AppKit
import PonLayout
import QuartzCore

/// Keep the full drop zone and a transparent margin for the two icon arcs.
/// Only the inner capsule uses glass. The icons can travel outside it.
@MainActor
final class ExchangeBadge: NSView {
    private let plate = CALayer()
    private let wash = CALayer()
    private let arrow = CAShapeLayer()
    private let icons = [CALayer(), CALayer()]
    private var active = false
    private var ready = false
    private let scale: CGFloat
    private let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

    init(size: CGSize, source: CGImage?, destination: CGImage?) {
        scale = CGRect(origin: .zero, size: size).exchangeScale
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let glass = PanelMaterial.background(radius: bounds.exchangeCapsule.height / 2, legacy: .hudWindow)
        glass.frame = bounds.exchangeCapsule
        glass.appearance = NSAppearance(named: .darkAqua)
        addSubview(glass)
        let ink = NSView(frame: bounds)
        ink.wantsLayer = true
        addSubview(ink)
        plate.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        plate.frame = glass.frame
        plate.cornerRadius = plate.bounds.height / 2
        ink.layer?.addSublayer(plate)
        wash.frame = plate.bounds
        wash.cornerRadius = plate.cornerRadius
        wash.backgroundColor = NSColor.ponYellow.cgColor
        plate.addSublayer(wash)

        let path = CGMutablePath()
        for sign: CGFloat in [-1, 1] {
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: bounds.midX + x * sign * scale, y: bounds.midY + y * sign * scale)
            }
            path.move(to: point(-9, 3))
            path.addLine(to: point(9, 3))
            path.addLine(to: point(5, 7))
        }
        arrow.frame = bounds
        arrow.path = path
        arrow.fillColor = nil
        arrow.lineCap = .round
        arrow.lineJoin = .round
        arrow.lineWidth = max(1, (contrast ? 2.1 : 1.6) * scale)
        arrow.contentsScale = 2
        ink.layer?.addSublayer(arrow)
        for (icon, image) in zip(icons, [source, destination]) {
            icon.bounds = CGRect(x: 0, y: 0, width: 38 * scale, height: 38 * scale)
            icon.contentsGravity = .resizeAspect
            icon.contents = image
            ink.layer?.addSublayer(icon)
        }
        setAccessibilityLabel(L10n.text("app.preview.swapHere"))
        update(animated: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // The opaque outer path preserves the exposed portion. Only the hole
    // shows the distance-driven alpha, with no time-based interpolation.
    private let visibilityMask = CAShapeLayer()

    func reveal(_ reveal: SwapOffers.Reveal?) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let reveal, reveal.opacity < 1 else {
            layer.mask = nil
            return
        }
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(reveal.covered)
        visibilityMask.frame = bounds
        visibilityMask.fillRule = .evenOdd
        visibilityMask.path = path
        visibilityMask.backgroundColor = NSColor.white.withAlphaComponent(reveal.opacity).cgColor
        if layer.mask !== visibilityMask { layer.mask = visibilityMask }
    }

    func highlight(_ value: Bool, armed: Bool = true, animated: @autoclosure () -> Bool) {
        // Dwell completion changes the action label without starting a second animation.
        if ready != (value && armed) {
            ready = value && armed
            setAccessibilityLabel(ready ? L10n.text("app.preview.swap") : L10n.text("app.preview.swapHere"))
        }
        guard active != value else { return }
        active = value
        update(animated: animated() && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func update(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let duration = active ? DragDwell.duration : 0.14
        let timing = CAMediaTimingFunction(name: .easeOut)
        func change(_ item: CALayer, _ key: String, to value: Any) {
            let current = (item.presentation() ?? item).value(forKeyPath: key)
            item.removeAnimation(forKey: key)
            item.setValue(value, forKeyPath: key)
            guard animated, let current else { return }
            let transition = CABasicAnimation(keyPath: key)
            transition.fromValue = current
            transition.toValue = value
            transition.duration = duration
            transition.timingFunction = timing
            item.add(transition, forKey: key)
        }
        change(wash, "opacity", to: active ? 1.0 : 0.0)
        change(
            plate, "borderColor",
            to: (active ? NSColor.ponYellow : NSColor.white.withAlphaComponent(contrast ? 0.64 : 0.28)).cgColor)
        change(plate, "borderWidth", to: max(0.75, (active ? 1.65 : 0.85) * scale))
        change(
            arrow, "strokeColor",
            to: (active ? NSColor.black : .white).cgColor)
        let opacity = arrow.presentation()?.opacity ?? arrow.opacity
        arrow.removeAnimation(forKey: "passing")
        let radius = 43 * scale
        for (index, icon) in icons.enumerated() {
            let sign: CGFloat = index == 0 ? 1 : -1
            let end = CGPoint(x: bounds.midX + sign * (active ? radius : -radius), y: bounds.midY)
            let start = icon.presentation()?.position ?? icon.position
            icon.position = end
            icon.removeAnimation(forKey: "exchange")
            guard animated, start != end else { continue }
            // Follow the remaining segment of the same parabola on reversal.
            // Its crest stays at ±20 pt, even after repeated interruptions.
            let x = (start.x - bounds.midX) / radius
            let direction = (end.x - bounds.midX) / radius
            let path = CGMutablePath()
            path.move(to: start)
            path.addQuadCurve(
                to: end,
                control: CGPoint(
                    x: (start.x + end.x) / 2,
                    y: end.y + sign * 20 * scale * (1 - x * direction)))
            let flight = CAKeyframeAnimation(keyPath: "position")
            flight.path = path
            flight.duration = duration
            flight.timingFunction = timing
            icon.add(flight, forKey: "exchange")
            if index == 0 {
                let passing = CAKeyframeAnimation(keyPath: "opacity")
                passing.values = [opacity, x * direction <= 0 ? 0.2 : opacity, Float(1)]
                passing.duration = flight.duration
                passing.timingFunction = flight.timingFunction
                arrow.add(passing, forKey: "passing")
            }
        }
    }
}
