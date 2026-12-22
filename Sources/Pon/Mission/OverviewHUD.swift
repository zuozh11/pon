import AppKit
import UniformTypeIdentifiers

@MainActor
final class OverviewHUD {
    // Window geometry is compared with the snapshot already held for input.
    // Keep only the remaining visual inputs here, never a second AX tree.
    private struct Layout: Equatable {
        let entries: [CGDirectDisplayID: ScreenHistory.Entry]
        let selection, cross: WindowTarget?
        let display: CGDirectDisplayID?
        let external: Bool?
        let options: Preferences
        let motion, dark, wallpaperOnly: Bool
        let backdropRevision: Int?
        let pointer: CGPoint?
    }
    private var layout: Layout?
    var backdrop: MissionBackdrop? {
        didSet {
            layout = nil
            if backdrop != nil { stopExit() }
        }
    }
    private var exiting: [OverviewPanel] = []
    private var exitTimer: Timer?
    private var panels: [CGDirectDisplayID: OverviewPanel] = [:]
    private var icons: [pid_t: NSImage] = [:]
    private lazy var fallbackIcon = NSWorkspace.shared.icon(for: .application)
    private var grouped: Bool?
    private var hint: (external: Bool, view: ShortcutHint)?
    private var caption: (target: WindowTarget, text: String, width: CGFloat)?

    private func appName(for target: WindowTarget) -> (text: String, width: CGFloat)? {
        if let caption, caption.target == target { return (caption.text, caption.width) }
        guard let text = target.pid == getpid() ? L10n.brand : target.owner?.localizedName, !text.isEmpty else {
            return nil
        }
        let width = ceil((text as NSString).size(withAttributes: [.font: MarkView.font]).width)
        caption = (target, text, width)
        return (text, width)
    }

    private func stopExit() {
        exitTimer?.invalidate()
        exitTimer = nil
        for panel in exiting { panel.orderOut(nil) }
        exiting.removeAll()
    }

    func clear(fadeWallpaper: Bool) {
        layout = nil
        if !fadeWallpaper { stopExit() }
        for panel in panels.values {
            if fadeWallpaper && panel.beginExit() { exiting.append(panel) } else { panel.orderOut(nil) }
        }
        panels.removeAll()
        icons.removeAll()
        grouped = nil
        hint = nil
        caption = nil
        guard !exiting.isEmpty, exitTimer == nil else { return }
        let start = CACurrentMediaTime()
        // Never rebuild or stretch wallpaper while the system restores windows.
        // Fade the detached panel only while its original tiles are still there.
        exitTimer = MainLoop.timer(1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let elapsed = CACurrentMediaTime() - start
            guard elapsed < OverviewPanel.exitDuration else { return stopExit() }
            let targets = Set(exiting.flatMap { $0.exitFrames.keys })
            let live = WindowStack.visibleFrames(targets, local: SettingsWindow.visibleTarget)
            for panel in exiting { panel.advanceExit(live: live, elapsed: elapsed) }
            if !exiting.contains(where: { $0.isVisible }) { stopExit() }
        }
    }

    private func icon(_ target: WindowTarget) -> NSImage {
        if let image = icons[target.pid] { return image }
        let image = target.owner?.icon ?? fallbackIcon
        icons[target.pid] = image
        return image
    }

