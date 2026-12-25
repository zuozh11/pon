import AppKit
import PonLayout

// The active band is fixed to the exposed seam, never to the moving grip.
struct GripSpan {
    let lower: CGFloat
    let length: CGFloat

    var inset: CGFloat { length * 0.30 }

    func center(at position: CGFloat, fixed: Bool = false) -> CGFloat? {
        guard length > 0, position >= lower + inset, position <= lower + length - inset else { return nil }
        let middle = lower + length / 2
        // Keep both end stops inside even the 40 pt grip at the start of its fade.
        let stop = min(length * 0.08, 16)
        let travel = fixed ? 0 : length / 2 - inset - stop
        return min(max(position, middle - travel), middle + travel)
    }
}

@MainActor
struct VisibleSplit: Equatable {
    var seam: SplitSeam
    let targets: [WindowTarget]
    let region: CGRect

    // Linked resizing moves the seam across the original exposed segment.
    var hintCenter: CGPoint {
        seam.vertical
            ? CGPoint(x: seam.strip.midX, y: region.midY)
            : CGPoint(x: region.midX, y: seam.strip.midY)
    }

    // macOS can hold a flush edge for about 33 pt of continued pointer
    // travel into its neighbor. Never hold when reversing or moving along it.
    func holdsFlushEdge(
        of source: WindowTarget, since anchor: CGPoint, from last: CGPoint, to point: CGPoint,
        tolerance: CGFloat = 0
    ) -> Bool {
        guard let index = targets.firstIndex(of: source), seam.contactGap(at: index) <= tolerance else {
            return false
        }
        let sign: CGFloat = index < seam.split ? 1 : -1
        let step = sign * (seam.coordinate(point) - seam.coordinate(last))
        let distance = sign * (seam.coordinate(point) - seam.coordinate(anchor))
        let lateral = seam.vertical ? point.y - anchor.y : point.x - anchor.x
        return step > 0 && distance <= 38 && abs(lateral) <= 2
    }

    var hitPadding: CGFloat = 14
    var widerRegion: CGRect = .null
    private(set) var widerCovers: [CGRect] = []
    var previewOnly = false

    func contains(_ point: CGPoint) -> Bool {
        region.contains(point) || (widerRegion.contains(point) && !widerCovers.contains { $0.contains(point) })
    }

    // Approaching from inside a window reveals the grip without capturing the press.
    private static let approach: CGFloat = 20

    func revealsGrip(at point: CGPoint) -> Bool {
        if contains(point) { return true }
        let pad = Self.approach
        return region.insetBy(dx: seam.vertical ? -pad : 0, dy: seam.vertical ? 0 : -pad).contains(point)
            && seam.frames.contains { $0.contains(point) }
    }

    func paddedOpening(_ rect: CGRect) -> CGRect {
        GripFootprint.padded(rect, vertical: seam.vertical)
    }

    // Use the two real openings instead of a rectangular hit area over
    // the shorter gap's window. Convert to the unflipped panel coordinates.
    var staggeredMask: CGPath? {
        guard !widerRegion.isNull else { return nil }
        let frame = hoverFrame
        func local(_ area: CGRect) -> CGRect {
            let clipped = area.intersection(frame)
            guard !clipped.isEmpty else { return .zero }
            return CGRect(
                x: clipped.minX - frame.minX, y: frame.maxY - clipped.maxY,
                width: clipped.width, height: clipped.height)
        }
        let wider = local(paddedOpening(widerRegion))
        var path = CGPath(rect: local(paddedOpening(region)), transform: nil)
        if wider.isEmpty { return path }
        path = path.union(CGPath(rect: wider, transform: nil))
        for cover in widerCovers {
            let cut = local(cover).intersection(wider)
            if !cut.isEmpty { path = path.subtracting(CGPath(rect: cut, transform: nil)) }
        }
        return path
    }

