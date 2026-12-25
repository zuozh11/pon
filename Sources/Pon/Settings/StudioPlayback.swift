import Foundation
import PonLayout

extension StudioScene {
    // Both players show the same two candidates. Only a click expands a choice into the open tile.
    mutating func playChoice(
        placed: CGRect, gallery: CGRect, right: CGRect, pointer origin: CGPoint, progress: Double
    ) {
        func ease(_ from: Double, _ to: Double) -> Double {
            let t = max(0, min(1, (progress - from) / (to - from)))
            return t * t * (3 - 2 * t)
        }
        let cards = Self.choices(for: .writing, in: right)
        let enter = ease(0, 0.20)
        let fill = ease(0.72, 1)
        let first = cards[0].frame
        let second = cards[1].frame
        windows = [
            Window(.gallery, gallery.blend(to: second, at: enter).blend(to: right, at: fill)),
            Window(.writing, placed),
        ]
        if fill == 0 {
            let calendar = gallery.offsetBy(dx: -45, dy: 18).blend(to: first, at: enter)
            windows.insert(Window(.calendar, calendar), at: 0)
        }
        if progress >= 0 {
            let approach = ease(0.02, 0.30)
            let cross = ease(0.41, 0.61)
            pointer = CGPoint(
                x: origin.x + (first.midX - origin.x) * approach + (second.midX - first.midX) * cross,
                y: origin.y + (first.midY - origin.y) * approach)
            pressed = (0.66...0.76).contains(progress)
            if enter > 0.87 && fill == 0 {
                pending = .right
                hoverCandidate(at: pointer)
            }
        }
    }

    // Edge tiling needs two independent drops. Only an island layout offers candidates.
    static func edgePair(at fraction: Double, options: Preferences) -> Self {
        let time = fraction * WindowDemo.Topic.edges.seconds
        let gap = options.spacing
        let left = Tile.left.frame(screen, gap: gap, margin: options.margin)
        let right = Tile.right.frame(screen, gap: gap, margin: options.margin)
        func ease(_ start: Double, _ end: Double) -> CGFloat {
            let p = max(0, min(1, (time - start) / (end - start)))
            return p * p * (3 - 2 * p)
        }
        let first = 202 - 196 * ease(0.3, 1.2)
        let second = 450 + 184 * ease(2.95, 3.8)
        let note = CGRect(x: first - 112, y: 48, width: 224, height: 144)
        let photos = CGRect(x: second - 108, y: 44, width: 216, height: 152)
        var scene = StudioScene()
        scene.windows = [
            Window(.writing, note.blend(to: left, at: ease(1.95, 2.23))),
            Window(.gallery, photos.blend(to: right, at: ease(4.55, 4.83))),
        ]
        if time < 1.95 {
            scene.pressed = time >= 0.3
            if time >= 1.2 + DragDwell.duration { scene.preview = left }
        } else if time < 4.55 {
            scene.pressed = time >= 2.95
            if time >= 3.8 + DragDwell.duration { scene.preview = right }
        }
        if scene.pressed {
            scene.keys = options.studioKeycaps
            if options.quickIsland { scene.shelf = DragShelf(in: virtualScreen, canUndo: false) }
        }
        let x = first + (second - first) * ease(2.18, 2.85)
        let reach = ease(4.76, 5.42)
        if time >= 5.35 && options.divider { scene.handle = screen.center }
        if fraction < 1 { scene.pointer = CGPoint(x: x + (screen.midX - x) * reach, y: screen.midY) }
        return scene
    }