    func render(
        _ snapshot: OverviewSnapshot, sameGeometry: Bool, entries: [CGDirectDisplayID: ScreenHistory.Entry],
        selection: WindowTarget?, navigation: (display: CGDirectDisplayID, external: Bool)?,
        cross: WindowTarget?, options: Preferences, wallpaperOnly: Bool
    ) {
        let backdrop = options.depthStrength > 0 ? self.backdrop : nil
        if wallpaperOnly && backdrop == nil {
            clear(fadeWallpaper: false)
            return
        }
        // An empty native tree can precede dismissal or a quick reversal.
        if snapshot.items.isEmpty {
            clear(fadeWallpaper: options.motion)
            return
        }
        let motion = options.motion
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let pointer = backdrop.map { _ in MainLoop.pointer }
        let next = Layout(
            entries: entries, selection: selection, cross: cross, display: navigation?.display,
            external: navigation?.external, options: options, motion: motion, dark: dark,
            wallpaperOnly: wallpaperOnly, backdropRevision: backdrop?.revision, pointer: pointer)
        if sameGeometry && next == layout { return }
        if layout?.dark != dark { hint = nil }
        layout = next
        if !exiting.isEmpty { stopExit() }
        if options.appIcons && grouped == nil {
            let dock = UserDefaults.standard.persistentDomain(forName: "com.apple.dock")
            grouped = dock?["expose-group-apps"] as? Bool ?? false
        }
        let badges = options.appIcons && grouped == false
        if caption?.target != selection { caption = nil }
        let screens = NSScreen.screens
        for id in panels.keys where !screens.contains(where: { $0.displayID == id }) {
            panels.removeValue(forKey: id)?.orderOut(nil)
        }

        for screen in screens {
            let id = screen.displayID
            let origin = entries[id]?.current
            let previousWindow = MissionMarks.previousWindow(
                defaultTarget: entries[id]?.recent.first, source: origin)
            let area = flip(screen.frame)
            let items = snapshot.items.filter { $0.display == id }
            // A flipped content view keeps every coordinate in Quartz points.
            func local(_ item: OverviewItem) -> CGRect {
                item.frame.offsetBy(dx: -area.minX, dy: -area.minY)
            }
            let selected = items.first { $0.target == selection }
            let hovered = items.first { $0.target == cross && options.closeControls }.map(local)
            let screenBounds = CGRect(origin: .zero, size: area.size)
            var marks: [Slot: Mark] = [:]
            func obstacles(for target: WindowTarget, avoidClose: Bool = true) -> [CGRect] {
                var others: [CGRect] = []
                others.reserveCapacity(items.count + 1)
                for item in items where item.target != target { others.append(local(item)) }
                if avoidClose, let hovered {
                    others.append(CGRect(x: hovered.minX - 12, y: hovered.minY - 13, width: 24, height: 24))
                }
                return others
            }
            backdrop?.prepare(on: id, screen: area, items: items, entry: entries[id])
            if let backdrop, let pointer, let desktop = backdrop.screens[id], desktop.frame == area,
                let weights = backdrop.blends[id], !weights.isEmpty
            {
                for item in items {
                    guard let weight = weights[item.target] else { continue }
                    // AX can publish the destination while WindowServer still reports
                    // the moving tile, even with Pon!'s fades disabled.
                    let tile = item.live
                    let clear = item.target == selection || item.target == cross || tile.contains(pointer)
                    guard let rect = desktop.localTile(tile) else { continue }
                    let cuts = items.compactMap { other -> CGRect? in
                        let cover = other.live
                        guard other.target != item.target, cover.intersects(tile) else { return nil }
                        return cover.offsetBy(dx: -tile.minX, dy: -tile.minY)
                    }
                    let progress = motion ? backdrop.progress(for: item) : 1
                    marks[.wallpaper(item.target)] = Mark(
                        frame: rect,
                        art: .wallpaper(
                            desktop.image, desktop.crop(rect), clear ? 0 : weight * options.depthStrength, cuts),
                        progress: progress)
                }
            }
            if !wallpaperOnly, options.originGlow {
                // The close button sits above both sets of corners.
                for item in items where item.target == origin || item.target == previousWindow {
                    let color = item.target == origin ? options.tint.color : MissionMarks.previousColor
                    let corners = MissionMarks.origin(
                        on: local(item), in: screenBounds, avoiding: obstacles(for: item.target, avoidClose: false))
                    for (corner, frame) in corners {
                        marks[.corner(item.target, corner)] = Mark(frame: frame, art: .corner(corner, color))
                    }
                }
            }
            if !wallpaperOnly, options.blueSelection, let selected {
                let rect = local(selected)
                let covers = obstacles(for: selected.target)
                let cuts = covers.compactMap { cover -> CGRect? in
                    guard rect.intersects(cover) else { return nil }
                    return cover.offsetBy(dx: -rect.minX, dy: -rect.minY)
                }
                marks[.selection] = Mark(frame: rect, art: .selection(cuts))
                if let app = appName(for: selected.target),
                    let frame = MissionMarks.label(
                        on: rect, width: min(320, app.width + (badges ? 48 : 26)),
                        in: screenBounds, avoiding: covers)
                {
                    marks[.caption] = Mark(
                        frame: frame,
                        art: .caption(
                            badges ? icon(selected.target) : nil, app.text))
                }
            }
            if !wallpaperOnly, badges {
                for item in items {
                    if item.target == selection && marks[.caption] != nil { continue }
                    let rect = local(item)
                    let x = max(0, min(area.width - 48, rect.midX - 24))
                    let y = max(0, min(area.height - 48, rect.maxY - 32))
                    let frame = CGRect(x: x, y: y, width: 48, height: 48)
                    if marks[.caption]?.frame.intersects(frame) == true { continue }
                    marks[.badge(item.target)] = Mark(
                        frame: frame.insetBy(dx: -5, dy: -5), art: .badge(icon(item.target)))
                }
            }
            if !wallpaperOnly, let hovered, min(hovered.width, hovered.height) >= 18 {
                let frame = CGRect(x: hovered.minX - 16, y: hovered.minY - 17, width: 32, height: 32)
                marks[.cross] = Mark(frame: frame, art: .cross)
            }
            if let navigation, navigation.display == id, !items.isEmpty {
                if hint?.external != navigation.external {
                    hint = (navigation.external, ShortcutHint(external: navigation.external, dark: dark))
                }
                if let view = hint?.view,
                    let frame = MissionMarks.hint(
                        size: view.frame.size, in: screenBounds,
                        avoiding: items.map(local) + marks.values.map(\.frame))
                {
                    marks[.hint] = Mark(frame: frame, art: .hint(view))
                }
            }
            guard !marks.isEmpty || panels[id] != nil else { continue }
            let panel = panels[id] ?? OverviewPanel(screen: screen)
            panels[id] = panel
            panel.present(marks, frame: screen.frame, motion: motion)
        }
    }
}

