import CoreGraphics
import Foundation

// The highlighted destination should clear as the real window reaches it.
enum SnapMotion {
    static let steps: [Double] = [0.12, 0.46, 0.79, 0.96, 1]
    static let interval = 1.0 / 60
    static let duration = Double(steps.count - 1) * interval
}

extension CGRect {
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

    func canSwap(with other: CGRect, in area: CGRect, gap: CGFloat = 10) -> Bool {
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
    let notch: Bool
    var nearby: CGRect? = nil
    var shelfCount = 0
    var gridHeight: CGFloat { notch ? 180 : 158 }
    var height: CGFloat { gridHeight + (shelfCount > 0 ? 61 : 0) }
    var scale: CGFloat { min(1, screen.width / 660) }
    var frame: CGRect {
        nearby ?? CGRect(x: screen.midX - 330 * scale, y: screen.minY, width: 660 * scale, height: height * scale)
    }

    // The pointer starts on the neutral lip so Space alone never chooses a tile.
    static func near(_ p: CGPoint, in area: CGRect, favorites: Int = 0) -> Island {
        var model = Island(screen: area, notch: false)
        // Keep a neutral landing strip on either side of the pointer. On a
        // short display, omit the shelf instead of opening under the cursor.
        let room = max(p.y - area.minY, area.maxY - p.y)
        if room >= 219 * model.scale { model.shelfCount = min(3, max(0, favorites)) }
        let w = 660 * model.scale
        let h = model.height * model.scale
        let x = min(max(area.minX, p.x - w / 2), area.maxX - w)
        let y = p.y + h - 12 * model.scale <= area.maxY ? p.y - 12 * model.scale : p.y - h + 6 * model.scale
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
    private static let flatCells = buildCells(y: 32)
    private static let notchCells = buildCells(y: 54)
    var cells: [Cell] { notch ? Self.notchCells : Self.flatCells }
    private static func buildCells(y: CGFloat) -> [Cell] {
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
    }
}
struct Hover {
    var expanded = false
    var index: Int?
    var tile: Tile?
    private(set) var remaining: [Tile] = []
    var hidden = false
    var allowsSwap: Bool { tile == nil && !expanded }
    mutating func update(
        _ p: CGPoint, _ island: Island, edge: Bool = true, picker: Bool = true, threshold: CGFloat = 16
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
        index = nil
        remaining = []
        if island.nearby != nil {
            expanded = picker && island.frame.insetBy(dx: -10, dy: -10).contains(p)
            hidden = !expanded
            if expanded, let i = island.index(at: p) {
                let cell = island.cells[i]
                index = i
                tile = cell.tile
                remaining = cell.layout.filter { $0 != tile }
            }
            return
        }
        expanded =
            picker
            && (expanded
                ? island.frame.contains(p) : (abs(x - w / 2) <= 100 && y <= (island.notch ? 54 : 40)))
        hidden = !picker || (!expanded && (side < 80 || h - y < 80))
        if expanded {
            let cells = island.cells
            if let i = island.index(at: p) {
                index = i
                tile = cells[i].tile
                remaining = cells[i].layout.filter { $0 != tile }
                return
            }
        }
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

    init?(_ a: CGRect, _ b: CGRect, spacing: CGFloat = 10) {
        guard min(a.width, b.width, a.height, b.height) >= 64 else { return nil }
        if abs(a.minY - b.minY) <= 1 && abs(a.maxY - b.maxY) <= 1 {
            vertical = true
            frames = a.minX < b.minX ? [a, b] : [b, a]
        } else if abs(a.minX - b.minX) <= 1 && abs(a.maxX - b.maxX) <= 1 {
            vertical = false
            frames = a.minY < b.minY ? [a, b] : [b, a]
        } else {
            return nil
        }
        // Thirds on a display not divisible by three can differ by one point.
        guard abs(gap - spacing) <= 1 else { return nil }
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
            let probe = max(24, expected + 12)
            for y in [p.y, p.y - max(16, expected + 6), p.y + max(16, expected + 6)] {
                guard let a = front(p.x - probe, y), let b = front(p.x + probe, y),
                    rects[a].maxX <= p.x, p.x < rects[b].minX,
                    abs(rects[b].minX - rects[a].maxX - expected) <= 1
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
        if vertical {
            return CGRect(x: first.maxX, y: first.minY, width: gap, height: first.height)
        }
        return CGRect(x: first.minX, y: first.maxY, width: first.width, height: gap)
    }
    var handle: CGRect {
        let size = vertical ? CGSize(width: 28, height: 84) : CGSize(width: 84, height: 28)
        return CGRect(
            x: floor((gripX ?? strip.midX) - size.width / 2), y: floor(strip.midY - size.height / 2),
            width: size.width, height: size.height)
    }
    var dragTrack: CGRect {
        let span = first.union(second)
        let grip = handle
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
