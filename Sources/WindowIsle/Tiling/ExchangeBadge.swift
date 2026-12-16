import AppKit
import QuartzCore

/// Only the two small glyphs fly. Window geometry and hit testing are unchanged
/// until mouse-up. Repeated movement within a target doesn't restart the effect.
@MainActor
final class ExchangeBadge: NSView {
    private let first = CALayer()
    private let second = CALayer()
    private var pair: (WindowTarget, WindowTarget)?
    private let arrow = NSImageView()
    private let hint = NSTextField(labelWithString: L10n.text("app.preview.swap"))

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 166, height: 96))
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.045, alpha: 0.72).cgColor
        layer?.cornerRadius = 22
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.8
        layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        arrow.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)
        arrow.symbolConfiguration = .init(pointSize: 17, weight: .semibold)
        arrow.contentTintColor = NSColor(white: 1, alpha: 0.78)
        arrow.frame = CGRect(x: 69, y: 42, width: 28, height: 23)
        addSubview(arrow)
        hint.font = .systemFont(ofSize: 12, weight: .medium)
        hint.textColor = .white
        hint.alignment = .center
        hint.frame = CGRect(x: 10, y: 8, width: 146, height: 17)
        addSubview(hint)
        for icon in [first, second] {
            icon.bounds = .init(x: 0, y: 0, width: 42, height: 42)
            icon.contentsGravity = .resizeAspect
            layer?.addSublayer(icon)
        }
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 166).isActive = true
        heightAnchor.constraint(equalToConstant: 96).isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func clear() {
        guard pair != nil else { return }
        pair = nil
        isHidden = true
        for icon in [first, second] {
            icon.removeAllAnimations()
            icon.contents = nil
        }
    }

    func show(source: WindowTarget, target: WindowTarget, animated: Bool) {
        guard source != pair?.0 || target != pair?.1 else { return }
        pair = (source, target)
        isHidden = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (icon, window, sign) in [(first, source, 1.0), (second, target, -1.0)] {
            let image = window.owner?.icon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
            var bounds = CGRect(x: 0, y: 0, width: 84, height: 84)
            icon.contents = image?.cgImage(forProposedRect: &bounds, context: nil, hints: nil)
            let dest = CGPoint(x: 83 + sign * 46, y: 54)
            let start =
                (icon.presentation()?.position).flatMap { $0.x > 0 ? $0 : nil } ?? CGPoint(x: 83 - sign * 46, y: 54)
            icon.position = dest
            icon.removeAllAnimations()
            guard animated else { continue }
            let arc = CAKeyframeAnimation(keyPath: "position")
            arc.values = [
                start, CGPoint(x: 83 - sign * 23, y: 54 + 14 * sign),
                CGPoint(x: 83 + sign * 12, y: 54 + 18 * sign),
                CGPoint(x: dest.x + 2 * sign, y: 54), dest,
            ].map(NSValue.init(point:))
            arc.keyTimes = [0, 0.30, 0.52, 0.86, 1]
            arc.calculationMode = .cubic
            let lift = CAKeyframeAnimation(keyPath: "transform.scale")
            lift.values = [0.96, sign > 0 ? 1.07 : 0.86, 1]
            let flight = CAAnimationGroup()
            flight.animations = [arc, lift]
            flight.duration = 0.32
            flight.timingFunction = .init(controlPoints: 0.19, 0.64, 0.32, 1)
            icon.add(flight, forKey: "exchange")
        }
    }
}