enum MissionMarks {
    static let previousColor = NSColor(srgbRed: 0.78, green: 0.86, blue: 0.94, alpha: 0.74)

    static func previousWindow(defaultTarget: WindowTarget?, source: WindowTarget?) -> WindowTarget? {
        guard let source, defaultTarget != source else { return nil }
        return defaultTarget
    }

    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var left: Bool { self == .topLeft || self == .bottomLeft }
        var top: Bool { self == .topLeft || self == .topRight }
        // Match the native rim's outer contour. Thicken the accent towards the tile only.
        static let outset: CGFloat = 6.5
        static let stroke: CGFloat = 6
        private static let outerRadius: CGFloat = 18.5

        func path(in box: CGRect) -> CGPath {
            let x = left ? box.minX + Self.stroke / 2 : box.maxX - Self.stroke / 2
            let y = top ? box.minY + Self.stroke / 2 : box.maxY - Self.stroke / 2
            let end = CGPoint(x: x, y: top ? box.maxY : box.minY)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: left ? box.maxX : box.minX, y: y))
            path.addArc(
                tangent1End: CGPoint(x: x, y: y), tangent2End: end,
                radius: min(Self.outerRadius - Self.stroke / 2, box.width / 2))
            path.addLine(to: end)
            return path
        }
    }

    // Four small backing layers keep the centre transparent even on large Retina displays.
    static func origin(on tile: CGRect, in screen: CGRect, avoiding covers: [CGRect]) -> [Corner: CGRect] {
        let outer = tile.insetBy(dx: -Corner.outset, dy: -Corner.outset)
        let side = min(32, min(outer.width, outer.height) / 3)
        guard side >= 10 else { return [:] }
        var corners: [Corner: CGRect] = [:]
        for corner in Corner.allCases {
            let box = CGRect(
                x: corner.left ? outer.minX : outer.maxX - side,
                y: corner.top ? outer.minY : outer.maxY - side, width: side, height: side)
            if screen.contains(box), !covers.contains(where: { $0.intersects(box) }) {
                corners[corner] = box
            }
        }
        return corners
    }

    static func hint(size: CGSize, in screen: CGRect, avoiding covers: [CGRect]) -> CGRect? {
        let frame = CGRect(
            x: floor(screen.midX - size.width / 2), y: screen.maxY - size.height - 10,
            width: size.width, height: size.height)
        guard screen.insetBy(dx: 10, dy: 0).contains(frame),
            !covers.contains(where: { $0.intersects(frame.insetBy(dx: -4, dy: -4)) })
        else { return nil }
        return frame
    }

    static func label(on tile: CGRect, width: CGFloat, in screen: CGRect, avoiding covers: [CGRect]) -> CGRect? {
        let w = min(max(68, width), tile.width, screen.width)
        guard w >= 68, tile.height >= 32 else { return nil }
        let x = min(max(screen.minX, tile.midX - w / 2), screen.maxX - w)
        for y in [tile.maxY - 16, tile.maxY - 36, tile.midY - 16] {
            let box = CGRect(x: x, y: y, width: w, height: 32)
            if screen.contains(box), !covers.contains(where: { $0.intersects(box) }) { return box }
        }
        return nil
    }
}

