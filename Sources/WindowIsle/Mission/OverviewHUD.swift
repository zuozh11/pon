import AppKit
import UniformTypeIdentifiers

@MainActor
final class OverviewHUD {
    private var panels: [CGDirectDisplayID: OverviewPanel] = [:]
    private var icons: [pid_t: NSImage] = [:]
    private lazy var fallbackIcon = NSWorkspace.shared.icon(for: .application)
    private var grouped: Bool?

    func clear() {
        for panel in panels.values { panel.orderOut(nil) }
        panels.removeAll()
        icons.removeAll()
        grouped = nil
    }

    private func icon(_ target: WindowTarget) -> NSImage {
        if let image = icons[target.pid] { return image }
        let image = target.owner?.icon ?? fallbackIcon
        icons[target.pid] = image
        return image
    }

    func render(
        _ snapshot: OverviewSnapshot, origin: WindowTarget?, selection: WindowTarget?,
        cross: WindowTarget?, pair: Direction?, options: Preferences
    ) {
        if options.appIcons && grouped == nil {
            let dock = UserDefaults.standard.persistentDomain(forName: "com.apple.dock")
            grouped = dock?["expose-group-apps"] as? Bool ?? false
        }
        let badges = options.appIcons && grouped == false
        let motion = options.motion
        let screens = NSScreen.screens
        for id in panels.keys where !screens.contains(where: { $0.displayID == id }) {
            panels.removeValue(forKey: id)?.orderOut(nil)
        }

        for screen in screens {
            let id = screen.displayID
            let area = flip(screen.frame)
            let items = snapshot.items.filter { $0.display == id }
            // A flipped content view keeps every coordinate in Quartz points.
            func local(_ item: OverviewItem) -> CGRect {
                item.frame.offsetBy(dx: -area.minX, dy: -area.minY)
            }
            let selected = items.first { $0.target == selection }.map(local)
            let hovered = items.first { $0.target == cross && options.closeControls }.map(local)
            var marks: [Slot: Mark] = [:]
            if options.originGlow, let source = items.first(where: { $0.target == origin }) {
                let body = local(source)
                let box = body.insetBy(dx: -18, dy: -18)
                // Store cutouts relative to the glow, even when only the source moved.
                func relative(_ rect: CGRect) -> CGRect {
                    rect.offsetBy(dx: -box.minX, dy: -box.minY)
                }
                let covers = items.compactMap { item -> CGRect? in
                    let rect = local(item)
                    return item.target != origin && box.intersects(rect) ? relative(rect) : nil
                }
                if !covers.contains(where: { $0.contains(relative(body)) }) {
                    let near = box.insetBy(dx: -12, dy: -12)
                    let rim = selected.flatMap { near.intersects($0) ? relative($0) : nil }
                    let corner = hovered.flatMap { near.contains($0.origin) ? relative($0).origin : nil }
                    marks[.origin] = Mark(frame: box, art: .glow(covers, rim, corner))
                }
            }
            if options.blueSelection, let selected {
                marks[.selection] = Mark(frame: selected, art: .selection(options.tint == .pull ? .sea : options.tint))
            }
            if badges {
                for item in items {
                    let rect = local(item)
                    let x = max(0, min(area.width - 48, rect.midX - 24))
                    let y = max(0, min(area.height - 48, rect.maxY - 32))
                    let frame = CGRect(x: x, y: y, width: 48, height: 48)
                    marks[.badge(item.target)] = Mark(
                        frame: frame.insetBy(dx: -5, dy: -5), art: .badge(icon(item.target)))
                }
            }
            if let hovered, min(hovered.width, hovered.height) >= 18 {
                let frame = CGRect(x: hovered.minX - 16, y: hovered.minY - 17, width: 32, height: 32)
                marks[.cross] = Mark(frame: frame, art: .cross)
            }
            if options.arrowPair, let pair, selected != nil, let selection {
                let frame = CGRect(x: area.width / 2 - 110, y: area.height - 110, width: 220, height: 78)
                let source = origin.map(icon) ?? fallbackIcon
                marks[.pair] = Mark(frame: frame, art: .pair(pair, source, icon(selection), options.tint == .pull ? .sea : options.tint))
            }
            guard !marks.isEmpty || panels[id] != nil else { continue }
            let panel = panels[id] ?? OverviewPanel(screen: screen)
            panels[id] = panel
            panel.present(marks, frame: screen.frame, motion: motion)
        }
    }
}

