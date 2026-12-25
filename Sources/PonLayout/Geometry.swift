import CoreGraphics
import Foundation

extension CGRect {
    package var center: CGPoint { .init(x: midX, y: midY) }
    package var isUsable: Bool {
        minX.isFinite && minY.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
    }
}

// The compositor can trail a fast pointer by several events. Match only
// real positions from this press, not a wider rectangle around the cursor.
package struct DragTrail: Sendable {
    package init() {}
    private var samples: [(CGPoint, TimeInterval)] = []

    package mutating func note(_ point: CGPoint, at time: TimeInterval) {
        if samples.count == 32 { samples.removeFirst() }
        samples.append((point, time))
    }

    package func matches(
        _ live: CGRect, from initial: CGRect, down: CGPoint, latest: CGPoint,
        visibleTop: CGFloat?, at time: TimeInterval
    ) -> Bool {
        if live.followsDrag(from: initial, down: down, to: latest, visibleTop: visibleTop) { return true }
        return samples.reversed().contains { point, stamp in
            time - stamp <= 0.08 && live.followsDrag(from: initial, down: down, to: point, visibleTop: nil)
        }
    }
}

extension CGRect {
    // AppKit can pin a title bar below the menu bar while the pointer continues upward.
    package func followsDrag(from initial: CGRect, down: CGPoint, to point: CGPoint, visibleTop: CGFloat?) -> Bool {
        let dx = minX - initial.minX
        let dy = minY - initial.minY
        guard size == initial.size, hypot(dx, dy) > 2, abs(dx - (point.x - down.x)) < 3 else { return false }
        let expectedY = initial.minY + point.y - down.y
        if abs(minY - expectedY) < 3 { return true }
        guard let visibleTop, expectedY < visibleTop, point.y < down.y else { return false }
        return abs(minY - visibleTop) < 3
    }

    // Matching sizes alone can leave the dragged window under the companion picker.
    package func matchesPlacement(_ target: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(minX - target.minX) < tolerance && abs(minY - target.minY) < tolerance
            && abs(width - target.width) < tolerance && abs(height - target.height) < tolerance
    }

    // Only the capsule accepts a drop. The larger panel is transparent
    // around it so that icon arcs and the shadow have room to draw.
    package var swapZone: CGRect {
        guard !isNull, isUsable, width >= 64, height >= 48 else { return .null }
        let rect = capsule(at: 0.84 * min(1, width / 166, height / 96))
        return CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width, height: rect.height)
    }

    package var exchangeScale: CGFloat { min(0.84, width / 166, height / 96) }
    package var exchangeCapsule: CGRect { capsule(at: exchangeScale) }

    private func capsule(at scale: CGFloat) -> CGRect {
        return CGRect(x: midX - 76 * scale, y: midY - 30 * scale, width: 152 * scale, height: 60 * scale)
    }

    package var swapCanvas: CGRect {
        let scale = height / 60
        return insetBy(dx: -7 * scale, dy: -18 * scale)
    }

    private func capsuleDistanceSquared(to rect: CGRect) -> CGFloat {
        let r = height / 2
        let dx = max(0, minX + r - rect.maxX, rect.minX - (maxX - r))
        let dy = max(0, midY - rect.maxY, rect.minY - midY)
        return dx * dx + dy * dy
    }

    package func swapDistance(to point: CGPoint) -> CGFloat {
        max(0, sqrt(capsuleDistanceSquared(to: CGRect(origin: point, size: .zero))) - height / 2)
    }

    package func swapContains(_ point: CGPoint) -> Bool {
        contains(point) && capsuleDistanceSquared(to: CGRect(origin: point, size: .zero)) <= height * height / 4
    }

    package func swapIntersects(_ cover: CGRect) -> Bool {
        intersects(cover) && capsuleDistanceSquared(to: cover) < height * height / 4
    }
}

extension CGRect {
    /// Keep the same relative grab point when pulling a snapped window free.
    package func restored(size: CGSize, press: CGPoint, location: CGPoint, titleBar: Bool) -> CGRect {
        let dx = (press.x - minX) * size.width / width
        let dy = (press.y - minY) * (titleBar ? 1 : size.height / height)
        return CGRect(
            x: (location.x - dx).rounded(), y: (location.y - dy).rounded(),
            width: size.width, height: size.height)
    }

    package func centered(in area: CGRect) -> CGRect {
        let width = min(width, area.width)
        let height = min(height, area.height)
        return CGRect(
            x: (area.midX - width / 2).rounded(), y: (area.midY - height / 2).rounded(),
            width: width, height: height)
    }

    package func transferred(from area: CGRect, to other: CGRect, gap: CGFloat, margin: CGFloat? = nil) -> CGRect {
        for tile in Tile.allCases where matchesPlacement(tile.frame(area, gap: gap, margin: margin)) {
            return tile.frame(other, gap: gap, margin: margin)
        }
        let size = CGSize(width: min(width, other.width), height: min(height, other.height))
        func offset(_ position: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
            guard from > 0 else { return (to / 2).rounded() }
            return (min(1, max(0, position / from)) * to).rounded()
        }
        let x = offset(minX - area.minX, area.width - width, other.width - size.width)
        let y = offset(minY - area.minY, area.height - height, other.height - size.height)
        return CGRect(origin: CGPoint(x: other.minX + x, y: other.minY + y), size: size)
    }
}
