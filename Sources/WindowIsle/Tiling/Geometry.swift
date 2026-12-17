import CoreGraphics
import Foundation

// The highlighted destination should clear as the real window reaches it.
enum SnapMotion {
    static let steps: [Double] = [0.12, 0.46, 0.79, 0.96, 1]
    static let interval = 1.0 / 60
    static let duration = Double(steps.count - 1) * interval
}

extension CGRect {
    // AppKit can pin a title bar below the menu bar while the pointer continues upward.
    func followsDrag(from initial: CGRect, down: CGPoint, to point: CGPoint, visibleTop: CGFloat?) -> Bool {
        let dx = minX - initial.minX
        let dy = minY - initial.minY
        guard size == initial.size, hypot(dx, dy) > 2, abs(dx - (point.x - down.x)) < 3 else { return false }
        let expectedY = initial.minY + point.y - down.y
        if abs(minY - expectedY) < 3 { return true }
        guard let visibleTop, expectedY < visibleTop, point.y < down.y else { return false }
        return abs(minY - visibleTop) < 3
    }

    // Matching sizes alone can leave the dragged window under the companion picker.
    func matchesPlacement(_ target: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(minX - target.minX) < tolerance && abs(minY - target.minY) < tolerance
            && abs(width - target.width) < tolerance && abs(height - target.height) < tolerance
    }

    // A resized tile still touches an outer corner, or spans the full height
    // (the middle column). This also works after restarting EdgeIsland.
    func isSplitSlot(in area: CGRect, gap: CGFloat = 10) -> Bool {
        let bounds = Tile.full.frame(area, gap: gap)
        guard min(width, height) >= 64, bounds.insetBy(dx: -1, dy: -1).contains(self),
            !matchesPlacement(bounds)
        else { return false }
        let top = abs(minY - bounds.minY) <= 1
        let bottom = abs(maxY - bounds.maxY) <= 1
        let side = abs(minX - bounds.minX) <= 1 || abs(maxX - bounds.maxX) <= 1
        return (top && bottom) || (side && (top || bottom))
    }

    var swapZone: CGRect { insetBy(dx: width * 0.35, dy: height * 0.35) }

    func canSwap(with other: CGRect, in area: CGRect, gap: CGFloat = 10) -> Bool {
        // Manual pairs share the divider's tolerance. Standard layouts also
        // support nonadjacent slots and unequal rows in a grid.
        if area.contains(self), area.contains(other), SplitSeam(self, other, spacing: gap) != nil {
            return true
        }
        guard isSplitSlot(in: area, gap: gap), other.isSplitSlot(in: area, gap: gap) else { return false }
        let xGap = max(minX, other.minX) - min(maxX, other.maxX)
        let yGap = max(minY, other.minY) - min(maxY, other.maxY)
        let across = abs(xGap - gap) <= 1
        let stacked = abs(yGap - gap) <= 1
        let alignedX = abs(minX - other.minX) <= 1 && abs(maxX - other.maxX) <= 1
        let alignedY = abs(minY - other.minY) <= 1 && abs(maxY - other.maxY) <= 1
        let bounds = Tile.full.frame(area, gap: gap)
        // Opposite corners, unequal rows in a T, or the two outer columns of thirds.
        if across { return stacked || alignedY || max(height, other.height) >= bounds.height - 1 }
        if stacked { return alignedX || max(width, other.width) >= bounds.width - 1 }
        let minimumMiddleColumn: CGFloat = 64 + 2 * (gap - 1)  // minimum width plus both gaps
        return xGap >= minimumMiddleColumn && alignedY && height >= bounds.height - 1
            && abs(union(other).width - bounds.width) <= 1
    }
}

enum Tile: CaseIterable {
    case left, right, top, bottom, tl, tr, bl, br, full, first, middle, last, leading, trailing

    static let halves: [Tile] = [.left, .right]
    static let wideLeft: [Tile] = [.leading, .last]
    static let quarters: [Tile] = [.tl, .bl, .tr, .br]

