import CoreGraphics

/// Quartz coordinates, with the origin at the top left.
struct ResizeTarget: Equatable, Sendable {
    enum Band: Int {
        case start = -1
        case middle = 0
        case end = 1

        static func at(_ fraction: CGFloat, center: CGFloat) -> Band {
            let margin = (1 - center) / 2
            if fraction < margin { return .start }
            if fraction >= 1 - margin { return .end }
            return .middle
        }

        func range(_ length: CGFloat, center: CGFloat) -> Range<CGFloat> {
            let inset = length * (1 - center) / 2
            switch self {
            case .start: return 0..<inset
            case .middle: return inset..<(length - inset)
            case .end: return (length - inset)..<length
            }
        }
    }

    let column: Band
    let row: Band

    static let move = Self(column: .middle, row: .middle)

    static func from(point: CGPoint, frame: CGRect, center: CGFloat = 0.25) -> Self {
        Self(
            column: .at((point.x - frame.minX) / frame.width, center: center),
            row: .at((point.y - frame.minY) / frame.height, center: center)
        )
    }

    func region(in bounds: CGRect, center: CGFloat = 0.25) -> CGRect {
        let x = column.range(bounds.width, center: center)
        let y = row.range(bounds.height, center: center)
        return CGRect(
            x: bounds.minX + x.lowerBound, y: bounds.minY + y.lowerBound,
            width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound
        )
    }

    func anchored(size: CGSize, in frame: CGRect) -> CGRect {
        CGRect(
            x: column == .start ? frame.maxX - size.width : frame.minX,
            y: row == .start ? frame.maxY - size.height : frame.minY,
            width: size.width, height: size.height
        )
    }
}

struct DragDisplay: Sendable {
    let frame: CGRect
    let workArea: CGRect
}

/// All coordinates are in global Quartz points, including displays above the primary.
struct DragGeometry {
    let target: ResizeTarget
    let start: CGRect
    let press: CGPoint
    private let displays: [DragDisplay]
    private let resizeLimits: CGRect

    // Keep fractional travel and size increments until the user reverses.
    private var previous = CGPoint.zero
    private(set) var requested: CGRect

    init(target: ResizeTarget, frame: CGRect, press: CGPoint, displays: [DragDisplay]) {
        self.target = target
        start = frame
        requested = frame
        self.press = press
        self.displays = displays
        // Keep the initial gap if a window already sits within 8 pt of an edge.
        let occupied = displays.map(\.workArea).filter { $0.intersects(frame) }
        resizeLimits =
            occupied.isEmpty
            ? .infinite
            : occupied.reduce(frame) {
                $0.union($1.insetBy(dx: 8, dy: 8))
            }
    }

    mutating func destination(at point: CGPoint, actual: CGRect) -> CGRect {
        let travel = CGPoint(x: (point.x - press.x).rounded(), y: (point.y - press.y).rounded())
        if target == .move {
            // Constrain only the displayed frame so the original grab point survives edge contact.
            requested = start.offsetBy(dx: travel.x, dy: travel.y)
            return reachable(requested, pointer: point)
        }

        let dx = travel.x - previous.x
        let dy = travel.y - previous.y
        previous = travel
        // At a size limit, reverse from the accepted edge, without first
        // making the pointer travel back through the rejected distance.
        func dimension(_ wanted: CGFloat, _ accepted: CGFloat, _ delta: CGFloat) -> CGFloat {
            let reversing = (wanted - accepted) * delta < 0
            return max(1, (reversing ? accepted : wanted) + delta)
        }
        let size = CGSize(
            width: dimension(requested.width, actual.width, dx * CGFloat(target.column.rawValue)),
            height: dimension(requested.height, actual.height, dy * CGFloat(target.row.rawValue))
        )
        requested = target.anchored(size: size, in: start).intersection(resizeLimits)
        return requested
    }

    private func reachable(_ proposed: CGRect, pointer: CGPoint) -> CGRect {
        var result = proposed
        var distance = CGFloat.infinity
        for candidate in displays {
            let screen = candidate.workArea
            let strip = min(64, proposed.width, screen.width)
            let x = min(max(proposed.minX, screen.minX + strip - proposed.width), screen.maxX - strip)
            let y = min(max(proposed.minY, screen.minY), screen.maxY - min(24, proposed.height))
            // Include the menu bar when identifying the pointer’s display.
            if candidate.frame.contains(pointer) {
                return CGRect(x: x, y: y, width: proposed.width, height: proposed.height)
            }
            // Fall back to the nearest reachable title bar for off-screen samples.
            let delta = hypot(x - proposed.minX, y - proposed.minY)
            if delta < distance {
                result.origin = CGPoint(x: x, y: y)
                distance = delta
            }
        }
        return result
    }
}
