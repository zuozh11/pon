import AppKit
import PonLayout

extension VisibleSplit {
    /// One exposed seam per side of the moving window. Two probes on a T can
    /// resolve to the same chain; retain only the nearest, most complete match.
    static func liveAll(
        for index: Int, windows: [WindowSwap.Surface], screen: CGRect, options: Preferences,
        workArea: CGRect? = nil, otherScreens: [CGRect] = [], includeApproach: Bool = false,
        held: [VisibleSplit] = []
    ) -> [VisibleSplit] {
        guard windows.indices.contains(index) else { return [] }
        let target = windows[index].target
        let windows = projectedStack(windows, index: index, held: held)
        let source = windows[index].frame.intersection(screen)
        guard !source.isEmpty else { return [] }
        let limit = includeApproach ? PonApproach.range : nil
        let spacing = options.spacing
        let realLimit = SplitSeam.maximumGap(spacing)
        func probe(_ point: CGPoint, limit: CGFloat? = nil) -> VisibleSplit? {
            at(
                point, windows: windows, screen: screen, options: options, workArea: workArea,
                otherScreens: otherScreens, previewLimit: limit)
        }
        // While approaching on two axes, a third exposed tile can
        // justify a partial preview, never a connected grip.
        func completesT(_ split: VisibleSplit, beside other: CGRect, limit: CGFloat) -> Bool {
            let vertical = split.seam.vertical
            func span(_ rect: CGRect) -> CGFloat { vertical ? rect.height : rect.width }
            let (short, long) = span(source) < span(other) ? (source, other) : (other, source)
            let shortFirst = vertical ? short.maxX <= long.minX : short.maxY <= long.minY
            for item in windows where item.target.canParticipate {
                let third = item.frame.intersection(screen)
                guard !third.isEmpty, third != short, third != long else { continue }
                let before = vertical ? third.maxX <= long.minX : third.maxY <= long.minY
                guard before == shortFirst,
                    let side = SplitSeam(long, third, spacing: spacing, allowUnequal: true, previewLimit: limit),
                    side.vertical == vertical,
                    let end = SplitSeam(short, third, spacing: spacing, previewLimit: limit),
                    end.vertical != vertical,
                    let union = SplitSeam(long, short.union(third), spacing: spacing, previewLimit: limit),
                    union.vertical == vertical,
                    let cross = probe(end.strip.center, limit: end.gap > realLimit ? limit : nil),
                    cross.seam.vertical != vertical, cross.targets.contains(item.target)
                else { continue }
                return true
            }
            return false
        }
        var edges: [(match: VisibleSplit, direct: Bool)] = []
        for (otherIndex, other) in windows.enumerated() where otherIndex != index && other.target.canParticipate {
            let neighbor = other.frame.intersection(screen)
            guard !neighbor.isEmpty,
                let point = SplitSeam.probe(
                    for: source, beside: neighbor, spacing: options.spacing, previewLimit: limit)
            else { continue }
            // A resolved chain already checked every exposed member. Do not
            // probe the same joined edge once more for each adjacent tile.
            let vertical = source.maxX <= neighbor.minX || neighbor.maxX <= source.minX
            if edges.contains(where: {
                $0.direct && $0.match.seam.vertical == vertical && $0.match.targets.contains(other.target)
            }) {
                continue
            }
            let distant =
                includeApproach
                && SplitSeam.probe(for: source, beside: neighbor, spacing: spacing) == nil
            var direct = distant ? nil : probe(point)
            // Retry only a covered midpoint of a nearby row. A normal
            // pair or a blocked common seam must not gain a new contact.
            if direct == nil, !distant,
                let cover = windows[..<max(index, otherIndex)].first(where: { $0.frame.contains(point) }),
                let pair = SplitSeam(source, neighbor, spacing: spacing, allowUnequal: true),
                pair.gap > 0, let opening = pair.bandBesideCover([cover.frame]),
                let joined = probe(opening.center), joined.seam.vertical == vertical,
                joined.widerCovers.contains(cover.frame), !joined.contains(point),
                pair.bandBesideCover(joined.widerCovers) != nil
            {
                direct = joined
            }
            let bound = distant ? (limit ?? realLimit) : realLimit
            guard direct != nil || includeApproach,
                var match = direct ?? probe(point, limit: bound),
                let side = match.targets.firstIndex(of: target),
                match.targets.contains(other.target)
            else { continue }
            if direct == nil, !distant || SplitSeam(source, neighbor, spacing: spacing, previewLimit: bound) == nil,
                !completesT(match, beside: neighbor, limit: limit ?? realLimit)
            {
                continue
            }
            match.previewOnly = direct == nil
            let leading = side < match.seam.split
            if let i = edges.firstIndex(where: { existing in
                existing.match.seam.vertical == match.seam.vertical
                    && existing.match.targets.prefix(existing.match.seam.split).contains(target) == leading
            }) {
                let old = edges[i].match
                if edges[i].direct, direct == nil { continue }
                if (direct != nil && !edges[i].direct) || match.seam.gap < old.seam.gap
                    || (match.seam.gap == old.seam.gap && match.targets.count > old.targets.count)
                {
                    edges[i] = (match, direct != nil)
                }
            } else {
                edges.append((match, direct != nil))
            }
        }
        return edges.compactMap { item in
            let split = item.match
            // A finished T has one shared grip. Grids still animate
            // only the moving row or column.
            guard split.targets.count > 2, !item.direct || split.targets.count != 3 else { return split }
            let span =
                split.seam.vertical
                ? CGRect(x: screen.minX, y: source.minY, width: screen.width, height: source.height)
                : CGRect(x: source.minX, y: screen.minY, width: source.width, height: screen.height)
            let region = span.intersection(split.region)
            guard !region.isEmpty, (split.seam.vertical ? region.height : region.width) >= 50 else { return nil }
            return VisibleSplit(
                seam: split.seam, targets: split.targets, region: region, hitPadding: split.hitPadding,
                previewOnly: split.previewOnly)
        }
    }

