import CoreGraphics
import Foundation

/// Frames use the same top-left coordinates as AX and the WindowServer.
package struct SplitSeam: Equatable, Sendable {
    // Left then right (or top then bottom), ordered along the seam on each side.
    package private(set) var frames: [CGRect]
    package private(set) var split = 1
    package let vertical: Bool
    private var screen: CGRect = .infinite
    private var recovery: [Int: CGFloat] = [:]
    private var gripColumn: Int?
    private var column: CGRect? { gripColumn.map { frames[$0].intersection(screen) } }
    package var first: CGRect { frames.prefix(split).reduce(CGRect.null) { $0.union($1) } }
    package var second: CGRect { frames.dropFirst(split).reduce(CGRect.null) { $0.union($1) } }

    // A hand-arranged pair can have a different gap from the snap preset.
    package static func maximumGap(_ spacing: CGFloat) -> CGFloat { max(24, spacing + 8) }

    package init?(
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
        let overlap =
            vertical
            ? min(a.maxY, b.maxY) - max(a.minY, b.minY)
            : min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let lengths = vertical ? (a.height, b.height) : (a.width, b.width)
        let reference = allowUnequal ? min(lengths.0, lengths.1) : max(lengths.0, lengths.1)
        guard gap <= (previewLimit ?? Self.maximumGap(spacing)), overlap >= reference * 0.8 else { return nil }
    }

    // Probe the shared part of adjacent edges. locate still decides whether
    // these are exposed peers, including a column made up of several rows.
    package static func probe(
        for frame: CGRect, beside other: CGRect, spacing: CGFloat, previewLimit: CGFloat? = nil
    ) -> CGPoint? {
        let limit = previewLimit ?? maximumGap(spacing)
        let top = max(frame.minY, other.minY)
        let bottom = min(frame.maxY, other.maxY)
        let left = max(frame.minX, other.minX)
        let right = min(frame.maxX, other.maxX)
        if (bottom > top && left >= right && left - right <= limit)
            || (right > left && top >= bottom && top - bottom <= limit)
        {
            return CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
        }
        return nil
    }

    // WindowServer returns windows front to back. Walk the exposed edges from the
    // pointer, so both a manually arranged desktop and an island layout work.
    package static func locate(
        at point: CGPoint, in frames: [CGRect], on screen: CGRect, spacing expected: CGFloat = 10,
        margin: CGFloat? = nil,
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
                let shortened =
                    left.count == 1 && right.count == 1
                    && [a, b].contains {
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
                    let u = rects[a]
                    let v = rects[b]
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
                let bounds = Tile.full.frame(workArea ?? screen, gap: margin ?? expected)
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
    package var gap: CGFloat { vertical ? second.minX - first.maxX : second.minY - first.maxY }
    package var strip: CGRect {
        let a = first.intersection(screen)
        let b = second.intersection(screen)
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
    package var widerStrip: CGRect {
        guard frames.count == 3 else { return .null }
        let leading = split == 2
        let a = frames[leading ? 0 : 1]
        let b = frames[leading ? 1 : 2]
        func edge(_ r: CGRect) -> CGFloat {
            if vertical { return leading ? r.maxX : r.minX }
            return leading ? r.maxY : r.minY
        }
        guard edge(a) != edge(b) else { return .null }
        let firstWider = leading ? edge(a) < edge(b) : edge(a) > edge(b)
        let start = min(edge(a), edge(b))
        let width = abs(edge(a) - edge(b))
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
    package func exposedStrip(at point: CGPoint, covers: [CGRect]) -> CGRect? {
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
                } else {
                    return nil
                }
            } else {
                if cover.maxX <= point.x {
                    region = region.divided(atDistance: cover.maxX - region.minX, from: .minXEdge).remainder
                } else if cover.minX > point.x {
                    region.size.width = cover.minX - region.minX
                } else {
                    return nil
                }
            }
        }
        guard region.contains(point), (vertical ? region.height : region.width) >= 50 else { return nil }
        return region
    }

    package var handle: CGRect {
        handle(at: CGPoint(x: floor(column?.midX ?? strip.midX), y: floor(strip.midY)), in: strip)
    }

    package func handle(at point: CGPoint, in region: CGRect) -> CGRect {
        let length = min(84, vertical ? region.height : region.width)
        if vertical {
            let y = min(max(point.y - length / 2, region.minY), region.maxY - length)
            return CGRect(x: floor(strip.midX - 14), y: y, width: 28, height: length)
        }
        let x = min(max(point.x - length / 2, region.minX), region.maxX - length)
        return CGRect(x: x, y: floor(strip.midY - 14), width: length, height: 28)
    }

    package var dragTrack: CGRect { dragTrack(for: handle) }

    package func dragTrack(for grip: CGRect) -> CGRect {
        let span = first.union(second).intersection(screen)
        return vertical
            ? CGRect(x: span.minX, y: grip.minY, width: span.width, height: grip.height)
            : CGRect(x: grip.minX, y: span.minY, width: grip.width, height: span.height)
    }
    package var position: CGFloat { coordinate(strip.origin) + (gap == 0 ? 0.5 : 0) }
    package func coordinate(_ p: CGPoint) -> CGFloat { vertical ? p.x : p.y }
    package func length(_ rect: CGRect) -> CGFloat { vertical ? rect.width : rect.height }
    // Recompute from mouse-down. Reversing from a proposed frame would
    // turn part of an unaccepted translation into a resize.
    package func adjusted(_ proposed: SplitSeam, forExcess excess: CGFloat, growingFirst: Bool) -> SplitSeam {
        guard excess > 0 else { return proposed }
        let delta = proposed.position - position
        return moved(by: delta + (growingFirst ? -excess : excess))
    }

    // AX and WindowServer can round adjacent edges differently. Apply the
    // user's travel to the measured frames and keep those for exact rollback.
    package func measured(_ actual: [CGRect?]) -> SplitSeam? {
        guard actual.count == frames.count else { return nil }
        var result = self
        for i in frames.indices {
            guard let frame = actual[i], frame.matchesPlacement(frames[i], tolerance: 2) else { return nil }
            result.frames[i] = frame
        }
        return result
    }

    package func moved(by delta: CGFloat) -> SplitSeam {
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
