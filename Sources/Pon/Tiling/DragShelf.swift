import AppKit
import PonLayout

/// A release may confirm time spent on the same target, never start a wait.
struct DragDwell: Equatable {
    enum Target: Equatable {
        case edge(Tile)
        case exchange(WindowTarget)
    }

    static let duration = 0.220
    private(set) var target: Target?
    private var readyAt: TimeInterval?
    private(set) var armed = false
    var deadline: TimeInterval? { armed ? nil : readyAt }

    var hoveredExchange: WindowTarget? {
        guard case .exchange(let id) = target else { return nil }
        return id
    }

    func exchangePreview(in ready: [WindowSwap.Invitation]) -> WindowStack.Surface? {
        guard let hoveredExchange else { return nil }
        return ready.first { $0.item.target == hoveredExchange }?.item
    }

    mutating func update(_ next: Target?, at now: TimeInterval, releasing: Bool) {
        if next != target {
            self = Self()
            guard !releasing, let next else { return }
            target = next
            readyAt = now + Self.duration
        }
        // The timer may run on either side of a queued mouse-up event.
        armed = readyAt.map { now >= $0 } ?? false
        if releasing && !armed { self = Self() }
    }
}

/// Enter through the neutral top lip. Once open, the whole island is
/// reachable without acquiring a second trigger or dwelling on a layout.
struct DragShelf: Equatable {
    let island: Island
    let canUndo: Bool
    var frame: CGRect { island.frame }
    let entrance: CGRect
    let compact: CGRect
    private(set) var undoSelected = false
    private(set) var visible = false

    @MainActor init?(on screen: NSScreen, canUndo: Bool) {
        let safe = screen.safeAreaInsets.top
        let notch: CGSize?
        if safe > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notch = CGSize(width: right.minX - left.maxX, height: safe)
        } else {
            notch = safe > 0 ? CGSize(width: 185, height: safe) : nil
        }
        self.init(
            in: flip(screen.frame), topInset: max(safe, screen.frame.maxY - screen.visibleFrame.maxY),
            notch: notch, canUndo: canUndo)
    }

    init?(in area: CGRect, topInset: CGFloat = 0, notch: CGSize? = nil, canUndo: Bool) {
        let inset = max(26, topInset)
        guard area.width >= 360, area.height >= inset + 140 else { return nil }
        island = Island.top(in: area, inset: inset)
        self.canUndo = canUndo
        // The black shell extends past both shoulders and just below the camera.
        let width = notch.map { ceil(($0.width + 24) / 2) * 2 } ?? 196
        compact = CGRect(
            x: area.midX - width / 2, y: area.minY, width: width, height: notch.map { $0.height + 6 } ?? 30)
        let lip = min(224, area.width * 0.4)
        let depth = min(notch != nil ? 54 : 40, island.cells[0].rect.minY * island.scale)
        entrance = CGRect(x: area.midX - lip / 2, y: area.minY, width: lip, height: depth)
    }

    var localUndo: CGRect {
        CGRect(x: 669, y: island.cells[0].rect.minY + 1, width: 82, height: 82)
    }

    var undoRect: CGRect {
        localUndo.applying(.init(scaleX: island.scale, y: island.scale))
            .offsetBy(dx: frame.minX, dy: frame.minY)
    }

    mutating func update(_ point: CGPoint, blocked: Bool, releasing: Bool = false) {
        let entering = entrance.contains(point)
        // Widen immediately below the lip for a diagonal stroke to either
        // end. A horizontal stroke along the edge can still switch to Fill.
        let depth = point.y - frame.minY
        let corridor = depth > 16 || (depth > 0 && abs(point.x - frame.midX) <= entrance.width / 2 + depth * 6)
        let retained = visible && frame.contains(point) && corridor
        visible = !blocked && (retained || entering && (visible || !releasing))
        // A release may confirm the highlighted action, never enter it.
        undoSelected = visible && canUndo && (!releasing || undoSelected) && undoRect.contains(point)
    }
}

@MainActor final class IslandUndo {
    let layer = CALayer()
    private let icon = CALayer()
    private let title = CATextLayer()

    init() {
        layer.cornerRadius = 41
        layer.borderWidth = 1
        icon.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
        icon.contentsGravity = .resizeAspect
        title.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        title.fontSize = 12
        title.alignmentMode = .center
        title.bounds = CGRect(x: 0, y: 0, width: 64, height: 16)
        title.string = L10n.text("gestures.drag.undo")
        layer.addSublayer(icon)
        layer.addSublayer(title)
    }

    func update(_ shelf: DragShelf, scale: CGFloat) {
        let selected = shelf.undoSelected
        let foreground =
            selected
            ? NSColor(white: 0.08, alpha: 0.91) : NSColor.white.withAlphaComponent(shelf.canUndo ? 0.94 : 0.42)
        layer.frame = shelf.localUndo
        layer.backgroundColor = (selected ? NSColor.ponYellow : NSColor.white.withAlphaComponent(0.10)).cgColor
        layer.borderColor = NSColor.white.withAlphaComponent(selected ? 0.58 : 0.18).cgColor
        icon.position = CGPoint(x: layer.bounds.midX, y: 30)
        title.position = CGPoint(x: layer.bounds.midX, y: 56)
        title.foregroundColor = foreground.cgColor
        title.contentsScale = scale
        let config = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
            .applying(.init(paletteColors: [foreground]))
        let image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        icon.contentsScale = scale
        icon.contents = image?.layerContents(forContentsScale: scale)
    }
}
