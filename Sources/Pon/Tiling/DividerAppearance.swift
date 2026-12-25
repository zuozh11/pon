import AppKit
import PonLayout

// The system can replace a background panel's cursor without changing
// NSCursor.current in Pon!. Check the cursor seed, never the cursor image.
struct GripCursor {
    private var vertical: Bool?
    private var seed: UInt32?
    private var nextCheck: TimeInterval = 0

    func matches(_ live: UInt32?) -> Bool {
        seed != nil && seed == live
    }

    mutating func release(read: () -> UInt32?, current: () -> Bool, restore: () -> Void) {
        defer { self = GripCursor() }
        guard vertical != nil else { return }
        if let seed, let live = read() {
            if seed == live { restore() }
        } else if current() {
            restore()
        }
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
            } else if current() {
                return
            }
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

    func contains(_ p: CGPoint) -> Bool { frame.contains(p) }

    // Reach three points into each native resize edge without extending along the seam.
    static let edgeOverlap: CGFloat = 3

    static func padded(_ opening: CGRect, vertical: Bool) -> CGRect {
        opening.insetBy(dx: vertical ? -edgeOverlap : 0, dy: vertical ? 0 : -edgeOverlap)
    }

    // Follow the current animated length. Across the seam take the entire
    // gap, retaining the visible grip as a minimum on narrow or flush edges.
    func spanning(_ gap: CGRect, vertical: Bool) -> Self {
        let opening = Self.padded(gap, vertical: vertical)
        var hit = frame
        if vertical {
            hit.origin.x = min(frame.minX, opening.minX)
            hit.size.width = max(frame.maxX, opening.maxX) - hit.minX
        } else {
            hit.origin.y = min(frame.minY, opening.minY)
            hit.size.height = max(frame.maxY, opening.maxY) - hit.minY
        }
        return Self(frame: hit)
    }

    func local(to canvas: CGRect) -> CGRect {
        CGRect(
            x: frame.minX - canvas.minX, y: canvas.maxY - frame.maxY,
            width: frame.width, height: frame.height)
    }
}

// Independent from the interactive panel so previewing cannot change the
// cursor, steal a native edge press or start a linked resize.
@MainActor
final class LiveGrip {
    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    enum State: CGFloat {
        case hidden = 40
        case preview = 50
        case hover = 54
        case pressed = 62
    }