    func frame(_ area: CGRect, preview: Bool = false, gap: CGFloat = 10) -> CGRect {
        let w = area.width
        let h = area.height
        let a = floor(w / 3)
        let b = floor(2 * w / 3)
        var l: CGFloat = 0
        var t: CGFloat = 0
        var r = w
        var d = h
        switch self {
        case .left, .tl, .bl: r = floor(w / 2)
        case .right, .tr, .br: l = floor(w / 2)
        case .first: r = a
        case .last: l = w - a
        case .middle:
            l = a
            r = preview ? w - a : b
        case .leading: r = b
        case .trailing: l = w - b
        default: break
        }
        switch self {
        case .top, .tl, .tr: d = floor(h / 2)
        case .bottom, .bl, .br: t = floor(h / 2)
        default: break
        }
        let inner: CGFloat = preview ? gap : gap / 2
        l += l == 0 ? gap : (preview && self == .right ? 0 : inner)
        r -= r == w ? gap : inner
        t += t == 0 ? gap : (preview && self == .bottom ? 0 : inner)
        d -= d == h ? gap : (preview && self == .top ? 0 : inner)
        return CGRect(x: area.minX + l, y: area.minY + t, width: r - l, height: d - t)
    }
}
struct Island {
    // The same tile can belong to different layouts, e.g. the two left halves.
    static let layouts = [Tile.halves, Tile.wideLeft, [.left, .tr, .br], Tile.quarters]
    let screen: CGRect
    var nearby: CGRect? = nil
    var shelfCount = 0
    var gridHeight: CGFloat { 158 }
    var height: CGFloat { gridHeight + (shelfCount > 0 ? 61 : 0) }
    var scale: CGFloat { min(1, screen.width / 660) }
    var frame: CGRect {
        nearby ?? .zero
    }

    // Keep the panel stationary through the tail of the shake. A deliberate
    // exit still hands the pointer back to edge snapping.
    func retains(_ point: CGPoint) -> Bool {
        guard let nearby else { return false }
        return nearby.insetBy(dx: -300, dy: -144).contains(point)
    }

