import AppKit
import PonLayout

extension WindowDestination {
    @MainActor init(_ rect: CGRect, options: Preferences) {
        let area = NSScreen.owning(rect).map { options.tilingArea(on: $0) } ?? rect
        self.init(rect, area: area, gap: options.spacing)
    }

    // Only correct a position we just requested, or a size-only write at the
    // starting origin. A different position belongs to another interaction.
    func align(_ window: Window, observed: CGRect?, from start: CGRect, active: () -> Bool) -> CGRect? {
        guard let actual = observed, actual.isUsable, actual.size != rect.size, !accepts(actual),
            actual.origin == rect.origin || actual.origin == start.origin,
            active()
        else { return observed }
        window.withImmediateFrameChanges {
            guard window.frame == actual, active() else { return }
            window.setPosition(fitting(actual.size).origin)
        }
        return window.frame
    }
}
