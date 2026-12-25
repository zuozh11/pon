import AppKit
import PonLayout

/// AX keeps the dragged button in its old slot. WindowServer moves its
/// surface with the mouse. Only the other buttons are drop destinations.
@MainActor
struct MissionPairing {
    struct Highlight: Equatable {
        let target: WindowTarget
        let side: Direction?
        var cover: CGRect?
    }

    struct Drop {
        let dragged, other: WindowTarget
        let side: Direction
        let display: CGDirectDisplayID
        let ticket: Int

        func desktopFrame(_ target: WindowTarget) -> CGRect? {
            if target.isSettings { return SettingsAccess.frame(target) }
            guard let element = target.axElement(), let window = Window(element: element),
                window.identity == target
            else { return nil }
            return window.frame
        }
    }

    private var source: WindowTarget?
    private var display: CGDirectDisplayID?
    private(set) var dragging = false
    private(set) var drop: Drop?
    private var hovered: WindowTarget?
    private var partner: WindowTarget?

    mutating func mouse(
        _ type: CGEventType, at point: CGPoint, snapshot: OverviewSnapshot, placement: Placement
    ) {
        switch type {
        case .leftMouseDown:
            self = Self()
            guard let hit = snapshot.hovered(point, exact: true),
                !snapshot.helpers.pending.contains(hit.target), !placement.options.excludes(hit.target)
            else { return }
            source = hit.target
            display = hit.display
        case .leftMouseDragged:
            dragging = source != nil
        case .leftMouseUp:
            defer {
                source = nil
                dragging = false
            }
            guard dragging, let source, let display,
                let fresh = OverviewSnapshot.readNative(), fresh.process == snapshot.process,
                let hit = destination(at: point, in: fresh, options: placement.options),
                let side = hit.side
            else { return }
            drop = Drop(
                dragged: source, other: hit.target, side: side, display: display, ticket: placement.token)
        default: self = Self()
        }
    }

    private func destination(at point: CGPoint, in snapshot: OverviewSnapshot, options: Preferences) -> Highlight? {
        guard let source, let item = snapshot.item(source), item.display == display,
            NSScreen.at(point)?.displayID == display, item.live.contains(point),
            !item.live.matchesPlacement(item.frame, tolerance: 2),
            !snapshot.helpers.pending.contains(source), !options.excludes(source)
        else { return nil }
        let hits = snapshot.items.filter {
            $0.target != source && $0.display == display && $0.frame.contains(point)
        }
        guard hits.count == 1, let hit = hits.first, !options.excludes(hit.target),
            !snapshot.helpers.pending.contains(hit.target)
        else { return nil }
        return Highlight(target: hit.target, side: point.x < hit.frame.midX ? .left : .right, cover: item.live)
    }

    mutating func highlight(in snapshot: OverviewSnapshot, placement: Placement) -> Highlight? {
        let point = MainLoop.pointer
        if dragging { return destination(at: point, in: snapshot, options: placement.options) }
        guard drop == nil, NSEvent.pressedMouseButtons == 0, !placement.history.pairs.isEmpty,
            let position = snapshot.pointer(point, in: snapshot.items), position.hit
        else {
            hovered = nil
            return nil
        }
        let item = snapshot.items[position.index]
        if hovered != item.target {
            hovered = item.target
            partner = nil
            // Check application AX frames, not the transformed desktop surfaces.
            if let pair = placement.history.pairs.first(where: { $0[item.target] != nil }),
                pair.allSatisfy({ id, frame in
                    !placement.options.excludes(id) && id.resolve(at: frame)?.identity == id
                })
            {
                partner = pair.keys.first { $0 != item.target }
            }
        }
        guard let partner, snapshot.item(partner)?.display == item.display else { return nil }
        return Highlight(target: partner, side: nil)
    }
}
