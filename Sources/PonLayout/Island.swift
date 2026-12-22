import CoreGraphics
import Foundation

package struct Island: Equatable, Sendable {
    // The same tile can belong to different layouts, e.g. the two left halves.
    package static let layouts = [[Tile.full], Tile.halves, Tile.wideLeft, [.left, .tr, .br], Tile.quarters]
    package let screen: CGRect
    package let frame: CGRect
    package let scale: CGFloat
    package let cells: [Cell]
    package var width: CGFloat { 800 }
    package var height: CGFloat { cells[0].rect.minY + 118 }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.screen == rhs.screen && lhs.frame == rhs.frame
    }

    package static func top(in area: CGRect, inset: CGFloat) -> Island {
        let scale = min(1, area.width / 800, (area.height - inset) / 154)
        let y = ceil(inset / scale) + 12
        let frame = CGRect(x: area.midX - 400 * scale, y: area.minY, width: 800 * scale, height: (y + 118) * scale)
        return Island(screen: area, frame: frame, scale: scale, cells: buildCells(x: 33, width: 114, y: y))
    }

    package func index(at point: CGPoint) -> Int? {
        let q = CGPoint(x: (point.x - frame.minX) / scale, y: (point.y - frame.minY) / scale)
        return cells.firstIndex { $0.rect.contains(q) }
    }
    package typealias Cell = (tile: Tile, rect: CGRect, layout: [Tile])
    private static func buildCells(x start: CGFloat, width: CGFloat, y: CGFloat) -> [Cell] {
        return Self.layouts.enumerated().flatMap { index, layout in
            let x = start + (width + 10) * CGFloat(index)
            let half = width / 2
            let wide = (width * 2 / 3).rounded()
            return layout.map { tile in
                let right = tile == .right || tile == .tr || tile == .br
                let lower = tile == .bl || tile == .br
                let halfHeight = lower || tile == .tl || tile == .tr
                let rect = CGRect(
                    x: x + (right ? half : tile == .last ? wide : 0), y: y + (lower ? 42 : 0),
                    width: tile == .full ? width : tile == .leading ? wide : tile == .last ? width - wide : half,
                    height: halfHeight ? 42 : 84)
                return (tile, rect, layout)
            }
        }
    }
}
package struct Hover: Sendable {
    package init() {}
    package var expanded = false
    package var index: Int?
    package var tile: Tile?
    package var fitted: CGRect?
    package private(set) var remaining: [Tile] = []
    package var previewsEdge: Bool { tile != nil && !expanded }
    package var allowsSwap: Bool { tile == nil && !expanded }
    // DragShelf owns entry and exit. A cell changes the selection immediately.
    package mutating func select(_ p: CGPoint, in island: Island) {
        self = Hover()
        expanded = true
        guard let i = island.index(at: p) else { return }
        let cell = island.cells[i]
        index = i
        tile = cell.tile
        remaining = cell.layout.filter { $0 != cell.tile }
    }

    package mutating func updateEdge(_ p: CGPoint, screen s: CGRect, enabled: Bool, threshold: CGFloat = 16) {
        let prior = tile
        self = Hover()
        guard enabled else { return }
        let x = p.x - s.minX
        let y = p.y - s.minY
        let w = s.width
        let h = s.height
        let left = x < w / 2
        let side = min(x, w - x)
        let end = min(y, h - y)
        let upper = y < h / 2
        if side <= 40 && end <= 40 {
            tile = upper ? (left ? .tl : .tr) : (left ? .bl : .br)
        } else if side <= threshold {
            tile = end <= 160 ? (upper ? .top : .bottom) : (left ? .left : .right)
        } else if y <= threshold {
            tile = .full
        } else if h - y <= threshold {
            if x < w / 3 {
                tile = .first
            } else if x >= 2 * w / 3 {
                tile = .last
            } else if prior == .first || prior == .leading {
                tile = .leading
            } else if prior == .last || prior == .trailing {
                tile = .trailing
            } else {
                tile = .middle
            }
        }
    }
}