    var panelFrame: CGRect {
        // When there is no empty gap, only the visible bar should catch clicks.
        let extra = min(
            hitPadding,
            seam.gap == 0 ? (PonMotion.gripWidth - 1) / 2 : max(GripFootprint.edgeOverlap, (28 - seam.gap) / 2))
        return region.insetBy(dx: seam.vertical ? -extra : 0, dy: seam.vertical ? 0 : -extra)
    }

    private var gripSpan: GripSpan {
        seam.vertical
            ? GripSpan(lower: region.minY, length: region.height)
            : GripSpan(lower: region.minX, length: region.width)
    }

    var hoverFrame: CGRect {
        let frame =
            targets.count == 3
            ? paddedOpening(region.union(widerRegion))
            : paddedOpening(region).intersection(panelFrame)
        return seam.vertical
            ? frame.insetBy(dx: 0, dy: gripSpan.inset)
            : frame.insetBy(dx: gripSpan.inset, dy: 0)
    }

    func hoverHandle(at point: CGPoint) -> CGRect? {
        guard targets.count != 3 || revealsGrip(at: point) else { return nil }
        let position = seam.vertical ? point.y : point.x
        guard let center = gripSpan.center(at: position, fixed: targets.count == 3) else { return nil }
        let anchor = seam.vertical ? CGPoint(x: point.x, y: center) : CGPoint(x: center, y: point.y)
        return seam.handle(at: anchor, in: region)
    }

