import AppKit
import PonLayout
import QuartzCore

/// Keep the full drop zone and a transparent margin for the two icon arcs.
/// The small gradient plate never samples the windows behind the badge.
@MainActor
final class ExchangeBadge: NSView {
    private let plate = CAGradientLayer()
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
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || contrast
        plate.frame = bounds.exchangeCapsule
        plate.cornerRadius = plate.bounds.height / 2
        plate.colors = [
            NSColor(white: 0.20, alpha: solid ? 1 : 0.83).cgColor,
            NSColor(white: 0.08, alpha: solid ? 1 : 0.87).cgColor,
        ]
        plate.shadowColor = NSColor.black.cgColor
        plate.borderWidth = contrast ? 1.5 : 0.75
        plate.borderColor = NSColor.white.withAlphaComponent(contrast ? 0.8 : 0.32).cgColor
        plate.shadowOpacity = 0.18
        plate.shadowOffset = CGSize(width: 0, height: -2 * scale)
        plate.shadowRadius = 5 * scale
        plate.shadowPath = CGPath(
            roundedRect: plate.bounds, cornerWidth: plate.cornerRadius,
            cornerHeight: plate.cornerRadius, transform: nil)
        layer?.addSublayer(plate)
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
        layer?.addSublayer(arrow)
        for (icon, image) in zip(icons, [source, destination]) {
            icon.bounds = CGRect(x: 0, y: 0, width: 38 * scale, height: 38 * scale)
            icon.contentsGravity = .resizeAspect
            icon.contents = image
            layer?.addSublayer(icon)
        }
        setAccessibilityLabel(L10n.text("app.preview.swapHere"))
        update(animated: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func highlight(_ value: Bool, armed: Bool = true, animated: @autoclosure () -> Bool) {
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
        func change(_ item: CALayer, _ key: String, to value: Any) {
            let current = (item.presentation() ?? item).value(forKeyPath: key)
            item.removeAnimation(forKey: key)
            item.setValue(value, forKeyPath: key)
            guard animated, let current else { return }
            let transition = CABasicAnimation(keyPath: key)
            transition.fromValue = current
            transition.toValue = value
            transition.duration = 0.10
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            item.add(transition, forKey: key)
        }
        change(wash, "opacity", to: active ? 0.16 : 0.0)
        change(
            plate, "borderColor",
            to: (active ? NSColor.ponYellow : NSColor.white.withAlphaComponent(contrast ? 0.64 : 0.28)).cgColor)
        change(plate, "borderWidth", to: max(0.75, (active ? 1.65 : 0.85) * scale))
        change(
            arrow, "strokeColor",
            to: (active ? NSColor.ponYellow.blended(withFraction: 0.24, of: .white) ?? NSColor.ponYellow : .white)
                .cgColor)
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
            flight.duration = 0.045 + 0.095 * min(1, abs(x - direction) / 2)
            flight.timingFunction = CAMediaTimingFunction(name: .easeOut)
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