private enum Slot: Hashable {
    case corner(WindowTarget, MissionMarks.Corner)
    case selection
    case wallpaper(WindowTarget)
    case badge(WindowTarget)
    case caption, cross, hint

    var depth: CGFloat {
        switch self {
        case .corner: 1
        case .selection: 0.5
        case .wallpaper: 0
        case .badge: 2
        case .caption: 3
        case .cross: 4
        case .hint: 5
        }
    }
}

// Keep only drawing data between ticks, never the AX snapshot.
private struct Mark: Equatable {
    let frame: CGRect
    let art: Art
    var progress: CGFloat = 1

    enum Art: Equatable {
        case corner(MissionMarks.Corner, NSColor)
        case selection([CGRect])
        case wallpaper(CGImage, CGRect, CGFloat, [CGRect])
        case caption(NSImage?, String)
        case badge(NSImage)
        case hint(ShortcutHint)
        case cross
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
        canvas.layer?.masksToBounds = true
        contentView = canvas
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    static let exitDuration: TimeInterval = 0.14

    private(set) var exitFrames: [WindowTarget: CGRect] = [:]

    func beginExit() -> Bool {
        let area = flip(frame)
        for (slot, view) in views {
            guard case .wallpaper(let target) = slot, let layer = view.layer else {
                view.removeFromSuperview()
                continue
            }
            let visible = layer.presentation()?.opacity ?? layer.opacity
            guard visible > 0 else {
                view.removeFromSuperview()
                continue
            }
            layer.removeAnimation(forKey: "appear")
            layer.opacity = visible
            exitFrames[target] = view.frame.offsetBy(dx: area.minX, dy: area.minY)
        }
        return !exitFrames.isEmpty
    }

    func advanceExit(live: [WindowTarget: CGRect], elapsed: TimeInterval) {
        guard isVisible else { return }
        var opacity: CGFloat = 0
        for (target, start) in exitFrames {
            let amount = live[target].map { MissionGeometry.exitOpacity(from: start, to: $0) } ?? 0
            if amount == 0 {
                views[.wallpaper(target)]?.removeFromSuperview()
                exitFrames[target] = nil
            } else {
                opacity = max(opacity, amount)
            }
        }
        guard opacity > 0 else { return orderOut(nil) }
        alphaValue = min(alphaValue, opacity, max(0, 1 - elapsed / Self.exitDuration))
    }

