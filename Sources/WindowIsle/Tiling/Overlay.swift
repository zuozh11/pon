import Cocoa

// AX uses a top-left origin on the primary display.
func flip(_ r: CGRect) -> CGRect {
    CGRect(
        x: r.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - r.maxY, width: r.width,
        height: r.height)
}
final class PickerView: NSView {
    var tint: NSColor = .controlAccentColor
    var model: Island?
    var selection: Int?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let big = model != nil && bounds.width > 210
        if big {
            let transform = NSAffineTransform()
            transform.scaleX(by: bounds.width / 660, yBy: bounds.height / (model?.height ?? 158))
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
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 14
        shadow.set()
        NSColor(white: model?.nearby != nil ? 0.075 : 0.0, alpha: 1).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        guard big, let model else { return }
        let cells = model.cells
        for group in Island.layouts.indices {
            let groupRect = CGRect(
                x: 47 + 144 * CGFloat(group), y: model.height - 126, width: 134, height: 98)
            let plate = NSBezierPath(roundedRect: groupRect, xRadius: 10, yRadius: 10)
            let lit = selection.map { groupRect.contains(cells[$0].rect.origin) } ?? false
            NSColor(white: lit ? 0.19 : 0.105, alpha: 1).setFill()
            plate.fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: groupRect.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8).addClip()
            for (i, cell) in cells.enumerated() where groupRect.contains(cell.rect.origin) {
                let active = selection == i
                let rect = cell.rect.insetBy(dx: 0.85, dy: 0.85)
                let shape = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
                let light: CGFloat = active ? 0.47 : (lit ? 0.34 : 0.27)
                let dark: CGFloat = active ? 0.29 : (lit ? 0.205 : 0.16)
                let start =
                    active
                    ? (tint.blended(withFraction: 0.32, of: .white) ?? tint) : NSColor(white: light, alpha: 1)
                let end = active ? tint : NSColor(white: dark, alpha: 1)
                NSGradient(starting: start, ending: end)?.draw(in: shape, angle: 81)
                NSColor.white.withAlphaComponent(active ? 0.44 : 0.08).setStroke()
                shape.lineWidth = 1
                shape.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.withAlphaComponent(lit ? 0.38 : 0.26).setStroke()
            plate.stroke()
        }
    }
}
final class Overlay: NSPanel {
    var animateChanges = true
    var target: CGRect?
    private var motion: Timer?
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
        let start = frame
        let initial = alphaValue
        let begin = CACurrentMediaTime()
        let size = kind.values
        let alpha = kind.opacity
        let reduced = !animateChanges || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let timer = MainLoop.timer(1.0 / 90, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let elapsed = CACurrentMediaTime() - begin
            let t: Double
            if reduced {
                t = 100
            } else if kind == .drop {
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
            let rect = CGRect(x: x - width / 2, y: y - height, width: width, height: height)
            self.alphaValue = initial + (opacity - initial) * at(alpha)
            if self.frame != rect { self.setFrame(rect, display: true) }
            if t >= Double(max(size.count, alpha.count) - 1) {
                timer.invalidate()
                self.motion = nil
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
            target == nil && (!isVisible || alphaValue < 0.02) || (picker && frame.midX != dest.midX)
        if fresh {
            let anchor =
                cursor.map { flip(CGRect(origin: $0, size: .zero)).origin }
                ?? CGPoint(x: dest.midX, y: dest.maxY)
            let w: CGFloat = picker ? 120 : 2
            setFrame(CGRect(x: anchor.x - w / 2, y: anchor.y - 2, width: w, height: 2), display: true)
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
                to: CGRect(x: frame.midX - 60, y: frame.maxY - 2, width: 120, height: 2), opacity: 0)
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
            preview.animateChanges = options.animate
            island.animateChanges = options.animate
            preview.contentView?.layer?.borderColor = options.tint.color.withAlphaComponent(0.6).cgColor
            preview.contentView?.layer?.backgroundColor = options.tint.color.withAlphaComponent(0.14).cgColor
        }
    }
    private let swapIcon = NSImageView()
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
        swapIcon.image = NSImage(
            systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "交换窗口")
        swapIcon.symbolConfiguration = .init(pointSize: 32, weight: .semibold)
        swapIcon.contentTintColor = .labelColor
        swapIcon.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(swapIcon)
        NSLayoutConstraint.activate([
            swapIcon.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            swapIcon.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        return Overlay(v, level: NSWindow.Level.floating.rawValue)
    }()
    func draw(_ h: Hover, _ m: Island, area: CGRect, cursor: CGPoint, swap: CGRect? = nil) {
        if h.hidden {
            island.hide()
        } else {
            if picker.model?.nearby != m.nearby { island.clear() }
            let changed = picker.selection != h.index || picker.model?.screen != m.screen
            if h.expanded { picker.model = m } else if island.frame.width < 400 { picker.model = nil }
            picker.selection = h.index
            if changed { picker.needsDisplay = true }
            let w: CGFloat = m.notch ? 210 : 196
            island.show(
                h.expanded
                    ? m.frame
                    : CGRect(x: m.screen.midX - w / 2, y: m.screen.minY, width: w, height: m.notch ? 38 : 30))
        }
        swapIcon.isHidden = swap == nil
        if let rect = swap ?? h.tile?.frame(area, gap: options.spacing) {
            preview.show(rect, from: cursor)
        } else {
            preview.hide()
        }
    }
    func clear() {
        island.clear()
        preview.clear()
        picker.model = nil
        picker.selection = nil
    }
    func hide(released: Bool = false) {
        island.hide(released: released)
        preview.hide(released: released)
    }
}