private enum Slot: Hashable {
    case origin, selection
    case badge(WindowTarget)
    case cross, pair

    var depth: CGFloat {
        switch self {
        case .origin: 0
        case .selection: 1
        case .badge: 2
        case .cross: 3
        case .pair: 4
        }
    }
}

// Keep only drawing data between ticks, never the AX snapshot.
private struct Mark: Equatable {
    let frame: CGRect
    let art: Art

    enum Art: Equatable {
        case glow([CGRect], CGRect?, CGPoint?)
        case selection(Tint)
        case badge(NSImage)
        case cross
        case pair(Direction, NSImage, NSImage, Tint)
    }
}

private final class OverviewCanvas: NSView {
    override var isFlipped: Bool { true }
}

private final class OverviewPanel: NSPanel {
    private var views: [Slot: MarkView] = [:]
    private var animated = false

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        animationBehavior = .none
        level = .init(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isMovable = false
        setAccessibilityElement(false)
        let canvas = OverviewCanvas(frame: CGRect(origin: .zero, size: screen.frame.size))
        canvas.wantsLayer = true
        contentView = canvas
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present(_ marks: [Slot: Mark], frame: CGRect, motion: Bool) {
        if self.frame != frame { setFrame(frame, display: false) }
        for slot in views.keys where marks[slot] == nil {
            views.removeValue(forKey: slot)?.removeFromSuperview()
        }
        if animated && !motion {
            for view in views.values { view.layer?.removeAnimation(forKey: "appear") }
        }
        animated = motion
        for (slot, mark) in marks {
            if let view = views[slot] {
                if view.mark != mark {
                    if motion && slot == .selection, let old = view.mark,
                        hypot(old.frame.midX - mark.frame.midX, old.frame.midY - mark.frame.midY) > 35
                    {
                        // Keep the native target exact. Blend its fill at the new
                        // location without animating across unrelated windows.
                        let fade = CABasicAnimation(keyPath: "opacity")
                        fade.fromValue = 0.4
                        fade.toValue = 1
                        fade.duration = 0.115
                        fade.timingFunction = .init(name: .easeOut)
                        view.layer?.add(fade, forKey: "appear")
                    }
                    view.update(mark)
                }
                continue
            }
            let view = MarkView(frame: mark.frame)
            view.wantsLayer = true
            view.layerContentsRedrawPolicy = .onSetNeedsDisplay
            view.update(mark)
            contentView?.addSubview(view)
            views[slot] = view
            view.layer?.zPosition = slot.depth
            if motion && slot != .cross {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = slot == .origin ? 0.14 : 0.12
                view.layer?.add(fade, forKey: "appear")
            }
        }
        if marks.isEmpty {
            if isVisible { orderOut(nil) }
        } else if !isVisible {
            orderFrontRegardless()
        }
    }
}

private final class MarkView: NSView {
    override var isFlipped: Bool { true }
    private(set) var mark: Mark?

