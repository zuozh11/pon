import CoreGraphics
import Foundation

/// The app owns its size limits. Request the layout size, then anchor the
/// actual size to the chosen side. Coordinates here are top-left screen points.
package struct WindowDestination: Sendable {
    package let rect: CGRect
    package let area: CGRect
    package let gap: CGFloat

    package init(_ rect: CGRect, area: CGRect, gap: CGFloat) {
        self.rect = rect
        self.area = area
        self.gap = gap
    }

    package func fitting(_ size: CGSize) -> CGRect {
        guard size != rect.size else { return rect }
        func pin(
            _ start: CGFloat, _ length: CGFloat, _ actual: CGFloat,
            _ low: CGFloat, _ high: CGFloat
        ) -> CGFloat {
            guard length != actual else { return start }
            let leading = abs(start - low - gap) < 2
            let trailing = abs(start + length - high + gap) < 2
            var value = start
            if abs(start + length / 2 - (low + high) / 2) < 1 {
                value = floor((low + high - actual) / 2)
            } else if trailing {
                value = start + length - actual
            }
            let margin = (leading || trailing) && actual + 2 * gap <= high - low ? gap : 0
            return max(low + margin, min(value, high - actual - margin))
        }
        return CGRect(
            x: pin(rect.minX, rect.width, size.width, area.minX, area.maxX),
            y: pin(rect.minY, rect.height, size.height, area.minY, area.maxY),
            width: size.width, height: size.height)
    }

    package func accepts(_ actual: CGRect) -> Bool {
        actual.isUsable && actual.matchesPlacement(fitting(actual.size))
    }
}

extension CGRect {
    // Keep the opposite outer edge. If neither minimum fits, let the windows
    // overlap instead of moving either of them off the display.
    package func makingRoom(for actual: CGRect, insteadOf planned: CGRect, gap: CGFloat) -> CGRect {
        var result = self
        if actual.width > planned.width, min(maxY, planned.maxY) > max(minY, planned.minY) {
            if abs(planned.maxX + gap - minX) < 2 {
                result.size.width = max(1, maxX - max(minX, actual.maxX + gap))
                result.origin.x = maxX - result.width
            } else if abs(maxX + gap - planned.minX) < 2 {
                result.size.width = max(1, min(width, actual.minX - gap - minX))
            }
        }
        if actual.height > planned.height, min(maxX, planned.maxX) > max(minX, planned.minX) {
            if abs(planned.maxY + gap - minY) < 2 {
                result.size.height = max(1, maxY - max(minY, actual.maxY + gap))
                result.origin.y = maxY - result.height
            } else if abs(maxY + gap - planned.minY) < 2 {
                result.size.height = max(1, min(height, actual.minY - gap - minY))
            }
        }
        return result
    }
}
