import AppKit
import UniformTypeIdentifiers

@MainActor
final class OverviewHUD {
    // Window geometry is compared with the snapshot already held for input.
    // Keep only the remaining visual inputs here, never a second AX tree.
    private struct Layout: Equatable {
        let entries: [CGDirectDisplayID: ScreenHistory.Entry]
        let highlight: MissionPairing.Highlight?
        let selection, cross: WindowTarget?
        let display: CGDirectDisplayID?
        let external: Bool?
        let options: Preferences
        let motion, dark, reduceTransparency, wallpaperOnly: Bool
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
        cross: WindowTarget?, options: Preferences, wallpaperOnly: Bool,
        highlight: MissionPairing.Highlight? = nil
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
            entries: entries, highlight: highlight, selection: selection, cross: cross,
            display: navigation?.display,
            external: navigation?.external, options: options, motion: motion, dark: dark,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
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
            func otherWindows(_ target: WindowTarget) -> [CGRect] {
                items.compactMap { $0.target == target ? nil : local($0) }
            }
            func cuts(in rect: CGRect, by windows: [CGRect]) -> [CGRect] {
                windows.compactMap { cover in
                    guard rect.intersects(cover) else { return nil }
                    return cover.offsetBy(dx: -rect.minX, dy: -rect.minY)
                }
            }
            func selectionMark(_ rect: CGRect, avoiding covers: [CGRect], side: Direction? = nil) -> Mark {
                let glass = !next.reduceTransparency && min(rect.width, rect.height) >= 56
                return Mark(frame: rect, art: .selection(cuts(in: rect, by: covers), glass: glass, side: side))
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
            if let highlight, let item = items.first(where: { $0.target == highlight.target }) {
                let tile = local(item)
                if let side = highlight.side {
                    let covers = otherWindows(item.target)
                    marks[.pairBase] = selectionMark(tile, avoiding: covers, side: side)
                    let rim = tile.insetBy(dx: -MissionMarks.outset, dy: -MissionMarks.outset)
                    marks[.pair] = Mark(frame: rim, art: .pair(cuts(in: rim, by: covers)))
                } else {
                    marks[.pair] = Mark(frame: tile, art: .partner)
                }
            }
            if !wallpaperOnly, options.blueSelection, let selected {
                let rect = local(selected)
                var covers = otherWindows(selected.target)
                marks[.selection] = selectionMark(rect, avoiding: covers)
                // The close disk floats above the tint. Only the label needs to avoid it.
                if let hovered {
                    covers.append(CGRect(x: hovered.minX - 12, y: hovered.minY - 13, width: 24, height: 24))
                }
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
    static let selectionColor = NSColor(srgbRed: 0.10, green: 0.48, blue: 0.96, alpha: 0.20)

    static let rim: CGFloat = 4.75
    static let outset = rim + 1.5
    static let rimColor = NSColor(srgbRed: 59 / 255, green: 153 / 255, blue: 252 / 255, alpha: 1)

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
    case selection, pairBase, pair
    case wallpaper(WindowTarget)
    case badge(WindowTarget)
    case caption, cross, hint

    var depth: CGFloat {
        switch self {
        case .pair: 1
        case .selection, .pairBase: 0.5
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
        case partner
        case pair([CGRect])
        case selection([CGRect], glass: Bool, side: Direction?)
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
            if motion && slot != .pair && slot != .pairBase {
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
    private lazy var caption = NSTextField(labelWithString: "")
    private lazy var appIcon = NSImageView()
    private var glass: NSView?
    private lazy var gold: CAGradientLayer = {
        let tint = reflection()
        let mask = CALayer()
        mask.backgroundColor = NSColor.black.cgColor
        tint.mask = mask
        return tint
    }()
    private(set) var mark: Mark?

    // Filling a Retina-sized selection in draw(_:) can stall the first
    // transaction for every display. Keep the fill on the compositor.
    override var wantsUpdateLayer: Bool {
        switch mark?.art {
        case .selection, .wallpaper, .pair, .partner: true
        default: false
        }
    }

    override func updateLayer() {
        guard let layer else { return }
        let cuts: [CGRect]
        layer.cornerRadius = 8
        switch mark?.art {
        case .partner:
            layer.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.10).cgColor
            layer.borderColor = NSColor.systemBlue.withAlphaComponent(0.55).cgColor
            layer.borderWidth = 1.5
            cuts = []
        case .pair(let covers):
            layer.backgroundColor = nil
            layer.borderColor = MissionMarks.rimColor.cgColor
            layer.cornerRadius += MissionMarks.outset
            layer.borderWidth = MissionMarks.rim
            cuts = covers
        case .selection(let covers, _, _):
            layer.masksToBounds = true
            layer.backgroundColor = glass?.isHidden == false ? nil : MissionMarks.selectionColor.cgColor
            cuts = covers
        case .wallpaper(let image, let crop, _, let covers):
            if (layer.contents as AnyObject?) !== image { layer.contents = image }
            if layer.contentsRect != crop { layer.contentsRect = crop }
            layer.masksToBounds = true
            cuts = covers
        default: return
        }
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

    private func reflection() -> CAGradientLayer {
        let shine = CAGradientLayer()
        shine.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        shine.startPoint = CGPoint(x: 0.15, y: 1)
        shine.endPoint = CGPoint(x: 0.85, y: 0)
        shine.locations = [0, 0.26, 0.59, 1]
        return shine
    }

    private func updateGlass(_ enabled: Bool, side: Direction?) {
        if enabled, glass == nil, let pane = PanelMaterial.previewGlass(radius: 8, opacity: 0.18) {
            // Use unflipped coordinates like LandingSurface. Keep the tint independent of pane opacity.
            let surface = NSView(frame: bounds)
            surface.wantsLayer = true
            surface.autoresizingMask = [.width, .height]
            pane.frame = surface.bounds
            pane.autoresizingMask = [.width, .height]
            surface.addSubview(pane)
            let shine = reflection()
            shine.frame = surface.bounds
            shine.colors = [
                NSColor(srgbRed: 0.68, green: 0.87, blue: 1, alpha: 0.23).cgColor,
                MissionMarks.selectionColor.withAlphaComponent(0.19).cgColor,
                MissionMarks.selectionColor.withAlphaComponent(0.23).cgColor,
                NSColor(srgbRed: 0.56, green: 0.77, blue: 1, alpha: 0.19).cgColor,
            ]
            surface.layer?.addSublayer(shine)
            addSubview(surface)
            glass = surface
        }
        glass?.isHidden = !enabled

        // Both gradients span the whole tile. Moving only the mask keeps the light continuous at the split.
        guard let side else { return }
        let surface = enabled ? glass : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let host = (surface ?? self).layer, gold.superlayer !== host {
            gold.colors =
                surface == nil
                ? nil
                : [
                    NSColor(srgbRed: 1, green: 240 / 255, blue: 170 / 255, alpha: 0.46).cgColor,
                    NSColor.ponYellow.withAlphaComponent(0.41).cgColor,
                    NSColor.ponYellow.withAlphaComponent(0.54).cgColor,
                    NSColor(srgbRed: 1, green: 230 / 255, blue: 134 / 255, alpha: 0.40).cgColor,
                ]
            gold.backgroundColor = surface == nil ? NSColor.ponYellow.withAlphaComponent(0.50).cgColor : nil
            host.addSublayer(gold)
        }
        if gold.frame != bounds { gold.frame = bounds }
        let edge: CGRectEdge = side == .left ? .minXEdge : .maxXEdge
        gold.mask?.frame = gold.bounds.divided(atDistance: gold.bounds.width / 2, from: edge).slice
    }

    func update(_ next: Mark) {
        // Moving a badge or cross reuses its backing layer.
        if mark?.art != next.art || mark?.frame.size != next.frame.size || mark?.progress != next.progress {
            needsDisplay = true
        }
        if case .hint(let view) = next.art, view.superview !== self {
            subviews = [view]
        }
        let fresh = mark == nil
        mark = next
        if frame != next.frame { frame = next.frame }
        // A slot has one role for its lifetime. Moving a caption reuses its glass.
        switch next.art {
        case .selection(_, let enabled, let side):
            updateGlass(enabled, side: side)
        case .caption(let icon, let text):
            if fresh {
                PanelMaterial.install(in: self, radius: 16, legacy: .popover)
                caption.font = Self.font
                caption.lineBreakMode = .byTruncatingTail
                addSubview(appIcon)
                addSubview(caption)
            }
            appIcon.image = icon
            appIcon.frame = CGRect(x: 5, y: 3, width: 26, height: 26)
            caption.stringValue = text
            let x: CGFloat = icon == nil ? 11 : 33
            caption.frame = CGRect(x: x, y: 7, width: max(1, bounds.width - x - 10), height: 19)
        case .cross where fresh:
            let disk = PanelMaterial.background(radius: 11, legacy: .popover)
            disk.frame = bounds.insetBy(dx: 5, dy: 5)
            addSubview(disk)
            let glyph = NSImageView(frame: bounds.insetBy(dx: 10, dy: 10))
            glyph.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
            glyph.contentTintColor = .labelColor
            addSubview(glyph)
        default: break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let mark, let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        switch mark.art {
        case .hint: break  // Shared keyboard guide, hosted as a subview.
        case .partner, .pair, .wallpaper: break  // Composited by updateLayer().
        case .selection(let cuts, _, _):
            MissionMarks.selectionColor.setFill()
            rounded(bounds, 8).fill()
            for cut in cuts { context.clear(cut) }
        case .caption, .cross: break
        case .badge(let image):
            context.setShadow(
                offset: CGSize(width: 0, height: -1), blur: 3,
                color: NSColor.black.withAlphaComponent(0.25).cgColor)
            drawIcon(image, in: bounds.insetBy(dx: 5, dy: 5))
        }
    }

    private func rounded(_ rect: CGRect, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    private func drawIcon(_ icon: NSImage, in rect: CGRect) {
        icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
