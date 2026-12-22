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

    static func moved(from down: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - down.x, point.y - down.y) >= 3
    }
}
