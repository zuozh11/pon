import AppKit

/// Redirect one confirmed Control drag to the window's native resize handle.
/// Keep the hardware pointer at the user's hand and translate only delivered events.
struct NativeResize {
    let anchor: CGPoint
    private let press: CGPoint
    private let target: ResizeTarget
    private let limits: CGRect

    init?(target: ResizeTarget, frame: CGRect, press: CGPoint, displays: [CGRect]) {
        guard target != .move else { return nil }
        let inset: CGFloat = target.column != .middle && target.row != .middle ? 5 : 2
        let anchor = CGPoint(
            x: target.column == .middle ? press.x : target.column == .start ? frame.minX + inset : frame.maxX - inset,
            y: target.row == .middle ? press.y : target.row == .start ? frame.minY + inset : frame.maxY - inset)
        guard frame.contains(anchor),
            let display = displays.first(where: { $0.contains(press) && $0.contains(anchor) })
        else { return nil }
        self.target = target
        self.anchor = anchor
        self.press = press
        let safe = display.insetBy(dx: 8 + inset, dy: 8 + inset)
        limits = safe.union(CGRect(origin: anchor, size: .zero))
    }

    func translate(_ point: CGPoint) -> CGPoint {
        let x = anchor.x + (point.x - press.x)
        let y = anchor.y + (point.y - press.y)
        return CGPoint(
            x: target.column == .middle ? anchor.x : min(max(x, limits.minX), limits.maxX),
            y: target.row == .middle ? anchor.y : min(max(y, limits.minY), limits.maxY))
    }

    struct Pointer {
        let physical: CGPoint
        let edge: CGPoint

        // A newer mouse movement takes priority over a queued correction.
        func restorePoint(at current: CGPoint) -> CGPoint? {
            guard physical != edge, hypot(current.x - edge.x, current.y - edge.y) <= 2 else { return nil }
            return physical
        }
    }

    @discardableResult
    func redirect(_ event: CGEvent) -> Pointer {
        let physical = event.location
        event.flags.remove(.maskControl)
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        if event.type == .leftMouseDown {
            event.location = anchor
            event.setIntegerValueField(.mouseEventDeltaX, value: 0)
            event.setIntegerValueField(.mouseEventDeltaY, value: 0)
            event.setDoubleValueField(.mouseEventPressure, value: 1)
        } else {
            event.location = translate(physical)
            if target.column == .middle { event.setIntegerValueField(.mouseEventDeltaX, value: 0) }
            if target.row == .middle { event.setIntegerValueField(.mouseEventDeltaY, value: 0) }
        }
        return Pointer(physical: physical, edge: event.location)
    }
}

extension WindowTarget {
    // Only sample the window being resized. Do not enumerate the desktop on every tick.
    var nativeResizeFrame: CGRect? {
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
            let row = rows.first, row["kCGWindowOwnerPID"] as? pid_t == pid,
            row["kCGWindowNumber"] as? CGWindowID == number, let bounds = row["kCGWindowBounds"],
            let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary), frame.isUsable
        else { return nil }
        return frame
    }
}
