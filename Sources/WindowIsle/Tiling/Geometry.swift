import CoreGraphics
import Foundation

// The highlighted destination should clear as the real window reaches it.
enum SnapMotion {
    static let steps: [Double] = [0.12, 0.46, 0.79, 0.96, 1]
    static let interval = 1.0 / 60
    static let duration = Double(steps.count - 1) * interval
}

// The compositor can trail a fast pointer by several events. Match only
// real positions from this press, not a wider rectangle around the cursor.
struct DragTrail {
    private var samples: [(CGPoint, TimeInterval)] = []

    mutating func note(_ point: CGPoint, at time: TimeInterval) {
        if samples.count == 32 { samples.removeFirst() }
        samples.append((point, time))
    }

    func matches(_ live: CGRect, from initial: CGRect, down: CGPoint, latest: CGPoint,
                 visibleTop: CGFloat?, at time: TimeInterval) -> Bool {
        if live.followsDrag(from: initial, down: down, to: latest, visibleTop: visibleTop) { return true }
        return samples.reversed().contains { point, stamp in
            time - stamp <= 0.08 && live.followsDrag(from: initial, down: down, to: point, visibleTop: nil)
        }
    }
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

    // Only the capsule accepts a drop. The larger panel is transparent
    // around it so that icon arcs and the shadow have room to draw.
    var swapZone: CGRect {
        guard !isNull, isUsable, width >= 64, height >= 48 else { return .null }
        let rect = capsule(at: 0.84 * min(1, width / 166, height / 96))
        return CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width, height: rect.height)
    }

    var exchangeScale: CGFloat { min(0.84, width / 166, height / 96) }
    var exchangeCapsule: CGRect { capsule(at: exchangeScale) }

    private func capsule(at scale: CGFloat) -> CGRect {
        return CGRect(x: midX - 76 * scale, y: midY - 30 * scale, width: 152 * scale, height: 60 * scale)
    }

    var swapCanvas: CGRect {
        let scale = height / 60
        return insetBy(dx: -7 * scale, dy: -18 * scale)
    }

    private func capsuleDistanceSquared(to rect: CGRect) -> CGFloat {
        let r = height / 2
        let dx = max(0, minX + r - rect.maxX, rect.minX - (maxX - r))
        let dy = max(0, midY - rect.maxY, rect.minY - midY)
        return dx * dx + dy * dy
    }

    func swapContains(_ point: CGPoint) -> Bool {
        contains(point) && capsuleDistanceSquared(to: CGRect(origin: point, size: .zero)) <= height * height / 4
    }

    func swapIntersects(_ cover: CGRect) -> Bool {
        intersects(cover) && capsuleDistanceSquared(to: cover) < height * height / 4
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
struct Island: Equatable {
    // The same tile can belong to different layouts, e.g. the two left halves.
    static let layouts = [[Tile.full], Tile.halves, Tile.wideLeft, [.left, .tr, .br], Tile.quarters]
    let screen: CGRect
    var nearby: CGRect? = nil
    private(set) var attachedCells: [Cell]? = nil
    var attached: Bool { attachedCells != nil }
    var width: CGFloat { attached ? 800 : 660 }
    var height: CGFloat { attached ? (attachedCells?.first?.rect.minY ?? 32) + 118 : 158 }
    var scale: CGFloat { min(1, (nearby?.width ?? screen.width) / width) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.screen == rhs.screen && lhs.nearby == rhs.nearby && lhs.attached == rhs.attached
    }

    static func top(in area: CGRect, inset: CGFloat) -> Island {
        var model = Island(screen: area)
        let scale = min(1, area.width / 800, (area.height - inset) / 154)
        model.attachedCells = buildCells(x: 33, width: 114, y: ceil(inset / scale) + 12)
        model.nearby = CGRect(x: area.midX - 400 * scale, y: area.minY,
                              width: 800 * scale, height: model.height * scale)
        return model
    }
    var frame: CGRect {
        nearby ?? .zero
    }

    // The trigger and the tiles both need to fit in the transition area.
    func retains(_ point: CGPoint) -> Bool {
        guard let nearby else { return false }
        return nearby.insetBy(dx: -300, dy: -144).contains(point)
    }

    static func near(_ p: CGPoint, in area: CGRect) -> Island {
        var model = Island(screen: area)
        let above = p.y - area.minY, below = area.maxY - p.y
        let w = 660 * model.scale
        let h = model.height * model.scale
        let x = min(max(area.minX, p.x - w / 2), area.maxX - w)
        let gap = 36 * model.scale
        // Preserve the neutral gap on either side of the pointer when possible.
        let placeAbove = above >= h + gap || (below < h + gap && above >= below)
        let y = placeAbove ? p.y - h - gap : p.y + gap
        model.nearby = CGRect(x: x, y: max(area.minY, min(area.maxY - h, y)), width: w, height: h)
        return model
    }
    func index(at point: CGPoint) -> Int? {
        let q = CGPoint(x: (point.x - frame.minX) / scale, y: (point.y - frame.minY) / scale)
        return cells.firstIndex { $0.rect.contains(q) }
    }
    typealias Cell = (tile: Tile, rect: CGRect, layout: [Tile])
    var cells: [Cell] { attachedCells ?? Self.layoutCells }
    private static let layoutCells = buildCells(x: 35, width: 110, y: 39)
    private static func buildCells(x start: CGFloat, width: CGFloat, y: CGFloat) -> [Cell] {
        return Self.layouts.enumerated().flatMap { index, layout in
            let x = start + (width + 10) * CGFloat(index)
            let half = width / 2, wide = (width * 2 / 3).rounded()
            return layout.map { tile in
                let right = tile == .right || tile == .tr || tile == .br
                let lower = tile == .bl || tile == .br
                let halfHeight = lower || tile == .tl || tile == .tr
                let rect = CGRect(
                    x: x + (right ? half : tile == .last ? wide : 0), y: y + (lower ? 42 : 0),
                    width: tile == .full ? width : tile == .leading ? wide : tile == .last ? width - wide : half,
                    height: halfHeight ? 42 : 84)
                return (tile, rect, layout)
            }
        }
    }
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
    private var screen: CGRect = .infinite
    private var recovery: [Int: CGFloat] = [:]
    private var gripColumn: Int?
    private var column: CGRect? { gripColumn.map { frames[$0].intersection(screen) } }
    var first: CGRect { frames.prefix(split).reduce(CGRect.null) { $0.union($1) } }
    var second: CGRect { frames.dropFirst(split).reduce(CGRect.null) { $0.union($1) } }

    // A hand-arranged pair can have a different gap from the snap preset.
    static func maximumGap(_ spacing: CGFloat) -> CGFloat { max(24, spacing + 8) }

    init?(
        _ a: CGRect, _ b: CGRect, spacing: CGFloat = 10, allowUnequal: Bool = false,
        previewLimit: CGFloat? = nil
    ) {
        guard min(a.width, b.width, a.height, b.height) >= 64 else { return nil }
        if a.maxX <= b.minX || b.maxX <= a.minX {
            vertical = true
            frames = a.minX < b.minX ? [a, b] : [b, a]
        } else if a.maxY <= b.minY || b.maxY <= a.minY {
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
        let lengths = vertical ? (a.height, b.height) : (a.width, b.width)
        let reference = allowUnequal ? min(lengths.0, lengths.1) : max(lengths.0, lengths.1)
        guard gap <= (previewLimit ?? Self.maximumGap(spacing)), overlap >= reference * 0.8 else { return nil }
    }

    // Probe the shared part of adjacent edges. locate still decides whether
    // these are exposed peers, including a column made up of several rows.
    static func probe(
        for frame: CGRect, beside other: CGRect, spacing: CGFloat, previewLimit: CGFloat? = nil
    ) -> CGPoint? {
        let limit = previewLimit ?? maximumGap(spacing)
        let top = max(frame.minY, other.minY), bottom = min(frame.maxY, other.maxY)
        let left = max(frame.minX, other.minX), right = min(frame.maxX, other.maxX)
        if (bottom > top && left >= right && left - right <= limit)
            || (right > left && top >= bottom && top - bottom <= limit)
        {
            return CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
        }
        return nil
    }

    // WindowServer returns windows front to back. Walk the exposed edges from the
    // pointer, so both a manually arranged desktop and an island layout work.
    static func locate(
        at point: CGPoint, in frames: [CGRect], on screen: CGRect, spacing expected: CGFloat = 10,
        workArea: CGRect? = nil, otherScreens: [CGRect] = [], previewLimit: CGFloat? = nil,
        horizontalOnly: Bool = false
    ) -> (seam: SplitSeam, indices: [Int])? {
        guard screen.contains(point) else { return nil }
        // Clip only for hit testing. AX identity checks and the first drag step
        // need the original bounds, including the portion outside this display.
        let visible = frames.map { $0.intersection(screen) }
        for vertical in [true, false] where !horizontalOnly || !vertical {
            // Work in coordinates where x is the resize axis and y runs along the gap.
            let p = vertical ? point : CGPoint(x: point.y, y: point.x)
            let rects =
                vertical
                ? visible
                : visible.map {
                    CGRect(x: $0.minY, y: $0.minX, width: $0.height, height: $0.width)
                }
            func front(_ x: CGFloat, _ y: CGFloat) -> Int? {
                rects.firstIndex { $0.contains(CGPoint(x: x, y: y)) }
            }
            let manualGap = maximumGap(expected)
            func chain(_ seed: Int, leading: Bool, opposite: Int) -> [Int] {
                func edge(_ i: Int) -> CGFloat { leading ? rects[i].maxX : rects[i].minX }
                let x = edge(seed) + (leading ? -manualGap - 1 : manualGap + 1)
                var row = [seed]
                for before in [true, false] {
                    var current = rects[seed]
                    while let next = front(x, before ? current.minY - manualGap - 2 : current.maxY + manualGap + 2)
                    {
                        let r = rects[next]
                        let spacing = before ? current.minY - r.maxY : r.minY - current.maxY
                        guard min(r.width, r.height) >= 64 else { break }
                        let offset = abs(edge(next) - edge(seed))
                        if abs(spacing - expected) > 1 || offset > 1 {
                            // Manual T. Both arms must independently face the same
                            // long edge. Their far ends need not line up.
                            let peer = rects[opposite]
                            let near = leading ? peer.minX : peer.maxX
                            let otherGap = leading ? near - edge(next) : edge(next) - near
                            guard row.count == 1, (0...manualGap).contains(spacing),
                                (0...manualGap).contains(otherGap), abs(near - edge(seed)) <= manualGap,
                                [current, r].allSatisfy({
                                    min(peer.maxY, $0.maxY) - max(peer.minY, $0.minY) >= $0.height * 0.8
                                })
                            else { break }
                        }
                        if before { row.insert(next, at: 0) } else { row.append(next) }
                        current = r
                    }
                }
                return row
            }
            // At a T or a cross the pointer itself can be between two rows.
            // A wider preview always probes from the center of the gap.
            // A wider preview never extends the manual row gap.
            let limit = previewLimit ?? manualGap
            let probe = max(manualGap + 4, limit / 2 + 8)
            for y in [p.y, p.y - max(16, expected + 6), p.y + max(16, expected + 6)] {
                guard let a = front(p.x - probe, y), let b = front(p.x + probe, y),
                    rects[a].maxX <= rects[b].minX,
                    rects[b].minX - rects[a].maxX <= limit,
                    rects[a].maxX == rects[b].minX
                        ? abs(p.x - rects[a].maxX) <= 0.5
                        // A flush sibling on a mirrored T can put the common
                        // center on this boundary. The final strip still
                        // excludes the trailing edge of ordinary open gaps.
                        : (rects[a].maxX <= p.x && p.x <= rects[b].minX)
                else { continue }
                var left = chain(a, leading: true, opposite: b)
                var right = chain(b, leading: false, opposite: a)
                func span(_ side: [Int]) -> CGRect {
                    side.reduce(CGRect.null) { $0.union(visible[$1]) }
                }
                // Only relax the overlap test when clipping shortened the shared
                // edge itself. An incomplete grid must keep its unpaired tile.
                let shortened = left.count == 1 && right.count == 1 && [a, b].contains {
                    vertical ? visible[$0].height < frames[$0].height : visible[$0].width < frames[$0].width
                }
                // A preview may see just one arm of a T before the second
                // column aligns. Keep the stricter rule for actual handles.
                var joined = SplitSeam(
                    span(left), span(right), spacing: expected,
                    allowUnequal: shortened || previewLimit != nil, previewLimit: previewLimit)
                // A much narrower arm still has a local perpendicular grip,
                // but only when the third window actually spans both arms.
                if joined == nil, left.count == 1, right.count == 1 {
                    let u = rects[a], v = rects[b]
                    for before in [true, false] {
                        let start = before ? min(u.minY, v.minY) : max(u.maxY, v.maxY)
                        let offset = before ? abs(u.minY - v.minY) : abs(u.maxY - v.maxY)
                        let sample = start + (before ? -1 : 1) * (manualGap + 2)
                        guard offset <= manualGap, let third = front(u.midX, sample),
                            front(v.midX, sample) == third,
                            let main = SplitSeam(rects[third], u.union(v), spacing: expected),
                            !main.vertical, main.gap + offset <= manualGap
                        else { continue }
                        joined = SplitSeam(visible[a], visible[b], spacing: expected, allowUnequal: true)
                        break
                    }
                }
                if joined == nil && left.count + right.count > 2 {
                    left = [a]
                    right = [b]
                    joined = SplitSeam(visible[a], visible[b], spacing: expected, previewLimit: previewLimit)
                }
                let indices = left + right
                guard var seam = joined, seam.vertical == vertical,
                    indices.allSatisfy({
                        min(rects[$0].width, rects[$0].height) >= 64
                    })
                else { continue }
                seam.frames = indices.map { frames[$0] }
                seam.split = left.count
                // Use the same outer margins as snapping, without changing the
                // actual gap, a wider margin, or an edge visible on another display.
                let bounds = Tile.full.frame(workArea ?? screen, gap: expected)
                for (i, index) in indices.enumerated() {
                    let frame = frames[index]
                    if visible[index] != frame { seam.screen = screen }
                    let deficit: CGFloat
                    if vertical {
                        deficit = i < seam.split ? bounds.minX - frame.minX : frame.maxX - bounds.maxX
                    } else {
                        deficit = i < seam.split ? bounds.minY - frame.minY : frame.maxY - bounds.maxY
                    }
                    guard deficit > 0 else { continue }
                    let spanning = otherScreens.contains { display in
                        let part = display.intersection(frame)
                        guard !part.isEmpty else { return false }
                        return vertical
                            ? part.minX < screen.minX || part.maxX > screen.maxX
                            : part.minY < screen.minY || part.maxY > screen.maxY
                    }
                    if !spanning { seam.recovery[i] = deficit }
                }
                // In a grid, put the horizontal grip in the hovered column, leaving
                // the intersection free for the vertical grip. Both rows still move.
                if !vertical && left.count > 1 && right.count > 1 {
                    seam.gripColumn = left.firstIndex(of: a)
                }
                guard seam.strip.contains(point) || seam.widerStrip.contains(point) else { continue }
                let center = vertical ? seam.handle.midY : seam.handle.midX
                if let cover = front(p.x, p.y), cover < min(a, b) { continue }
                if let cover = front(p.x, center), cover < min(a, b), !indices.contains(cover) { continue }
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
        let a = first.intersection(screen), b = second.intersection(screen)
        // macOS can align two edges with no gap. Give only the hit test a
        // one-point strip; resizing must preserve the real zero spacing.
        let inset: CGFloat = gap == 0 ? 0.5 : 0
        if vertical {
            let top = max(a.minY, b.minY)
            return CGRect(x: a.maxX - inset, y: top, width: gap + 2 * inset, height: min(a.maxY, b.maxY) - top)
        }
        let left = max(a.minX, b.minX)
        return CGRect(x: left, y: a.maxY - inset, width: min(a.maxX, b.maxX) - left, height: gap + 2 * inset)
    }
    // An uneven T has one continuous strip and a wider opening along
    // one arm, including the junction but stopping at the other window.
    var widerStrip: CGRect {
        guard frames.count == 3 else { return .null }
        let leading = split == 2
        let a = frames[leading ? 0 : 1], b = frames[leading ? 1 : 2]
        func edge(_ r: CGRect) -> CGFloat {
            if vertical { return leading ? r.maxX : r.minX }
            return leading ? r.maxY : r.minY
        }
        guard edge(a) != edge(b) else { return .null }
        let firstWider = leading ? edge(a) < edge(b) : edge(a) > edge(b)
        let start = min(edge(a), edge(b)), width = abs(edge(a) - edge(b))
        let common = strip
        if vertical {
            let top = firstWider ? common.minY : a.maxY
            let end = firstWider ? b.minY : common.maxY
            guard end > top else { return .null }
            return CGRect(x: start, y: top, width: width, height: end - top)
        }
        let left = firstWider ? common.minX : a.maxX
        let end = firstWider ? b.minX : common.maxX
        guard end > left else { return .null }
        return CGRect(x: left, y: start, width: end - left, height: width)
    }

    // Clip the hit surface to the contiguous exposed section containing the
    // pointer. A floating window across the seam must still receive its clicks.
    func exposedStrip(at point: CGPoint, covers: [CGRect]) -> CGRect? {
        var region = strip
        if let column {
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
        handle(at: CGPoint(x: floor(column?.midX ?? strip.midX), y: floor(strip.midY)), in: strip)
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
        let span = first.union(second).intersection(screen)
        return vertical
            ? CGRect(x: span.minX, y: grip.minY, width: span.width, height: grip.height)
            : CGRect(x: grip.minX, y: span.minY, width: grip.width, height: span.height)
    }
    var position: CGFloat { coordinate(strip.origin) + (gap == 0 ? 0.5 : 0) }
    func coordinate(_ p: CGPoint) -> CGFloat { vertical ? p.x : p.y }
    func length(_ rect: CGRect) -> CGFloat { vertical ? rect.width : rect.height }
    // Recompute from mouse-down. Reversing from a proposed frame would
    // turn part of an unaccepted translation into a resize.
    func adjusted(_ proposed: SplitSeam, forExcess excess: CGFloat, growingFirst: Bool) -> SplitSeam {
        guard excess > 0 else { return proposed }
        let delta = proposed.position - position
        return moved(by: delta + (growingFirst ? -excess : excess))
    }

    func moved(by delta: CGFloat) -> SplitSeam {
        var result = self
        let visible = frames.map { length($0.intersection(screen)) }
        let lower = 64 - visible.prefix(split).min()!
        let upper = visible.dropFirst(split).min()! - 64
        let change = min(upper, max(lower, delta.rounded()))
        for i in frames.indices {
            // Only the growing side spends travel on recovering its outer margin.
            let travel = i < split ? change : -change
            let remaining = recovery[i] ?? 0
            let shift = min(remaining, max(0, travel))
            if shift > 0 { result.recovery[i] = remaining > shift ? remaining - shift : nil }
            let origin = i < split ? shift : change
            let growth = travel - shift
            if vertical {
                result.frames[i].origin.x += origin
                result.frames[i].size.width += growth
            } else {
                result.frames[i].origin.y += origin
                result.frames[i].size.height += growth
            }
        }
        return result
    }
}
