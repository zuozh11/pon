import Foundation
import PonLayout

/// Previews use the same top-left coordinate system as the desktop. All state here
/// is local to the player. No events, preferences or actual window frames are set.
struct StudioScene {
    static let screen = CGRect(x: 0, y: 0, width: 640, height: 240)
    // Keep production edge and island hit tests at desktop scale.
    static let virtualScreen = screen.applying(.init(scaleX: 2, y: 2))

    struct Window: Identifiable {
        let id: MiniWindow.Kind
        var frame: CGRect
        init(_ id: MiniWindow.Kind, _ frame: CGRect) {
            self.id = id
            self.frame = frame
        }
    }

    var windows: [Window] = []  // back to front
    var pointer: CGPoint?
    var keys: [String] = []
    var pressed = false
    var zone: ResizeTarget?
    var preview: CGRect?
    var pending: Tile?
    var hoveredCandidate: MiniWindow.Kind?
    var island: Island?
    var dwellDeadline: TimeInterval?
    var shelf: DragShelf?
    var shelfSize: CGSize?
    var slot: Int?
    var handle: CGPoint?
    var floatingPair = false
    var apartSince: TimeInterval?
    var ponElapsed: TimeInterval?
    var ponStarted: TimeInterval?
    var smokeCenter: CGPoint?
    var overview = 0.0
    var focused = MiniWindow.Kind.writing
    var selected = MiniWindow.Kind.gallery

    func hit(_ point: CGPoint) -> Window? {
        windows.last { $0.frame.contains(point) }
    }

    mutating func focus(at point: CGPoint, automatic: Bool) {
        guard let hit = hit(point) else { return }
        if overview > 0 {
            selected = hit.id
        } else if automatic {
            let above = windows.reversed().prefix { $0.id != hit.id }
            if !above.contains(where: { $0.frame.intersects(hit.frame) }) {
                focused = hit.id
            }
        }
    }

    static let desktop = [
        Window(.gallery, CGRect(x: 25, y: 22, width: 252, height: 172)),
        Window(.calendar, CGRect(x: 445, y: 41, width: 172, height: 157)),
        Window(.writing, CGRect(x: 143, y: 54, width: 277, height: 165)),
    ]

    static let spread = [
        Window(.gallery, CGRect(x: 21, y: 47, width: 181, height: 132)),
        Window(.calendar, CGRect(x: 451, y: 41, width: 168, height: 149)),
        Window(.writing, CGRect(x: 225, y: 53, width: 203, height: 124)),
    ]

    mutating func presentOverview(_ amount: CGFloat) {
        overview = amount
        windows = Self.desktop.enumerated().map { i, item in
            Window(item.id, item.frame.blend(to: Self.spread[i].frame, at: amount))
        }
        // Clicking a covered window brings it in front on the way back.
        if focused == .gallery { windows.swapAt(0, 2) }
    }

    mutating func cycleSelection(backward: Bool) {
        guard overview > 0 else {
            selected = focused == .gallery ? .writing : .gallery
            presentOverview(1)
            return
        }
        selected = adjacentSelection(backward: backward)
    }

    func adjacentSelection(backward: Bool) -> MiniWindow.Kind {
        // Follow the visible order of the thumbnails, regardless of stacking.
        let ids = windows.sorted { $0.frame.minX < $1.frame.minX }.map(\.id)
        guard let index = ids.firstIndex(of: selected) else { return selected }
        return ids[(index + (backward ? -1 : 1) + ids.count) % ids.count]
    }

    // Selection, opacity and focus all refer to the original stack.
    func dimming(_ id: MiniWindow.Kind) -> CGFloat {
        guard id != selected, overview > 0 else { return 0 }
        let galleryBehind = focused != .gallery
        return (galleryBehind ? id == .gallery : id == .writing) ? 0 : 0.6 * overview
    }

    static func halves(
        at x: CGFloat, gap: CGFloat, margin: CGFloat, leading: MiniWindow.Kind = .writing,
        trailing: MiniWindow.Kind? = nil
    ) -> [Window] {
        var left = Tile.left.frame(screen, gap: gap, margin: margin)
        var right = Tile.right.frame(screen, gap: gap, margin: margin)
        let offset = x - screen.midX
        left.size.width += offset
        right.origin.x += offset
        right.size.width -= offset
        return [Window(leading, left), Window(trailing ?? (leading == .writing ? .gallery : .writing), right)]
    }

    mutating func pair(
        at x: CGFloat, gap: CGFloat, margin: CGFloat, leading: MiniWindow.Kind = .writing,
        trailing: MiniWindow.Kind? = nil
    ) {
        let neighbor = trailing ?? windows.first(where: { $0.id != leading })?.id
        pending = nil
        hoveredCandidate = nil
        let center = min(485, max(155, x))
        windows = Self.halves(at: center, gap: gap, margin: margin, leading: leading, trailing: neighbor)
        handle = CGPoint(x: center, y: Self.screen.midY)
    }

    static func candidate(in tile: CGRect) -> CGRect {
        CGRect(x: tile.midX - 96, y: tile.midY - 60, width: 192, height: 120)
    }

