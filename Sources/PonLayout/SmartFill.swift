import CoreGraphics
import Foundation

extension Tile {
    // Mirror the workspace so the requested corner is always bottom right.
    // Corners can follow either neighbor independently. Half-screen snaps
    // require a neighbor spanning the entire opposite edge.
    package func smartFill(in area: CGRect, gap: CGFloat, margin: CGFloat? = nil, neighbors: [CGRect]) -> CGRect? {
        let horizontal = self == .left || self == .right || Self.quarters.contains(self)
        let vertical = self == .top || self == .bottom || Self.quarters.contains(self)
        guard horizontal || vertical else { return nil }
        let left = self == .left || self == .tl || self == .bl
        let top = self == .top || self == .tl || self == .tr
        func mirror(_ rect: CGRect) -> CGRect {
            CGRect(
                x: left ? 2 * area.midX - rect.maxX : rect.minX,
                y: top ? 2 * area.midY - rect.maxY : rect.minY,
                width: rect.width, height: rect.height)
        }
        let bounds = Tile.full.frame(area, gap: gap, margin: margin)
        let frames = neighbors.filter {
            area.insetBy(dx: -2, dy: -2).contains($0) && min($0.width, $0.height) >= 64
        }.map(mirror)
        // Accept both flush manual layouts and Pon!'s outer margins.
        func atLeft(_ r: CGRect) -> Bool { r.minX <= bounds.minX + 2 }
        func atTop(_ r: CGRect) -> Bool { r.minY <= bounds.minY + 2 }
        func atRight(_ r: CGRect) -> Bool { r.maxX >= bounds.maxX - 2 }
        func atBottom(_ r: CGRect) -> Bool { r.maxY >= bounds.maxY - 2 }

        let standard = mirror(frame(area, gap: gap, margin: margin))
        let beside = frames.first { atLeft($0) && atBottom($0) && (vertical || atTop($0)) }
        let above = frames.first { atTop($0) && atRight($0) && (horizontal || atLeft($0)) }
        let x = horizontal ? beside.map { $0.maxX + gap } ?? standard.minX : standard.minX
        let y = vertical ? above.map { $0.maxY + gap } ?? standard.minY : standard.minY
        guard x != standard.minX || y != standard.minY,
            bounds.maxX - x >= 64, bounds.maxY - y >= 64
        else { return nil }
        // Reject a diagonal window that ends before the proposed shared edge.
        if horizontal, vertical, let beside, let above,
            beside.minY > y + 2 || above.minX > x + 2
        {
            return nil
        }
        return mirror(CGRect(x: x, y: y, width: bounds.maxX - x, height: bounds.maxY - y))
    }
}
