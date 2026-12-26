import CoreGraphics
import Foundation

struct MissionTile: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect
}

enum MissionGeometry {
    static func ordered(_ tiles: [MissionTile]) -> [MissionTile] {
        guard tiles.count > 1 else { return tiles }

        let horizontal = tiles.sorted {
            ($0.frame.midX, $0.frame.midY, $0.id) < ($1.frame.midX, $1.frame.midY, $1.id)
        }
        let widths = tiles.map { $0.frame.width }.sorted()
        let median = (widths[(widths.count - 1) / 2] + widths[widths.count / 2]) / 2
        let largestGap =
            zip(horizontal, horizontal.dropFirst()).map {
                $1.frame.midX - $0.frame.midX
            }.max() ?? 0
        let span = max(median / 4, min(largestGap, median) * 2 / 3)

        // Anchor each column at its first centre so small offsets cannot accumulate.
        var columns: [[MissionTile]] = []
        for tile in horizontal {
            if let first = columns.last?.first, tile.frame.midX - first.frame.midX <= span {
                columns[columns.count - 1].append(tile)
            } else {
                columns.append([tile])
            }
        }

        // Only the original columns can support a staggered middle window.
        var filled = columns
        for (source, column) in columns.enumerated() where column.count == 1 {
            let tile = column[0]
            var best: Int?
            var bestDistance = CGFloat.infinity
            for (index, target) in columns.enumerated() where target.count > 1 {
                if let distance = gapDistance(tile.frame, in: target), distance < bestDistance {
                    best = index
                    bestDistance = distance
                }
            }
            if let best {
                filled[best].append(tile)
                filled[source] = []
            }
        }
        return filled.flatMap { column in
            column.sorted {
                ($0.frame.midY, $0.frame.midX, $0.id) < ($1.frame.midY, $1.frame.midX, $1.id)
            }
        }
    }

    private static func gapDistance(_ frame: CGRect, in column: [MissionTile]) -> CGFloat? {
        var top = CGFloat.infinity
        var bottom = -CGFloat.infinity
        var distance = CGFloat.infinity
        for member in column {
            let other = member.frame
            let vertical = min(frame.maxY, other.maxY) - max(frame.minY, other.minY)
            if vertical > min(frame.height, other.height) / 4 { return nil }

            top = min(top, other.midY)
            bottom = max(bottom, other.midY)
            let horizontal = min(frame.maxX, other.maxX) - max(frame.minX, other.minX)
            if horizontal >= min(frame.width, other.width) / 3 {
                distance = min(distance, abs(frame.midX - other.midX))
            }
        }
        guard frame.midY > top, frame.midY < bottom, distance.isFinite else { return nil }
        return distance
    }

