import CoreGraphics

@MainActor
enum DragGesture {
    case idle
    case cancelled
    case pressed(CGEvent, AXFrameApplier)
    case dragging(AXFrameApplier)

    var isActive: Bool {
        if case .idle = self { return false }
        return true
    }

    private static let modifiers: CGEventFlags = [.maskControl, .maskCommand, .maskAlternate, .maskShift, .maskSecondaryFn]

    static func controlOnly(_ flags: CGEventFlags) -> Bool {
        flags.intersection(modifiers) == .maskControl
    }

    static func moved(from down: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - down.x, point.y - down.y) >= 3
    }
}