    /// The final frame becomes an interactive desktop without replaying the intro.
    static func playback(
        _ pane: Pane, at t: Double, options: Preferences, heightScale: CGFloat = 1,
        candidateCount: Int = 1
    ) -> Self {
        var scene = StudioScene()
        func ease(_ from: Double, _ to: Double) -> Double {
            let p = max(0, min(1, (t - from) / (to - from)))
            return p * p * (3 - 2 * p)
        }
        switch pane {
        case .motion:
            let move = ease(0, 0.4)
            let reach = ease(0.42, 0.56)
            let resize = ease(0.58, 0.95)
            let frame = CGRect(
                x: 128 + 89 * move, y: 59 - 32 * move, width: 241 + 91 * resize, height: 134 + 53 * resize)
            scene.windows = [Window(.writing, frame)]
            let point = CGPoint(
                x: frame.midX + (frame.width / 2 - 14) * reach,
                y: frame.midY + (frame.height / 2 - 11) * reach)
            scene.pointer = point
            scene.zone = .from(point: point, frame: frame, center: options.centerFraction)
            scene.pressed = t < 0.4 || (0.58...0.95).contains(t)
            if t < 0.95 { scene.keys = options.studioKeycaps }
        case .snap:
            let gap = options.spacing
            guard options.quickIsland, var shelf = DragShelf(in: virtualScreen, canUndo: false) else {
                if options.edge { return edgePair(at: t, options: options) }
                scene.pair(at: screen.midX, gap: gap, margin: options.margin)
                return scene
            }
            let left = Tile.left.frame(screen, gap: gap, margin: options.margin)
            let right = Tile.right.frame(screen, gap: gap, margin: options.margin)
            let gallery = CGRect(x: 371, y: 42, width: 229, height: 161)
            let land = 0.53
            let approach = ease(0.05, 0.23)
            let pick = ease(0.29, 0.43)
            let entry = shelf.entrance.center
            let panel = shelf.island
            let cell = panel.cells[1].rect.applying(.init(scaleX: panel.scale, y: panel.scale))
            var point = CGPoint(
                x: 300 + (entry.x / 2 - 300) * approach, y: 125 + (entry.y / (2 * heightScale) - 125) * approach)
            point.x += ((panel.frame.minX + cell.midX) / 2 - point.x) * pick
            point.y += ((panel.frame.minY + cell.midY) / (2 * heightScale) - point.y) * pick
            let dragged = CGRect(x: point.x - 112, y: max(4, point.y - 57), width: 240, height: 145)
            let placed = dragged.blend(to: left, at: ease(land, land + 0.06))
            if t < land {
                scene.pointer = point
                scene.pressed = t >= 0.05
                if scene.pressed {
                    scene.keys = options.studioKeycaps
                    // Reconstruct entry before hit testing the current frame, even when seeking.
                    if approach == 1 { shelf.update(entry, blocked: false) }
                    let cursor = CGPoint(x: 2 * point.x, y: 2 * point.y * heightScale)
                    shelf.update(cursor, blocked: false)
                    scene.shelf = shelf
                    if shelf.visible {
                        // Use the film clock for the expansion, independent of SwiftUI layout.
                        let open = ease(0.20, 0.26)
                        scene.shelfSize = shelf.compact.blend(to: shelf.frame, at: open).size
                        scene.island = panel
                        scene.slot = panel.index(at: cursor)
                        scene.preview = scene.slot.map {
                            panel.cells[$0].tile.frame(screen, gap: gap, margin: options.margin)
                        }
                    }
                }
            }
            let singleCandidate = candidateCount == 1
            let paired = singleCandidate ? 0.67 : 0.87
            if !options.companions {
                scene.windows = [Window(.gallery, gallery), Window(.writing, placed)]
            } else if t < paired {
                if singleCandidate {
                    let other = gallery.blend(to: right, at: ease(land + 0.06, paired))
                    scene.windows = [Window(.gallery, other), Window(.writing, placed)]
                } else {
                    scene.playChoice(
                        placed: placed, gallery: gallery, right: right, pointer: point,
                        progress: (t - land) / (paired - land))
                }
            } else {
                let from = singleCandidate ? point : Self.choices(for: .writing, in: right)[1].frame.center
                let reach = ease(paired, paired + 0.08)
                let slide = options.divider && singleCandidate ? ease(0.78, 0.94) : 0
                let seam = screen.midX + 79 * slide
                scene.pair(at: seam, gap: gap, margin: options.margin)
                if options.divider {
                    scene.pointer = CGPoint(
                        x: from.x + (seam - from.x) * reach,
                        y: from.y + (screen.midY - from.y) * reach)
                    scene.pressed = slide > 0 && slide < 1
                }
            }
        default:
            // Command goes down first. Keep holding it past the physical
            // 180 ms threshold after the first Tab before spreading the windows.
            if options.commandTab {
                let taps = [0.045, 0.36, 0.54, 0.72]
                if t < 0.91 {
                    scene.keys = ["⌘"]
                    if taps.contains(where: { $0 <= t && t < $0 + 0.05 }) { scene.keys.append("Tab") }
                }
                scene.presentOverview(ease(0.10, 0.25))
                scene.selected =
                    t < taps[1] ? .gallery : t < taps[2] ? .writing : t < taps[3] ? .calendar : .gallery
            } else {
                scene.presentOverview(ease(0, 0.23))
                let next = ease(0.25, 0.52) - ease(0.63, 0.93)
                scene.pointer = CGPoint(x: 120 + 413 * next, y: 113 - 28 * sin(next * .pi))
                scene.selected = next < 0.23 ? .gallery : next > 0.76 ? .calendar : .writing
            }
        }
        if t >= 1 {
            scene.pointer = nil
            scene.zone = nil
        }
        return scene
    }
}