    // Candidate windows precede the placed window. Drawing, hover and clicks use identical rectangles.
    static func choices(for placed: MiniWindow.Kind, in slot: CGRect) -> [Window] {
        let width = min(130, (slot.width - 44) / 2)
        let kinds: [MiniWindow.Kind] = [.calendar, .gallery, .writing]
        return kinds.filter { $0 != placed }.enumerated().map { i, kind in
            let x = slot.midX + (i == 0 ? -width - 8 : 8)
            return Window(kind, CGRect(x: x, y: slot.midY - 58, width: width, height: 105))
        }
    }

    mutating func offerChoices(in slot: Tile, gap: CGFloat, margin: CGFloat, beside placed: Window) {
        pending = slot
        hoveredCandidate = nil
        handle = nil
        windows = Self.choices(for: placed.id, in: slot.frame(Self.screen, gap: gap, margin: margin)) + [placed]
    }

    @discardableResult
    mutating func hoverCandidate(at point: CGPoint?) -> Bool {
        guard pending != nil else { return false }
        let before = hoveredCandidate
        hoveredCandidate = point.flatMap { p in
            windows.dropLast().first { choice in
                // Include the caption that straddles the bottom of the thumbnail.
                var frame = choice.frame
                frame.size.height += 13
                return frame.contains(p)
            }?.id
        }
        return before != hoveredCandidate
    }

    mutating func acceptCandidate(at point: CGPoint, gap: CGFloat, margin: CGFloat) {
        guard let pending, let placed = windows.last else { return }
        hoverCandidate(at: point)
        guard let picked = hoveredCandidate else { return }
        pair(
            at: Self.screen.midX, gap: gap, margin: margin, leading: pending == .left ? picked : placed.id,
            trailing: pending == .left ? placed.id : picked)
    }

    mutating func showFillMode(_ options: Preferences) {
        let screen = Self.screen
        let gap = options.spacing
        let margin = options.margin
        self = StudioScene()
        if options.islandMode == .assisted {
            pair(at: screen.midX, gap: gap, margin: margin)
        } else {
            let right = Tile.right.frame(screen, gap: gap, margin: margin)
            windows = [
                Window(.gallery, right.insetBy(dx: 26, dy: 30)),
                Window(.writing, Tile.left.frame(screen, gap: gap, margin: margin)),
            ]
        }
    }

    func handlePosition(at point: CGPoint) -> CGPoint? {
        guard let handle, windows.count == 2 else { return nil }
        let a = windows[0].frame
        let b = windows[1].frame
        let gap = max(a.minX, b.minX) - min(a.maxX, b.maxX)
        guard abs(point.x - handle.x) <= max(14, gap / 2) else { return nil }
        let top = max(a.minY, b.minY, Self.screen.minY)
        let bottom = min(a.maxY, b.maxY, Self.screen.maxY)
        let span = GripSpan(lower: top, length: bottom - top)
        guard let y = span.center(at: point.y) else { return nil }
        return CGPoint(x: handle.x, y: y)
    }
}

extension CGRect {
    func blend(to target: CGRect, at t: CGFloat) -> CGRect {
        CGRect(
            x: minX + (target.minX - minX) * t, y: minY + (target.minY - minY) * t,
            width: width + (target.width - width) * t, height: height + (target.height - height) * t)
    }
}

extension StudioScene {
    struct Drag {
        let pane: Pane
        private let heightScale: CGFloat
        let down: CGPoint
        let start: Window
        let zone: ResizeTarget
        let divider: CGPoint?
        private var seam: SplitSeam?
        private var shelf: DragShelf?
        private var hover = Hover()
        private var rawEdge = Hover()
        private var landing = DragDwell()

        init?(
            pane: Pane, at point: CGPoint, scene: StudioScene, options: Preferences, time: TimeInterval,
            modified: Bool = false, heightScale: CGFloat = 1
        ) {
            self.heightScale = heightScale
            self.pane = pane
            down = point
            if options.divider, !modified, pane != .motion || scene.hit(point) == nil,
                let grip = scene.handle, scene.handlePosition(at: point) != nil,
                let left = scene.windows.first, let right = scene.windows.last,
                let opening = SplitSeam(left.frame, right.frame, spacing: options.spacing), opening.vertical,
                GripFootprint(
                    frame: CGRect(
                        x: grip.x - PonMotion.gripWidth / 2, y: grip.y * heightScale - 25,
                        width: PonMotion.gripWidth, height: 50)
                )
                .spanning(opening.strip, vertical: true)
                .contains(CGPoint(x: point.x, y: point.y * heightScale))
            {
                seam = scene.floatingSeam(gap: options.spacing)
                divider = grip
                start = left
                zone = .move
            } else {
                guard let window = scene.hit(point) else { return nil }
                let rect = window.frame
                let target: ResizeTarget
                if scene.floatingPair {
                    target = .move
                } else if pane == .motion || modified {
                    target = .from(point: point, frame: rect, center: options.centerFraction)
                } else {
                    // Unmodified tiling previews can be grabbed like a regular
                    // macOS window, with a narrow resize band on all four edges.
                    let x: ResizeTarget.Band =
                        point.x < rect.minX + 9 ? .start : point.x >= rect.maxX - 9 ? .end : .middle
                    let y: ResizeTarget.Band =
                        point.y < rect.minY + 9 ? .start : point.y >= rect.maxY - 9 ? .end : .middle
                    target = ResizeTarget(column: x, row: y)
                }
                divider = nil
                start = window
                zone = target
                if pane == .snap, target == .move, options.quickIsland {
                    shelf = DragShelf(in: virtualScreen, canUndo: false)
                }
            }
        }