    static func near(_ p: CGPoint, in area: CGRect, favorites: Int = 0) -> Island {
        var model = Island(screen: area)
        // Keep a neutral landing strip on either side of the pointer. On a
        // short display, omit the shelf instead of opening under the cursor.
        let above = p.y - area.minY, below = area.maxY - p.y
        if max(above, below) >= 219 * model.scale { model.shelfCount = min(3, max(0, favorites)) }
        let w = 660 * model.scale
        let h = model.height * model.scale
        let x = min(max(area.minX, p.x - w / 2), area.maxX - w)
        let gap = 36 * model.scale
        // Preserve the neutral gap when possible, including the saved layouts.
        let placeAbove = above >= h + gap || (below < h + gap && above >= below)
        let y = placeAbove ? p.y - h - gap : p.y + gap
        model.nearby = CGRect(x: x, y: max(area.minY, min(area.maxY - h, y)), width: w, height: h)
        return model
    }
    var shelf: [CGRect] {
        guard shelfCount > 0 else { return [] }
        let width = (566 - 9 * CGFloat(shelfCount - 1)) / CGFloat(shelfCount)
        return (0..<shelfCount).map { index in
            CGRect(x: 47 + (width + 9) * CGFloat(index), y: gridHeight - 16, width: width, height: 48)
        }
    }
    func favorite(at point: CGPoint) -> Int? {
        guard shelfCount > 0 else { return nil }
        let q = CGPoint(x: (point.x - frame.minX) / scale, y: (point.y - frame.minY) / scale)
        return shelf.firstIndex { $0.contains(q) }
    }
    func index(at point: CGPoint) -> Int? {
        let q = CGPoint(x: (point.x - frame.minX) / scale, y: (point.y - frame.minY) / scale)
        return cells.firstIndex { $0.rect.contains(q) }
    }
    typealias Cell = (tile: Tile, rect: CGRect, layout: [Tile])
    var cells: [Cell] { Self.layoutCells }
    private static let layoutCells: [Cell] = {
        let y: CGFloat = 32
        return Self.layouts.enumerated().flatMap { index, layout in
            let x = 47 + 144 * CGFloat(index)
            return layout.map { tile in
                let right = tile == .right || tile == .tr || tile == .br
                let lower = tile == .bl || tile == .br
                let halfHeight = lower || tile == .tl || tile == .tr
                let rect = CGRect(
                    x: x + (right ? 67 : tile == .last ? 88 : 0), y: y + (lower ? 49 : 0),
                    width: tile == .leading ? 88 : tile == .last ? 46 : 67, height: halfHeight ? 49 : 98)
                return (tile, rect, layout)
            }
        }
    }()
}
struct Hover {
    var expanded = false
    var index: Int?
    var tile: Tile?
    var fitted: CGRect?
    private(set) var remaining: [Tile] = []
    var previewsEdge: Bool { tile != nil && !expanded }
    var allowsSwap: Bool { tile == nil && !expanded }
    mutating func update(
        _ p: CGPoint, _ island: Island, edge: Bool = true, threshold: CGFloat = 16
    ) {
        let s = island.screen
        let x = p.x - s.minX
        let y = p.y - s.minY
        let w = s.width
        let h = s.height
        let left = x < w / 2
        let side = min(x, w - x)
        let end = min(y, h - y)
        let upper = y < h / 2
        let prior = tile
        tile = nil
        fitted = nil
        index = nil
        remaining = []
        if island.nearby != nil {
            expanded = island.retains(p)
            if expanded, let i = island.index(at: p) {
                let cell = island.cells[i]
                index = i
                tile = cell.tile
                remaining = cell.layout.filter { $0 != tile }
            }
            return
        }
        expanded = false
        guard edge else { return }
        if side <= 40 && end <= 40 {
            tile = upper ? (left ? .tl : .tr) : (left ? .bl : .br)
        } else if side <= threshold {
            tile = end <= 160 ? (upper ? .top : .bottom) : (left ? .left : .right)
        } else if y <= threshold {
            tile = .full
        } else if h - y <= threshold {
            if x < w / 3 {
                tile = .first
            } else if x >= 2 * w / 3 {
                tile = .last
            } else if prior == .first || prior == .leading {
                tile = .leading
            } else if prior == .last || prior == .trailing {
                tile = .trailing
            } else {
                tile = .middle
            }
        }
    }
}

/// Frames use the same top-left coordinates as AX and the WindowServer.
struct SplitSeam: Equatable {
    // Left then right (or top then bottom), ordered along the seam on each side.
    private(set) var frames: [CGRect]
    private(set) var split = 1
    let vertical: Bool
    private var gripX: CGFloat?
    var first: CGRect { frames.prefix(split).reduce(CGRect.null) { $0.union($1) } }
    var second: CGRect { frames.dropFirst(split).reduce(CGRect.null) { $0.union($1) } }

    // A hand-arranged pair can have a different gap from the snap preset.
    private static func maximumGap(_ spacing: CGFloat) -> CGFloat { max(24, spacing + 8) }

    init?(_ a: CGRect, _ b: CGRect, spacing: CGFloat = 10) {
        guard min(a.width, b.width, a.height, b.height) >= 64 else { return nil }
        if a.maxX < b.minX || b.maxX < a.minX {
            vertical = true
            frames = a.minX < b.minX ? [a, b] : [b, a]
        } else if a.maxY < b.minY || b.maxY < a.minY {
            vertical = false
            frames = a.minY < b.minY ? [a, b] : [b, a]
        } else {
            return nil
        }
        // Require substantial common edge, so a short window beside a full
        // column doesn't accidentally replace a missing member of a grid.
        let overlap = vertical
            ? min(a.maxY, b.maxY) - max(a.minY, b.minY)
            : min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let longer = vertical ? max(a.height, b.height) : max(a.width, b.width)
        guard gap <= Self.maximumGap(spacing), overlap >= longer * 0.8 else { return nil }
    }

