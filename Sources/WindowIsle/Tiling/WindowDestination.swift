import AppKit

/// The app owns its size limits. Request the layout size, then anchor the
/// actual size to the chosen side. Coordinates here are top-left screen points.
struct WindowDestination: Sendable {
    let rect: CGRect
    let area: CGRect
    let gap: CGFloat

    @MainActor init(_ rect: CGRect, options: Preferences) {
        self.rect = rect
        area = NSScreen.owning(rect).map { options.tilingArea(on: $0) } ?? rect
        gap = options.spacing
    }

    func fitting(_ size: CGSize) -> CGRect {
        guard size != rect.size else { return rect }
        func pin(_ start: CGFloat, _ length: CGFloat, _ actual: CGFloat,
                 _ low: CGFloat, _ high: CGFloat) -> CGFloat {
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
        return CGRect(x: pin(rect.minX, rect.width, size.width, area.minX, area.maxX),
                      y: pin(rect.minY, rect.height, size.height, area.minY, area.maxY),
                      width: size.width, height: size.height)
    }

    func accepts(_ actual: CGRect) -> Bool {
        actual.isUsable && actual.matchesPlacement(fitting(actual.size), tolerance: 2)
    }

    // Only correct a position we just requested, or a size-only write at the
    // starting origin. A different position belongs to another interaction.
    func align(_ window: Window, observed: CGRect?, from start: CGRect, active: () -> Bool) -> CGRect? {
        guard let actual = observed, actual.isUsable, actual.size != rect.size, !accepts(actual),
              actual.origin == rect.origin || actual.origin == start.origin,
              active() else { return observed }
        window.withImmediateFrameChanges {
            guard window.frame == actual, active() else { return }
            window.setPosition(fitting(actual.size).origin)
        }
        return window.frame
    }
}

extension CGRect {
    // Keep the opposite outer edge. If neither minimum fits, let the windows
    // overlap instead of moving either of them off the display.
    func makingRoom(for actual: CGRect, insteadOf planned: CGRect, gap: CGFloat) -> CGRect {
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