    /// Keep the last decoration for one short measurement only when all
    /// involved edges remain close and the contact is still unobstructed.
    func toleratesMiss(in windows: [WindowSwap.Surface]) -> Bool {
        guard targets.count == seam.frames.count else { return false }
        let grip = CGRect(x: hintCenter.x - 3, y: hintCenter.y - 3, width: 6, height: 6)
        for (target, frame) in zip(targets, seam.frames) {
            guard let i = windows.firstIndex(where: { $0.target == target }),
                windows[i].frame.matchesPlacement(frame, tolerance: 6),
                !windows[..<i].contains(where: { !targets.contains($0.target) && $0.frame.intersects(grip) })
            else { return false }
        }
        return true
    }

    // During system alignment, opposite bounds can briefly overlap by one
    // or two points. Trim only the already connected edge for decoration.
    // Fresh contacts, real grip hit tests and window writes use raw bounds.
    private static func projectedStack(
        _ windows: [WindowSwap.Surface], index: Int, held: [VisibleSplit]
    ) -> [WindowSwap.Surface] {
        let source = windows[index]
        var rect = source.frame
        for previous in held {
            guard let i = previous.targets.firstIndex(of: source.target) else { continue }
            let leading = i < previous.seam.split
            let peers =
                leading
                ? previous.targets.dropFirst(previous.seam.split)
                : previous.targets.prefix(previous.seam.split)
            for target in peers {
                guard let peer = windows.first(where: { $0.target == target })?.frame else { continue }
                let overlap = rect.intersection(peer)
                guard !overlap.isEmpty else { continue }
                if previous.seam.vertical, overlap.height >= 50, overlap.width <= 2 {
                    if !leading { rect.origin.x += overlap.width }
                    rect.size.width -= overlap.width
                } else if !previous.seam.vertical, overlap.width >= 50, overlap.height <= 2 {
                    if !leading { rect.origin.y += overlap.height }
                    rect.size.height -= overlap.height
                }
            }
        }
        guard rect != source.frame else { return windows }
        var projected = windows
        projected[index].frame = rect
        return projected
    }
}

extension SplitSeam {
    // Both the retry and the local band must stay on the moving row.
    func bandBesideCover(_ covers: [CGRect]) -> CGRect? {
        let span = strip
        guard let cover = covers.first(where: { $0.contains(span.center) }) else { return nil }
        let before =
            vertical
            ? CGPoint(x: span.midX, y: cover.minY - 1)
            : CGPoint(x: cover.minX - 1, y: span.midY)
        let after =
            vertical
            ? CGPoint(x: span.midX, y: cover.maxY + 1)
            : CGPoint(x: cover.maxX + 1, y: span.midY)
        return exposedStrip(at: before, covers: covers) ?? exposedStrip(at: after, covers: covers)
    }
}