    private static let colors = (0...32).map { step in
        let white = NSColor(white: 241.0 / 255, alpha: 1)
        return (white.blended(withFraction: CGFloat(step) / 32, of: .ponYellow) ?? white).cgColor
    }
    private var lengthVelocity: CGFloat = 0
    private var frameInterval: TimeInterval {
        1 / Double(min(120, max(60, panel.screen?.maximumFramesPerSecond ?? 60)))
    }
    private let bar = CALayer()
    private let core = CALayer()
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
        bar.cornerRadius = PonMotion.gripWidth / 2
        bar.borderWidth = 0.5
        bar.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
        bar.shadowColor = NSColor.black.cgColor
        bar.shadowOpacity = 0.32
        core.cornerRadius = 0.75
        core.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
        bar.addSublayer(core)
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
        let regroup =
            group.map {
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
                landing = MainLoop.timer(frameInterval, repeats: true) { [weak self] timer in
                    guard let self, self.landing === timer else { return timer.invalidate() }
                    let t = min(1, (CACurrentMediaTime() - began) / 0.16)
                    let k = t * t * (3 - 2 * t)
                    let p = CGPoint(
                        x: origin.x + (self.destination.x - origin.x) * k,
                        y: origin.y + (self.destination.y - origin.y) * k)
                    self.panel.setFrameOrigin(
                        flip(CGRect(x: p.x - 130, y: p.y - 130, width: 260, height: 260)).origin)
                    if t >= 1 {
                        timer.invalidate()
                        self.landing = nil
                    }
                }
                return place(origin, vertical: split.seam.vertical, pressed: pressed, animated: animated)
            }
        }
        if landing == nil {
            place(destination, vertical: split.seam.vertical, pressed: pressed, animated: animated)
        }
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

    func celebrate(_ split: VisibleSplit, from local: VisibleSplit) {
        hide(animated: false)
        display(local, animated: false)
        if local.targets != split.targets {
            display(split, animated: true)
        }
        guard let parent = panel.contentView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let canvas = burstCanvas
        canvas.frame = parent.bounds
        parent.addSubview(canvas)
        burst = canvas
        canvas.smokeOnly = false
        canvas.display(0, vertical: vertical)
        draw()
        canvas.displayIfNeeded()
        CATransaction.commit()
        let start = CACurrentMediaTime()
        transition = MainLoop.timer(frameInterval, repeats: true) { [weak self] timer in
            guard let self, self.transition === timer else { return timer.invalidate() }
            let elapsed = CACurrentMediaTime() - start
            if self.burst?.smokeOnly == true, elapsed >= PonMotion.smokeTailEnd {
                self.hide(animated: false)
            } else if elapsed < PonMotion.duration {
                self.burst?.display(elapsed, vertical: self.vertical)
                self.draw()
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
            bar.isHidden = true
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
        draw()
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
            lengthVelocity = 0
            length = next.rawValue
            if next == .hidden { panel.orderOut(nil) }
            return
        }
        // Present the first hover sample and its hit surface in the same turn.
        if next == .hover, panel.alphaValue == 0 { panel.alphaValue = 0.05 }
        let initial = panel.alphaValue
        // Critically damped. Keep the velocity on a quick reversal, and
        // move the hit footprint with the visible bar on each display tick.
        let delta = length - next.rawValue
        let rate: CGFloat = 42
        let speed = lengthVelocity
        let slope = speed + rate * delta
        let start = CACurrentMediaTime()
        transition = MainLoop.timer(frameInterval, repeats: true) { [weak self] timer in
            guard let self, self.transition === timer else { return timer.invalidate() }
            let elapsed = CACurrentMediaTime() - start
            let t = min(1, elapsed / 0.18)
            let decay = t >= 1 ? 0 : exp(-rate * elapsed)
            self.panel.alphaValue = initial + (end - initial) * t * t * (3 - 2 * t)
            self.length = next.rawValue + (delta + slope * elapsed) * decay
            self.lengthVelocity = (speed - rate * slope * elapsed) * decay
            self.draw()
            if t >= 1 {
                timer.invalidate()
                self.transition = nil
                if next == .hidden { self.panel.orderOut(nil) }
            }
        }
    }

    private func draw() {
        // Keep one bar and shadow through impact and rest. The canvas only paints particles.
        let sample = burst?.sample
        let width = sample?.bar.width ?? PonMotion.gripWidth
        let span = sample?.bar.height ?? length
        let offset = sample?.bar.midY ?? 0
        let size = vertical ? CGSize(width: width, height: span) : CGSize(width: span, height: width)
        let frame = CGRect(
            x: center.x - size.width / 2 - (vertical ? 0 : offset),
            y: center.y - size.height / 2 - (vertical ? offset : 0),
            width: size.width, height: size.height)
        if state == .hover, let hoverInkChanged {
            let canvas = flip(panel.frame)
            let ink = CGRect(
                x: canvas.minX + frame.minX, y: canvas.maxY - frame.maxY,
                width: frame.width, height: frame.height)
            hoverInkChanged(panel.alphaValue > 0 && !bar.isHidden ? GripFootprint(frame: ink) : nil)
        }
        let highlight =
            sample?.accent ?? ((length - State.hover.rawValue) / (State.pressed.rawValue - State.hover.rawValue))
        let color = Self.colors[Int((min(1, max(0, highlight)) * CGFloat(Self.colors.count - 1)).rounded())]
        let frameChanged = bar.frame != frame
        let colorChanged = bar.backgroundColor != color
        let shadow = Float(sample?.shadowOpacity ?? 0.32)
        let line = Float(sample?.coreOpacity ?? 1)
        guard frameChanged || colorChanged || shadow != bar.shadowOpacity || line != core.opacity else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        bar.shadowOpacity = shadow
        core.opacity = line
        if frameChanged {
            bar.cornerRadius = min(width, span) / 2
            bar.frame = frame
            core.bounds = CGRect(
                origin: .zero, size: vertical ? CGSize(width: 1.5, height: 16) : CGSize(width: 16, height: 1.5))
            core.position = CGPoint(x: size.width / 2, y: size.height / 2)
        }
        if colorChanged { bar.backgroundColor = color }
        if bar.shadowPath?.boundingBoxOfPath.size != size {
            bar.shadowPath = CGPath(
                roundedRect: bar.bounds, cornerWidth: bar.cornerRadius, cornerHeight: bar.cornerRadius,
                transform: nil)
        }
    }
}

// The four sides of a moving window can settle independently. Only the
// passive panels are per contact. Sampling and AX verification stay shared.