    static func at(_ point: CGPoint, options: Preferences, snapshot: [WindowSwap.Surface]? = nil) -> VisibleSplit? {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { flip($0.frame).contains(point) }) else { return nil }
        let windows = snapshot ?? WindowTarget.visible(including: SettingsWindow.visibleTarget)
        let area = flip(screen.frame)
        let work = options.tilingArea(on: screen)
        let others = screens.filter { $0 != screen }.map { flip($0.frame) }
        return approaching(
            point, windows: windows, screen: area, options: options, workArea: work, otherScreens: others)
    }

    static func approaching(
        _ point: CGPoint, windows: [WindowSwap.Surface], screen: CGRect,
        options: Preferences, workArea: CGRect, otherScreens: [CGRect]
    ) -> VisibleSplit? {
        func locate(_ probe: CGPoint) -> VisibleSplit? {
            at(
                probe, windows: windows, screen: screen, options: options, workArea: workArea,
                otherScreens: otherScreens)
        }
        if let exact = locate(point) { return exact }
        // Probe just across the nearest edge of the frontmost window. Never
        // reveal a seam through an unrelated window covering the pointer.
        guard let front = windows.first(where: { $0.frame.contains(point) }) else { return nil }
        let frame = front.frame
        let dx = point.x < frame.midX ? frame.minX - point.x : frame.maxX - point.x
        let dy = point.y < frame.midY ? frame.minY - point.y : frame.maxY - point.y
        for vertical in [abs(dx) <= abs(dy), abs(dx) > abs(dy)] {
            let offset = vertical ? dx : dy
            guard abs(offset) <= approach else { continue }
            var probe = point
            if vertical {
                probe.x = point.x < frame.midX ? frame.minX - 0.25 : frame.maxX + 0.25
            } else {
                probe.y = point.y < frame.midY ? frame.minY - 0.25 : frame.maxY + 0.25
            }
            if let split = locate(probe), split.seam.vertical == vertical, split.targets.contains(front.target),
                split.revealsGrip(at: point), split.hoverHandle(at: point) != nil
            {
                return split
            }
        }
        return nil
    }

    // Preserve stack indices for clipping, but never let Settings become a
    // resize target or invalidate an exposed segment by covering its midpoint.
    private static func candidateFrames(_ windows: [WindowSwap.Surface]) -> [CGRect] {
        return windows.indices.map { i in
            let (target, frame) = windows[i]
            guard target.canParticipate else { return .zero }
            // Internal controls can cover a row probe without reaching
            // the seam. Keep the original stack for actual occlusion.
            if min(frame.width, frame.height) < 64,
                let behind = windows[(i + 1)...].first(where: { $0.frame.contains(frame.center) }),
                behind.target.pid == target.pid, behind.frame.insetBy(dx: 0.5, dy: 0.5).contains(frame)
            {
                return .zero
            }
            return frame
        }
    }

    static func live(
        for index: Int, windows: [WindowSwap.Surface], screen: CGRect, options: Preferences,
        workArea: CGRect? = nil, otherScreens: [CGRect] = [], includeApproach: Bool = false
    ) -> VisibleSplit? {
        let matches = liveAll(
            for: index, windows: windows, screen: screen, options: options,
            workArea: workArea, otherScreens: otherScreens, includeApproach: includeApproach)
        return matches.first(where: { !$0.previewOnly && $0.seam.gap <= SplitSeam.maximumGap(options.spacing) })
            ?? matches.min { $0.seam.gap < $1.seam.gap }
    }

    static func at(
        _ point: CGPoint, windows: [WindowSwap.Surface], screen: CGRect, options: Preferences,
        workArea: CGRect? = nil, otherScreens: [CGRect] = [], previewLimit: CGFloat? = nil
    ) -> VisibleSplit? {
        let frames = candidateFrames(windows)
        func match(horizontalOnly: Bool) -> VisibleSplit? {
            guard
                let split = SplitSeam.locate(
                    at: point, in: frames, on: screen, spacing: options.spacing, margin: options.margin,
                    workArea: workArea, otherScreens: otherScreens, previewLimit: previewLimit,
                    horizontalOnly: horizontalOnly),
                !split.indices.contains(where: { options.excludes(windows[$0].target) })
            else { return nil }
            return exposed(split, at: point, windows: windows)
        }
        guard let first = match(horizontalOnly: false) else { return nil }
        // A flush T's horizontal grip can coincide with the inactive end
        // of the vertical pair. Keep the usual priority everywhere else.
        guard first.seam.vertical, first.targets.count == 2, windows.count >= 3,
            min(point.y - first.region.minY, first.region.maxY - point.y) <= 0.5,
            first.hoverHandle(at: point) == nil,
            let main = match(horizontalOnly: true), main.targets.count == 3,
            first.targets.allSatisfy(main.targets.contains), main.hoverHandle(at: point) != nil
        else { return first }
        return main
    }

    private static func exposed(
        _ split: (seam: SplitSeam, indices: [Int]), at point: CGPoint, windows: [WindowSwap.Surface]
    ) -> VisibleSplit? {
        let covers = windows.indices.prefix(upTo: split.indices.max() ?? 0)
            .filter { !split.indices.contains($0) }.map { windows[$0].frame }
        let seam = split.seam
        let anchor =
            seam.vertical
            ? CGPoint(x: seam.strip.midX, y: point.y)
            : CGPoint(x: point.x, y: seam.strip.midY)
        guard let region = seam.exposedStrip(at: anchor, covers: covers) else { return nil }
        var result = VisibleSplit(
            seam: split.seam, targets: split.indices.map { windows[$0].target }, region: region)
        let wider = seam.widerStrip
        if !wider.isNull {
            let span =
                seam.vertical
                ? CGRect(x: wider.minX, y: region.minY, width: wider.width, height: region.height)
                : CGRect(x: region.minX, y: wider.minY, width: region.width, height: wider.height)
            let opening = wider.intersection(span)
            if !opening.isEmpty {
                result.widerRegion = opening
                let padded = result.paddedOpening(opening)
                result.widerCovers = covers.filter { $0.intersects(padded) }
            }
        }
        guard result.contains(point) else { return nil }
        // Keep the bar centered while narrowing the extra hit area beside a cover.
        for cover in covers where result.panelFrame.intersects(cover) {
            result.hitPadding =
                split.seam.vertical
                ? max(region.minX - cover.maxX, cover.minX - region.maxX)
                : max(region.minY - cover.maxY, cover.minY - region.maxY)
        }
        return result
    }
}
