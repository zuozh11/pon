import AppKit

@MainActor
final class DragFeedbackOverlay {
    private let panel = makePanel(frame: .zero)
    private let view = ResizeRegionPreviewView(frame: .zero)

    init() {
        panel.contentView = view
        panel.setAccessibilityElement(false)
    }

    func show(_ target: ResizeTarget, frame: CGRect, options: Preferences) {
        if view.centerFraction != options.centerFraction || view.accent != options.tint.color {
            view.centerFraction = options.centerFraction
            view.accent = options.tint.color
            view.needsDisplay = true
        }
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        var rect = frame
        rect.origin.y = top - frame.maxY
        if view.target != target { view.target = target }
        if panel.frame != rect { panel.setFrame(rect, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }

    private static func makePanel(frame: NSRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary,
        ]
        return panel
    }
}

private final class ResizeRegionPreviewView: NSView {
    var centerFraction: CGFloat = 0.25
    var accent = NSColor.controlAccentColor
    var target: ResizeTarget = .move {
        didSet {
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let center = ResizeTarget.move.region(in: bounds, center: centerFraction)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).addClip()
        accent.withAlphaComponent(0.052).setFill()
        NSRect(x: center.minX, y: bounds.minY, width: center.width, height: bounds.height).fill()
        NSRect(x: bounds.minX, y: center.minY, width: bounds.width, height: center.height).fill()

        accent.withAlphaComponent(0.15).setFill()
        target.region(in: bounds, center: centerFraction).fill()

        let grid = NSBezierPath()
        for x in [center.minX, center.maxX] {
            grid.move(to: NSPoint(x: x, y: bounds.minY))
            grid.line(to: NSPoint(x: x, y: bounds.maxY))
        }
        for y in [center.minY, center.maxY] {
            grid.move(to: NSPoint(x: bounds.minX, y: y))
            grid.line(to: NSPoint(x: bounds.maxX, y: y))
        }
        NSColor.black.withAlphaComponent(0.14).setStroke()
        grid.lineWidth = 1.6
        grid.stroke()
        grid.lineWidth = 0.9
        NSColor.white.withAlphaComponent(0.67).setStroke()
        grid.stroke()

        let active = target.region(in: bounds, center: centerFraction).insetBy(dx: 1.5, dy: 1.5)
        let handle = NSBezierPath(roundedRect: active, xRadius: 9, yRadius: 9)
        accent.withAlphaComponent(0.85).setStroke()
        handle.lineWidth = 2
        handle.stroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        border.lineWidth = 1
        accent.withAlphaComponent(0.8).setStroke()
        border.stroke()
    }
}