    func update(_ next: Mark) {
        // Moving a badge or cross reuses its backing layer.
        if mark?.art != next.art || mark?.frame.size != next.frame.size { needsDisplay = true }
        mark = next
        if frame != next.frame { frame = next.frame }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let mark, let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        switch mark.art {
        case .glow(let covers, let rim, let corner):
            let body = bounds.insetBy(dx: 18, dy: 18)
            let pad: CGFloat = body == rim ? 3 : 0
            let warm = NSColor(srgbRed: 1, green: 0.78, blue: 0.16, alpha: 0.83)
            context.saveGState()
            context.setShadow(offset: .zero, blur: 14, color: warm.cgColor)
            NSColor.white.setFill()
            rounded(body.insetBy(dx: -pad, dy: -pad), 8).fill()
            context.restoreGState()
            // Erase only this layer, preserving all other marks and the native rim.
            context.setBlendMode(.clear)
            rounded(body, 8).fill()
            for cover in covers { rounded(cover, 8).fill() }
            if let rim {
                rounded(rim.insetBy(dx: -6, dy: -6), 14).fill()
                cutCorner(rim.origin)
            }
            if let corner { cutCorner(corner) }
        case .selection(let tint):
            tint.color.withAlphaComponent(0.20).setFill()
            rounded(bounds, 8).fill()
        case .badge(let image):
            context.setShadow(
                offset: CGSize(width: 0, height: -1), blur: 3,
                color: NSColor.black.withAlphaComponent(0.25).cgColor)
            drawIcon(image, in: bounds.insetBy(dx: 5, dy: 5))
        case .cross:
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2.5, color: NSColor.black.cgColor)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 5.5, dy: 5.5)).fill()
            context.restoreGState()
            let lines = NSBezierPath()
            lines.lineWidth = 1.7
            lines.lineCapStyle = .round
            lines.move(to: CGPoint(x: 12.4, y: 12.4))
            lines.line(to: CGPoint(x: 19.6, y: 19.6))
            lines.move(to: CGPoint(x: 12.4, y: 19.6))
            lines.line(to: CGPoint(x: 19.6, y: 12.4))
            NSColor(white: 0.43, alpha: 1).setStroke()
            lines.stroke()
        case .pair(let direction, let source, let selected, let tint):
            drawPair(direction, source: source, selected: selected, tint: tint.color)
        }
    }

    private func rounded(_ rect: CGRect, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    private func cutCorner(_ point: CGPoint) {
        NSBezierPath(ovalIn: CGRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24)).fill()
    }

    private func drawIcon(_ icon: NSImage, in rect: CGRect) {
        icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawPair(_ direction: Direction, source: NSImage, selected: NSImage, tint: NSColor) {
        let horizontal = direction.horizontal
        let label = NSAttributedString(
            string: horizontal ? L10n.text("app.mission.horizontal") : L10n.text("app.mission.vertical"),
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
            ])
        let size = label.size()
        let width = ceil(size.width) + 92
        let card = CGRect(x: floor((bounds.width - width) / 2), y: 5, width: width, height: 68)
        let plate = rounded(card, 17)
        NSColor(white: 0.09, alpha: 0.94).setFill()
        plate.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        plate.stroke()
        for first in [true, false] {
            let active = first == direction.leading
            let offset: CGFloat = first ? 0 : 27
            let rect = CGRect(
                x: card.minX + 11 + (horizontal ? offset : 0),
                y: card.minY + 8 + (horizontal ? 0 : offset),
                width: horizontal ? 25 : 52, height: horizontal ? 52 : 25)
            (active ? tint : NSColor(white: 0.32, alpha: 1)).setFill()
            rounded(rect, 5).fill()
            drawIcon(
                active ? selected : source,
                in: CGRect(x: rect.midX - 11, y: rect.midY - 11, width: 22, height: 22))
        }
        label.draw(at: CGPoint(x: card.minX + 75, y: floor(card.midY - size.height / 2)))
    }
}

#if DEBUG || ISLE_LAB
    extension OverviewHUD {
        static func sample(in frame: CGRect, origin: Bool) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let view = MarkView()
            let box = origin ? frame.insetBy(dx: -18, dy: -18) : frame
            let mark = Mark(frame: box, art: origin ? .glow([], nil, nil) : .selection(.sea))
            view.update(mark)
            context.saveGState()
            context.translateBy(x: box.minX, y: box.minY)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            view.draw(view.bounds)
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }
#endif
