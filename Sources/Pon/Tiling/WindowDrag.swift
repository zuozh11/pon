import AppKit
import PonLayout

/// The action is fixed at mouse-up, before any queued AX writes finish.
enum WindowDrop {
    case undo(LayoutHistory.Step)
    case tile(frame: CGRect, slots: [CGRect], screen: CGRect)
    case exchange(WindowSwap, WindowSwap.Surface)
}

/// One screen's preview. Crossing displays discards the shelf, the edge
/// trajectory and both dwell targets as a unit.
struct DragPreview {
    var shelf: DragShelf?
    private var edge = Hover()
    private(set) var landing = DragDwell()
    var hover = Hover()

    var allowsSwap: Bool { hover.allowsSwap && shelf?.visible != true }

    mutating func update(
        at point: CGPoint, time: TimeInterval, released: Bool,
        screen: CGRect, target: WindowTarget?, options: Preferences
    ) -> Bool {
        let previous = shelf
        shelf?.update(point, blocked: !options.quickIsland, releasing: released)
        if let shelf, shelf.visible, previous == shelf, hover.expanded,
            shelf.island.index(at: point) == hover.index
        {
            return false
        }
        let inIsland = shelf?.visible == true
        edge.updateEdge(point, screen: screen, enabled: options.edge && !inIsland)
        let next: DragDwell.Target?
        if let tile = edge.tile {
            next = .edge(tile)
        } else if !inIsland, let target, options.swap {
            next = .exchange(target)
        } else {
            next = nil
        }
        landing.update(next, at: time, releasing: released)
        hover = landing.armed ? edge : Hover()
        if let shelf, shelf.visible { hover.select(point, in: shelf.island) }
        return true
    }
}

@MainActor
final class WindowDrag {
    let window: Window
    let start: CGRect
    let press: CGPoint
    let controlled: Bool
    let offers = SwapOffers()
    private var surfaces: [WindowSwap.Surface]?
    private var pressStack: WindowSwap.Stack?
    private var neighbors: [CGRect]?
    private(set) var confirmed = false
    var trail = DragTrail()
    var measuring: Task<Void, Never>?
    private(set) var screen: NSScreen?
    private(set) var tilingArea = CGRect.zero
    private(set) var preview = DragPreview()
    var dwell: Timer?
    var undoStep: LayoutHistory.Step?
    var verifiedHelper: WindowTarget? { didSet { neighbors = nil } }
    var point: CGPoint
    var restoredSize: CGSize?
    var movingFrame: CGRect {
        if window.target?.isSettings == true, let frame = window.frame { return frame }
        return start.restored(
            size: restoredSize ?? start.size, press: press, location: point, titleBar: !controlled)
    }
    var bypass = false
    var deadline: TimeInterval? { preview.landing.deadline }
    var hover: Hover { preview.hover }
    var shelf: DragShelf? { preview.shelf }
    var exchange: WindowSwap.Surface? { preview.landing.exchangePreview(in: offers.ready) }

    init(
        _ window: Window, _ frame: CGRect, _ press: CGPoint, controlled: Bool,
        atPress: WindowSwap.Stack? = nil, nativeSnapshot: [WindowSwap.Surface]? = nil
    ) {
        self.window = window
        self.start = frame
        self.press = press
        self.point = press
        self.controlled = controlled
        surfaces = nativeSnapshot ?? atPress?.windows
        pressStack = atPress
    }

    func confirm(options: Preferences) {
        confirmed = true
        // Keep the original order for offers even if the new frontmost
        // window now covers a destination. Undo uses the resolved surfaces.
        if options.swap, let pressStack {
            offers.swap = WindowSwap(window, frame: start, down: press, atPress: pressStack, options: options)
        }
        pressStack = nil
    }

    func cancel() {
        dwell?.invalidate()
        measuring?.cancel()
        offers.cancel()
    }

    func enter(_ next: NSScreen?, options: Preferences, released: Bool = false) {
        guard screen?.displayID != next?.displayID else { return }
        dwell?.invalidate()
        dwell = nil
        screen = next
        offers.drawn = nil
        preview = DragPreview()
        guard let next else { return }
        tilingArea = options.tilingArea(on: next)
        if options.quickIsland && !released {
            preview.shelf = DragShelf(on: next, canUndo: undoStep != nil)
        }
    }

    func updatePreview(in bounds: CGRect, at time: TimeInterval, released: Bool, options: Preferences) -> Bool {
        guard
            preview.update(
                at: point, time: time, released: released, screen: bounds,
                target: offers.target(at: point), options: options)
        else { return false }
        if hover.previewsEdge, let tile = hover.tile,
            Tile.halves.contains(tile) || Tile.quarters.contains(tile) || tile == .top || tile == .bottom
        {
            if neighbors == nil, let source = window.target ?? offers.swap?.source.target {
                neighbors = Self.exposedNeighbors(
                    in: snapshot(), source: source, helper: verifiedHelper, options: options)
            }
            preview.hover.fitted = tile.smartFill(
                in: tilingArea, gap: options.spacing, margin: options.margin, neighbors: neighbors ?? [])
        }
        return true
    }

    func drop(options: Preferences) -> WindowDrop? {
        guard confirmed, !bypass, let screen else { return nil }
        if shelf?.undoSelected == true { return undoStep.map(WindowDrop.undo) }
        if let tile = hover.tile {
            let frame = hover.fitted ?? tile.frame(tilingArea, gap: options.spacing, margin: options.margin)
            let slots =
                options.companions
                ? hover.remaining.map { $0.frame(tilingArea, gap: options.spacing, margin: options.margin) } : []
            return .tile(frame: frame, slots: slots, screen: flip(screen.frame))
        }
        guard preview.landing.armed, let swap = offers.swap, let hit = exchange else { return nil }
        return .exchange(swap, hit)
    }

    // Reuse the press snapshot for smart fill and undo when available.
    func snapshot() -> [WindowSwap.Surface] {
        if let surfaces { return surfaces }
        let visible = WindowTarget.visible(including: SettingsAccess.current)
        surfaces = visible
        return visible
    }

    static func exposedNeighbors(
        in stack: [WindowSwap.Surface], source: WindowTarget,
        helper: WindowTarget?, options: Preferences
    ) -> [CGRect] {
        let controls = helper.flatMap { FixedHelpers.Pair.candidate($0, in: stack) }?.controls ?? []
        let others = stack.filter { row in
            row.target != source && row.target != helper && !controls.contains { $0.target == row.target }
        }
        // WindowServer lists front to back. Even excluded apps obscure other windows.
        return others.indices.compactMap { i in
            let item = others[i]
            guard !others[..<i].contains(where: { $0.frame.intersects(item.frame) }),
                !options.excludes(item.target)
            else { return nil }
            return item.frame
        }
    }
}