    // Prefer a shared row/column. A small centre offset in the same row
    // should never turn a horizontal neighbour into an Up or Down target.
    static func neighbor(
        _ direction: Direction, from tile: MissionTile, in tiles: [MissionTile],
        returningTo previous: CGWindowID? = nil
    ) -> MissionTile? {
        func axes(_ rect: CGRect) -> CGRect {
            direction.horizontal ? rect : CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width)
        }
        let origin = axes(tile.frame)
        var best: (Int, CGFloat, CGFloat, CGWindowID)?
        var result: MissionTile?
        for candidate in tiles where candidate.id != tile.id {
            let frame = axes(candidate.frame)
            let along = (frame.midX - origin.midX) * (direction.leading ? -1 : 1)
            let across = abs(frame.midY - origin.midY)
            let overlap = min(origin.maxY, frame.maxY) - max(origin.minY, frame.minY)
            let aligned = overlap >= min(origin.height, frame.height) / 2
            // A wide tile below two narrower ones can have a distant centre
            // but a very close side edge. Require real progress in the chosen
            // direction before allowing this diagonal fallback.
            let gap = max(0, -overlap)
            let diagonal = along >= min(origin.width, frame.width) / 2 && along >= gap
            guard along > 2, aligned || along >= across || diagonal else { continue }
            // Break near ties on an immediate reversal, never outrank a shared row.
            let distance = hypot(along, across) + gap
            let score = (aligned ? 0 : 1, distance - (candidate.id == previous ? 8 : 0), across, candidate.id)
            if let best, best <= score { continue }
            best = score
            result = candidate
        }
        return result
    }

    static func pointer(_ point: CGPoint, in tiles: [MissionTile]) -> (index: Int, hit: Bool)? {
        guard !tiles.isEmpty else { return nil }
        var hits = 0
        var found = 0
        var nearest = 0
        var best = (CGFloat.infinity, CGFloat.infinity)
        for (index, tile) in tiles.enumerated() {
            let frame = tile.frame
            if frame.contains(point) {
                hits += 1
                found = index
            }

            // Compare squared distances to the edge first, then to the centre.
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            let cx = point.x - frame.midX
            let cy = point.y - frame.midY
            let distances = (dx * dx + dy * dy, cx * cx + cy * cy)
            if distances < best {
                best = distances
                nearest = index
            }
        }
        return hits == 1 ? (found, true) : (nearest, false)
    }

    static func exposedPoint(for target: MissionTile, among tiles: [MissionTile]) -> CGPoint? {
        let covers = tiles.filter { $0.id != target.id }.map(\.frame)
        let pieces = uncovered(target.frame, by: covers, minimum: 8)
        let largest = pieces.max { $0.width * $0.height < $1.width * $1.height }
        return largest.map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    static func wallpaperWeights(
        stack: [(target: WindowTarget, frame: CGRect)], screen: CGRect
    ) -> [WindowTarget: CGFloat] {
        var front: [CGRect] = []
        var visibility: [WindowTarget: CGFloat] = [:]
        for (target, frame) in stack {
            let rect = frame.intersection(screen)
            guard !rect.isEmpty else { continue }
            // Each cut only removes pixels that survived the previous cuts.
            let area = uncovered(rect, by: front, minimum: 0).reduce(CGFloat.zero) { $0 + $1.width * $1.height }
            visibility[target] = min(1, area / (rect.width * rect.height))
            front.append(rect)
        }
        return wallpaperWeights(visibility: visibility)
    }

    static func wallpaperWeights(visibility: [WindowTarget: CGFloat]) -> [WindowTarget: CGFloat] {
        let levels = Set(visibility.values).sorted()
        guard let low = levels.first, let high = levels.last, high - low > 0.000001 else { return [:] }

        // Equal gaps stay linear. More uneven spacing gently expands clusters while
        // keeping large gaps dominant. Duplicate windows must not bias the curve.
        let gaps = zip(levels.dropFirst(), levels).map { $0 - $1 }
        let mean = (high - low) / CGFloat(gaps.count)
        let imbalance = gaps.reduce(CGFloat.zero) { $0 + abs($1 - mean) } / (2 * (high - low))
        let exponent = max(0.72, 1 - 0.55 * imbalance)
        var distance: [CGFloat: CGFloat] = [:]
        var total: CGFloat = 0
        for (level, gap) in zip(levels.dropFirst(), gaps) {
            // Bound amplification near zero, where sub-pixel differences can dominate.
            total += min(2 * gap, mean * pow(gap / mean, exponent))
            distance[level] = total
        }
        // Omit the lowest level (fully clear), preserving the highest level's original blend.
        return visibility.compactMapValues { level in
            distance[level].map { 0.6 * high * ($0 / total) }
        }
    }

    private static func uncovered(_ frame: CGRect, by covers: [CGRect], minimum: CGFloat) -> [CGRect] {
        var pieces = [frame]
        for other in covers where other.intersects(frame) {
            var remaining: [CGRect] = []
            for rect in pieces {
                let cut = rect.intersection(other)
                if cut.isEmpty {
                    remaining.append(rect)
                    continue
                }

                // Keep the top and bottom strips full-width, then split the middle.
                let strips = [
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cut.minY - rect.minY),
                    CGRect(x: rect.minX, y: cut.maxY, width: rect.width, height: rect.maxY - cut.maxY),
                    CGRect(x: rect.minX, y: cut.minY, width: cut.minX - rect.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: rect.maxX - cut.maxX, height: cut.height),
                ]
                remaining.append(contentsOf: strips.filter { !$0.isEmpty && min($0.width, $0.height) >= minimum })
            }
            if remaining.isEmpty { return [] }
            pieces = remaining
        }
        return pieces
    }

    static func stable(_ before: [MissionTile], _ after: [MissionTile]) -> Bool {
        guard !after.isEmpty, before.count == after.count else { return false }
        return before.allSatisfy { tile in
            guard let current = after.first(where: { $0.id == tile.id }) else { return false }
            return maxChange(tile.frame, current.frame) <= 2
        }
    }

    // Interactive trackpad entry can pause or reverse. Use the live distance
    // to each endpoint rather than assuming the gesture has a fixed duration.
    static func wallpaperProgress(from original: CGRect, live: CGRect, to destination: CGRect) -> CGFloat {
        let travelled = maxChange(original, live)
        let remaining = maxChange(live, destination)
        guard travelled + remaining > 0 else { return 1 }
        let t = travelled / (travelled + remaining)
        return t * t * (3 - 2 * t)
    }

    static func exitOpacity(from start: CGRect, to live: CGRect) -> CGFloat {
        let drift = max(
            abs(live.minX - start.minX), abs(live.maxX - start.maxX),
            abs(live.minY - start.minY), abs(live.maxY - start.maxY))
        // An old rectangle becomes conspicuous as soon as the native tile moves.
        let tolerance = min(12, min(start.width, start.height) / 8)
        guard tolerance > 0 else { return 0 }
        return max(0, 1 - drift / tolerance)
    }

    static func landed(_ frame: CGRect, live: CGRect) -> Bool {
        maxChange(frame, live) <= min(24, min(frame.width, frame.height) / 8)
    }

    private static func maxChange(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(
            abs(a.origin.x - b.origin.x), abs(a.origin.y - b.origin.y),
            abs(a.width - b.width), abs(a.height - b.height))
    }
}