    // Probe the shared part of adjacent edges. locate still decides whether
    // these are exposed peers, including a column made up of several rows.
    static func probe(for frame: CGRect, beside other: CGRect, spacing: CGFloat) -> CGPoint? {
        let top = max(frame.minY, other.minY), bottom = min(frame.maxY, other.maxY)
        let left = max(frame.minX, other.minX), right = min(frame.maxX, other.maxX)
        if (bottom > top && left > right && left - right <= maximumGap(spacing))
            || (right > left && top > bottom && top - bottom <= maximumGap(spacing))
        {
            return CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
        }
        return nil
    }

    // WindowServer returns windows front to back. Walk the exposed edges from the
    // pointer, so both a manually arranged desktop and an island layout work.
    static func locate(at point: CGPoint, in frames: [CGRect], on screen: CGRect, spacing expected: CGFloat = 10)
        -> (seam: SplitSeam, indices: [Int])?
    {
        for vertical in [true, false] {
            // Work in coordinates where x is the resize axis and y runs along the gap.
            let p = vertical ? point : CGPoint(x: point.y, y: point.x)
            let rects =
                vertical
                ? frames
                : frames.map {
                    CGRect(x: $0.minY, y: $0.minX, width: $0.height, height: $0.width)
                }
            func front(_ x: CGFloat, _ y: CGFloat) -> Int? {
                rects.firstIndex { $0.contains(CGPoint(x: x, y: y)) }
            }
            func chain(_ seed: Int, leading: Bool) -> [Int] {
                func edge(_ i: Int) -> CGFloat { leading ? rects[i].maxX : rects[i].minX }
                let x = edge(seed) + (leading ? -16 : 16)
                var row = [seed]
                for before in [true, false] {
                    var current = rects[seed]
                    while let next = front(x, before ? current.minY - expected - 14 : current.maxY + expected + 14)
                    {
                        let r = rects[next]
                        let spacing = before ? current.minY - r.maxY : r.minY - current.maxY
                        guard abs(spacing - expected) <= 1, abs(edge(next) - edge(seed)) <= 1,
                            min(r.width, r.height) >= 64, screen.contains(frames[next])
                        else { break }
                        if before { row.insert(next, at: 0) } else { row.append(next) }
                        current = r
                    }
                }
                return row
            }
            // At a T or a cross the pointer itself can be between two rows.
            let probe = maximumGap(expected) + 4
            for y in [p.y, p.y - max(16, expected + 6), p.y + max(16, expected + 6)] {
                guard let a = front(p.x - probe, y), let b = front(p.x + probe, y),
                    rects[a].maxX <= p.x, p.x < rects[b].minX,
                    rects[b].minX - rects[a].maxX <= maximumGap(expected)
                else { continue }
                var left = chain(a, leading: true)
                var right = chain(b, leading: false)
                func span(_ side: [Int]) -> CGRect {
                    side.reduce(CGRect.null) { $0.union(frames[$1]) }
                }
                // A partly filled grid may have just one complete row or column.
                var joined = SplitSeam(span(left), span(right), spacing: expected)
                if joined == nil && left.count + right.count > 2 {
                    left = [a]
                    right = [b]
                    joined = SplitSeam(frames[a], frames[b], spacing: expected)
                }
                let indices = left + right
                guard var seam = joined, seam.vertical == vertical,
                    seam.strip.contains(point),
                    indices.allSatisfy({
                        screen.contains(frames[$0]) && min(rects[$0].width, rects[$0].height) >= 64
                    })
                else { continue }
                seam.frames = indices.map { frames[$0] }
                seam.split = left.count
                // In a grid, put the horizontal grip in the hovered column, leaving
                // the intersection free for the vertical grip. Both rows still move.
                if !vertical && left.count > 1 && right.count > 1 {
                    seam.gripX = frames[a].midX
                }
                let center = vertical ? seam.handle.midY : seam.handle.midX
                if let cover = front(p.x, p.y), cover < min(a, b) { continue }
                if let cover = front(p.x, center), cover < min(a, b) { continue }
                func exposed(_ side: [Int], x: CGFloat) -> Bool {
                    for i in side {
                        let r = rects[i]
                        for sample in [r.midY, p.y, center, center - 16, center + 16]
                        where sample >= r.minY && sample < r.maxY {
                            if front(x, sample) != i { return false }
                        }
                    }
                    return true
                }
                guard exposed(left, x: p.x - probe), exposed(right, x: p.x + probe) else { continue }
                return (seam, indices)
            }
        }
        return nil
    }
    var gap: CGFloat { vertical ? second.minX - first.maxX : second.minY - first.maxY }
    var strip: CGRect {
        let a = first, b = second
        if vertical {
            let top = max(a.minY, b.minY)
            return CGRect(x: a.maxX, y: top, width: gap, height: min(a.maxY, b.maxY) - top)
        }
        let left = max(a.minX, b.minX)
        return CGRect(x: left, y: a.maxY, width: min(a.maxX, b.maxX) - left, height: gap)
    }
    // Clip the hit surface to the contiguous exposed section containing the
    // pointer. A floating window across the seam must still receive its clicks.
    func exposedStrip(at point: CGPoint, covers: [CGRect]) -> CGRect? {
        var region = strip
        if let gripX, let column = frames.prefix(split).first(where: { $0.midX == gripX }) {
            region.origin.x = column.minX
            region.size.width = column.width
        }
        for cover in covers where cover.intersects(region) {
            if vertical {
                if cover.maxY <= point.y {
                    region = region.divided(atDistance: cover.maxY - region.minY, from: .minYEdge).remainder
                } else if cover.minY > point.y {
                    region.size.height = cover.minY - region.minY
                } else { return nil }
            } else {
                if cover.maxX <= point.x {
                    region = region.divided(atDistance: cover.maxX - region.minX, from: .minXEdge).remainder
                } else if cover.minX > point.x {
                    region.size.width = cover.minX - region.minX
                } else { return nil }
            }
        }
        guard region.contains(point), (vertical ? region.height : region.width) >= 50 else { return nil }
        return region
    }

