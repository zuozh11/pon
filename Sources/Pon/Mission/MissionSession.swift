import AppKit

/// One traversal of the overview. The controller alone posts events and
/// changes focus. This session chooses the window and the next hover point.
@MainActor
final class MissionSession {
    enum Phase { case pending, switching, opening, navigating, closing, confirming }
    var gesture: SwitchGesture
    var phase: Phase = .pending
    var checked = false
    var helperDeadline: CFTimeInterval?
    var aliases: [WindowTarget: WindowTarget] = [:]
    var display: CGDirectDisplayID = 0
    var lastConfirmed: WindowTarget?
    private var resumeAnchor: WindowTarget?
    var source: WindowTarget?
    var entries: [CGDirectDisplayID: ScreenHistory.Entry] = [:]
    var restore: WindowTarget?
    var recent: [WindowTarget] = []
    var target: WindowTarget?
    var opened: CFTimeInterval?
    var landing: CFTimeInterval = 0
    var presented = false
    private var settleDeadline: CFTimeInterval?
    var closing: CFTimeInterval?
    var pairFrames: (CGRect, CGRect)?
    var awaitingPairDesktop = false
    var engine: pid_t?
    var retried = false
    var originalPoint = CGPoint.zero
    var moved = false
    private var lastArrow:
        (direction: Direction, source: WindowTarget, display: CGDirectDisplayID, tiles: [MissionTile])?
    var mouse = false {
        didSet { if mouse { lastArrow = nil } }
    }
    var manual = false
    var lastHover: CGPoint?
    var hoverRefresh: CFTimeInterval?
    private var previous: [MissionTile] = []
    private var ordered: [WindowTarget] = []
    private var base = 0
    private var firstStep: Int
    private var resumeDirection: Int?
    var selectionChanged = false
    var hasSelection: Bool { target != nil || (!mouse && selectionChanged) }
    var focusAfterExit = false
    var focusDeadline: CFTimeInterval = 0
    var checkAt: CFTimeInterval = 0
    var focusRetry = false
    var activationTarget: WindowTarget?
    var endMessage: String?

    init(gesture: SwitchGesture) {
        self.gesture = gesture
        firstStep = gesture.initial
    }

    func startConfirming(_ target: WindowTarget, now: CFTimeInterval) {
        phase = .confirming
        activationTarget = target
        checkAt = now + (restore?.pid == target.pid ? 0 : 0.05)
        focusDeadline = now + 0.25
    }

    func navigate(reverse: Bool, at point: @autoclosure () -> CGPoint) {
        lastArrow = nil
        gesture.navigate(reverse: reverse)
        selectionChanged = true
        guard mouse else { return }
        mouse = false
        originalPoint = point()
        if let screen = NSScreen.at(originalPoint) { display = screen.displayID }
        ordered = []
        previous = []
        resumeAnchor = nil
        resumeDirection = reverse ? -1 : 1
        firstStep = gesture.steps
        target = nil
        lastHover = nil
        manual = false
        moved = false
    }

    private func navigationOrder(_ candidates: [OverviewItem]) -> [OverviewItem] {
        let lookup = Dictionary(
            candidates.map { ($0.target.number, $0) }, uniquingKeysWith: { first, _ in first })
        return MissionGeometry.ordered(candidates.map(\.tile)).compactMap { lookup[$0.id] }
    }