    func present(_ marks: [Slot: Mark], frame: CGRect, motion: Bool) {
        var appearing: [MarkView] = []
        var changed = self.frame != frame || views.count != marks.count || animated != motion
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
                    changed = true
                    if motion && (slot == .selection || slot == .caption), let old = view.mark,
                        hypot(old.frame.midX - mark.frame.midX, old.frame.midY - mark.frame.midY) > 35
                    {
                        // Fade in place without travelling across unrelated windows.
                        let fade = CABasicAnimation(keyPath: "opacity")
                        fade.fromValue = 0.4
                        fade.toValue = 1
                        fade.duration = 0.115
                        fade.timingFunction = .init(name: .easeOut)
                        view.layer?.add(fade, forKey: "appear")
                    }
                    view.update(mark)
                    if case .wallpaper(_, _, let weight, _) = mark.art {
                        view.blend(to: weight, duration: motion ? (weight == 0 ? 0.10 : 0.22) : 0)
                    }
                }
                continue
            }
            changed = true
            let view = MarkView(frame: mark.frame)
            view.wantsLayer = true
            view.layerContentsRedrawPolicy = .onSetNeedsDisplay
            view.update(mark)
            contentView?.addSubview(view)
            views[slot] = view
            view.layer?.zPosition = slot.depth
            if motion {
                view.layer?.opacity = 0
                appearing.append(view)
            } else if case .wallpaper(_, _, let weight, _) = mark.art {
                view.blend(to: weight, duration: 0)
            }
        }
        guard !marks.isEmpty else {
            if isVisible { orderOut(nil) }
            return
        }
        // Commit changed HUD state in this tick even during native event tracking.
        if changed { contentView?.displayIfNeeded() }
        if !isVisible { orderFrontRegardless() }
        if changed { CATransaction.flush() }
        // Ordering a deferred panel and drawing the first frame can consume the
        // fade before the compositor sees it. Start on the attached layers only
        // after committing the transparent frame, including late wallpaper.
        if !appearing.isEmpty {
            CATransaction.begin()
            for view in appearing {
                if case .wallpaper(_, _, let weight, _) = view.mark?.art {
                    view.blend(to: weight, duration: 0.24, entering: true)
                } else {
                    view.blend(to: 1, duration: 0.12, entering: true)
                }
            }
            CATransaction.commit()
        }
    }
}

private final class MarkView: NSView {
    override var isFlipped: Bool { true }
    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let graphite = NSColor(white: 0.14, alpha: 1)
    private(set) var mark: Mark?

    // Filling a Retina-sized selection in draw(_:) can stall the first
    // transaction for every display. Keep the fill on the compositor.
    override var wantsUpdateLayer: Bool {
        switch mark?.art {
        case .selection, .wallpaper: true
        default: false
        }
    }

    override func updateLayer() {
        guard let layer else { return }
        let cuts: [CGRect]
        switch mark?.art {
        case .selection(let covers):
            layer.backgroundColor = Tint.sea.color.withAlphaComponent(0.20).cgColor
            cuts = covers
        case .wallpaper(let image, let crop, _, let covers):
            if (layer.contents as AnyObject?) !== image { layer.contents = image }
            if layer.contentsRect != crop { layer.contentsRect = crop }
            layer.masksToBounds = true
            cuts = covers
        default: return
        }
        layer.cornerRadius = 8
        let progress = mark?.progress ?? 1
        guard !cuts.isEmpty || progress < 1 else {
            layer.mask = nil
            return
        }
        let mask = CAShapeLayer()
        mask.frame = bounds
        // Keep gesture progress separate from hover opacity so motion never restarts the fade.
        mask.opacity = Float(progress)
        mask.path = cuts.reduce(CGPath(rect: bounds, transform: nil)) { path, cut in
            path.subtracting(CGPath(rect: cut, transform: nil))
        }
        layer.mask = mask
    }