    var handle: CGRect {
        handle(at: CGPoint(x: floor(gripX ?? strip.midX), y: floor(strip.midY)), in: strip)
    }

    func handle(at point: CGPoint, in region: CGRect) -> CGRect {
        let length = min(84, vertical ? region.height : region.width)
        if vertical {
            let y = min(max(point.y - length / 2, region.minY), region.maxY - length)
            return CGRect(x: floor(strip.midX - 14), y: y, width: 28, height: length)
        }
        let x = min(max(point.x - length / 2, region.minX), region.maxX - length)
        return CGRect(x: x, y: floor(strip.midY - 14), width: length, height: 28)
    }

    var dragTrack: CGRect { dragTrack(for: handle) }

    func dragTrack(for grip: CGRect) -> CGRect {
        let span = first.union(second)
        return vertical
            ? CGRect(x: span.minX, y: grip.minY, width: span.width, height: grip.height)
            : CGRect(x: grip.minX, y: span.minY, width: grip.width, height: span.height)
    }
    func coordinate(_ p: CGPoint) -> CGFloat { vertical ? p.x : p.y }
    func length(_ rect: CGRect) -> CGFloat { vertical ? rect.width : rect.height }
    func moved(by delta: CGFloat) -> SplitSeam {
        var result = self
        let lower = 64 - frames.prefix(split).map(length).min()!
        let upper = frames.dropFirst(split).map(length).min()! - 64
        let change = min(upper, max(lower, delta.rounded()))
        for i in frames.indices {
            if vertical {
                if i >= split { result.frames[i].origin.x += change }
                result.frames[i].size.width += i < split ? change : -change
            } else {
                if i >= split { result.frames[i].origin.y += change }
                result.frames[i].size.height += i < split ? change : -change
            }
        }
        return result
    }
}