    // Rebase Tab on the spatial selection without changing its cycle order.
    func move(_ direction: Direction?, at point: CGPoint, in snapshot: OverviewSnapshot, candidates: [OverviewItem])
    {
        let sorted = navigationOrder(candidates)
        let tiles = sorted.map(\.tile)
        let index: Int
        let prior = lastArrow
        lastArrow = nil
        if let direction {
            let origin: MissionTile
            if !mouse, let target, let item = sorted.first(where: { $0.target == target }) {
                origin = item.tile
            } else {
                guard let position = snapshot.pointer(point, in: sorted) else { return }
                origin =
                    position.hit
                    ? tiles[position.index] : MissionTile(id: 0, frame: CGRect(origin: point, size: .zero))
            }
            var returningTo: CGWindowID?
            if let prior, prior.direction.horizontal == direction.horizontal, prior.direction != direction,
                prior.display == display, MissionGeometry.stable(prior.tiles, tiles),
                sorted.contains(where: { $0.target == prior.source })
            {
                returningTo = prior.source.number
            }
            guard let next = MissionGeometry.neighbor(direction, from: origin, in: tiles, returningTo: returningTo),
                let i = tiles.firstIndex(of: next)
            else { return }
            if let source = sorted.first(where: { $0.tile.id == origin.id }) {
                lastArrow = (direction, source.target, display, tiles)
            }
            index = i
        } else {
            // A keyboard minimization left a gap. Pick the nearest surviving tile.
            guard let nearest = MissionGeometry.pointer(point, in: tiles) else { return }
            index = nearest.index
        }
        if mouse {
            originalPoint = point
            manual = false
            moved = false
        }
        mouse = false
        phase = .navigating
        ordered = sorted.map(\.target)
        base = index
        firstStep = gesture.steps
        resumeDirection = nil
        resumeAnchor = nil
        selectionChanged = true
        target = ordered[index]
        lastConfirmed = target
        lastHover = nil
    }

    func point(at point: CGPoint, in snapshot: OverviewSnapshot, candidates: [OverviewItem]) {
        guard let pointer = snapshot.pointer(point, in: candidates), pointer.hit else {
            target = nil
            return
        }
        target = candidates[pointer.index].target
    }

    func select(
        in snapshot: OverviewSnapshot, candidates: [OverviewItem],
        now: CFTimeInterval, options: Preferences
    ) -> CGPoint? {
        let tiles = candidates.map(\.tile)
        if let prior = lastArrow, !MissionGeometry.stable(prior.tiles, tiles) { lastArrow = nil }
        let ids = Set(candidates.map(\.target))
        if !ordered.isEmpty,
            let index = SwitchGesture.index(
                base: base,
                offset: gesture.steps - firstStep, count: ordered.count),
            !ids.contains(ordered[index])
        {
            // Continue with the next survivor from the old cycle after closing a window.
            recent = (1...ordered.count).map { self.ordered[(index + $0) % self.ordered.count] }
            firstStep = gesture.steps
            ordered = []
            previous = []
            lastHover = nil
            resumeAnchor = nil
            phase = .opening
            selectionChanged = false
            landing = now + 0.35
            settleDeadline = now + options.openTimeout
        }
        if ordered.isEmpty || phase == .opening {
            let sorted = navigationOrder(candidates)
            ordered = sorted.map(\.target)
            if let direction = resumeDirection, let pointer = snapshot.pointer(originalPoint, in: sorted) {
                base = pointer.index
                if pointer.hit { firstStep -= direction }
                resumeAnchor = sorted[pointer.index].target
                resumeDirection = nil
            } else if let anchor = resumeAnchor, let index = ordered.firstIndex(of: anchor) {
                base = index
            } else {
                base = recent.lazy.compactMap { self.ordered.firstIndex(of: $0) }.first ?? 0
            }
            let ready =
                MissionGeometry.stable(previous, tiles)
                || now >= (settleDeadline ?? ((opened ?? now) + options.openTimeout))
            previous = tiles
            if ready || phase == .navigating {
                phase = .navigating
                hoverRefresh = now + options.hoverDelay
            }
        }
        guard
            let index = SwitchGesture.index(
                base: base, offset: gesture.steps - firstStep,
                count: ordered.count)
        else {
            target = nil
            return nil
        }
        let chosen = ordered[index]
        target = chosen
        guard !gesture.released, let target = snapshot.item(chosen),
            selectionChanged || (phase == .navigating && arrived(target, in: snapshot, now: now)),
            let point = MissionGeometry.exposedPoint(for: target.tile, among: tiles)
        else { return nil }
        let refresh = hoverRefresh.map { now >= $0 } ?? false
        if let previous = lastHover, hypot(previous.x - point.x, previous.y - point.y) <= 2 && !refresh {
            return nil
        }
        if refresh { hoverRefresh = nil }
        return point
    }

    private func arrived(_ target: OverviewItem, in snapshot: OverviewSnapshot, now: CFTimeInterval)
        -> Bool
    {
        let originReady = source == nil || snapshot.item(source)?.landed == true
        return now >= landing || (target.landed && originReady)
    }
}