        mutating func update(
            _ scene: inout StudioScene, to point: CGPoint, options: Preferences, time: TimeInterval
        ) {
            let dx = point.x - down.x
            let dy = point.y - down.y
            if let divider {
                scene.ponElapsed = nil
                if let seam {
                    let moved = seam.moved(by: dx)
                    scene.windows.sort { $0.frame.minX < $1.frame.minX }
                    scene.windows[0].frame = moved.first
                    scene.windows[1].frame = moved.second
                    scene.handle = moved.strip.center
                } else {
                    scene.pair(at: divider.x + dx, gap: options.spacing, margin: options.margin, leading: start.id)
                    scene.zone = nil
                }
                scene.handle?.y = divider.y
                return
            }
            if scene.floatingPair {
                guard let index = scene.windows.firstIndex(where: { $0.id == start.id }) else { return }
                scene.windows.remove(at: index)
                scene.windows.append(Window(start.id, start.frame.offsetBy(dx: dx, dy: dy).clamped(to: screen)))
                scene.checkContact(gap: options.spacing, time: time, animated: options.animate)
                return
            }
            scene.handle = nil
            scene.focused = start.id
            scene.zone = zone
            let frame = start.frame
            let proposed: CGRect
            if zone == .move {
                var rect = frame.offsetBy(dx: dx, dy: dy)
                if pane == .snap && frame.height > 190 {
                    rect = CGRect(
                        x: point.x - (down.x - frame.minX) / frame.width * 242,
                        y: point.y - (down.y - frame.minY) / frame.height * 150, width: 242, height: 150)
                }
                proposed = rect.clamped(to: screen)
            } else {
                let size = CGSize(
                    width: max(min(frame.width, 139), frame.width + dx * CGFloat(zone.column.rawValue)),
                    height: max(min(frame.height, 95), frame.height + dy * CGFloat(zone.row.rawValue)))
                proposed = zone.anchored(size: size, in: frame).intersection(
                    screen.insetBy(dx: 5, dy: 5).union(frame))
            }
            scene.windows.removeAll { $0.id == start.id }
            scene.windows.append(Window(start.id, proposed))
            guard pane == .snap, zone == .move else { return }

            let virtual = CGPoint(x: point.x * 2, y: point.y * 2)
            // The island stays pinned to the top at its native proportions.
            let shelfPoint = CGPoint(x: virtual.x, y: virtual.y * heightScale)
            shelf?.update(shelfPoint, blocked: !options.quickIsland)
            rawEdge.updateEdge(
                virtual, screen: virtualScreen, enabled: options.edge && shelf?.visible != true, threshold: 24)
            landing.update(rawEdge.tile.map(DragDwell.Target.edge), at: time, releasing: false)
            hover = landing.armed ? rawEdge : Hover()
            scene.dwellDeadline = landing.deadline
            scene.shelf = shelf
            scene.island = shelf?.visible == true ? shelf?.island : nil
            if let island = scene.island { hover.select(shelfPoint, in: island) }
            scene.slot = hover.index
            scene.preview = hover.tile?.frame(screen, gap: options.spacing, margin: options.margin)
        }

        func finish(_ scene: inout StudioScene, options: Preferences) {
            defer {
                scene.dwellDeadline = nil
                scene.shelf = nil
                scene.island = nil
                scene.preview = nil
                scene.slot = nil
            }
            guard let target = scene.preview, let tile = hover.tile else { return }
            scene.windows[scene.windows.count - 1].frame = target
            guard tile == .left || tile == .right else { return }
            let opposite: Tile = tile == .left ? .right : .left
            let fits =
                scene.windows.first?.frame.matchesPlacement(
                    opposite.frame(screen, gap: options.spacing, margin: options.margin)) == true
            let fill = options.companions && hover.remaining == [opposite]
            if fill && scene.windows.count > 2 {
                scene.offerChoices(
                    in: opposite, gap: options.spacing, margin: options.margin, beside: Window(start.id, target))
            } else if fits || fill {
                let leading = tile == .left ? start.id : scene.windows[0].id
                scene.pair(at: screen.midX, gap: options.spacing, margin: options.margin, leading: leading)
            }
        }
    }
}

extension CGRect {
    fileprivate func clamped(to bounds: CGRect) -> CGRect {
        CGRect(
            x: max(5, min(bounds.width - width - 5, minX)),
            y: max(5, min(bounds.height - height - 5, minY)), width: width, height: height)
    }
}