    func blend(to weight: CGFloat, duration: TimeInterval, entering: Bool = false) {
        guard let layer else { return }
        let target = Float(weight)
        guard entering || layer.opacity != target else { return }
        let current = entering ? 0 : (layer.presentation()?.opacity ?? layer.opacity)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = target
        layer.removeAnimation(forKey: "appear")
        if duration > 0, current != target {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = current
            fade.toValue = target
            fade.duration = duration
            fade.timingFunction = .init(name: .easeInEaseOut)
            layer.add(fade, forKey: "appear")
        }
        CATransaction.commit()
    }

    func update(_ next: Mark) {
        // Moving a badge or cross reuses its backing layer.
        if mark?.art != next.art || mark?.frame.size != next.frame.size || mark?.progress != next.progress {
            needsDisplay = true
        }
        if case .hint(let view) = next.art, view.superview !== self {
            subviews = [view]
        }
        mark = next
        if frame != next.frame { frame = next.frame }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let mark, let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        switch mark.art {
        case .hint: break  // Shared keyboard guide, hosted as a subview.
        case .wallpaper: break  // Composited by updateLayer().
        case .corner(let corner, let color):
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(MissionMarks.Corner.stroke)
            context.addPath(corner.path(in: bounds))
            context.strokePath()
        case .selection(let cuts):
            Tint.sea.color.withAlphaComponent(0.20).setFill()
            rounded(bounds, 8).fill()
            for cut in cuts { context.clear(cut) }
        case .caption(let icon, let text):
            Self.graphite.setFill()
            rounded(bounds, 16).fill()
            if let icon { drawIcon(icon, in: CGRect(x: 4, y: 2, width: 28, height: 28)) }
            let start: CGFloat = icon == nil ? 13 : 35
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let rect = CGRect(x: start, y: 8, width: bounds.width - start - 13, height: 17)
            (text as NSString).draw(
                in: rect,
                withAttributes: [
                    .font: Self.font, .foregroundColor: NSColor.white, .paragraphStyle: style,
                ])
        case .badge(let image):
            context.setShadow(
                offset: CGSize(width: 0, height: -1), blur: 3,
                color: NSColor.black.withAlphaComponent(0.25).cgColor)
            drawIcon(image, in: bounds.insetBy(dx: 5, dy: 5))
        case .cross:
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2.5, color: NSColor.black.cgColor)
            Self.graphite.setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 5.5, dy: 5.5)).fill()
            context.restoreGState()
            let lines = NSBezierPath()
            lines.lineWidth = 1.7
            lines.lineCapStyle = .round
            lines.move(to: CGPoint(x: 12.4, y: 12.4))
            lines.line(to: CGPoint(x: 19.6, y: 19.6))
            lines.move(to: CGPoint(x: 12.4, y: 19.6))
            lines.line(to: CGPoint(x: 19.6, y: 12.4))
            NSColor.white.setStroke()
            lines.stroke()
        }
    }

    private func rounded(_ rect: CGRect, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    private func drawIcon(_ icon: NSImage, in rect: CGRect) {
        icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

#if DEBUG || PON_LAB
    extension OverviewHUD {
        static func sample(in frame: CGRect, origin: Bool) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let color = origin ? Tint.pon.color : MissionMarks.previousColor
            var marks = MissionMarks.origin(on: frame, in: .infinite, avoiding: []).map {
                Mark(frame: $0.value, art: .corner($0.key, color))
            }
            if !origin { marks.insert(Mark(frame: frame, art: .selection([])), at: 0) }
            for mark in marks {
                let view = MarkView()
                view.update(mark)
                context.saveGState()
                context.translateBy(x: mark.frame.minX, y: mark.frame.minY)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                view.draw(view.bounds)
                context.endTransparencyLayer()
                context.restoreGState()
            }
        }
    }
#endif
